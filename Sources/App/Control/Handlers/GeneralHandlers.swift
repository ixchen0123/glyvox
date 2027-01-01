import AVFoundation
import GlyvoxControl
import GlyvoxCore

@MainActor
enum GeneralHandlers {
    static let handlers: [String: ControlOperation] = ["status": status, "doctor": doctor]

    private static func status(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        await ReadinessChecks.refresh(container)
        let checks = ReadinessChecks(container: container).all
        let issues = checks.filter { $0.state == .problem }
        let speech = container.speechConfig
        let llm = container.settings.llm
        let device = container.microphones.selected(container.settings.microphone)
        let info = Bundle.main.infoDictionary
        let permissions = permissionStates(container)
        return ControlResult([
            "version": .optional(info?["CFBundleShortVersionString"] as? String),
            "build": .optional(info?["CFBundleVersion"] as? String),
            "ready": .bool(checks.allSatisfy { $0.state == .ok }),
            "activity": .string(activity(container)),
            "issues": .array(issues.map(\.json)),
            "profile": ["id": .string(container.profiles.activeProfile.id.uuidString),
                        "name": .string(container.profiles.activeProfile.displayName)],
            "speech": ["id": .optional(SpeechModelResolver.chosenID(of: speech)), "name": .string(speech.displayName),
                       "local": .bool(speech.kind.isLocal)],
            "refinement": ["provider": .string(llm.kind.rawValue), "name": .string(llm.kind == .none ? "Off" : llm.displayName), "model": .string(llm.model),
                           "active": .bool(llm.kind != .none && container.effectiveProfile.usesLLM)],
            "microphone": ["name": .optional(device?.name), "systemDefault": .bool(container.settings.microphone == .systemDefault),
                           "connected": .bool(device != nil)],
            "permissions": ["microphone": .string(permissions.microphone), "accessibility": .string(permissions.accessibility)],
            "recordingAllowed": .bool(container.settings.commandLineMayRecord),
            // `doctor` leaves the transcript out: nothing failed, the person is still typing.
            "unsaved": .strings(unsaved(container) + (container.navigation.drafts.hasUnsavedTranscripts ? ["transcript"] : [])),
        ])
    }

    /// What is in use but not on disk.
    static func unsaved(_ container: AppContainer) -> [String] {
        var names: [String] = []
        if container.profiles.hasUnsavedChanges { names.append("profiles") }
        if container.dictionary.hasUnsavedChanges { names.append("dictionary") }
        if container.pipeline.hasUnsavedDictations || container.pipeline.historyStorageError != nil { names.append("history") }
        return names
    }

    private static func doctor(_ context: ControlContext) async throws -> ControlResult {
        let cleanup = context.container.cleanup
        // Saving during a cleanup, or after a reset, would bring back what it deletes.
        if context.arguments.flag("retry"), !cleanup.isRunning, !cleanup.blocksWork {
            let container = context.container
            if container.profiles.persistenceError != nil { container.profiles.retrySave() }
            if container.dictionary.persistenceError != nil { container.dictionary.retrySave() }
            await container.pipeline.retryHistorySave()
        }
        await ReadinessChecks.refresh(context.container)
        let readiness = ReadinessChecks(container: context.container)
        let checks = await readiness.all + readiness.sharedServerKeys + readiness.retirements() + ReadinessChecks.outdatedSkills(context.container.bundledSkill)
        return ControlResult(["ok": .bool(!checks.contains { $0.state == .problem }), "checks": .array(checks.map(\.json))])
    }

    static func permissionStates(_ container: AppContainer) -> (microphone: String, accessibility: String) {
        let microphone = switch container.permissions.microphone {
        case .authorized: "granted"
        case .notDetermined: "notDetermined"
        default: "denied"
        }
        let accessibility = switch container.permissions.accessibility {
        case .full: "granted"
        case .someApps: "partial"
        case .none: "denied"
        }
        return (microphone, accessibility)
    }

    static func activity(_ container: AppContainer) -> String {
        let pipeline = container.pipeline
        if container.cleanup.blocksWork || pipeline.isMaintainingData { return "maintenance" }
        switch pipeline.state {
        case .recording: return "dictating"
        case .preparingModel: return "loading-model"
        case .transcribing: return "transcribing"
        case .refining: return "refining"
        case .inserting: return "inserting"
        case .idle, .failed, .notice: break
        }
        return switch pipeline.transcribeWork {
        case .recording: "recording-audio"
        case .savingRecording: "saving-recording"
        case .transcription: "transcribing-file"
        case .summary: "summarizing"
        case .modelDownload: "downloading-model"
        case nil: pipeline.isBusy ? "starting" : "idle"
        }
    }
}
