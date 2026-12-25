import AVFoundation
import Foundation
import GRDB

public enum MeetingTrack: String, Codable, CaseIterable, Sendable { case microphone, system }
public struct MeetingDraft: Codable, Identifiable, Sendable {
    public var id: String
    public var createdAt: Date
    public var microphone: Bool
    public var interruptions: [String] = []
    /// Set when one app was chosen instead of All Apps, so its silence means something is missing (AD-300).
    public var choseApplication: Bool?
    /// Set when that app was FaceTime or Phone, so its silence is the other person's (AD-379).
    public var choseCallApp: Bool?
    /// False for a recording of the microphone alone, which misses no app audio (AD-317).
    public var appAudio: Bool?
    /// What a source did not deliver, known once the recording has stopped. Long enough to matter.
    public var losses: [MeetingLoss]?
    /// Older drafts do not say. An iPhone can record only its microphone.
    var recordsApps: Bool {
        #if os(macOS)
        appAudio ?? true
        #else
        appAudio ?? false
        #endif
    }
}
public enum MeetingError: LocalizedError {
    case storage, invalidClock, permission, noDisplay, sourceGone, diskSpace, noAudio
    /// Too little space to begin, so nothing was recorded.
    case diskSpaceToStart(Int64)
    public var errorDescription: String? {
        switch self {
        case .storage: return String(localized: "The recording could not be saved. Check disk access, then recover it from Transcribe.", bundle: .module)
        case .invalidClock: return String(localized: "The audio device's timing changed, so recording stopped. What was recorded is saved in Transcribe.", bundle: .module)
        case .permission: return String(localized: "Allow Microphone and Screen & System Audio Recording in System Settings, then try again.", bundle: .module)
        case .noDisplay: return String(localized: "No display is available for app audio capture. Connect a display and try again.", bundle: .module)
        case .sourceGone: return String(localized: "The selected app is no longer running. Choose it again.", bundle: .module)
        case .diskSpace: return String(localized: "There isn’t enough disk space to save the recording. Free up space, then recover it from Transcribe.", bundle: .module)
        case .noAudio: return String(localized: "No audio was received. Check the selected app, microphone and permissions.", bundle: .module)
        case .diskSpaceToStart(let bytes):
            return String(localized: "Recording didn’t start because disk space is low. Free up space until \(bytes.formatted(.byteCount(style: .file))) is available, then try again.", bundle: .module)
        }
    }
}

/// What a recording asks of the disk. Tests pass one that is full or fails, so none is ever filled (AD-317).
struct RecordingDisk {
    /// Kept free for everything else on the device.
    static let reserve: Int64 = 256 * 1_024 * 1_024
    var write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
    var synchronize: (FileHandle) throws -> Void = { try $0.synchronize() }
    var available: (URL) throws -> Int64? = {
        try $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }
}

/// Single serial capture queue owns this writer. Raw PCM files survive process interruption;
/// their lengths, rather than a buffered header, determine the recoverable duration.
public final class MeetingAudioWriter {
    public static let sampleRate = 16_000
    private let folder: URL
    private var handles: [MeetingTrack: FileHandle] = [:]
    private var ends: [MeetingTrack: Int] = [:]
    /// Breaks after which the microphone went on.
    private var breaks = MeetingLoss(track: .microphone, start: 0, seconds: 0, isUntilEnd: false)
    private(set) var draft: MeetingDraft
    private let disk: RecordingDisk
    private var lastSyncFrame = 0
    private var closed = false
    public var duration: Double { Double(ends.values.max() ?? 0) / 16_000 }
    public var id: String { draft.id }
    public func end(of track: MeetingTrack) -> Double { Double(ends[track] ?? 0) / 16_000 }
    public convenience init(directory: URL, microphone: Bool) throws {
        try self.init(directory: directory, microphone: microphone, appAudio: nil, disk: RecordingDisk())
    }
    init(directory: URL, microphone: Bool, appAudio: Bool?, disk: RecordingDisk) throws {
        self.disk = disk
        let root = directory.appendingPathComponent("MeetingStaging", isDirectory: true)
        try MeetingAudioStore.ensureDirectory(root)
        draft = MeetingDraft(id: UUID().uuidString, createdAt: Date(), microphone: microphone, appAudio: appAudio)
        folder = root.appendingPathComponent(draft.id, isDirectory: true)
        try MeetingAudioStore.ensureDirectory(folder)
        do {
            try MeetingAudioStore.save(draft, in: folder)
            for track in MeetingTrack.allCases {
                let url = folder.appendingPathComponent(track.rawValue + ".pcm")
                guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw MeetingError.storage }
                handles[track] = try FileHandle(forWritingTo: url)
            }
        } catch {
            // This folder is new and nothing was captured. Left with a missing track, it could never be recovered.
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
    deinit { for handle in handles.values { try? handle.close() } }
    /// Offset is measured on the common SCStream presentation clock, not callback arrival time.
    public func append(_ samples: [Float], track: MeetingTrack, at seconds: Double) throws {
        guard !closed, seconds.isFinite, seconds > -5, seconds <= MediaConfiguration.maximumDuration,
              !samples.isEmpty, samples.count <= 5 * Self.sampleRate,
              samples.allSatisfy(\.isFinite), let handle = handles[track] else { throw MeetingError.invalidClock }
        let start = Int((seconds * 16_000).rounded())
        let previous = ends[track] ?? 0
        let skipped = max(0, previous - start)
        guard skipped < samples.count else { return } // Duplicate or late buffer; never overwrite captured audio.
        let position = max(previous, start)
        let count = min(samples.count - skipped, Int(MediaConfiguration.maximumDuration * 16_000) - position)
        guard count > 0 else { throw MediaError.tooLong }
        let missing = Double(position - previous) / 16_000
        if track == .microphone, missing >= (previous == 0 ? MeetingLoss.opening : MeetingLoss.shortestBreak) {
            if breaks.seconds == 0 { breaks.start = Double(previous) / 16_000 }
            breaks.seconds += missing
        }
        if position - previous > 4_000 {
            try note(String(localized: "\(track.displayName) gap at \(NumberText.decimal(Double(previous) / 16_000)) seconds (\(NumberText.decimal(Double(position - previous) / 16_000)) seconds).", bundle: .module))
        }
        let pcm = samples[skipped..<(skipped + count)].map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }
        try handle.seek(toOffset: UInt64(position * 2)) // Sparse holes preserve missing time without unbounded allocations.
        try pcm.withUnsafeBytes { try disk.write(handle, Data($0)) }
        ends[track] = position + count
        if position + count - lastSyncFrame >= 32_000 {
            try disk.synchronize(handle); lastSyncFrame = position + count
            // Saving writes the recording once more, in stereo, before the tracks are removed.
            let finished = Int64(ends.values.max() ?? 0) * 4
            if let free = try disk.available(folder), free < RecordingDisk.reserve + finished { throw MeetingError.diskSpace }
        }
    }
    public func note(_ issue: String) throws {
        if draft.interruptions.count < 100 && !draft.interruptions.contains(issue) {
            draft.interruptions.append(issue)
            try MeetingAudioStore.save(draft, in: folder)
        }
    }
    func noteChosenApplication(isCallApp: Bool = false) throws {
        draft.choseApplication = true
        draft.choseCallApp = isCallApp ? true : nil
        try MeetingAudioStore.save(draft, in: folder)
    }
    /// `stoppedAt` is when the recording was stopped, on the clock of `append`. Without it, sources
    /// that fell silent together leave no trace.
    public func finish(reason: String? = nil, stoppedAt: Double? = nil) throws -> MeetingDraft {
        guard !closed else { return draft }
        let longest = ends.values.max() ?? 0
        var stop = Double(longest) / 16_000
        // The last buffers of a recording that is well come up to half a second before it stops.
        if let stoppedAt, stoppedAt.isFinite, stoppedAt - stop >= MeetingLoss.shortestBreak { stop = min(stoppedAt, MediaConfiguration.maximumDuration) }
        let recorded = MeetingTrack.allCases.filter { $0 == .system ? draft.recordsApps : draft.microphone }
        let untilEnd = recorded.compactMap { MeetingLoss.untilEnd($0, end: end(of: $0), stop: stop) }
        draft.losses = [breaks].filter { $0.seconds >= MeetingLoss.shortestTold } + untilEnd
        if let reason { try note(reason) }
        if draft.recordsApps && (ends[.system] ?? 0) == 0 { try note(MeetingAudioStore.noAppAudio) }
        if draft.microphone && (ends[.microphone] ?? 0) == 0 { try note(MeetingAudioStore.noMicrophoneAudio) }
        for track in recorded where ends[track] != nil {
            if let loss = untilEnd.first(where: { $0.track == track }) { try note(loss.message) }
            else if stop - end(of: track) > 0.25 {
                try note(String(localized: "\(track.displayName) ended \(NumberText.decimal(stop - end(of: track))) seconds before the recording stopped.", bundle: .module))
            }
        }
        for handle in handles.values { try disk.synchronize(handle); try handle.close() }
        handles.removeAll(); closed = true
        guard longest > 0 else { throw MeetingError.noAudio }
        return draft
    }
}

public enum MeetingAudioStore {
    static var noAppAudio: String { String(localized: "No app audio was received.", bundle: .module) }
    static var noCallAudio: String { String(localized: "No call audio was received, so the other person may be missing from this recording.", bundle: .module) }
    static var noMicrophoneAudio: String { String(localized: "No microphone audio was received.", bundle: .module) }
    static func ensureDirectory(_ url: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else { throw MeetingError.storage }
        } else { try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    }
    static func regular(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.referenceCount] as? NSNumber)?.intValue == 1 else { throw MeetingError.storage }
    }
    static func save(_ draft: MeetingDraft, in folder: URL) throws {
        let url = folder.appendingPathComponent("session.json")
        try JSONEncoder().encode(draft).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    public static func drafts(in directory: URL) throws -> [MeetingDraft] { try scanDrafts(in: directory).drafts }
    public static func scanDrafts(in directory: URL) throws -> (drafts: [MeetingDraft], unreadable: Int) {
        let root = directory.appendingPathComponent("MeetingStaging")
        guard !UnreadableFile.isMissing(root) else { return ([], 0) }
        try ensureDirectory(root)
        var drafts: [MeetingDraft] = []; var unreadable = 0
        for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where UUID(uuidString: folder.lastPathComponent) != nil {
            do {
                try ensureDirectory(folder)
                let url = folder.appendingPathComponent("session.json"); try regular(url)
                let draft = try JSONDecoder().decode(MeetingDraft.self, from: Data(contentsOf: url))
                guard draft.id == folder.lastPathComponent else { throw MeetingError.storage }
                drafts.append(draft)
            } catch { unreadable += 1 }
        }
        return (drafts.sorted { $0.createdAt < $1.createdAt }, unreadable)
    }
    /// Mix captured sources equally into both playback channels using bounded reads.
    public static func recover(_ draft: MeetingDraft, directory: URL, history: HistoryStore, interrupted: Bool) throws -> RecordingAsset {
        try recover(draft, directory: directory, history: history, interrupted: interrupted, disk: RecordingDisk())
    }
    static func recover(_ draft: MeetingDraft, directory: URL, history: HistoryStore, interrupted: Bool, disk: RecordingDisk) throws -> RecordingAsset {
        guard UUID(uuidString: draft.id) != nil else { throw MeetingError.storage }
        let root = directory.appendingPathComponent("MeetingStaging")
        try ensureDirectory(root)
        let folder = root.appendingPathComponent(draft.id); try ensureDirectory(folder)
        // A crash after the SQL commit must not duplicate the recording on recovery.
        if let existing = try history.recording(id: draft.id) {
            guard existing.source == .meeting, history.audioURL(for: existing) != nil else { throw MeetingError.storage }
            try FileManager.default.removeItem(at: folder)
            return existing
        }
        let tracks = try MeetingTrack.allCases.map { track -> (FileHandle, Int) in
            let url = folder.appendingPathComponent(track.rawValue + ".pcm"); try regular(url)
            let bytes = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
            let count = (bytes?.intValue ?? 0) / 2
            guard count <= Int(MediaConfiguration.maximumDuration * 16_000) else { throw MediaError.tooLong }
            return (try FileHandle(forReadingFrom: url), count)
        }
        defer { for (handle, _) in tracks { try? handle.close() } }
        let length = tracks.map(\.1).max() ?? 0
        guard length > 0 else { throw MeetingError.noAudio }
        // Without room for the finished file, trying would only fill the disk.
        if let free = try disk.available(folder), free < Int64(length) * 4 { throw MeetingError.diskSpace }
        let sourceCount = Float(tracks.filter { $0.1 > 0 }.count)
        // A stream can deliver nothing but zeros. Any other sample counts; there is no level threshold.
        var heard = tracks.map { _ in false }
        let output = folder.appendingPathComponent("complete.wav")
        if FileManager.default.fileExists(atPath: output.path) { try regular(output); try FileManager.default.removeItem(at: output) }
        // Half a file would only take the space the next attempt needs.
        defer { try? FileManager.default.removeItem(at: output) }
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2)!
            let file = try AVAudioFile(forWriting: output, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
            for offset in stride(from: 0, to: length, by: 16_000) {
                let count = min(16_000, length - offset)
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
                buffer.frameLength = AVAudioFrameCount(count)
                for (channel, pair) in tracks.enumerated() {
                    let data = try pair.0.read(upToCount: count * 2) ?? Data()
                    if !heard[channel] { heard[channel] = data.contains { $0 != 0 } }
                    let pointer = buffer.floatChannelData![channel]
                    pointer.initialize(repeating: 0, count: count)
                    data.withUnsafeBytes { bytes in
                        for i in 0..<(data.count / 2) { pointer[i] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768 }
                    }
                }
                let left = buffer.floatChannelData![0]
                let right = buffer.floatChannelData![1]
                for frame in 0..<count {
                    // Average for headroom when both sources exist. A missing source
                    // does not halve the surviving source's volume.
                    let mixed = (left[frame] + right[frame]) / sourceCount
                    left[frame] = mixed
                    right[frame] = mixed
                }
                try file.write(from: buffer)
            }
        } // Close WAV before publishing its asset.
        var notes = draft.interruptions
        if interrupted { notes.insert(String(localized: "Recovered after recording was interrupted; the final audio may be incomplete.", bundle: .module), at: 0) }
        // With All Apps, a microphone that heard something can be a conversation in the room.
        let expectsAppAudio = draft.choseApplication == true || !heard[0]
        // A track without samples was never heard either. A microphone left out on purpose is not missing (AD-308).
        let missesApp = draft.recordsApps && (tracks[1].1 == 0 || (!heard[1] && expectsAppAudio))
        let missesMicrophone = draft.microphone && !heard[0]
        // The writer may have noted one of them already; one sentence covers both.
        notes.removeAll { $0 == noAppAudio || $0 == noMicrophoneAudio }
        if missesApp && missesMicrophone {
            notes.append(String(localized: "No app or microphone audio was received.", bundle: .module))
        } else if missesApp {
            notes.append(draft.choseCallApp == true ? noCallAudio : noAppAudio)
        } else if missesMicrophone {
            notes.append(noMicrophoneAudio)
        }
        // A recording that was cut off never compared where its sources ended. The files still show it.
        for (index, track) in MeetingTrack.allCases.enumerated() where tracks[index].1 > 0 && (track == .system ? draft.recordsApps : draft.microphone) {
            let losses = draft.losses?.filter { $0.track == track && $0.isUntilEnd }
                ?? [MeetingLoss.untilEnd(track, end: Double(tracks[index].1) / 16_000, stop: Double(length) / 16_000)].compactMap { $0 }
            for message in losses.map(\.message) {
                notes.removeAll { $0 == message }
                // "No microphone audio was received" already covers the end.
                if track == .system ? !missesApp : !missesMicrophone { notes.append(message) }
            }
        }
        let asset = try history.importRecording(from: output, source: .meeting, recordingID: draft.id,
            captureIssue: notes.isEmpty ? nil : FailureText.sentences(Array(Set(notes)).sorted()), createdAt: draft.createdAt)
        try FileManager.default.removeItem(at: folder)
        return asset
    }
    /// What became of recordings that were never finished.
    public struct Recovery: Sendable {
        public var saved: [RecordingAsset] = []
        /// Why some could not be saved this time, such as a full disk. Their audio is still in the folder.
        public var waiting: [any Error] = []
        /// Drafts whose files cannot be read. They stay too, but nothing can be promised about them.
        public var unreadable = 0
    }
    /// Saves each draft as a normal recording and removes the ones without a single byte (AD-317).
    /// Pass drafts listed before a new recording can start, so none of them is still being written.
    public static func recover(_ drafts: [MeetingDraft], directory: URL, history: HistoryStore) -> Recovery {
        var result = Recovery()
        for draft in drafts {
            if (try? discardEmpty(id: draft.id, directory: directory)) == true { continue }
            // A crash can leave part of a folder whose recording is already saved, so its files come second.
            do { result.saved.append(try recover(draft, directory: directory, history: history, interrupted: true)) }
            catch MeetingError.noAudio { result.unreadable += 1 } // Half a sample is not a sound, but it is not empty either.
            catch {
                // A missing track never comes back, unlike free space.
                if canRead(id: draft.id, directory: directory) { result.waiting.append(explained(error, at: directory)) } else { result.unreadable += 1 }
            }
        }
        return result
    }
    /// A full disk arrives as many different codes, some of them without words. Glyvox's own errors stay as they are.
    public static func explained(_ error: any Error, at directory: URL) -> any Error {
        explained(error, at: directory, disk: RecordingDisk())
    }
    static func explained(_ error: any Error, at directory: URL, disk: RecordingDisk) -> any Error {
        guard !FailureText.isOwn(error) else { return error }
        if (error as? DatabaseError)?.resultCode == .SQLITE_FULL { return MeetingError.diskSpace }
        var next: NSError? = error as NSError
        while let code = next {
            switch (code.domain, code.code) {
            case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)): return MeetingError.diskSpace
            default: next = code.userInfo[NSUnderlyingErrorKey] as? NSError
            }
        }
        // Audio frameworks report a write that failed, never why.
        if let free = try? disk.available(directory), free < RecordingDisk.reserve / 4 { return MeetingError.diskSpace }
        return error
    }
    private static func canRead(id: String, directory: URL) -> Bool {
        guard let folder = try? stagingFolder(id: id, directory: directory) else { return false }
        return MeetingTrack.allCases.allSatisfy { track in
            let url = folder.appendingPathComponent(track.rawValue + ".pcm")
            return (try? regular(url)) != nil && FileManager.default.isReadableFile(atPath: url.path)
        }
    }
    /// Whether both track files are there without a single byte. A file that cannot be checked throws.
    public static func isEmpty(id: String, directory: URL) throws -> Bool {
        let folder = try stagingFolder(id: id, directory: directory)
        for track in MeetingTrack.allCases {
            let url = folder.appendingPathComponent(track.rawValue + ".pcm"); try regular(url)
            guard (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue == 0 else { return false }
        }
        return true
    }
    /// Removes a draft only when it is empty, and says whether it did.
    @discardableResult
    public static func discardEmpty(id: String, directory: URL) throws -> Bool {
        guard try isEmpty(id: id, directory: directory) else { return false }
        try FileManager.default.removeItem(at: stagingFolder(id: id, directory: directory))
        return true
    }
    /// Never creates the folder: an empty one without its session would count as an unreadable recording.
    private static func stagingFolder(id: String, directory: URL) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw MeetingError.storage }
        let root = directory.appendingPathComponent("MeetingStaging")
        let folder = root.appendingPathComponent(id)
        for url in [root, folder] {
            guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else { throw MeetingError.storage }
        }
        return folder
    }
    public static func removeDrafts(in directory: URL) throws {
        let root = directory.appendingPathComponent("MeetingStaging")
        if !UnreadableFile.isMissing(root) { try ensureDirectory(root); try FileManager.default.removeItem(at: root) }
    }
}

extension MeetingTrack {
    /// The source named in recording notes.
    var displayName: String {
        self == .microphone ? String(localized: "Microphone", bundle: .module) : String(localized: "App audio", bundle: .module)
    }
}
