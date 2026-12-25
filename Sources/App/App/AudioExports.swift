import Foundation
import GlyvoxCore
import Observation

/// Every copy of a saved recording on its way to a file of the person's own, whichever page or command
/// asked for it (AD-406). It outlives the page, so quitting can name what is not saved yet and a failure
/// is still shown when someone comes back.
@MainActor @Observable
final class AudioExports {
    struct Item: Identifiable {
        let id = UUID()
        let recordingID: String
        /// The name of the file that is not there yet.
        let name: String
        fileprivate let task: Task<Void, any Error>
    }

    private(set) var items: [Item] = []
    /// The last copy that a page asked for and that failed, until someone dismisses it.
    var issue: String?
    private struct RemovingData: LocalizedError {
        let errorDescription: String? = String(localized: "Glyvox is managing its data.")
    }

    /// No copy begins while a cleanup runs. One that is interrupted waits for the person, who may
    /// want to save audio first.
    @ObservationIgnored var isRemovingData: @MainActor () -> Bool = { false }
    @ObservationIgnored private var isStopped = false
    /// Tests copy slowly, fail or act in the middle of a copy.
    @ObservationIgnored var open: @Sendable (HistoryStore, String, URL, Bool) throws -> RecordingExport = {
        try $0.openForExport(id: $1, to: $2, replacing: $3)
    }

    func isSaving(_ recordingID: String) -> Bool { items.contains { $0.recordingID == recordingID } }

    /// Returns when the whole file is there. Stopping throws `CancellationError`; then, and after a
    /// failure, there is no new file and one that was there before is unchanged.
    func save(_ recordingID: String, to destination: URL, name: String? = nil, replacing: Bool = false, from history: HistoryStore) async throws {
        guard !isStopped else { throw CancellationError() }
        guard !isRemovingData() else { throw RemovingData() }
        let open = open
        let task = Task.detached {
            let copy = try open(history, recordingID, destination, replacing)
            try await copy.run()
        }
        let item = Item(recordingID: recordingID, name: name ?? destination.lastPathComponent, task: task)
        items.append(item)
        defer { items.removeAll { $0.id == item.id } }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// For a page, which may be gone before the copy ends. The save panel already asked about replacing a file.
    @discardableResult
    func start(_ recordingID: String, to destination: URL, from history: HistoryStore) -> Task<Void, Never> {
        issue = nil
        return Task {
            do { try await save(recordingID, to: destination, replacing: true, from: history) } catch is CancellationError {} catch {
                issue = FailureText.sentences(
                    FailureText.because(String(localized: "“\(destination.lastPathComponent)” could not be saved."), error),
                    Self.isKept(recordingID, in: history) ? String(localized: "The audio is still in Glyvox.")
                        : String(localized: "Its recording was deleted from Glyvox, so this audio is gone."))
            }
        }
    }

    func stop(_ recordingID: String) {
        for item in items where item.recordingID == recordingID { item.task.cancel() }
    }

    /// The names of the files that are not there yet, apart by whether Glyvox still has the recording.
    func unfinished(in history: HistoryStore?) -> (kept: [String], last: [String]) {
        var names: (kept: [String], last: [String]) = ([], [])
        for item in items {
            if Self.isKept(item.recordingID, in: history) { names.kept.append(item.name) } else { names.last.append(item.name) }
        }
        return names
    }

    private static func isKept(_ recordingID: String, in history: HistoryStore?) -> Bool {
        // Not knowing is no reason to promise it.
        ((try? history?.recording(id: recordingID)) ?? nil) != nil
    }

    /// Quitting was approved: stops every copy and begins no other.
    func stopForQuit() {
        isStopped = true
        for item in items { item.task.cancel() }
    }

    /// Waits until the stopped copies have removed what they wrote. A disk that does not answer cannot
    /// hold up quitting; its hidden `.Glyvox-….pending` file may then stay.
    func finishStopping(seconds: TimeInterval) async {
        let tasks = items.map(\.task)
        guard !tasks.isEmpty else { return }
        try? await OperationDeadline.run(seconds: seconds) { for task in tasks { _ = await task.result } }
    }
}
