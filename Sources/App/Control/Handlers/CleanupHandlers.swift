import Foundation
import GlyvoxControl
import GlyvoxCore

/// Deleting everything is never done from the command line: `preview` counts, and
/// `request` opens the confirmation in Settings for a person to answer.
@MainActor
enum CleanupHandlers {
    static let handlers: [String: ControlOperation] = ["cleanup preview": preview, "cleanup request": request]

    private static let scopes: [String: DataCleanupScope] = [
        "history": .history, "audio": .audio, "history-and-audio": .historyAndAudio, "reset-app": .reset,
    ]

    private static func preview(_ context: ControlContext) async throws -> ControlResult {
        let (name, scope) = try scope(context)
        let preview = try await context.container.cleanupPreview(allowUnavailable: scope == .reset)
        guard preview.countsAvailable else {
            context.notice("The history could not be read, so nothing is counted.")
            return ControlResult(["scope": .string(name), "items": []])
        }
        var items: [JSONValue] = []
        if scope.removesHistory { items.append(["kind": "history", "count": .int(preview.historyCount), "bytes": .null]) }
        if scope.removesAudio { items.append(["kind": "audio", "count": .int(preview.recordingCount), "bytes": .int(Int(preview.audioBytes))]) }
        if scope == .reset { items.append(["kind": "app-data", "count": .null, "bytes": .int(Int(preview.managedBytes))]) }
        return ControlResult(["scope": .string(name), "items": .array(items)])
    }

    private static func request(_ context: ControlContext) async throws -> ControlResult {
        let (name, scope) = try scope(context)
        guard context.container.requestCleanup(scope) else {
            throw ControlError(.busy, "Glyvox cannot open the confirmation now. Finish the work in progress, or answer the one already open.",
                               next: "glyvox status")
        }
        return ControlResult(["scope": .string(name), "requested": true])
    }

    private static func scope(_ context: ControlContext) throws -> (String, DataCleanupScope) {
        let name = try context.arguments.required("scope")
        guard let scope = scopes[name] else { throw ControlError.invalid("“\(name)” is not a cleanup scope.") }
        return (name, scope)
    }
}
