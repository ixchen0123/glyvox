import Foundation

public struct TranscriptionHints: Sendable {
    /// ISO 639-1 code, or nil for auto-detect.
    public var language: String?
    /// Preferred dictionary spellings (never aliases). Cloud providers send
    /// these through their own keyword fields.
    public var vocabulary: [String]
    public var chineseScript: ChineseScript
    /// Settings > Vocabulary "Use in on-device recognition", captured with the
    /// recording. Off keeps on-device decoding free of dictionary terms;
    /// among online models only AssemblyAI-STT-3.7, which charges for terms, follows it.
    public var biasOnDeviceSpeech: Bool
    /// AD-190: word confidence that costs extra decoding time (Qwen3-ASR
    /// re-reads its transcript, about a third more time) is computed only when
    /// this is on, i.e. when review before pasting will read it. Confidence an
    /// engine returns anyway is always read.
    public var scoresWords: Bool
    /// Transcribe only: a passage a local model cannot finish becomes a gap in the
    /// transcript instead of failing all of it (`LocalASRRecovery`).
    public var marksGaps = false

    public init(language: String? = nil, vocabulary: [String] = [], chineseScript: ChineseScript = .auto,
                biasOnDeviceSpeech: Bool = true, scoresWords: Bool = false) {
        self.language = language
        self.vocabulary = vocabulary
        self.chineseScript = chineseScript
        self.biasOnDeviceSpeech = biasOnDeviceSpeech
        self.scoresWords = scoresWords
    }

    /// Bounded, language-filtered terms for on-device runtimes with a measured
    /// biasing input (Qwen3-ASR context, sherpa-onnx transducer hotwords).
    /// Empty when biasing is off.
    public var onDeviceVocabulary: [String] {
        biasOnDeviceSpeech ? SpeechVocabulary.terms(vocabulary, language: language) : []
    }

    /// Whether `onDeviceVocabulary` holds any term. Asked before the microphone opens, so it reads no more than it needs.
    var hasOnDeviceVocabulary: Bool {
        biasOnDeviceSpeech && SpeechVocabulary.hasTerms(vocabulary, language: language)
    }

    /// Whisper-style "initial prompt". A short sentence in the wanted script
    /// steers Whisper's Chinese output far more reliably than the language flag.
    /// Whisper treats the prompt as preceding speech and repeats bare terms on
    /// silence or trailing audio, so dictionary terms stay out of it; the LLM
    /// and dictionary aliases apply them after transcription.
    /// Only sent when Chinese is the selected language: with auto-detect a
    /// Chinese prompt pulls detection to Chinese and Whisper translates English
    /// speech. `ChineseScriptConverter` still normalises the script afterwards
    /// (Japanese text with kana excepted).
    public var promptText: String? {
        guard let code = language?.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "-").first?.lowercased(),
              code == "zh" || code == "yue" else { return nil }
        switch chineseScript {
        case .traditional: return "以下是繁體中文的內容。"
        case .simplified: return "以下是简体中文的内容。"
        case .auto: return nil
        }
    }

    /// Context for engines with a dedicated hot-word context (Qwen3-ASR).
    public var contextText: String? {
        let terms = onDeviceVocabulary
        let parts = [promptText, terms.isEmpty ? nil : terms.joined(separator: ", ")].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

public struct Transcript: Sendable, Equatable {
    public var text: String
    public var language: String?
    public var engine: String
    public var latencyMs: Int
    /// Deterministic corrections the local output guards applied (AD-082).
    public var adjustments: [TranscriptAdjustment]
    /// In-memory evidence only. Never stored with the transcript or sent to a refiner.
    struct Cue: Equatable, Sendable {
        var text: String
        var start: Double
        var end: Double
        /// The engine was unsure of this word: its confidence is below the
        /// threshold measured for that engine (`WordConfidence`, AD-190).
        var uncertain = false
        /// Decoder windows remain approximate regardless of their duration.
        var isApproximate = false
        /// The word's probability, 0...1: the least confident of its tokens.
        /// Nil where the engine reports none. Uncalibrated: compare only with
        /// the same engine's threshold, never across engines.
        var confidence: Double?
    }
    var cues: [Cue] = []
    /// Speech a local model could not finish. Only with `TranscriptionHints.marksGaps`.
    public internal(set) var gaps: [TranscriptGap] = []
    /// With gaps, the text between them, each run with the bounds of its audio.
    var runs: [Cue] = []
    /// The joined text before the casing and final mark an engine's output needs. Live segments
    /// are joined from this, so those are decided once for the whole recording (AD-307).
    var textBeforeNormalization: String?
    /// The tokens `cues` were built from, for the same reason: a word can go on in the next window.
    var tokens: [WordConfidence.Token] = []

    public init(text: String, language: String? = nil, engine: String, latencyMs: Int,
                adjustments: [TranscriptAdjustment] = []) {
        self.text = text
        self.language = language
        self.engine = engine
        self.latencyMs = latencyMs
        self.adjustments = adjustments
    }

    public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

public protocol Transcriber: Sendable {
    /// Stable identifier for history records, e.g. "whisperkit:large-v3-v20240930_turbo".
    var id: String { get }
    /// Whether Glyvox keeps a model in memory for it. The system keeps the one of Apple Speech, so
    /// there is nothing to unload.
    var holdsModel: Bool { get }
    /// False while a local model still has to be loaded or compiled.
    func isReady() async -> Bool
    /// `isReady` for a person waiting to speak. An answer that takes long counts as ready, since
    /// transcribing asks again.
    func isReadyToRecord() async -> Bool
    /// Load models, warm caches. Safe to call repeatedly.
    func prepare() async throws
    /// Release model memory. The next transcribe loads again.
    func unload() async
    /// `samples` are 16 kHz mono Float32 in -1...1.
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript
}

public extension Transcriber {
    var holdsModel: Bool { true }
    func isReady() async -> Bool { true }
    func isReadyToRecord() async -> Bool { await isReady() }
    func unload() async {}
}

public enum TranscriberError: Error, LocalizedError {
    case emptyAudio
    case http(status: Int, body: String)
    case invalidResponse
    /// The provider no longer finds a model that was due to be retired (AD-269).
    case modelRetired(String)
    case modelNotDownloaded
    case modelLoadTimedOut
    case modelLoadStillStopping
    case appleUnavailable
    case missingAPIKey(String)
    case timedOut
    /// Apple Speech gave no result within `AppleSpeechDeadline` (AD-407).
    case appleSpeechTimedOut
    /// The provider has several models and none is chosen (AD-289).
    case modelNotChosen
    case providerFailure(String, String)
    /// The recording had reached the provider, which may charge for it (AD-415).
    case timedOutAfterUpload

    public var errorDescription: String? {
        switch self {
        case .emptyAudio: return String(localized: "No audio was captured.", bundle: .module)
        case .http(let status, let body) where status == 429 || Self.isEmptyAccount(status: status, body: body):
            return String(localized: "The provider's rate or quota limit was reached. Check your account and try again later.", bundle: .module)
        case .http(let status, let body): return FailureText.adding(FailureText.http(status, body: body), to: Self.meaning(of: status))
        case .invalidResponse: return String(localized: "The speech provider returned an unexpected response. Try again or choose another model in Models.", bundle: .module)
        case .modelRetired(let model): return String(localized: "\(model) may have been retired. Choose another model.", bundle: .module)
        case .modelNotDownloaded: return String(localized: "Speech model is not downloaded. Download it on the Models page.", bundle: .module)
        case .modelLoadTimedOut: return String(localized: "Speech model loading took too long. Try again or choose another model in Models.", bundle: .module)
        case .modelLoadStillStopping: return String(localized: "The previous model load is still stopping. Choose another model, or try this one again later.", bundle: .module)
        case .appleUnavailable: return String(localized: "Apple speech recognition needs macOS 26 or newer.", bundle: .module)
        case .missingAPIKey(let provider): return String(localized: "Add your \(provider) API key on the Models page.", bundle: .module)
        case .appleSpeechTimedOut: return String(localized: "Apple Speech took too long. Try again or choose another model in Models.", bundle: .module)
        case .timedOut: return String(localized: "Transcription took too long. Please try again.", bundle: .module)
        case .timedOutAfterUpload: return String(localized: "Transcription took too long. The provider may already have charged for it, and trying again uploads the audio again.", bundle: .module)
        case .modelNotChosen: return RecordingPrerequisites.missingSpeechModel
        case .providerFailure(let provider, let message): return "\(provider): \(message.prefix(300))"
        }
    }

    /// The provider took the recording and then gave up on it. Its own words come last.
    static func jobFailed(_ provider: String, _ detail: String?) -> TranscriberError {
        .providerFailure(provider, FailureText.adding(detail, to: unprocessedRecording))
    }

    /// `error` once the provider has the recording: running out of time may still have cost
    /// something. Every other reason stays as it is.
    static func afterUpload(_ error: any Error) -> any Error {
        if case TranscriberError.timedOut = error { return TranscriberError.timedOutAfterUpload }
        return error
    }

    /// The account has no credit or quota left. Only a clear statement counts: Gemini speaks of quota and
    /// billing for its limit per minute too. AssemblyAI answers 400 with a sentence of its own.
    static func isEmptyAccount(status: Int, body: String) -> Bool {
        status == 402 || (status == 429 && body.contains("insufficient_quota"))
            || ((400..<500).contains(status) && body.localizedCaseInsensitiveContains("account balance is negative"))
    }

    private static func meaning(of status: Int) -> String {
        switch status {
        case 401: String(localized: "The speech provider rejected the API key. Check it in Models.", bundle: .module)
        case 403: String(localized: "The speech provider refused access. Check the API key’s permissions, or choose another model in Models.", bundle: .module)
        case 413: String(localized: "The recording is too large for this speech provider. Choose another model in Models.", bundle: .module)
        case 408, 500...: String(localized: "The speech provider isn’t available right now. Try again later, or choose another model in Models.", bundle: .module)
        default: unprocessedRecording
        }
    }

    private static var unprocessedRecording: String {
        String(localized: "The speech provider couldn’t process the recording. Try again or choose another model in Models.", bundle: .module)
    }
}
