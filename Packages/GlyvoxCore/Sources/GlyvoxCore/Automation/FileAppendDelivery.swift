import Foundation
import Synchronization

/// Appends a profile's final text to a file the user chose (AD-104), for
/// example today's note. The path may contain `{date}`, `{time}` and `{app}`;
/// a model never decides where text is written. Files are coordinated, so an
/// iCloud folder such as an Obsidian vault is safe.
public enum FileAppendDelivery {
    public enum Failure: Error, LocalizedError {
        case unavailable(String)
        case write(String)
        /// Another program held the file, and nothing was or will be written.
        case busy
        /// Writing began, and how much of the text is in the file is unknown.
        case uncertain

        public var errorDescription: String? {
            switch self {
            case .unavailable(let reason): reason
            case .write(let reason): String(reason.prefix(300))
            case .busy: String(localized: "The file was busy, for example syncing or in use by another app.", bundle: .module)
            case .uncertain: String(localized: "Check the file before you add the text again.", bundle: .module)
            }
        }
    }

    /// The template with its fields filled in and `~` expanded.
    public static func resolvedPath(_ template: String, app: String?, date: Date = Date()) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "HH-mm"
        let appName = (app?.isEmpty == false ? app! : "Unknown App")
            .components(separatedBy: CharacterSet(charactersIn: "/:\\\0")).joined(separator: "-")
        let filled = template
            .replacingOccurrences(of: "{date}", with: day.string(from: date))
            .replacingOccurrences(of: "{time}", with: time.string(from: date))
            .replacingOccurrences(of: "{app}", with: appName)
        return (filled as NSString).expandingTildeInPath
    }

    /// Why text cannot be appended with this template now, or nil.
    public static func unavailableReason(template: String, app: String? = nil, date: Date = Date()) -> String? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return String(localized: "Choose a file for this profile's text.", bundle: .module) }
        let path = resolvedPath(trimmed, app: app, date: date)
        guard path.hasPrefix("/"), !path.contains("\0") else {
            return String(localized: "Choose the file using its full path.", bundle: .module)
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
            return isDirectory.boolValue ? String(localized: "The chosen path is a folder. Choose a file.", bundle: .module) : nil
        }
        return folderIssue((path as NSString).deletingLastPathComponent)
    }

    /// The same check before any app is known, for Settings and Home. A folder named after the
    /// app is left to the check a recording makes; the folders before it must exist (AD-360).
    public static func templateIssue(_ template: String, date: Date = Date()) -> String? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = (trimmed as NSString).deletingLastPathComponent
        guard let field = folder.range(of: "{app}"), let slash = folder[..<field.lowerBound].lastIndex(of: "/") else {
            return unavailableReason(template: trimmed, date: date)
        }
        let known = resolvedPath(String(folder[...slash]), app: nil, date: date)
        guard known.hasPrefix("/") else { return String(localized: "Choose the file using its full path.", bundle: .module) }
        return folderIssue(known)
    }

    private static func folderIssue(_ folder: String) -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            return String(localized: "The folder for this profile's file doesn't exist.", bundle: .module)
        }
        return nil
    }

    /// Writes that have not ended.
    static let running = FileWrites()

    /// Quitting ends the wait for a busy file, so the text can go to History instead (AD-360).
    public static func stopForQuit() { running.giveUpAll() }

    /// Adds `text` as its own line at the end of the file, creating it when needed. Another
    /// program can hold a file for as long as it likes, so the wait has a limit (AD-360).
    public static func append(_ text: String, template: String, app: String?, date: Date = Date()) async throws {
        try await append(text, template: template, app: app, date: date, timeout: 10, writes: running)
    }

    static func append(_ text: String, template: String, app: String?, date: Date = Date(), timeout: TimeInterval, writes: FileWrites,
                       write: @escaping @Sendable (String, URL) throws -> Void = { try appendLine($0, to: $1) }) async throws {
        try Task.checkCancellation()
        if let reason = unavailableReason(template: template, app: app, date: date) { throw Failure.unavailable(reason) }
        let url = URL(fileURLWithPath: resolvedPath(template.trimmingCharacters(in: .whitespacesAndNewlines), app: app, date: date))
        let pending = FileWrite()
        writes.add(pending)
        defer { writes.remove(pending) }
        let deadline = Task {
            try await Task.sleep(for: .seconds(timeout))
            pending.giveUp()
        }
        defer { deadline.cancel() }
        do {
            try await pending.run(at: url) { try write(text, $0) }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.write(error.localizedDescription)
        }
    }

    /// Leaves the file as it was when the line cannot be written in full. `write` is replaced in tests.
    static func appendLine(_ text: String, to url: URL,
                           write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }) throws {
        let manager = FileManager.default
        let isNew = !manager.fileExists(atPath: url.path)
        if isNew {
            guard manager.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        do {
            try addLine(text, to: url, write: write)
        } catch {
            // Only the empty file made above, never one that holds anything.
            if isNew, (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int == 0 { try? manager.removeItem(at: url) }
            throw error
        }
    }

    private static func addLine(_ text: String, to url: URL, write: (FileHandle, Data) throws -> Void) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        var prefix = ""
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            let last = try handle.read(upToCount: 1)
            if last != Data("\n".utf8) { prefix = "\n" }
            try handle.seekToEnd()
        }
        let line = Data((prefix + text + "\n").utf8)
        do {
            try write(handle, line)
        } catch {
            // Half a line would stay behind text that is reported as not added (AD-360). Only bytes
            // of this line are taken back, never what another program wrote meanwhile.
            guard (try? handle.seek(toOffset: end)) != nil, let left = try? handle.readToEnd() ?? Data(),
                  line.starts(with: left), (try? handle.truncate(atOffset: end)) != nil else { throw Failure.uncertain }
            throw error
        }
        // Some volumes report a failed write only here.
        do { try handle.close() } catch { throw Failure.uncertain }
    }
}

/// File writes that have not ended, so that quitting can end their wait.
final class FileWrites: Sendable {
    private let writes = Mutex<[FileWrite]>([])

    var count: Int { writes.withLock { $0.count } }
    func add(_ write: FileWrite) { writes.withLock { $0.append(write) } }
    func remove(_ write: FileWrite) { writes.withLock { $0.removeAll { $0 === write } } }
    func giveUpAll() { writes.withLock { $0 }.forEach { $0.giveUp() } }
}

/// One coordinated write. Its caller gets one answer: the result, or the first `giveUp`. After an
/// answer that nothing was written, nothing is written later either.
final class FileWrite: Sendable {
    private struct State {
        var hasBegun = false
        var answer: Result<Void, any Error>?
        var waiter: CheckedContinuation<Void, any Error>?
    }
    private let state = Mutex(State())
    /// Only the writing thread uses it, except for `cancel()`, which any thread may call.
    nonisolated(unsafe) private let coordinator = NSFileCoordinator()

    func run(at url: URL, _ write: @escaping @Sendable (URL) throws -> Void) async throws {
        // On a thread of its own: this blocks for as long as another program holds the file (AD-332).
        Task(executorPreference: BlockingWorkQueue(label: "com.ixchen.glyvox.file-output")) {
            self.answer(Result { try self.coordinate(at: url, write) })
        }
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, any Error>) in
            let answer = state.withLock { state in
                if state.answer == nil { state.waiter = waiter }
                return state.answer
            }
            if let answer { waiter.resume(with: answer) }
        }
    }

    /// Ends the wait for the file. A write that has begun gets one more second.
    func giveUp() {
        if answer(.failure(FileAppendDelivery.Failure.busy), beforeWriting: true) { return coordinator.cancel() }
        Task {
            try? await Task.sleep(for: .seconds(1))
            answer(.failure(FileAppendDelivery.Failure.uncertain))
        }
    }

    private func coordinate(at url: URL, _ write: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var written: Result<Void, any Error>?
        coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { target in
            guard begin() else { return }
            written = Result { try write(target) }
        }
        if let written { return try written.get() }
        if let coordinationError { throw coordinationError }
    }

    /// False once the caller was told that nothing was written.
    private func begin() -> Bool {
        state.withLock { state in
            guard state.answer == nil else { return false }
            state.hasBegun = true
            return true
        }
    }

    /// Only the first answer counts. True when this was it.
    @discardableResult private func answer(_ answer: Result<Void, any Error>, beforeWriting: Bool = false) -> Bool {
        let (isFirst, waiter) = state.withLock { state -> (Bool, CheckedContinuation<Void, any Error>?) in
            guard state.answer == nil, !(beforeWriting && state.hasBegun) else { return (false, nil) }
            state.answer = answer
            defer { state.waiter = nil }
            return (true, state.waiter)
        }
        waiter?.resume(with: answer)
        return isFirst
    }
}
