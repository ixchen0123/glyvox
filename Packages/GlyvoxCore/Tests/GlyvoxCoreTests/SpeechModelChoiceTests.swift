import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-289: Glyvox chooses no provider's speech model and never replaces a saved one. A setup from
/// before keeps the model it has been using.
@MainActor
final class SpeechModelChoiceTests: XCTestCase {
    private let several: Set<ASRProviderKind> = [.openAI, .openRouter, .groq, .elevenLabs, .deepgram, .assemblyAI]

    // MARK: Choosing

    func testProvidersWithSeveralModelsAndCustomServersWaitForAChoice() throws {
        XCTAssertFalse(ASRConfig().needsModel, "A model on this Mac is not affected")
        var config = ASRConfig()
        for preset in EndpointPreset.asr {
            config.select(preset.kind)
            XCTAssertEqual(config.needsModel, several.contains(preset.kind), preset.name)
            XCTAssertEqual(config.selectedSpeechModel == nil, config.needsModel, preset.name)
            XCTAssertEqual(config.displayName.contains(preset.name), true, "A name without a model is still readable: \(config.displayName)")
            XCTAssertFalse(config.isModelUnlisted, preset.name)
        }
        for blank in ["", "  "] {
            config = ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:9000/v1", model: blank)
            XCTAssertTrue(config.needsModel)
            config.select(.groq)
            config.selectModel(blank)
            XCTAssertTrue(config.needsModel, "Blank is not a model")
        }
    }

    /// The custom server used to take whatever model another provider or a local engine left behind.
    func testEachProviderAndTheCustomServerRememberOnlyTheirOwnModel() throws {
        var config = ASRConfig(kind: .transcribeCpp, model: "local-gguf")
        config.select(.openAICompatible)
        XCTAssertTrue(config.needsModel)
        config.model = "studio-speech"
        config.select(.groq)
        XCTAssertTrue(config.needsModel)
        config.selectModel("whisper-large-v3")
        config.select(.parakeet)
        config = try JSONDecoder().decode(ASRConfig.self, from: JSONEncoder().encode(config))
        config.select(.openAICompatible)
        XCTAssertEqual(config.model, "studio-speech")
        config.select(.groq)
        XCTAssertEqual(config.model, "whisper-large-v3")
        config.select(.deepgram)
        XCTAssertTrue(config.needsModel)
    }

    // MARK: A model that is not listed

    func testAnUnlistedModelIsKeptNamedAndSentAsSaved() async throws {
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in "fixture-key" })
        for preset in EndpointPreset.asr {
            let saved = ASRConfig(kind: preset.kind, model: "retired-model")
            var config = try JSONDecoder().decode(ASRConfig.self, from: JSONEncoder().encode(saved))
            XCTAssertEqual(config, saved, preset.name)
            config.select(preset.kind)
            config.select(.parakeet)
            config.select(preset.kind)
            XCTAssertEqual(config.speechModelID, "retired-model", preset.name)
            XCTAssertFalse(config.needsModel, preset.name)
            XCTAssertEqual(config.isModelUnlisted, preset.kind != .openRouter, "\(preset.name): OpenRouter has a live list")
            XCTAssertEqual(config.selectedSpeechModel?.id, "retired-model", preset.name)
            XCTAssertTrue(config.displayName.contains("retired-model"), config.displayName)
            XCTAssertNil(SpeechLanguagePolicy.capabilities(for: config).supportedLanguages, "\(preset.name): nothing is known about it")
            let engine = await factory.transcriber(for: config)
            XCTAssertFalse(engine is CredentialFailureEngine, preset.name)
            XCTAssertEqual(engine.id, config.engineID, preset.name)
            XCTAssertTrue(engine.id.contains("retired-model"), "\(preset.name) must not run another model: \(engine.id)")

            let binding = ProfileSpeechModel(config: config)
            XCTAssertNil(binding.unavailableReason, preset.name)
            XCTAssertEqual(binding.applying(to: ASRConfig()).speechModelID, "retired-model", preset.name)
        }
    }

    // MARK: Without a model

    func testNothingIsRecordedReadOrSentWithoutAModel() async throws {
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail("No key is needed yet"); return nil })
        var configs = several.map { ASRConfig(kind: $0) }
        configs.append(ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:9000/v1"))
        for config in configs {
            XCTAssertThrowsError(try RecordingPrerequisites.checkEngines(asr: config, llm: LLMConfig(), refinementEnabled: false, environment:
                .init(microphoneAuthorized: true, accessibilityAuthorized: true, devices: [], defaultDeviceID: nil,
                      readCredential: { _ in XCTFail("The model comes first"); return nil }, installed: { _ in true }))) {
                XCTAssertEqual($0.localizedDescription, RecordingPrerequisites.missingSpeechModel, "\(config.kind)")
            }
            do {
                _ = try await factory.transcriber(for: config).transcribe(samples: [0.1], hints: .init())
                XCTFail("\(config.kind) transcribed without a model")
            } catch {
                XCTAssertEqual(error.localizedDescription, RecordingPrerequisites.missingSpeechModel, "\(config.kind)")
            }
            XCTAssertFalse(CloudStreaming.supports(config), "\(config.kind)")
        }
    }

    // MARK: Setups from before

    /// The stored JSON is what 0.35 and earlier wrote; each keeps the model that version ran.
    func testAnEarlierSetupKeepsTheModelItWasUsing() throws {
        let cases: [(name: String, saved: [String: Any], kind: ASRProviderKind, model: String)] = [
            ("the provider's first model", ["kind": "groq", "model": "whisper-large-v3-turbo"], .groq, "whisper-large-v3-turbo"),
            ("another model", ["kind": "groq", "model": "whisper-large-v3"], .groq, "whisper-large-v3"),
            ("no model key", ["kind": "deepgram"], .deepgram, "nova-3"),
            ("no Scribe model key", ["kind": "elevenLabs", "elevenLabsModel": "scribe_v2_medical"], .elevenLabs, "scribe_v2_medical"),
            ("Scribe v1", ["kind": "elevenLabs", "model": "gpt-transcribe", "elevenLabsModel": "scribe_v1"], .elevenLabs, "scribe_v2"),
            ("a model that was replaced", ["kind": "soniox", "model": "stt-async-v4"], .soniox, "stt-async-v5"),
            ("a blank model", ["kind": "openAI", "model": ""], .openAI, "gpt-transcribe"),
            ("a blank OpenRouter model", ["kind": "openRouter", "model": ""], .openRouter, "openai/whisper-1"),
            ("an OpenRouter model of the user's own", ["kind": "openRouter", "model": "maker/own"], .openRouter, "maker/own"),
            ("an old OpenAI endpoint", ["kind": "openAICompatible", "baseURL": "https://api.openai.com/v1", "apiKeyRef": "asr.openai", "model": "whisper-1"],
             .openAI, "gpt-transcribe"),
            ("a custom server", ["kind": "openAICompatible", "baseURL": "http://localhost:9000/v1", "apiKeyRef": "asr.custom", "model": "studio-speech"],
             .openAICompatible, "studio-speech"),
            ("a custom server without a model key", ["kind": "openAICompatible", "baseURL": "http://localhost:9000/v1", "apiKeyRef": "asr.custom"],
             .openAICompatible, "gpt-transcribe"),
        ]
        for (name, saved, kind, model) in cases {
            try withDefaults { defaults in
                defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: "settings.asr")
                let first = settings(defaults).asr
                XCTAssertEqual(first.kind, kind, name)
                XCTAssertEqual(first.speechModelID, model, name)
                XCTAssertFalse(first.needsModel, name)
                XCTAssertEqual(settings(defaults).asr, first, "\(name): the next launch reads the same")
            }
        }
    }

    /// Models remembered for the providers not in use, and the custom server behind another one.
    func testAnEarlierSetupKeepsWhatEachOtherProviderRemembered() throws {
        try withDefaults { defaults in
            let saved: [String: Any] = ["kind": "parakeet", "baseURL": "http://localhost:9000/v1", "apiKeyRef": "asr.custom", "model": "studio-speech",
                                        "modelByProvider": ["groq": "whisper-large-v3", "soniox": "stt-async-v4", "openRouter": "maker/own"]]
            defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: "settings.asr")
            var asr = settings(defaults).asr
            for (kind, model) in [(ASRProviderKind.groq, "whisper-large-v3"), (.soniox, "stt-async-v5"), (.openRouter, "maker/own"),
                                  (.openAICompatible, "studio-speech")] {
                asr.select(kind)
                XCTAssertEqual(asr.speechModelID, model, "\(kind)")
            }
            asr.select(.deepgram)
            XCTAssertTrue(asr.needsModel, "One never used is a new choice")
        }
        // A local setup's leftover cloud model was never a custom server's.
        try withDefaults { defaults in
            let saved: [String: Any] = ["kind": "parakeet", "baseURL": "https://api.openai.com/v1", "model": "gpt-transcribe"]
            defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: "settings.asr")
            var asr = settings(defaults).asr
            asr.select(.openAICompatible)
            XCTAssertTrue(asr.needsModel)
        }
    }

    /// Only the first launch reads a setup that way. Later, a model no longer listed or not yet
    /// chosen stays exactly as saved.
    func testNothingIsFilledInOrReplacedAfterTheFirstLaunch() throws {
        for (kind, model) in [(ASRProviderKind.soniox, "stt-async-v4"), (.groq, ""), (.openAI, "gpt-next"), (.openAICompatible, "")] {
            try withDefaults { defaults in
                settings(defaults).asr = ASRConfig(kind: kind, model: model)
                let data = defaults.data(forKey: "settings.asr")
                let asr = settings(defaults).asr
                XCTAssertEqual(asr.model, model, "\(kind)")
                XCTAssertEqual(asr.needsModel, model.isEmpty, "\(kind)")
                XCTAssertEqual(defaults.data(forKey: "settings.asr"), data, "\(kind)")
            }
        }
    }

    func testANewInstallationWritesNoSpeechChoiceAndResetAllLeavesNoOldReading() throws {
        try withDefaults { defaults in
            XCTAssertTrue(settings(defaults).asr.kind.isLocal)
            XCTAssertNil(defaults.data(forKey: "settings.asr"), "Nothing the user did not choose is written")
        }
        #if os(macOS)
        let suite = "glyvox-speech-choice-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AppResetAdapters.resetPreferences(in: defaults, domains: [suite])
        XCTAssertTrue(defaults.bool(forKey: AppSettings.speechModelsKeptKey))
        #endif
    }

    // MARK: Fixtures

    private func settings(_ defaults: UserDefaults) -> AppSettings {
        AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "glyvox-speech-choice-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }
}
