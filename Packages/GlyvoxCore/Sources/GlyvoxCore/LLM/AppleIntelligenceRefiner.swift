import Foundation
import FoundationModels
import NaturalLanguage

/// Apple's system model runs entirely on this Mac. Each dictation gets a new
/// session so one app's context can never carry into another dictation.
public struct AppleIntelligenceRefiner: Refiner {
    static let engineID = "apple-intelligence:system"
    public let id = engineID
    private let timeout: TimeInterval
    private let availability: @Sendable () -> String?
    private let generate: @Sendable (String, String) async throws -> String
    /// The same with the guardrail for an app that only transforms what someone else wrote.
    private let transform: (@Sendable (String, String) async throws -> String)?
    private let room: @Sendable () -> Room?

    public init(timeout: TimeInterval = 20) {
        self.init(timeout: timeout, availability: { Self.unavailableReason },
                  generate: { try await Self.generate(instructions: $0, prompt: $1) },
                  transform: { try await Self.generate(instructions: $0, prompt: $1, asTransformation: true) },
                  room: { Self.room })
    }

    init(timeout: TimeInterval, availability: @escaping @Sendable () -> String?,
         generate: @escaping @Sendable (String, String) async throws -> String,
         transform: (@Sendable (String, String) async throws -> String)? = nil,
         room: @escaping @Sendable () -> Room? = { nil }) {
        self.timeout = timeout
        self.availability = availability
        self.generate = generate
        self.transform = transform
        self.room = room
    }

    /// The system's own availability, as a value that setup can explain in plain words.
    public enum Availability: String, Sendable, CaseIterable {
        case available, requiresNewerSystem, deviceNotEligible, notEnabled, modelNotReady, unavailable
    }

    public static var availability: Availability {
        guard #available(macOS 26, *) else { return .requiresNewerSystem }
        switch SystemLanguageModel.default.availability {
        case .available: return .available
        case .unavailable(.deviceNotEligible): return .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled): return .notEnabled
        case .unavailable(.modelNotReady): return .modelNotReady
        case .unavailable: return .unavailable
        }
    }

    public static var unavailableReason: String? {
        guard #available(macOS 26, *) else { return String(localized: "Apple Intelligence requires macOS 26 or later.", bundle: .module) }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return String(localized: "This Mac does not support Apple Intelligence.", bundle: .module)
        case .unavailable(.appleIntelligenceNotEnabled):
            return String(localized: "Enable Apple Intelligence in System Settings.", bundle: .module)
        case .unavailable(.modelNotReady):
            return String(localized: "Apple Intelligence preparing · check System Settings", bundle: .module)
        case .unavailable: return String(localized: "Unavailable · check Apple Intelligence in System Settings", bundle: .module)
        }
    }

    /// How many tokens one request may hold, with the instructions and the answer.
    static var contextSize: Int? {
        guard #available(macOS 26, *) else { return nil }
        return SystemLanguageModel.default.contextSize
    }

    /// What one request may hold, and how much of it a text takes.
    struct Room: Sendable {
        let size: Int
        let tokens: @Sendable (String) async -> Int

        /// A twentieth stays free, since the model counts a little more than it reports. Counting takes the
        /// system up to half a second, so it is asked only where the estimate, a fifth low for names, is close.
        func holds(_ text: String) async -> Bool {
            let most = size * 19 / 20
            if MeetingSummaryPrompt.tokenThirds(text) * 5 / 12 <= most { return true }
            return await tokens(text) <= most
        }
    }

    static var room: Room? {
        contextSize.map { size in
            Room(size: size) { text in
                let estimate = MeetingSummaryPrompt.tokenThirds(text) / 3
                guard #available(macOS 26.4, iOS 26.4, *) else { return estimate }
                return (try? await SystemLanguageModel.default.tokenCount(for: Prompt(text))) ?? estimate
            }
        }
    }

    /// The instructions and the prompt. They name the words of Vocabulary that help most (AD-466), and
    /// fewer only where the answer, about as long as the speech or the text it edits, would not fit too.
    func messages(for request: RefineRequest) async throws -> (instructions: String, prompt: String) {
        var request = try await PromptVocabulary.chosen(for: request, by: .appleIntelligence)
        let answer = request.transcript + (request.context.selectedText ?? "")
        while true {
            let instructions = Self.languageDirective(for: request) + PromptBuilder.systemPrompt(for: request)
            let prompt = PromptBuilder.userMessage(for: request)
            guard !request.dictionary.isEmpty, let room = room(),
                  await !room.holds(instructions + prompt + answer) else { return (instructions, prompt) }
            request = try await PromptVocabulary.closest(request.dictionary.count / 2, in: request)
        }
    }

    /// Whether the system model refused a request because it, or its answer, did not fit.
    static func isContextSizeExceeded(_ error: any Error) -> Bool {
        guard #available(macOS 26, *) else { return false }
        if case LanguageModelSession.GenerationError.exceededContextWindowSize = error { return true }
        guard #available(macOS 27, iOS 27, *), case LanguageModelError.contextSizeExceeded = error else { return false }
        return true
    }

    /// Whether the system model would not work with the text it was given.
    static func isDeclined(_ error: any Error) -> Bool {
        guard #available(macOS 26, *) else { return false }
        switch error {
        case LanguageModelSession.GenerationError.guardrailViolation, LanguageModelSession.GenerationError.refusal: return true
        default: break
        }
        guard #available(macOS 27, iOS 27, *) else { return false }
        switch error {
        case LanguageModelError.guardrailViolation, LanguageModelError.refusal: return true
        default: return false
        }
    }

    /// The default guardrail declined a reminder to take medicine, a message to a lawyer and a clinic's
    /// meeting, which stayed as recognized (AD-449). Only such a text is asked for again with Apple's
    /// guardrail for content transformations, so every other answer stays what it was. There the model
    /// declines in words of its own, in any language and without an error: at most half of those were the
    /// speaker's, and at least five in six of a real cleanup (measured with 59 texts in seven languages).
    static func isMostlySaid(_ answer: String, in said: String) -> Bool {
        func words(_ text: String) -> [String] { RefinementFidelity.tokens(ChineseScriptConverter.convert(text, to: .simplified)) }
        var left = words(said).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        let answer = words(answer)
        let kept = answer.filter { word in
            guard let count = left[word], count > 0 else { return false }
            left[word] = count - 1
            return true
        }
        return Double(kept.count) >= 0.75 * Double(answer.count)
    }

    /// The name of the language Apple Intelligence cannot write for this setup, or
    /// nil when it can or Glyvox cannot tell. The language is the selected speech
    /// language, or the first preferred language under Auto. Refinement still runs:
    /// an unsupported language tends to come back unchanged or refused, which keeps
    /// the raw transcript, so setup says so instead of offering it as the answer.
    public static func unsupportedLanguageName(for config: ASRConfig,
                                               preferredLanguages: [String] = SystemLanguages.preferred) -> String? {
        guard #available(macOS 26, *) else { return nil }
        let supported = Set(SystemLanguageModel.default.supportedLanguages.compactMap { $0.languageCode?.identifier })
        return unsupportedLanguageName(for: config, preferredLanguages: preferredLanguages, supported: supported)
    }

    static func unsupportedLanguageName(for config: ASRConfig, preferredLanguages: [String],
                                        supported: Set<String>) -> String? {
        guard !supported.isEmpty else { return nil }
        let selected = config.kind == .apple ? config.effectiveAppleLocale : config.language
        let explicit = (try? SpeechLanguagePolicy.canonicalLanguage(selected)) ?? nil
        let fallback = preferredLanguages.lazy.compactMap { (try? SpeechLanguagePolicy.canonicalLanguage($0)) ?? nil }.first
        guard let code = explicit ?? fallback else { return nil }
        // Cantonese and Hong Kong speech are written in Chinese characters.
        let written = ["yue", "zh-hk"].contains(code) ? "zh" : code
        return supported.contains(written) ? nil : SpeechLanguagePolicy.languageName(code)
    }

    public func refine(_ request: RefineRequest) async throws -> RefineResult {
        if let message = availability() { throw RecordingPrerequisiteError(message) }
        let started = Date()
        let text = try await OperationDeadline.run(seconds: timeout) {
            let (instructions, prompt) = try await messages(for: request)
            do { return try await generate(instructions, prompt) } catch {
                guard Self.isDeclined(error), let transform else { throw error }
                let text = try await transform(instructions, prompt)
                let said = request.transcript + "\n" + (request.context.selectedText ?? "")
                guard Self.isMostlySaid(text, in: said) else { throw error }
                return text
            }
        }
        try Task.checkCancellation()
        let cleaned = Self.droppingLoneBullet(ModelReply.finalText(text))
        guard !cleaned.isEmpty else { throw RefinerError.emptyOutput }
        return RefineResult(text: cleaned, engine: id,
                            latencyMs: Int(Date().timeIntervalSince(started) * 1000),
                            promptVersion: PromptBuilder.version + Self.promptRevision)
    }

    /// History tells these requests apart from the shared prompt's: the system
    /// model gets the language directive below in front of it.
    static let promptRevision = "+ai1"

    /// The system model translated non-English dictation into English even with
    /// the language notes and the closing OUTPUT LANGUAGE rule (AD-228: 10 of 64
    /// short sentences with the speech language selected, 23 under Auto). Apple
    /// advises naming the language at the start of the instructions; with this
    /// line no sentence was answered in English. English speech needs none, and a
    /// TASK or selected text may ask for another language.
    static func languageDirective(for request: RefineRequest) -> String {
        guard request.profile.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !request.context.hasSelection,
              let code = spokenLanguage(request.transcript, among: request.speechLanguages),
              code != "en" else { return "" }
        let name = Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
        return "LANGUAGE: the speaker is speaking \(name). Write the result in \(name). "
            + "Never translate it into English or any other language; words spoken in another language stay as spoken.\n\n"
    }

    /// The language of the transcript among the recording's speech languages.
    /// Kana and Hangul show Japanese and Korean. Chinese characters alone could
    /// be either's too (AD-425: 三時半 came back as 三时半 with Japanese selected),
    /// so the speech languages decide, Chinese first. Latin-script languages are
    /// told apart by the recognizer when there are several.
    static func spokenLanguage(_ transcript: String, among languages: [String]) -> String? {
        let codes = languages.map { String($0.lowercased().split(separator: "-")[0]) }
        let counts = RefinementFidelity.scriptCounts(transcript)
        if counts.cjk > 0, counts.cjk >= counts.other {
            let marks = RefinementFidelity.scriptMarks(transcript)
            if marks.kana > 0 { return "ja" }
            if marks.hangul > 0 { return "ko" }
            return RefinementFidelity.languageOfHan(among: languages) ?? "zh"
        }
        let candidates = codes.filter { !["zh", "ja", "ko", "yue"].contains($0) }
        guard candidates.count > 1 else { return candidates.first }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = candidates.map { NLLanguage($0) }
        recognizer.processString(transcript)
        return recognizer.dominantLanguage.map { String($0.rawValue.split(separator: "-")[0]) }
    }

    /// A one-item "list": the system model started 3 of 24 QA-set refinements of
    /// plain prose with "- " (AD-118). A real list keeps its bullets.
    static func droppingLoneBullet(_ text: String) -> String {
        let markers = ["- ", "* ", "• "]
        guard let marker = markers.first(where: { text.hasPrefix($0) }) else { return text }
        let rest = text.components(separatedBy: "\n").dropFirst()
        guard rest.allSatisfy({ line in !markers.contains { line.trimmingCharacters(in: .whitespaces).hasPrefix($0) } }) else {
            return text
        }
        return String(text.dropFirst(marker.count))
    }

    private static func generate(instructions: String, prompt: String, asTransformation: Bool = false) async throws -> String {
        guard #available(macOS 26, *) else {
            throw RecordingPrerequisiteError(String(localized: "Apple Intelligence requires macOS 26 or later.", bundle: .module))
        }
        let model = asTransformation ? SystemLanguageModel(guardrails: .permissiveContentTransformations) : .default
        let session = LanguageModelSession(model: model, instructions: instructions)
        // No output cap: hitting a cap could silently insert half a dictation.
        // Context limits, refusals and generation errors use the raw-text fallback.
        return try await session.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy)).content
    }
}
