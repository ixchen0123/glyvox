import Foundation
import GlyvoxControl
import GlyvoxCore

/// `keys`: whether a provider's key is saved, saving one from stdin and removing one.
/// A key never appears in a result, an error or the log.
@MainActor
enum KeyHandlers {
    static let handlers: [String: ControlOperation] = [
        "keys list": list,
        "keys set": set,
        "keys remove": remove,
    ]

    enum Use: String, CaseIterable { case speech, refinement }

    /// One saved key. Some providers serve both stages with separate keys.
    struct Slot {
        /// Its Keychain account, such as `asr.openai`.
        let id: String
        let provider: String
        let name: String
        var uses: [Use]
        let console: URL?

        var reference: JSONValue {
            ["id": .string(id), "provider": .string(provider), "name": .string(name), "uses": .strings(uses.map(\.rawValue))]
        }
    }

    static func slots(_ container: AppContainer) -> [Slot] {
        var slots: [Slot] = []
        func add(_ slot: Slot) {
            if let index = slots.firstIndex(where: { $0.id == slot.id }) {
                slots[index].uses += slot.uses.filter { !slots[index].uses.contains($0) }
            } else { slots.append(slot) }
        }
        for preset in EndpointPreset.asr {
            add(Slot(id: preset.keyRef, provider: preset.kind.rawValue, name: preset.name, uses: [.speech], console: preset.consoleURL))
        }
        add(Slot(id: container.settings.asr.apiKeyRef, provider: "custom", name: "Custom speech server", uses: [.speech], console: nil))
        for kind in LLMProviderKind.allCases where kind.requiresKey {
            add(Slot(id: kind.keyRef, provider: kind.rawValue, name: RefinementNames.name(kind), uses: [.refinement], console: kind.keyConsoleURL))
        }
        for server in RefinementServer.all {
            add(Slot(id: server.keyRef, provider: server.id, name: server.name, uses: [.refinement], console: nil))
        }
        return slots
    }

    /// The command that saves the key `account` names.
    static func setCommand(_ account: String) -> String { "glyvox keys set \(account)" }

    private static func find(_ context: ControlContext) throws(ControlError) -> Slot {
        var slots = slots(context.container)
        if let use = context.arguments.string("for").flatMap(Use.init(rawValue:)) { slots = slots.filter { $0.uses.contains(use) } }
        return try ControlMatch.one(context.arguments.required("provider"), in: slots, kind: "provider", next: "glyvox keys list",
                                    id: \.id, names: { [$0.provider, $0.name] }, describe: \.reference)
    }

    private static func describe(_ slot: Slot, _ state: ControlKeychain.State) -> JSONValue {
        ["id": .string(slot.id), "provider": .string(slot.provider), "name": .string(slot.name),
         "uses": .strings(slot.uses.map(\.rawValue)), "state": .string(state.rawValue), "console": .optional(slot.console?.absoluteString)]
    }

    private static func list(_ context: ControlContext) async throws -> ControlResult {
        let slots = slots(context.container)
        let keychain = context.container.controlKeychain
        let accounts = slots.map(\.id)
        let states = await Task.detached { accounts.map(keychain.state) }.value
        return ControlResult(["keys": .array(zip(slots, states).map(describe))])
    }

    private static func set(_ context: ControlContext) async throws -> ControlResult {
        let slot = try find(context)
        let keychain = context.container.controlKeychain
        let value = try context.arguments.required(CommandValidator.secretKey)
        let account = slot.id
        // A key that cannot be read without asking is never replaced.
        let state = await Task.detached { () -> ControlKeychain.State in
            guard keychain.state(account) != .locked else { return .locked }
            do { _ = try keychain.read(account) } catch { return .locked }
            return keychain.write(value, account) ? keychain.state(account) : .locked
        }.value
        guard state == .saved else { throw locked(slot) }
        await refresh(context.container)
        return ControlResult(["id": .string(slot.id), "provider": .string(slot.provider), "state": .string(state.rawValue)])
    }

    private static func remove(_ context: ControlContext) async throws -> ControlResult {
        let slot = try find(context)
        let keychain = context.container.controlKeychain
        let account = slot.id
        let state = await Task.detached { keychain.state(account) }.value
        if state != .missing, !context.isDryRun {
            let removed = await Task.detached { keychain.write("", account) }.value
            guard removed else { throw locked(slot) }
            await refresh(context.container)
        }
        return ControlResult(["removed": .array(state == .missing ? [] : [slot.reference])])
    }

    private static func locked(_ slot: Slot) -> ControlError {
        ControlError(.setupRequired, "macOS wants a person to allow access to the saved \(slot.name) key, so it was not changed.",
                     next: "Settings > Models")
    }

    private static func refresh(_ container: AppContainer) async {
        if !container.isolatedData { await container.credentialPresence.refresh(container) }
    }
}
