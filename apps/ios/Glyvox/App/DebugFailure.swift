#if DEBUG
import GlyvoxCore
import SwiftUI

/// Debug-only: `-GlyvoxFailure <case>` shows one failure in the words people read, for simulator
/// screenshots together with `-GlyvoxScreen`. Nothing is recorded, sent or deleted.
/// `history-closed` is real: History opens in a folder that cannot exist. `retiring` chooses models
/// that stop working and `switching` models their provider replaces by itself (AD-349). `-GlyvoxScroll <0…1>`
/// opens pages that far down, for the parts below the first screenful.
enum DebugFailure: String {
    case start, key, unsaved, refinement, models
    case historyClosed = "history-closed"
    case historyRead = "history-read"
    case recording, recovered, file, keyboard
    case retiring, switching

    static let current = value(of: "-GlyvoxFailure").flatMap(DebugFailure.init)

    private static func value(of argument: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static let scrollAnchor: UnitPoint? = value(of: "-GlyvoxScroll").flatMap(Double.init).map { UnitPoint(x: 0.5, y: $0) }

    /// Stands for the system's own errors: a full disk and a file that is gone.
    static let diskFull = CocoaError(.fileWriteOutOfSpace)
    static let missingFile = CocoaError(.fileReadNoSuchFile)
    static let rejectedKey = RefinerError.http(status: 401, body: #"{"error":{"message":"Incorrect API key provided"}}"#)

    static func directory(_ usual: URL) -> URL {
        current == .historyClosed ? URL(fileURLWithPath: "/dev/null/glyvox") : usual
    }

    @MainActor
    static func show(in container: MobileContainer) {
        guard let current else { return }
        container.settings.asr.select(current == .key ? .openAI : .apple)
        container.settings.llm = LLMConfig()
        switch current {
        case .start:
            container.controller.debugShow(failure: PhoneFailure.recordingStart(AudioRecorderError.sessionUnavailable(561_015_905)))
        case .unsaved, .refinement:
            let text = "Let's move the design review to Thursday afternoon and invite the iOS team."
            let result = MobileDictationResult(
                transcript: Transcript(text: text, language: "en", engine: "apple-speech:en-US", latencyMs: 420),
                refined: text, final: text,
                refinementError: current == .refinement ? FailureText.reason(rejectedKey) : nil,
                audioSeconds: 5.2, profileName: "Clean")
            container.controller.debugShow(result)
            if current == .unsaved { container.dictation.showPreviewUnsaved(result, error: diskFull) }
        case .recording:
            container.transcribe.debugShow(issue: PhoneFailure.recordingStopped(MeetingError.diskSpace, then: PhoneFailure.recordingKept))
        case .recovered: container.transcribe.debugShow(issue: PhoneFailure.recordingsRecovered(1))
        case .file: container.transcribe.debugShow(issue: PhoneFailure.fileImport(missingFile))
        case .models: container.settings.llm.select(.openAI)
        case .retiring:
            container.settings.asr.select(.openAI)
            container.settings.asr.selectModel("gpt-4o-transcribe")
            container.settings.llm.select(.anthropic)
            container.settings.llm.model = "claude-opus-4-5"
        case .switching:
            container.settings.asr.select(.soniox)
            container.settings.asr.selectModel("stt-async-v5")
            container.settings.llm.select(.gemini)
            container.settings.llm.model = "gemini-2.5-pro"
        case .keyboard:
            Task {
                // After `KeyboardPreviewScreen` has written the state it shows.
                try? await Task.sleep(for: .seconds(1.5))
                guard let store = KeyboardBridge.Store() else { return }
                store.state.message = FailureText.reason(rejectedKey)
                KeyboardBridge.post(.state)
            }
        case .key, .historyClosed, .historyRead: break
        }
    }
}
#endif
