import XCTest
@testable import GlyvoxCore

final class SpeechPresetTests: XCTestCase {
    /// The Models table lists prices per hour, so the explanation must not switch to minutes (AD-345).
    func testBillingExplainsTheHourlyPriceTheTableShows() throws {
        for kind in ASRProviderKind.allCases {
            for model in SpeechModelInfo.models(for: kind) {
                XCTAssertFalse(model.billing.localizedCaseInsensitiveContains("minute"), "\(model.id): \(model.billing)")
            }
        }
        let hourly: [(ASRProviderKind, String, Double)] = [
            (.openAI, "gpt-transcribe", 0.27), (.openAI, "gpt-4o-mini-transcribe", 0.18), (.openAI, "gpt-4o-transcribe", 0.36),
            (.gemini, "gemini-transcribe-1", 0.19), (.gemini, "gemini-3.5-transcribe", 0.30),
            (.deepgram, "nova-3", 0.258), (.deepgram, "nova-3-multilingual", 0.312), (.deepgram, "whisper-large", 0.288),
            (.mistral, "voxtral-mini-transcribe-3-0", 0.21),
        ]
        for (kind, id, price) in hourly {
            let model = try XCTUnwrap(SpeechModelInfo.models(for: kind).first { $0.id == id }, id)
            XCTAssertTrue(model.billing.contains(NumberText.dollars(price)), "\(id): \(model.billing)")
            XCTAssertTrue(model.price.contains(NumberText.dollars(price)), "\(id): \(model.price)")
        }
    }

    /// Twelve providers with independent speech credentials (OpenRouter shares its key); the factory builds
    /// each native adapter with a matching identity.
    @MainActor
    func testTwelveProvidersHaveIndependentCredentialsAndMatchingNativeAdapters() async {
        do {
            let presets = EndpointPreset.asr
            XCTAssertEqual(presets.count, 12)
            XCTAssertEqual(Set(presets.map(\.kind)), [.openAI, .openRouter, .groq, .elevenLabs, .deepgram, .soniox, .assemblyAI, .cartesia, .speechmatics, .xAI, .mistral, .gemini])
            XCTAssertEqual(Set(presets.map(\.keyRef)).count, 12)
            XCTAssertEqual(ASRProviderKind.openRouter.preset?.keyRef, LLMProviderKind.openRouter.keyRef)
            XCTAssertEqual(Set(presets.map(\.purpose)).count, 12)
            for preset in presets {
                var config = ASRConfig()
                config.select(preset.kind)
                XCTAssertFalse(config.kind.isLocal)
                XCTAssertEqual(config.keyRef, preset.keyRef)
                let models = ModelCatalog.transcriptionModels(for: preset.kind)
                XCTAssertEqual(config.model, models.count == 1 ? models[0] : "", "\(preset.name): only a sole model needs no choice")
                XCTAssertEqual(config.needsModel, models.count > 1, preset.name)
                XCTAssertTrue(LocalModels.isInstalled(config))
                XCTAssertNil(LocalModels.folder(for: config))
                for model in SpeechModelInfo.models(for: preset.kind) {
                    XCTAssertFalse(model.billing.contains("://"), "\(model.title): Models shows this as a sentence")
                }
            }
            XCTAssertEqual(ModelCatalog.transcriptionModels(for: .openAI), ["gpt-transcribe", "gpt-4o-mini-transcribe", "gpt-4o-transcribe"])
            XCTAssertEqual(ModelCatalog.transcriptionModels(for: .elevenLabs), ["scribe_v3", "scribe_v2", "scribe_v2_medical"])
            XCTAssertEqual(ModelCatalog.transcriptionModels(for: .soniox), ["stt-async-v6", "stt-async-v5"])
            XCTAssertEqual(ModelCatalog.transcriptionModels(for: .assemblyAI), ["assemblyai-stt-3-7", "universal-3-5-pro", "universal-3-6-pro-preview"])
        }
        do {
            let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
            for (kind, type) in [(ASRProviderKind.openAI, "OpenAITranscriber"), (.openRouter, "OpenRouterTranscriber"), (.groq, "OpenAICompatibleTranscriber"),
                                 (.elevenLabs, "ElevenLabsTranscriber"), (.deepgram, "DeepgramTranscriber"), (.soniox, "SonioxTranscriber"),
                                 (.assemblyAI, "AssemblyAITranscriber"), (.cartesia, "CartesiaTranscriber"),
                                 (.speechmatics, "SpeechmaticsTranscriber"), (.xAI, "XAITranscriber"),
                                 (.mistral, "MistralTranscriber"), (.gemini, "GeminiTranscriber")] {
                var config = ASRConfig()
                config.select(kind)
                for model in ModelCatalog.transcriptionModels(for: kind) {
                    config.selectModel(model)
                    let engine = await factory.transcriber(for: config)
                    XCTAssertEqual(String(describing: Swift.type(of: engine)), type)
                    XCTAssertEqual(engine.id, config.engineID)
                    switch engine {
                    case let e as OpenAITranscriber: XCTAssertEqual(e.model, model)
                    case let e as OpenRouterTranscriber: XCTAssertEqual(e.model, model)
                    case let e as OpenAICompatibleTranscriber: XCTAssertEqual(e.model, model)
                    case let e as ElevenLabsTranscriber: XCTAssertEqual(e.modelId, model)
                    case let e as DeepgramTranscriber: XCTAssertEqual(e.model, model)
                    case let e as AssemblyAITranscriber: XCTAssertEqual(e.model, model)
                    default: break
                    }
                }
            }
        }
    }

    /// Every listed model shows the one check date, except a model its provider's pages no
    /// longer name, which keeps the day it was last found, and those added since (AD-344). A model Glyvox does not list has none.
    func testCheckDateHasOneSourceAndUnlistedModelsHaveNone() throws {
        let english = Locale(identifier: "en_US")
        let added = ["stt-async-v6", "assemblyai-stt-3-7", "scribe_v3", "voxtral-mini-transcribe-3-0", "gemini-transcribe-1"]
        for preset in EndpointPreset.asr {
            for model in SpeechModelInfo.models(for: preset.kind) {
                if model.id == "universal-3-6-pro-preview" {
                    XCTAssertEqual(model.checkedText(.abbreviated, locale: english), "Oct 14, 2026")
                } else if added.contains(model.id) {
                    XCTAssertEqual(model.checkedText(.abbreviated, locale: english), "Dec 25, 2026")
                } else {
                    XCTAssertEqual(model.checkedOn, SpeechModelInfo.lastChecked, model.title)
                }
            }
            var config = ASRConfig()
            config.select(preset.kind)
            config.selectModel("vendor/unknown-model")
            XCTAssertNil(try XCTUnwrap(config.selectedSpeechModel, preset.name).checkedText(.abbreviated), preset.name)
        }
    }

    /// A provider's price in the picker is one its own models list, so the two copies cannot drift.
    func testProviderPriceMatchesOneOfItsModels() {
        for preset in EndpointPreset.asr where preset.kind != .openRouter {
            XCTAssertTrue(SpeechModelInfo.models(for: preset.kind).map(\.price).contains(preset.price), "\(preset.name): \(preset.price)")
        }
    }

    /// Every catalogue model, and a dynamic OpenRouter model, survives provider switches and settings reload.
    func testEveryModelIncludingOpenRouterDynamicSurvivesSwitchesAndReload() throws {
        do {
            for preset in EndpointPreset.asr {
                for model in SpeechModelInfo.models(for: preset.kind) {
                    var config = ASRConfig()
                    config.select(preset.kind)
                    config.selectModel(model.id)
                    config.select(preset.kind) // Clicking an already selected row must not reset it.
                    XCTAssertEqual(config.selectedSpeechModel, model)
                    config.select(.whisperKit)
                    config.select(preset.kind)
                    for other in EndpointPreset.asr where other.kind != preset.kind { config.select(other.kind) }
                    config = try JSONDecoder().decode(ASRConfig.self, from: JSONEncoder().encode(config))
                    config.select(preset.kind)
                    XCTAssertEqual(config.model, model.id)
                    XCTAssertEqual(config.selectedSpeechModel, model)
                    XCTAssertEqual(config.keyRef, preset.keyRef)
                    XCTAssertFalse(model.price.isEmpty)
                    XCTAssertFalse(model.qualityDetail.isEmpty)
                    XCTAssertFalse(model.speedDetail.isEmpty)
                }
            }
        }
        do {
            var config = ASRConfig()
            config.select(.openRouter)
            config.selectModel("vendor/new-speech-model")
            XCTAssertEqual(config.model, "vendor/new-speech-model")
            XCTAssertEqual(config.selectedSpeechModel?.id, config.model)
            XCTAssertEqual(config.engineID, "openRouter:vendor/new-speech-model")
            XCTAssertEqual(config.keyRef, "llm.openrouter")
            config.select(.openAI)
            config.select(.openRouter)
            XCTAssertEqual(config.model, "vendor/new-speech-model")
            let restored = try JSONDecoder().decode(ASRConfig.self, from: JSONEncoder().encode(config))
            XCTAssertEqual(restored.model, "vendor/new-speech-model")
            XCTAssertEqual(restored.selectedSpeechModel?.id, restored.model)
            XCTAssertTrue(restored.engineLabel.contains("vendor/new-speech-model"))
        }
    }

    /// Saved models are read as they are, listed or not; old OpenAI/Groq endpoints become their providers without
    /// losing model, language or local models; custom endpoints, credentials and current configs round-trip.
    func testLegacySettingsMigrateWhileCustomEndpointsAndCurrentConfigsRoundTrip() throws {
        do {
            for (kind, model) in [(ASRProviderKind.openAI, "gpt-4o-mini-transcribe"), (.groq, "whisper-large-v3"), (.elevenLabs, "scribe_v2_medical")] {
                let data = try JSONSerialization.data(withJSONObject: ["kind": kind.rawValue, "model": model])
                let config = try JSONDecoder().decode(ASRConfig.self, from: data)
                XCTAssertEqual(config.selectedSpeechModel?.id, model)
            }
            var config = ASRConfig(kind: .soniox, model: "stt-async-v4", modelByProvider: ["soniox": "stt-async-v4"])
            config.select(.soniox)
            XCTAssertEqual(config.model, "stt-async-v4")
        }
        do {
            for (url, key, expected) in [("https://api.openai.com/v1/", "asr.openai", ASRProviderKind.openAI),
                                         ("https://api.groq.com/openai/v1", "asr.groq", .groq)] {
                let data = try JSONSerialization.data(withJSONObject: ["kind": "openAICompatible", "baseURL": url,
                    "apiKeyRef": key, "model": "whisper-1", "language": "zh", "chineseScript": "traditional", "qwen3Model": "saved-local-model"])
                let config = try JSONDecoder().decode(ASRConfig.self, from: data)
                XCTAssertEqual(config.kind, expected)
                XCTAssertEqual(config.keyRef, key)
                XCTAssertEqual(config.model, "whisper-1")
                XCTAssertEqual(config.language, "zh")
                XCTAssertEqual(config.chineseScript, .traditional)
                XCTAssertEqual(config.qwen3Model, "saved-local-model")
            }
        }
        do {
            for (url, key) in [("https://api.openai.com.example.org/v1", "asr.openai"),
                               ("https://proxy.example.com/v1", "asr.custom"),
                               ("https://api.openai.com/v1", "my-custom-key")] {
                let original = ASRConfig(kind: .openAICompatible, baseURL: url, model: "my-model", apiKeyRef: key)
                let restored = try JSONDecoder().decode(ASRConfig.self, from: JSONEncoder().encode(original))
                XCTAssertEqual(restored, original)
            }
        }
        do {
            for preset in EndpointPreset.asr {
                var config = ASRConfig()
                config.select(preset.kind)
                let restored = try JSONDecoder().decode(ASRConfig.self, from: JSONEncoder().encode(config))
                XCTAssertEqual(restored, config)
            }
        }
    }
}
