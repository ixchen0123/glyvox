import Foundation
import Observation
import Darwin

public enum DataCleanupScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case history, audio, historyAndAudio, reset
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .history: String(localized: "Remove History", bundle: .module)
        case .audio: String(localized: "Remove Audio Files", bundle: .module)
        case .historyAndAudio: String(localized: "Remove History and Audio Files", bundle: .module)
        case .reset: String(localized: "Reset App", bundle: .module)
        }
    }
    public var removesHistory: Bool { self != .audio }
    public var removesAudio: Bool { self != .history }
    public var explanation: String {
        switch self {
        case .history: String(localized: "Deletes dictation history, all transcripts and remembered speaker names. Recordings, settings and models stay.", bundle: .module)
        case .audio: String(localized: "Deletes all dictation audio and recordings, including interrupted ones. Saved text, settings and models stay.", bundle: .module)
        case .historyAndAudio: String(localized: "Deletes all dictation history, transcripts, remembered speaker names and recordings, including interrupted ones. Settings and models stay.", bundle: .module)
        case .reset: String(localized: "Deletes app data, settings, profiles, vocabulary, provider keys and downloaded models. Resets this app’s permissions and removes it from Login Items. Quit when finished to restart setup.", bundle: .module)
        }
    }
}

public struct CleanupPreview: Sendable {
    public var dictationCount: Int
    /// Every transcript of a recording in Transcribe, also an earlier version or an unfinished one.
    public var transcriptCount: Int
    public var recordingCount: Int
    public var audioBytes: Int64
    /// The part of `audioBytes` that `recordingCount` leaves out: interrupted recordings, unfinished imports and queued files.
    public var unfinishedAudioBytes: Int64
    public var managedBytes: Int64
    public var countsAvailable: Bool
    /// What Remove History deletes: both together.
    public var historyCount: Int { dictationCount + transcriptCount }
    public init(dictationCount: Int, transcriptCount: Int, recordingCount: Int, audioBytes: Int64,
                unfinishedAudioBytes: Int64 = 0, managedBytes: Int64, countsAvailable: Bool = true) {
        self.dictationCount = dictationCount; self.transcriptCount = transcriptCount; self.recordingCount = recordingCount
        self.audioBytes = audioBytes; self.unfinishedAudioBytes = unfinishedAudioBytes; self.managedBytes = managedBytes; self.countsAvailable = countsAvailable
    }
}

public enum CleanupError: LocalizedError {
    case busy, savingAudio, differentScope, invalidJournal, otherInstance, unsafeRoot, storageUnavailable, settingsStay, filesStay
    public var errorDescription: String? {
        switch self {
        case .storageUnavailable: String(localized: "History storage is unavailable. Check available disk space and reopen Glyvox.", bundle: .module)
        case .busy: String(localized: "Stop recording and wait for current work to finish before removing data.", bundle: .module)
        case .savingAudio: String(localized: "Audio is still being saved to a file. Wait until it is saved, or stop saving in History or Transcribe, before removing data.", bundle: .module)
        case .differentScope: String(localized: "Finish or stop the interrupted cleanup before starting another one.", bundle: .module)
        case .invalidJournal: String(localized: "The cleanup record could not be read, so that cleanup cannot be finished.", bundle: .module)
        case .otherInstance: String(localized: "Quit other Glyvox or Transcribar copies that share this data folder, then retry.", bundle: .module)
        case .unsafeRoot: String(localized: "The app data folder is not a regular local directory. Cleanup stopped without following its link.", bundle: .module)
        case .settingsStay: String(localized: "Some of Glyvox’s settings are still saved on this Mac. Choose Retry to remove them again.", bundle: .module)
        case .filesStay: String(localized: "Some app files are still on this Mac. Choose Retry to remove them again.", bundle: .module)
        }
    }
}

/// One durable, immutable deletion scope. Completed steps are never repeated by
/// Retry. Each step must tolerate a crash after its effect but before checkpoint.
/// `stop` gives up a cleanup that cannot be finished, so it never blocks Glyvox for good (AD-331).
@MainActor @Observable
public final class DataCleanupCoordinator {
    public struct Step {
        public let id: String
        public let title: String
        public let run: @MainActor () async throws -> Void
        public init(_ id: String, title: String, run: @escaping @MainActor () async throws -> Void) {
            self.id = id; self.title = title; self.run = run
        }
    }
    private struct Journal: Codable {
        var version = 1
        var scope: DataCleanupScope
        var completed: [String] = []
        /// Nil in records written before AD-331.
        var notes: Notes?
    }
    /// What the person has to know at the end, also when Glyvox was opened again meanwhile.
    public struct Notes: Codable, Equatable, Sendable {
        /// A transcript's provider IDs could not be read (AD-319).
        public var sonioxMayKeepAudio = false
        /// Dictation copies at providers that Reset could not delete (AD-324).
        public var copiesLeft: [String] = []
        public init() {}
    }
    public struct Stopped: Equatable, Sendable {
        /// Nil when the record could not be read.
        public let scope: DataCleanupScope?
        public let completedSteps: [String]
    }
    public private(set) var isRunning = false
    public private(set) var pendingScope: DataCleanupScope?
    public private(set) var completedSteps: [String] = []
    public private(set) var currentStep: String?
    public private(set) var error: String?
    public private(set) var finishedScope: DataCleanupScope?
    /// The scope that failed before anything was deleted. It can be asked for again.
    public private(set) var refusedScope: DataCleanupScope?
    public private(set) var stopped: Stopped?
    /// Saved with the next step.
    public var notes = Notes()
    /// After Reset, finished or stopped, this copy still holds in memory what was deleted, so it
    /// only quits: anything it saved would bring that back.
    public var needsReopening: Bool { finishedScope == .reset || stopped?.scope == .reset }
    public var blocksWork: Bool { isRunning || pendingScope != nil || invalidJournal || needsReopening }
    public var canStop: Bool { !isRunning && (pendingScope != nil || invalidJournal) }
    enum Moment { case starting, done, saved }
    /// Tests end a cleanup here as a crash would.
    @ObservationIgnored var onStep: (@MainActor (String, Moment) async throws -> Void)?
    private var invalidJournal = false
    private let journalURL: URL

    public init(directory: URL) {
        journalURL = directory.appendingPathComponent("cleanup.json")
        // One that cannot be reached may be unfinished, so it blocks work like one that cannot be read.
        guard !UnreadableFile.isMissing(journalURL) else { return }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: journalURL.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.referenceCount] as? NSNumber)?.intValue == 1 else { throw CleanupError.invalidJournal }
            let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
            guard journal.version == 1 else { throw CleanupError.invalidJournal }
            pendingScope = journal.scope; completedSteps = journal.completed; notes = journal.notes ?? Notes()
        } catch {
            invalidJournal = true; self.error = CleanupError.invalidJournal.localizedDescription
        }
    }

    public func execute(_ scope: DataCleanupScope, prepare: @MainActor () async throws -> Void,
                        steps: [Step], finish: @MainActor (Bool) -> Void = { _ in }) async {
        guard !isRunning, !needsReopening else { return }
        guard !invalidJournal else { error = CleanupError.invalidJournal.localizedDescription; return }
        guard pendingScope == nil || pendingScope == scope else { error = CleanupError.differentScope.localizedDescription; return }
        isRunning = true; error = nil; finishedScope = nil; refusedScope = nil; stopped = nil
        if pendingScope == nil { completedSteps = []; notes = Notes() }
        defer { isRunning = false; currentStep = nil; finish(finishedScope == scope) }
        do {
            // Preparation checks busy/sibling processes before any destructive step.
            try await prepare()
            try begin(scope)
            for step in steps where !completedSteps.contains(step.id) {
                currentStep = step.title
                try await onStep?(step.id, .starting)
                try await step.run()
                try await onStep?(step.id, .done)
                completedSteps.append(step.id)
                try checkpoint(scope)
                try await onStep?(step.id, .saved)
            }
            try FileManager.default.removeItem(at: journalURL)
            pendingScope = nil; completedSteps = []; finishedScope = scope
        } catch {
            self.error = error.localizedDescription
            if pendingScope == nil { refusedScope = scope }
        }
    }

    /// Nothing may be deleted before the record is on disk. Without one, as on a full disk, there
    /// is nothing to finish either, so Glyvox goes on as before.
    private func begin(_ scope: DataCleanupScope) throws {
        do { try checkpoint(scope) } catch {
            if pendingScope == nil {
                try? FileManager.default.removeItem(at: journalURL)
                if FileManager.default.fileExists(atPath: journalURL.path) { pendingScope = scope }
            }
            throw error
        }
        pendingScope = scope
    }

    /// Gives up an unfinished cleanup. Deletes nothing but its record: what was removed stays removed.
    public func stop() {
        guard canStop else { return }
        do {
            if !UnreadableFile.isMissing(journalURL) { try FileManager.default.removeItem(at: journalURL) }
        } catch { self.error = error.localizedDescription; return }
        stopped = Stopped(scope: pendingScope, completedSteps: completedSteps)
        pendingScope = nil; invalidJournal = false; completedSteps = []; error = nil
    }

    private func checkpoint(_ scope: DataCleanupScope) throws {
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Journal(scope: scope, completed: completedSteps, notes: notes))
        try data.write(to: journalURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journalURL.path)
        let handle = try FileHandle(forWritingTo: journalURL)
        defer { try? handle.close() }
        try handle.synchronize()
    }
}

/// One writer owns the data directory for its entire lifetime, including reset.
/// The lock file survives reset so another process cannot lock a different inode.
public final class DataDirectoryLease: Sendable {
    private let descriptor: Int32
    public let holdsLease = true
    public init(directory: URL) throws {
        try ManagedDataFiles.validateRoot(directory)
        let url = directory.appendingPathComponent(".glyvox-data.lock")
        descriptor = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(.EACCES) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor); throw CleanupError.otherInstance
        }
    }
    deinit { flock(descriptor, LOCK_UN); close(descriptor) }
}

public enum ManagedDataFiles {
    public static func validateRoot(_ directory: URL) throws {
        guard directory.isFileURL, directory.standardizedFileURL.path != "/",
              (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw CleanupError.unsafeRoot
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    public static func bytes(in directory: URL) throws -> Int64 {
        guard FileManager.default.fileExists(atPath: directory.path) else { return 0 }
        guard let iterator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in iterator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values.isSymbolicLink == true { iterator.skipDescendants(); continue }
            if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
        }
        return total
    }
    /// Everything audio cleanup deletes: saved recordings, unfinished imports and
    /// recordings, the copies a transcription queue keeps of its files, and what the
    /// `glyvox` command left on its way in or out.
    public static func audioBytes(in root: URL) throws -> Int64 {
        try bytes(in: root.appendingPathComponent("Recordings")) + unfinishedAudioBytes(in: root)
    }
    /// The same without the saved recordings, which are the only ones counted one by one.
    public static func unfinishedAudioBytes(in root: URL) throws -> Int64 {
        try ["MediaStaging", "MeetingStaging", "TranscriptionInputs", "Control/Staging"].reduce(0) { try $0 + bytes(in: root.appendingPathComponent($1)) }
    }
    /// The entire designated app-data root belongs to the app. Never follows
    /// symlink children; deleting a link leaves its external target untouched.
    public static func resetContents(in directory: URL) throws {
        try resetContents(in: directory) { try FileManager.default.removeItem(at: $0) }
    }
    /// Looks again after deleting: a file written meanwhile goes in a second round, and Reset is not
    /// done while anything stays (AD-346).
    static func resetContents(in directory: URL, remove: (URL) throws -> Void) throws {
        try validateRoot(directory)
        func contents() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { !["cleanup.json", ".glyvox-data.lock"].contains($0.lastPathComponent) }
        }
        for _ in 1...2 {
            let found = try contents()
            if found.isEmpty { return }
            for url in found { try remove(url) }
        }
        guard try contents().isEmpty else { throw CleanupError.filesStay }
    }
}
