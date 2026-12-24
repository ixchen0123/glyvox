import AVFoundation
import Foundation

public enum MeetingTrack: String, Codable, CaseIterable, Sendable { case microphone, system }
public struct MeetingDraft: Codable, Identifiable, Sendable {
    public var id: String
    public var createdAt: Date
    public var microphone: Bool
    public var interruptions: [String] = []
    /// Set when one app was chosen instead of All Apps, so its silence means something is missing (AD-300).
    public var choseApplication: Bool?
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
        case .diskSpace: return String(localized: "Recording stopped because disk space is low. Free space, then recover the saved audio from Transcribe.", bundle: .module)
        case .noAudio: return String(localized: "No audio was received. Check the selected app, microphone and permissions.", bundle: .module)
        case .diskSpaceToStart(let bytes):
            return String(localized: "Recording didn’t start because disk space is low. Free up space until \(bytes.formatted(.byteCount(style: .file))) is available, then try again.", bundle: .module)
        }
    }
}

/// Single serial capture queue owns this writer. Raw PCM files survive process interruption;
/// their lengths, rather than a buffered header, determine the recoverable duration.
public final class MeetingAudioWriter {
    public static let sampleRate = 16_000
    private let folder: URL
    private var handles: [MeetingTrack: FileHandle] = [:]
    private var ends: [MeetingTrack: Int] = [:]
    private var draft: MeetingDraft
    private var lastSyncFrame = 0
    private var closed = false
    public var duration: Double { Double(ends.values.max() ?? 0) / 16_000 }
    public var id: String { draft.id }
    public func end(of track: MeetingTrack) -> Double { Double(ends[track] ?? 0) / 16_000 }
    public init(directory: URL, microphone: Bool) throws {
        let root = directory.appendingPathComponent("MeetingStaging", isDirectory: true)
        try MeetingAudioStore.ensureDirectory(root)
        draft = MeetingDraft(id: UUID().uuidString, createdAt: Date(), microphone: microphone)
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
        if position - previous > 4_000 {
            try note(String(localized: "\(track.displayName) gap at \(NumberText.decimal(Double(previous) / 16_000)) seconds (\(NumberText.decimal(Double(position - previous) / 16_000)) seconds).", bundle: .module))
        }
        let pcm = samples[skipped..<(skipped + count)].map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }
        try handle.seek(toOffset: UInt64(position * 2)) // Sparse holes preserve missing time without unbounded allocations.
        try pcm.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        ends[track] = position + count
        if position + count - lastSyncFrame >= 32_000 {
            try handle.synchronize(); lastSyncFrame = position + count
            let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            if let free, free < 256 * 1_024 * 1_024 { throw MeetingError.diskSpace }
        }
    }
    public func note(_ issue: String) throws {
        if draft.interruptions.count < 100 && !draft.interruptions.contains(issue) {
            draft.interruptions.append(issue)
            try MeetingAudioStore.save(draft, in: folder)
        }
    }
    func noteChosenApplication() throws {
        draft.choseApplication = true
        try MeetingAudioStore.save(draft, in: folder)
    }
    public func finish(reason: String? = nil) throws -> MeetingDraft {
        guard !closed else { return draft }
        if let reason { try note(reason) }
        if (ends[.system] ?? 0) == 0 { try note(MeetingAudioStore.noAppAudio) }
        if draft.microphone && (ends[.microphone] ?? 0) == 0 { try note(MeetingAudioStore.noMicrophoneAudio) }
        let longest = ends.values.max() ?? 0
        for track in MeetingTrack.allCases where track == .system || draft.microphone {
            if let end = ends[track], longest - end > 4_000 { try note(String(localized: "\(track.displayName) ended \(NumberText.decimal(Double(longest - end) / 16_000)) seconds before the recording stopped.", bundle: .module)) }
        }
        for handle in handles.values { try handle.synchronize(); try handle.close() }
        handles.removeAll(); closed = true
        guard (ends.values.max() ?? 0) > 0 else { throw MeetingError.noAudio }
        return draft
    }
}

public enum MeetingAudioStore {
    static var noAppAudio: String { String(localized: "No app audio was received.", bundle: .module) }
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
        guard FileManager.default.fileExists(atPath: root.path) else { return ([], 0) }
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
        let sourceCount = Float(tracks.filter { $0.1 > 0 }.count)
        // A stream can deliver nothing but zeros. Any other sample counts; there is no level threshold.
        var heard = tracks.map { _ in false }
        let output = folder.appendingPathComponent("complete.wav")
        if FileManager.default.fileExists(atPath: output.path) { try regular(output); try FileManager.default.removeItem(at: output) }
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
        let missesApp = tracks[1].1 == 0 || (!heard[1] && expectsAppAudio)
        let missesMicrophone = draft.microphone && !heard[0]
        // The writer may have noted one of them already; one sentence covers both.
        notes.removeAll { $0 == noAppAudio || $0 == noMicrophoneAudio }
        if missesApp && missesMicrophone {
            notes.append(String(localized: "No app or microphone audio was received.", bundle: .module))
        } else if missesApp {
            notes.append(noAppAudio)
        } else if missesMicrophone {
            notes.append(noMicrophoneAudio)
        }
        let asset = try history.importRecording(from: output, source: .meeting, recordingID: draft.id,
            captureIssue: notes.isEmpty ? nil : FailureText.sentences(Array(Set(notes)).sorted()), createdAt: draft.createdAt)
        try FileManager.default.removeItem(at: folder)
        return asset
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
        if FileManager.default.fileExists(atPath: root.path) { try ensureDirectory(root); try FileManager.default.removeItem(at: root) }
    }
}

extension MeetingTrack {
    /// The source named in recording notes.
    var displayName: String {
        self == .microphone ? String(localized: "Microphone", bundle: .module) : String(localized: "App audio", bundle: .module)
    }
}
