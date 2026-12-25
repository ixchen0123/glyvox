import AppIntents
import Foundation
import GlyvoxCore

/// What Stop Dictation did, so a shortcut can tell without an error (AD-360).
enum StopDictationResult: String, AppEnum {
    case stopped, notRecording, cancelledBeforeRecording

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Stop Dictation Result"
    static let caseDisplayRepresentations: [StopDictationResult: DisplayRepresentation] = [
        .stopped: "Recording Stopped",
        .notRecording: "Not Recording",
        .cancelledBeforeRecording: "Cancelled Before Recording",
    ]

    init(_ result: DictationStopResult) {
        self = switch result {
        case .stopped: .stopped
        case .notRecording: .notRecording
        case .cancelledBeforeRecording: .cancelledBeforeRecording
        }
    }
}

/// What Cancel Dictation did (AD-360).
enum CancelDictationResult: String, AppEnum {
    case cancelled, nothingToCancel, sendCancelled

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Cancel Dictation Result"
    static let caseDisplayRepresentations: [CancelDictationResult: DisplayRepresentation] = [
        .cancelled: "Dictation Cancelled",
        .nothingToCancel: "Nothing to Cancel",
        .sendCancelled: "Pasted, Not Sent",
    ]

    init(_ result: DictationCancelResult) {
        self = switch result {
        case .cancelled: .cancelled
        case .nothingToCancel: .nothingToCancel
        case .sendCancelled: .sendCancelled
        }
    }
}

struct StartDictationIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Start Dictation"
    static let description = IntentDescription("Start recording with your current speech model and refinement profile.")
    static let openAppWhenRun = false
    @available(macOS 26, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult {
        let app = AppContainer.shared
        try await app.prepareForAutomation()
        try await app.pipeline.startFromAutomation()
        return .result()
    }
}

struct StopDictationIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Stop Dictation"
    static let description = IntentDescription("Stop recording and begin transcription. Processing and text delivery continue after this action returns.")
    static let openAppWhenRun = false
    @available(macOS 26, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<StopDictationResult> {
        let app = AppContainer.shared
        try await app.prepareForAutomation()
        return .result(value: StopDictationResult(try app.pipeline.stopFromAutomation()))
    }
}

struct CancelDictationIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Cancel Dictation"
    static let description = IntentDescription("Cancel the current dictation and discard its unsaved audio. Words already recognized stay in History. Once the text is pasted, only a Return that hasn’t been pressed yet can be cancelled.")
    static let openAppWhenRun = false
    @available(macOS 26, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<CancelDictationResult> {
        let app = AppContainer.shared
        try await app.prepareForAutomation()
        return .result(value: CancelDictationResult(try app.pipeline.cancelFromAutomation()))
    }
}

struct GlyvoxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartDictationIntent(),
                    phrases: ["Start dictation in \(.applicationName)"],
                    shortTitle: "Start Dictation", systemImageName: "mic")
        AppShortcut(intent: StopDictationIntent(),
                    phrases: ["Stop dictation in \(.applicationName)"],
                    shortTitle: "Stop Dictation", systemImageName: "stop.circle")
        AppShortcut(intent: CancelDictationIntent(),
                    phrases: ["Cancel dictation in \(.applicationName)"],
                    shortTitle: "Cancel Dictation", systemImageName: "xmark.circle")
    }
}
