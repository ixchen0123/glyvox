#if DEBUG
import GlyvoxCore
import SwiftUI

/// Debug-only: `-GlyvoxFailure <case>` shows one failure in the words people read, for simulator
/// screenshots together with `-GlyvoxScreen`. Nothing is recorded, sent or deleted.
/// `history-closed` is real: History opens in a folder that cannot exist. `retiring` chooses models
/// that stop working and `switching` models their provider replaces by itself (AD-349).
/// AD-351: `model-missing` uses a model whose files are gone, `gaps` and `transcript-failed` change the
/// sample transcript (`-GlyvoxSampleData`), and `key-save` and `key-unreadable` show a key field over a
/// made-up Keychain; with `-GlyvoxConfirm`, `key-save` asks before removing.
/// AD-352: `no-speech` empties the sample transcript, and `own-server` and `own-server-here` choose a
/// server of one's own without an address and with this iPhone's, and `own-server-denied` one that iOS
/// does not let Glyvox reach (AD-367). `-GlyvoxScroll <0…1>`
/// opens pages that far down, for the parts below the first screenful.
/// `not-agreed` chooses online services the person was never asked about, and `agreed` ones they agreed to;
/// `not-agreed` with `-GlyvoxConfirm` asks the question on `speech` or `refinement`.
/// `history-closed-kept` adds a recording that waits for a retry, and `files-unreadable` opens profiles
/// and vocabulary where neither can be read. `model-installed` lists Parakeet as downloaded and in use, or,
/// with `-GlyvoxConfirm`, unused with the question before its deletion; no file is there.
/// `unnamed` is no failure: the sample transcript has the title of a recording nobody named (AD-380).
/// `models-loaded` is no failure: Refinement with a made-up list of models, so Choose is there (AD-375).
enum DebugFailure: String {
    case start, key, unsaved, refinement, models
    case modelsLoaded = "models-loaded"
    case historyClosed = "history-closed"
    case historyClosedKept = "history-closed-kept"
    case filesUnreadable = "files-unreadable"
    case historyRead = "history-read"
    /// With `-GlyvoxSampleData`: the list loads once, then can no longer be read.
    case transcriptsRead = "transcripts-read"
    case recording, recovered, file, keyboard
    case retiring, switching
    case modelMissing = "model-missing"
    case modelInstalled = "model-installed"
    case gaps
    case transcriptFailed = "transcript-failed"
    case keySave = "key-save"
    case keyUnreadable = "key-unreadable"
    case noSpeech = "no-speech"
    case unnamed
    case ownServer = "own-server"
    case ownServerHere = "own-server-here"
    case ownServerDenied = "own-server-denied"
    case notAgreed = "not-agreed"
    case agreed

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

    /// Why Load Models has no list; nothing was asked.
    static let modelListError: (any Error)? = switch current {
    case .models: rejectedKey
    case .ownServerDenied: URLError(.notConnectedToInternet)
    default: nil
    }

    /// What Load Models brought; nothing was asked.
    static let modelList: [String]? = current == .modelsLoaded ? ["sample-model", "sample-model-large", "sample-model-mini"] : nil

    static let asksConsent = current == .notAgreed && DebugLaunch.confirms

    /// The row of `MobileSpeechCatalogue` that only looks downloaded.
    static let installedModel = current == .modelInstalled ? "coreml:parakeet-v3-int4" : nil

    /// Never the simulator's Keychain; the sample key opens nothing.
    @MainActor static var keyEditor: CredentialEditor? {
        switch current {
        case .keySave:
            let saved = DebugLaunch.confirms ? "sample-key" : nil
            return CredentialEditor(read: { _, _ in saved }, write: { _, _ in false })
        case .keyUnreadable:
            return CredentialEditor(read: { _, _ in throw Keychain.AccessError.authorizationRequired }, write: { _, _ in false })
        default: return nil
        }
    }

    /// Changes only what the first transcript shows, never the saved one.
    static func change(_ documents: inout [TranscriptDocument]) {
        guard var document = documents.first else { return }
        defer { documents[0] = document }
        switch current {
        case .gaps:
            document.gaps = [.init(start: 4, end: 6), .init(start: 9, end: 17)]
        case .transcriptFailed:
            document.stage = .failed
            document.issue = FailureText.reason(TranscriberError.modelNotDownloaded)
        case .noSpeech:
            document.words = []
            document.turns = []
            document.transcriptionComplete = true
        case .unnamed:
            document.title = MeetingLibraryEntry.defaultTitle(for: .meeting)
        default: break
        }
    }

    static func directory(_ usual: URL) -> URL {
        [.historyClosed, .historyClosedKept].contains(current) ? URL(fileURLWithPath: "/dev/null/glyvox") : usual
    }

    /// Folders stand where the files belong, so nothing can be read there.
    static func stores(_ usual: URL) -> URL {
        guard current == .filesUnreadable else { return usual }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-unreadable")
        for name in ["profiles.json", "dictionary.json"] {
            try? FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        return folder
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
        case .modelsLoaded:
            container.settings.llm.select(.openAI)
            container.settings.llm.model = "sample-model"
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
        case .modelMissing:
            // Never installed for screenshots.
            container.settings.asr.select(.transcribeCpp)
            container.settings.asr.model = "whisper-base"
        case .modelInstalled:
            guard !DebugLaunch.confirms else { break }
            container.settings.asr.select(.fluidAudio)
            container.settings.asr.model = "parakeet-v3-int4"
        case .keySave, .keyUnreadable: container.settings.llm.select(.openAI)
        case .ownServer: container.settings.llm.selectOnPhone(.openAICompatible)
        case .ownServerHere:
            container.settings.llm.selectOnPhone(.openAICompatible)
            container.settings.llm.baseURL = LLMProviderKind.openAICompatible.defaultBaseURL
        case .ownServerDenied:
            container.settings.llm.selectOnPhone(.openAICompatible)
            container.settings.llm.baseURL = RefinementSettingsView.exampleServer
        case .notAgreed, .agreed:
            container.settings.asr.select(.openAI)
            container.settings.asr.selectModel("gpt-transcribe")
            container.settings.llm.selectOnPhone(.openAICompatible)
            container.settings.llm.baseURL = RefinementSettingsView.exampleServer
            container.settings.llm.model = "sample-model"
        case .historyClosedKept:
            container.dictation.showPreviewKept(seconds: 83, reason: FailureText.reason(URLError(.notConnectedToInternet)))
        case .key, .historyClosed, .filesUnreadable, .historyRead, .transcriptsRead, .gaps, .transcriptFailed, .noSpeech, .unnamed: break
        }
        guard current != .notAgreed else { return }
        container.consents.debugAgree(to: [OnlineService(container.settings.asr), OnlineService(container.settings.llm)])
    }
}
#endif
