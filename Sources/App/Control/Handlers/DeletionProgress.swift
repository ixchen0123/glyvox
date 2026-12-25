import Foundation
import GlyvoxControl
import GlyvoxCore

/// Deletes named items one after another. The first failure ends the command, and its error
/// says what is gone, what failed and what is left, so nobody has to guess or repeat an ID
/// that no longer exists (AD-359).
@MainActor
struct DeletionProgress {
    private(set) var removed: [JSONValue] = []
    /// Named with `--audio-only`, but without a recording.
    private var withoutAudio: [String] = []
    private let context: ControlContext
    /// The options to repeat the command with. Never `--yes`: what is left is asked about again.
    private let options: String

    init(_ context: ControlContext, options: String = "") {
        self.context = context
        self.options = options
    }

    mutating func add(_ item: JSONValue) { removed.append(item) }
    mutating func hasNoAudio(_ id: String) { withoutAudio.append(id) }

    /// Deletes one item. `remaining` starts with its own ID. `partly` adds what of it was
    /// already gone when it failed.
    func step(_ item: [String: JSONValue], remaining: [String], partly: () -> [String: JSONValue] = { [:] },
              _ work: () async throws -> Void) async throws {
        // Between two items is the only place Control-C stops a deletion.
        if Task.isCancelled { throw stopped(CancellationError(), failed: nil, remaining: remaining) }
        do { try await work() } catch {
            let reason = ControlRouter.controlError(error)
            var failed = item.merging(partly()) { $1 }
            failed["code"] = .string(reason.code.rawValue)
            failed["message"] = .string(reason.message)
            throw stopped(error, failed: failed, remaining: remaining)
        }
    }

    private func stopped(_ error: any Error, failed: [String: JSONValue]?, remaining: [String]) -> ControlError {
        let versionsGone = failed?["versionsRemoved"]?.intValue ?? 0
        if !removed.isEmpty || versionsGone > 0 { announce() }
        var error = ControlRouter.controlError(error)
        error.message = "Deleted \(removed.count) of \(removed.count + remaining.count), then stopped. " + error.message
        error.details["removed"] = .array(removed)
        error.details["failed"] = failed.map(JSONValue.object)
        error.details["remaining"] = .strings(remaining)
        error.details["next"] = .string(["glyvox", context.spec.id, remaining.joined(separator: " "), options]
            .filter { !$0.isEmpty }.joined(separator: " "))
        return error
    }

    /// The pages that list these items read them again.
    func announce() { NotificationCenter.default.post(name: .historyEntriesChanged, object: nil) }

    func finish() -> ControlResult {
        if !context.isDryRun, !removed.isEmpty { announce() }
        var data: [String: JSONValue] = ["removed": .array(removed)]
        if !withoutAudio.isEmpty {
            let notice = "No recording to delete for: \(withoutAudio.joined(separator: ", "))."
            context.notice(notice)
            data["notice"] = .string(notice)
        }
        return ControlResult(data)
    }

    /// Every name that fits nothing, at once.
    static func missing(_ kind: String, _ names: [String], next: String) -> ControlError {
        let list = names.prefix(5).map { "“\($0)”" }.joined(separator: ", ") + (names.count > 5 ? " and \(names.count - 5) more" : "")
        return ControlError(.notFound, "No \(kind) matches \(list). Nothing was deleted.", next: next, details: ["missing": .strings(names)])
    }
}
