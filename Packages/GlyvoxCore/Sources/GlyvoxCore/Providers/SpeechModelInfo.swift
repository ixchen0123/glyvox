import Foundation

/// Curated file-transcription choices from provider documentation.
/// Quality/speed describe published evidence, not a cross-provider benchmark.
public struct SpeechModelInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let price: String
    public let billing: String
    public let quality: String
    public let qualityDetail: String
    public let speed: String
    public let speedDetail: String
    public let documentationURL: URL
    public var realtimeSpeedFactor: Double? = nil
    public var wordErrorRate: Double? = nil
    /// The day the provider's pages were last read for this model, or nil when Glyvox
    /// holds no data about it. Only a model its provider's pages no longer name keeps an
    /// earlier day than `lastChecked`, and only one added since has a later day.
    public var checkedOn: Date? = SpeechModelInfo.lastChecked
    /// What decides between the two amounts in `price`, for a model that costs more with vocabulary.
    public var vocabularyPricing: String? = nil
    /// What OpenRouter's catalogue says about removing the model: the last day, or none within the
    /// outer optional. Nil when Glyvox did not read it or could not.
    var openRouterLastDay: Date?? = nil

    /// The one date for every price and description here. Move it only after comparing all
    /// of them with the providers' pages (`docs/transcription-apis.md`).
    public static let lastChecked = SpeechModelRetirement.day(2026, 12, 24)
    /// The models added in AD-344. The next full check replaces this with `lastChecked`.
    private static let addedModelsChecked = SpeechModelRetirement.day(2026, 12, 25)

    /// Models Glyvox knows but no longer offers: their provider stopped listing them. One that
    /// is in use stays visible and is sent as before.
    private static let withdrawn: Set<String> = ["universal-3-6-pro-preview"]

    /// The models to choose from. A list adds the saved one when it is not among them.
    public static func offered(for provider: ASRProviderKind) -> [Self] {
        models(for: provider).filter { !withdrawn.contains($0.id) }
    }

    public func checkedText(_ style: Date.FormatStyle.DateStyle, locale: Locale = .current) -> String? {
        checkedOn.map { SpeechModelRetirement.text($0, style, locale) }
    }

    /// The model of a provider that has exactly one, which leaves nothing to choose.
    static func onlyModel(of provider: ASRProviderKind) -> Self? {
        let models = models(for: provider)
        return models.count == 1 ? models[0] : nil
    }

    /// A saved model Glyvox does not list for its provider, which goes by its ID.
    static func unlisted(id: String, documentationURL: URL) -> Self {
        Self(id: id, title: id, price: String(localized: "See pricing", bundle: .module),
             billing: String(localized: "Glyvox has no price for this model. Check the provider's current rate.", bundle: .module),
             quality: String(localized: "Not rated", bundle: .module),
             qualityDetail: String(localized: "No comparable transcription accuracy is published for this model.", bundle: .module),
             speed: String(localized: "Not published", bundle: .module),
             speedDetail: String(localized: "No comparable file-transcription latency is published. Upload and network time affect your wait.", bundle: .module),
             documentationURL: documentationURL, checkedOn: nil)
    }

    public static func models(for provider: ASRProviderKind) -> [Self] {
        let unpublished = String(localized: "The provider does not publish comparable file-transcription latency. Upload and network time also affect your wait.", bundle: .module)
        switch provider {
        case .openRouter:
            return [
                .init(id: "openai/whisper-large-v3-turbo", title: "Whisper Large v3 Turbo", price: String(localized: "See pricing", bundle: .module),
                      billing: String(localized: "The price depends on the provider OpenRouter picks. Its model page lists them.", bundle: .module),
                      quality: String(localized: "General speech", bundle: .module), qualityDetail: String(localized: "A hosted Whisper Large v3 Turbo option for comparing recognition on your own audio.", bundle: .module),
                      speed: openRouterSpeed, speedDetail: openRouterSpeedDetail,
                      documentationURL: URL(string: "https://openrouter.ai/openai/whisper-large-v3-turbo")!),
                .init(id: "openai/gpt-transcribe", title: "GPT-Transcribe", price: NumberText.dollarsPerHour(0.27),
                      billing: String(localized: "OpenRouter bills by the second. Its model page shows the current price.", bundle: .module),
                      quality: String(localized: "General speech", bundle: .module), qualityDetail: String(localized: "A hosted GPT-Transcribe option for comparing recognition on your own audio.", bundle: .module),
                      speed: openRouterSpeed, speedDetail: openRouterSpeedDetail,
                      documentationURL: URL(string: "https://openrouter.ai/openai/gpt-transcribe")!),
                .init(id: "qwen/qwen3-asr-1.7b", title: "Qwen3-ASR 1.7B", price: NumberText.dollarsPerHour(0.0288),
                      billing: String(localized: "OpenRouter bills by the second. Its model page shows the current price.", bundle: .module),
                      quality: String(localized: "Multilingual", bundle: .module), qualityDetail: String(localized: "The model page lists 30 languages and 22 Chinese dialects.", bundle: .module),
                      speed: openRouterSpeed, speedDetail: openRouterSpeedDetail,
                      documentationURL: URL(string: "https://openrouter.ai/qwen/qwen3-asr-1.7b")!),
                .init(id: "openai/whisper-1", title: "Whisper 1", price: NumberText.dollarsPerHour(0.36),
                      billing: String(localized: "OpenRouter bills by the second. Its model page shows the current price.", bundle: .module),
                      quality: String(localized: "General speech", bundle: .module), qualityDetail: String(localized: "The model used in OpenRouter's transcription API example.", bundle: .module),
                      speed: openRouterSpeed, speedDetail: openRouterSpeedDetail,
                      documentationURL: URL(string: "https://openrouter.ai/openai/whisper-1")!)
            ]
        case .openAI:
            return [
                .init(id: "gpt-transcribe", title: "GPT-Transcribe", price: NumberText.dollarsPerHour(0.27),
                      billing: String(localized: "\(NumberText.dollars(0.27)) per audio hour.", bundle: .module), quality: String(localized: "High accuracy", bundle: .module),
                      qualityDetail: String(localized: "Keyword hints from your dictionary and mixed-language recognition.", bundle: .module),
                      speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                      documentationURL: URL(string: "https://developers.openai.com/api/docs/models/gpt-transcribe")!),
                .init(id: "gpt-4o-mini-transcribe", title: "GPT-4o Mini Transcribe", price: NumberText.dollarsPerHour(0.18, estimated: true),
                      billing: String(localized: "Token-based estimate of \(NumberText.dollars(0.18)) per hour; actual cost varies with audio and output.", bundle: .module),
                      quality: String(localized: "Improved vs Whisper", bundle: .module), qualityDetail: String(localized: "OpenAI reports improved word error rate and language recognition over original Whisper models, at a lower price than GPT-4o Transcribe.", bundle: .module),
                      speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                      documentationURL: URL(string: "https://developers.openai.com/api/docs/models/gpt-4o-mini-transcribe")!),
                .init(id: "gpt-4o-transcribe", title: "GPT-4o Transcribe", price: NumberText.dollarsPerHour(0.36, estimated: true),
                      billing: String(localized: "Token-based estimate of \(NumberText.dollars(0.36)) per hour; actual cost varies with audio and output.", bundle: .module),
                      quality: String(localized: "Improved vs Whisper", bundle: .module), qualityDetail: String(localized: "Improved recognition over original Whisper; accepts dictionary context as a text prompt.", bundle: .module),
                      speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                      documentationURL: URL(string: "https://developers.openai.com/api/docs/models/gpt-4o-transcribe")!)
            ]
        case .groq:
            let docs = URL(string: "https://console.groq.com/docs/speech-to-text")!
            let billing = String(localized: "10-second minimum billed per request. USD per audio hour.", bundle: .module)
            let benchmark = String(localized: "Groq's published inference benchmark; excludes upload and network time. Results vary with audio.", bundle: .module)
            return [
                .init(id: "whisper-large-v3-turbo", title: "Whisper Large v3 Turbo", price: NumberText.dollarsPerHour(0.04), billing: billing,
                      quality: String(localized: "\(NumberText.percent(0.12)) word error", bundle: .module), qualityDetail: String(localized: "Groq's benchmark. Faster and cheaper than Large v3, with a higher error rate.", bundle: .module),
                      speed: String(localized: "216× real time", bundle: .module), speedDetail: benchmark, documentationURL: docs,
                      realtimeSpeedFactor: 216, wordErrorRate: 12),
                .init(id: "whisper-large-v3", title: "Whisper Large v3", price: NumberText.dollarsPerHour(0.111), billing: billing,
                      quality: String(localized: "\(NumberText.percent(0.103)) word error", bundle: .module), qualityDetail: String(localized: "Groq's benchmark. Lower error rate than Turbo; costs more per hour.", bundle: .module),
                      speed: String(localized: "189× real time", bundle: .module), speedDetail: benchmark, documentationURL: docs,
                      realtimeSpeedFactor: 189, wordErrorRate: 10.3)
            ]
        case .elevenLabs:
            let docs = URL(string: "https://elevenlabs.io/docs/overview/models")!
            let billing = String(localized: "Published base API rate. Paid keyterm and entity-detection add-ons are off.", bundle: .module)
            return [
                .init(id: "scribe_v3", title: "Scribe v3", price: NumberText.dollarsPerHour(0.20), billing: billing,
                      quality: String(localized: "90+ languages", bundle: .module), qualityDetail: String(localized: "General speech recognition across varied languages and accents.", bundle: .module),
                      speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished, documentationURL: docs, checkedOn: addedModelsChecked),
                .init(id: "scribe_v2", title: "Scribe v2", price: NumberText.dollarsPerHour(0.20), billing: billing,
                      quality: String(localized: "90+ languages", bundle: .module), qualityDetail: String(localized: "General speech recognition across varied languages and accents.", bundle: .module),
                      speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished, documentationURL: docs),
                .init(id: "scribe_v2_medical", title: "Scribe v2 Medical", price: NumberText.dollarsPerHour(0.20), billing: billing,
                      quality: String(localized: "Clinical vocabulary", bundle: .module), qualityDetail: String(localized: "Specialized for clinical terms, medication names and medical dictation.", bundle: .module),
                      speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished, documentationURL: docs)
            ]
        case .deepgram:
            let docs = URL(string: "https://developers.deepgram.com/docs/models-languages-overview")!
            let speed = String(localized: "Deepgram states its non-Whisper models return results faster than its Whisper models. No comparable latency is published.", bundle: .module)
            return [
                .init(id: "nova-3", title: "Nova-3 · Single language", price: NumberText.dollarsPerHour(0.258),
                      billing: String(localized: "Pre-recorded pay-as-you-go: \(NumberText.dollars(0.258)) per hour. Optional add-ons are off.", bundle: .module),
                      quality: String(localized: "Noisy audio", bundle: .module), qualityDetail: String(localized: "Designed for noisy and far-field speech. Auto-detects one language.", bundle: .module),
                      speed: String(localized: "Faster than Whisper", bundle: .module), speedDetail: speed, documentationURL: docs),
                .init(id: "nova-3-multilingual", title: "Nova-3 · Multilingual", price: NumberText.dollarsPerHour(0.312),
                      billing: String(localized: "Pre-recorded pay-as-you-go: \(NumberText.dollars(0.312)) per hour. This is Nova-3 with multilingual mode enabled.", bundle: .module),
                      quality: String(localized: "Mixed languages", bundle: .module), qualityDetail: String(localized: "Switches between \(SpeechLanguagePolicy.novaMultilingualLanguages.count) languages. The Language setting is ignored.", bundle: .module),
                      speed: String(localized: "Faster than Whisper", bundle: .module), speedDetail: speed, documentationURL: docs),
                .init(id: "whisper-large", title: "Whisper Large", price: NumberText.dollarsPerHour(0.288),
                      billing: String(localized: "Pre-recorded pay-as-you-go: \(NumberText.dollars(0.288)) per hour. Deepgram hosts Whisper Large v2.", bundle: .module),
                      quality: String(localized: "Broad language support", bundle: .module), qualityDetail: String(localized: "An alternative recognition model to compare against Nova-3 for your recordings.", bundle: .module),
                      speed: String(localized: "Slower than Nova-3", bundle: .module), speedDetail: speed, documentationURL: docs)
            ]
        case .soniox:
            // The same price and features: Soniox changed only the name in the request.
            return [("stt-async-v6", "Soniox v6", addedModelsChecked), ("stt-async-v5", "Soniox v5", lastChecked)].map { id, title, checked in
                .init(id: id, title: title, price: NumberText.dollarsPerHour(0.10, estimated: true),
                      billing: String(localized: "Token-based estimate. Dictionary context can add cost. Glyvox deletes the audio and job after use, and tries again later if that fails.", bundle: .module),
                      quality: String(localized: "Mixed languages", bundle: .module), qualityDetail: String(localized: "Recognizes language switches within speech.", bundle: .module),
                      speed: String(localized: "Not published", bundle: .module), speedDetail: FailureText.sentences(String(localized: "Asynchronous processing adds job scheduling and polling.", bundle: .module), unpublished),
                      documentationURL: URL(string: "https://docs.soniox.com/stt/models")!, checkedOn: checked)
            }
        case .assemblyAI:
            // The iPhone has no switch for it: there this sentence says that any vocabulary costs more.
            let pricing = String(localized: "\(NumberText.dollars(0.21)) per audio hour, or \(NumberText.dollars(0.26)) when Glyvox sends your vocabulary.", bundle: .module)
            #if os(macOS)
            let vocabularyPricing = FailureText.sentences(pricing, String(localized: "To send none, turn off Vocabulary in speech recognition in Settings.", bundle: .module))
            #else
            let vocabularyPricing = pricing
            #endif
            return [.init(id: AssemblyAITranscriber.stt37, title: "AssemblyAI-STT-3.7", price: NumberText.dollarsPerHour(0.21...0.26),
                          billing: FailureText.sentences(vocabularyPricing, String(localized: "Glyvox deletes the job after use, and tries again later if that fails. Uploads without a job follow provider retention.", bundle: .module)),
                          quality: String(localized: "\(SpeechLanguagePolicy.assemblySTT37Languages.count) languages", bundle: .module),
                          qualityDetail: String(localized: "Recognizes language switches within speech; uses dictionary keyterms.", bundle: .module), speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                          documentationURL: URL(string: "https://www.assemblyai.com/docs/pre-recorded-audio/select-the-speech-model")!, checkedOn: addedModelsChecked,
                          vocabularyPricing: vocabularyPricing),
                    .init(id: "universal-3-5-pro", title: "Universal-3.5 Pro", price: String(localized: "See pricing", bundle: .module),
                          billing: FailureText.sentences(launchPrice(0.21), String(localized: "Glyvox deletes the job after use, and tries again later if that fails. Uploads without a job follow provider retention.", bundle: .module)), quality: String(localized: "18 languages", bundle: .module),
                          qualityDetail: String(localized: "Includes Mandarin and English code-switching; uses dictionary keyterms.", bundle: .module), speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                          documentationURL: URL(string: "https://www.assemblyai.com/docs/pre-recorded-audio/select-the-speech-model")!),
                    .init(id: "universal-3-6-pro-preview", title: "Universal-3.6 Pro (Preview)", price: String(localized: "See pricing", bundle: .module),
                          billing: String(localized: "Glyvox deletes the job after use, and tries again later if that fails. Uploads without a job follow provider retention.", bundle: .module), quality: String(localized: "Batch preview", bundle: .module),
                          qualityDetail: String(localized: "AssemblyAI no longer lists this preview. Language coverage and accuracy have not been verified.", bundle: .module),
                          speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                          documentationURL: URL(string: "https://www.assemblyai.com/docs/pre-recorded-audio/select-the-speech-model")!,
                          checkedOn: SpeechModelRetirement.day(2026, 10, 14))]
        case .cartesia:
            return [.init(id: "ink-whisper", title: "Ink-Whisper", price: String(localized: "See pricing", bundle: .module),
                          billing: FailureText.sentences(String(localized: "One credit per two seconds of audio. The price of a credit depends on your plan.", bundle: .module),
                                                         String(localized: "Ink-Whisper is the file model. Automatic detection and streaming Ink-2 are unavailable here.", bundle: .module)), quality: String(localized: "Broad language coverage", bundle: .module),
                          qualityDetail: String(localized: "File recognition with an explicit language. Streaming-only models are separate.", bundle: .module), speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                          documentationURL: URL(string: "https://docs.cartesia.ai/api-reference/stt/transcribe")!)]
        case .speechmatics:
            return [.init(id: "enhanced", title: "Enhanced", price: NumberText.dollarsPerHour(0.75),
                          billing: String(localized: "Uses the EU batch endpoint. Glyvox deletes the audio and job after use, and tries again later if that fails. Automatic detection works best with at least 60 seconds of speech.", bundle: .module), quality: String(localized: "Custom vocabulary", bundle: .module),
                          qualityDetail: String(localized: "Batch recognition with dictionary terms. Automatic detection selects the predominant language.", bundle: .module), speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                          documentationURL: URL(string: "https://docs.speechmatics.com/speech-to-text/batch/quickstart")!)]
        case .xAI:
            return [.init(id: "grok-voice-transcribe-2.0", title: "Grok Voice Transcribe 2.0", price: NumberText.dollarsPerHour(0.10),
                          billing: String(localized: "Published rate for recorded audio. Check your account limits before use.", bundle: .module), quality: String(localized: "Multilingual", bundle: .module),
                          qualityDetail: String(localized: "Automatic language detection and native keyterm hints.", bundle: .module), speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                          documentationURL: URL(string: "https://docs.grok.com/developers/model-capabilities/audio/speech-to-text")!)]
        case .mistral:
            return [.init(id: "voxtral-mini-transcribe-3-0", title: "Voxtral Mini Transcribe 3 (Preview)", price: NumberText.dollarsPerHour(0.21),
                          billing: String(localized: "\(NumberText.dollars(0.21)) per audio hour.", bundle: .module),
                          quality: String(localized: "\(SpeechLanguagePolicy.voxtral3Languages.count) languages", bundle: .module),
                          qualityDetail: String(localized: "Mistral offers this model as a public preview.", bundle: .module), speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                          documentationURL: URL(string: "https://docs.mistral.ai/models/voxtral-mini-transcribe-3-0")!, checkedOn: addedModelsChecked),
                    .init(id: "voxtral-mini-latest", title: "Voxtral Mini Transcribe", price: String(localized: "See pricing", bundle: .module),
                          billing: FailureText.sentences(launchPrice(0.18), String(localized: "Uses Voxtral Mini Latest. Dictionary substitutions still apply after transcription.", bundle: .module)), quality: String(localized: "13 languages", bundle: .module),
                          qualityDetail: String(localized: "Voxtral Mini transcription with an optional language hint.", bundle: .module), speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                          documentationURL: URL(string: "https://docs.mistral.ai/models/voxtral-mini-transcribe-26-02")!)]
        case .gemini:
            return [("gemini-transcribe-1", "Gemini Transcribe 1", 0.19, addedModelsChecked),
                    ("gemini-3.5-transcribe", "Gemini 3.5 Transcribe", 0.30, lastChecked)].map { id, title, hour, checked in
                .init(id: id, title: title, price: NumberText.dollarsPerHour(hour, estimated: true),
                      billing: FailureText.sentences(String(localized: "Token-based estimate of \(NumberText.dollars(hour)) per hour; actual cost varies with audio and output.", bundle: .module),
                                                     String(localized: "Uses a separate speech key. Interaction storage is off. Glyvox deletes the uploaded file after use, and tries again later if that fails.", bundle: .module)), quality: String(localized: "Verbatim & multilingual", bundle: .module),
                      qualityDetail: String(localized: "Preserves fillers and repetitions; supports native custom vocabulary. Refinement remains independent.", bundle: .module), speed: String(localized: "Not published", bundle: .module), speedDetail: unpublished,
                      documentationURL: URL(string: "https://aistudio.google.com/docs/transcribe")!, checkedOn: checked)
            }
        default: return []
        }
    }

    /// OpenRouter measures each host's speed all the time, so its page has the figure and Glyvox does not.
    static var openRouterSpeed: String { String(localized: "See model page", bundle: .module) }
    static var openRouterSpeedDetail: String {
        String(localized: "OpenRouter's model page shows live speeds. Upload and network time also affect your wait.", bundle: .module)
    }

    /// For a retiring model the provider's price list leaves out, though it still answers requests.
    private static func launchPrice(_ dollarsPerHour: Double) -> String {
        String(localized: "Not on the provider's current price list. It was \(NumberText.dollarsPerHour(dollarsPerHour)) at launch.", bundle: .module)
    }
}
