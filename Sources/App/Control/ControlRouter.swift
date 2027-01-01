import Foundation
import GlyvoxControl
import GlyvoxCore
import os

/// Checks a request against the catalog and the safety rules, then runs its handler.
@MainActor
struct ControlRouter {
    static let handlers: [String: ControlOperation] = [
        GeneralHandlers.handlers,
        ProfileHandlers.handlers,
        RuleHandlers.handlers,
        PromptHandlers.handlers,
        DeviceHandlers.handlers,
        StatsHandlers.handlers,
        ModelHandlers.handlers,
        RefinementHandlers.handlers,
        KeyHandlers.handlers,
        SettingsHandlers.handlers,
        TranscriptionHandlers.handlers, HistoryHandlers.handlers, TranscriptHandlers.handlers,
        DictionaryHandlers.handlers, RecordingHandlers.handlers, CleanupHandlers.handlers,
    ].reduce(into: [:]) { all, group in
        all.merge(group) { _, _ in preconditionFailure("Two handlers for one command") }
    }

    /// Commands the catalog promises that no handler runs yet. They answer
    /// `unsupported`. Must be empty before 0.33.0 ships (ControlRouterTests).
    static let pending: Set<String> = []

    /// They report a problem instead of failing because of it.
    private static let availableDuringMaintenance: Set<String> = ["status", "doctor"]
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "control")

    let container: AppContainer
    let staging: ControlStaging

    func perform(_ request: ControlRequest, cancellation: ControlCancellation,
                 report: @escaping @Sendable (ControlEvent) -> Void) async -> ControlReply {
        let started = ContinuousClock.now
        let reply: ControlReply
        do { reply = .result(try await run(request, cancellation: cancellation, report: report)) } catch {
            reply = .failure(Self.controlError(error))
        }
        let code = if case .failure(let error) = reply { error.code.rawValue } else { "ok" }
        // Names, codes and durations only: arguments and messages can hold a user's text.
        let name = CommandCatalog.command(request.command)?.id ?? "unknown"
        let elapsed = ContinuousClock.now - started
        Self.log.notice("command \(name, privacy: .public): \(code, privacy: .public), \(elapsed / .milliseconds(1), format: .fixed(precision: 0), privacy: .public) ms")
        return reply
    }

    private func run(_ request: ControlRequest, cancellation: ControlCancellation,
                     report: @escaping @Sendable (ControlEvent) -> Void) async throws -> ControlResult {
        guard request.v == ControlProtocol.version else {
            throw ControlError(.versionMismatch, "This glyvox command and the running Glyvox do not speak the same version.",
                               next: "glyvox install", details: ["client": .int(request.v), "app": .int(ControlProtocol.version)])
        }
        guard container.settings.commandLineEnabled else { throw Self.disabled }
        guard let spec = CommandCatalog.command(request.command), !spec.flags.contains(.local) else {
            throw ControlError(.unsupported, "This version of Glyvox has no such command.", next: "glyvox commands")
        }
        guard let handler = Self.handlers[spec.id] else {
            throw ControlError(.unsupported, "“\(spec.id)” is not available in this version of Glyvox.")
        }
        var values = try CommandValidator.validate(request.args, for: spec)
        if !Self.availableDuringMaintenance.contains(spec.id) { try Self.checkDataIsOpen(container) }
        if spec.flags.contains(.usesMicrophone), !container.settings.commandLineMayRecord {
            throw ControlError(.recordingDisabled,
                               "Starting recordings from the command line is off. Turn it on in Glyvox: \(ControlTarget.settingsPage) > Allow starting recordings.",
                               next: ControlTarget.settingsPage)
        }
        let unconfirmed = spec.flags.contains(.destructive) && values["yes"]?.boolValue != true
            && values["dry-run"]?.boolValue != true
        if unconfirmed { values["dry-run"] = true }
        let context = ControlContext(container: container, spec: spec, arguments: ControlArguments(values: values),
                                     staging: staging, cancellation: cancellation, report: report)
        let result = try await handler(context)
        guard !unconfirmed else {
            throw ControlError(.confirmationRequired, "“\(spec.id)” removes something. Check the preview, then repeat the command with --yes.",
                               details: ["preview": .object(result.data)])
        }
        return result
    }

    static func checkDataIsOpen(_ container: AppContainer) throws(ControlError) {
        guard container.cleanup.blocksWork else { return }
        if container.cleanup.needsReopening { throw ControlError(.busy, "Glyvox was reset. Quit it and open it again first.") }
        throw ControlError(.busy, "Glyvox is cleaning up its data. Finish it in the Glyvox window, then try again.",
                           next: "Settings")
    }

    static let disabled = ControlError(
        .cliDisabled, "Command-line control is off. Turn it on in Glyvox: \(ControlTarget.settingsPage) > Allow command-line control.",
        next: ControlTarget.settingsPage)

    static func controlError(_ error: any Error) -> ControlError {
        switch error {
        case let error as ControlError: error
        case is CancellationError: ControlError(.cancelled, "Stopped.")
        case let error as RecordingPrerequisiteError where error.kind == .away:
            ControlError(.userAway, "Dictation stops and cannot start while the Mac is locked, asleep or showing another user. Start it again when someone is back.")
        case let error as RecordingPrerequisiteError where error.kind == .loading:
            ControlError(.busy, "The speech model is still loading. Try again in a moment.", next: "glyvox status")
        case let error as RecordingPrerequisiteError: ControlError(.setupRequired, error.localizedDescription, next: "glyvox doctor")
        default: ControlError(.internal, error.localizedDescription)
        }
    }
}
