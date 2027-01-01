import Foundation
import GlyvoxControl
import Synchronization

/// One command's work on the main actor. It uses the app's own stores and pipelines,
/// never a file or preference behind their back, and throws a `ControlError` a person
/// or an agent can act on.
typealias ControlOperation = @MainActor (ControlContext) async throws -> ControlResult

/// Why a running command was told to stop.
final class ControlCancellation: Sendable {
    enum Reason: Sendable {
        /// Control-C: stop the work itself.
        case interrupted
        /// The connection closed: stop waiting, but leave queued work running.
        case disconnected
    }

    private let value = Mutex<Reason?>(nil)
    var reason: Reason? { value.withLock { $0 } }

    /// The first reason stands.
    func set(_ reason: Reason) { value.withLock { $0 = $0 ?? reason } }
}

@MainActor
struct ControlContext {
    let container: AppContainer
    let spec: CommandSpec
    let arguments: ControlArguments
    /// Files the tool cloned in, and files handed back to it (`ControlArtifact.staged`).
    let staging: ControlStaging
    let cancellation: ControlCancellation
    let report: @Sendable (ControlEvent) -> Void

    /// Report what a destructive command would do and change nothing. The router also
    /// sets it to build the preview of a command that came without `--yes`.
    var isDryRun: Bool { arguments.flag("dry-run") }

    func progress(_ message: String? = nil, fraction: Double? = nil, data: [String: JSONValue]? = nil) {
        report(.progress(message, fraction: fraction, data: data))
    }

    func notice(_ message: String) { report(.notice(message)) }

    /// Nothing may be saved once a cleanup began: it would bring back what Reset deletes. The router asks
    /// before a command starts, and a command that waited for something asks again right before it saves.
    func checkDataIsOpen() throws(ControlError) { try ControlRouter.checkDataIsOpen(container) }
}

/// Typed access to arguments `CommandValidator` already checked against the catalog.
struct ControlArguments: Sendable {
    let values: [String: JSONValue]

    func has(_ key: String) -> Bool { values[key] != nil }
    func string(_ key: String) -> String? { values[key]?.stringValue }
    func strings(_ key: String) -> [String] { values[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    func int(_ key: String) -> Int? { values[key]?.intValue }
    func double(_ key: String) -> Double? { values[key]?.doubleValue }
    /// Nil when the option was not given.
    func bool(_ key: String) -> Bool? { values[key]?.boolValue }
    func flag(_ key: String) -> Bool { bool(key) ?? false }

    func required(_ key: String) throws(ControlError) -> String {
        guard let value = string(key) else { throw .invalid("Missing \(key).") }
        return value
    }

    func files(_ key: String) throws(ControlError) -> [StagedInput] {
        do { return try (values[key]?.arrayValue ?? []).map { try $0.decode(StagedInput.self) } } catch {
            throw .invalid("\(key) holds no staged files.")
        }
    }
}

/// Finds one item by its ID or name. An exact ID wins; a name that fits several is
/// `ambiguous` with the candidates, never a guess.
enum ControlMatch {
    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func one<Item>(_ query: String, in items: [Item], kind: String, next: String? = nil,
                          id: (Item) -> String, names: (Item) -> [String],
                          describe: (Item) -> JSONValue) throws(ControlError) -> Item {
        let wanted = key(query)
        if let exact = items.first(where: { key(id($0)) == wanted }) { return exact }
        let found = items.filter { names($0).contains { key($0) == wanted } }
        guard let first = found.first else { throw .notFound(kind, query, next: next) }
        guard found.count == 1 else { throw .ambiguous(kind, query, candidates: found.map(describe)) }
        return first
    }
}
