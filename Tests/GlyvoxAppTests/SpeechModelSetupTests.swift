import GlyvoxControl
import GlyvoxCore
import XCTest

/// AD-289: no page or command chooses a cloud speech model for the user, and each says when one is
/// still needed or no longer listed.
@MainActor
final class SpeechModelSetupTests: ControlTestCase {
    /// Guided setup: Online service, then a provider, then its model, then the key.
    func testSetupPreselectsNoProviderAndNoModel() {
        let speech = OnboardingSpeechChoice(isInstalled: { _ in true }, keyPresent: true)
        speech.configure(container)
        XCTAssertFalse(speech.useCloud)
        XCTAssertNil(speech.cloudChoice)
        speech.useCloud = true
        XCTAssertNil(speech.preset)
        XCTAssertNil(speech.credential, "No key is looked up before a provider is chosen")
        XCTAssertFalse(speech.canContinue)

        speech.cloudChoice = .groq
        XCTAssertEqual(speech.cloudModel, "")
        XCTAssertGreaterThan(speech.cloudModels.count, 1)
        XCTAssertFalse(speech.canContinue, "Groq has several models")
        speech.cloudModel = "whisper-large-v3"
        XCTAssertEqual(speech.config.kind, .groq)
        XCTAssertEqual(speech.config.speechModelID, "whisper-large-v3")
        XCTAssertTrue(speech.canContinue)

        speech.cloudChoice = .deepgram
        XCTAssertEqual(speech.cloudModel, "", "Another provider's model is a new choice")
        XCTAssertFalse(speech.canContinue)
        speech.cloudChoice = .groq
        XCTAssertEqual(speech.cloudModel, "whisper-large-v3")
        speech.cloudChoice = .soniox
        XCTAssertFalse(speech.canContinue, "Neither the new model nor the old one is chosen for anyone")
        XCTAssertEqual(speech.cloudModels.map(\.id), ["stt-async-v6", "stt-async-v5"])
        speech.cloudChoice = .xAI
        XCTAssertTrue(speech.canContinue, "A sole model leaves nothing to choose")
    }

    func testSetupKeepsASavedProviderAndAModelThatIsNotListed() {
        container.settings.asr.select(.openAI)
        container.settings.asr.selectModel("gpt-retired")
        let speech = OnboardingSpeechChoice(isInstalled: { _ in true })
        speech.configure(container)
        XCTAssertTrue(speech.useCloud)
        XCTAssertEqual(speech.cloudChoice, .openAI)
        XCTAssertEqual(speech.cloudModel, "gpt-retired")
        XCTAssertEqual(speech.cloudModels.first?.id, "gpt-retired")
        XCTAssertEqual(speech.config.engineID, container.settings.asr.engineID)
    }

    func testHomeAsksForAModelBeforeAKeyOrLanguage() {
        for kind in [ASRProviderKind.groq, .openAICompatible] {
            container.settings.asr = ASRConfig(kind: kind, language: "en")
            XCTAssertTrue(container.readiness.speechNeedsModel)
            XCTAssertEqual(container.readiness.speechDetail, "Model needed")
            XCTAssertEqual(container.readiness.speechTone, .attention)
        }
        container.settings.asr = ASRConfig(kind: .groq, model: "retired", language: "en")
        XCTAssertFalse(container.readiness.speechNeedsModel)
        XCTAssertEqual(container.readiness.speechDetail, "API key missing or locked")
    }

    func testCommandsSayWhichModelIsMissingAndReachOneThatIsNotListed() async throws {
        container.settings.asr.select(.groq)
        var models = try await data("models list")
        XCTAssertEqual(models["default"], .null)
        XCTAssertEqual(models["active"], .null)
        XCTAssertFalse(models["models"]?.arrayValue?.contains { $0["inUse"] == true } ?? true)
        let checks = (try await data("doctor")["checks"]?.arrayValue ?? []).compactMap(\.objectValue)
        let speech = try XCTUnwrap(checks.first { $0["id"] == "speech" })
        XCTAssertEqual(speech["state"], "problem")
        XCTAssertEqual(speech["message"], "Groq has no model chosen.")
        XCTAssertEqual(speech["next"], "glyvox models list --provider groq")

        container.settings.asr.selectModel("whisper-retired")
        models = try await data("models list")
        XCTAssertEqual(models["default"], "groq/whisper-retired")
        XCTAssertTrue(models["models"]?.arrayValue?.contains { $0["id"] == "groq/whisper-retired" && $0["inUse"] == true } ?? false)
        container.settings.asr.select(.deepgram)
        container.settings.asr.selectModel("nova-3")
        XCTAssertNil(SpeechModelResolver(container).choices.first { $0.id == "groq/whisper-retired" }, "Only models in use are added")

        _ = try await data("models use", ["model": "custom/studio-speech", "base-url": "http://localhost:9000/v1"])
        XCTAssertEqual(container.settings.asr.speechModelID, "studio-speech")
        XCTAssertFalse(container.settings.asr.needsModel)
    }

    func testAServerOfOnesOwnNeverTakesOverAProvidersKey() async throws {
        let server: [String: JSONValue] = ["model": "custom/studio-speech", "base-url": "http://localhost:9000/v1"]
        for preset in EndpointPreset.asr {
            container.settings.asr = ASRConfig()
            container.settings.asr.select(preset.kind)
            container.settings.asr.selectModel(try XCTUnwrap(SpeechModelInfo.models(for: preset.kind).first?.id ?? "any/model"))
            _ = try await data("models use", server)
            XCTAssertEqual(container.settings.asr.baseURL, "http://localhost:9000/v1")
            XCTAssertEqual(container.settings.asr.keyRef, "asr.custom", preset.name)
            let keys = try await data("keys list")["keys"]?.arrayValue ?? []
            XCTAssertTrue(keys.contains { $0["id"] == "asr.custom" && $0["provider"] == "custom" }, preset.name)
        }
        // The same after a model on this Mac, and in settings nobody has touched.
        container.settings.asr = ASRConfig(kind: .parakeet)
        _ = try await data("models use", server)
        XCTAssertEqual(container.settings.asr.keyRef, "asr.custom")

        container.settings.asr = ASRConfig(kind: .parakeet, baseURL: "http://localhost:9000/v1", apiKeyRef: "asr.groq")
        _ = try await data("models use", server)
        XCTAssertEqual(container.settings.asr.keyRef, "asr.custom", "The address alone was left from before")

        // A server in use keeps its key, and a provider's own address keeps the provider's.
        container.settings.asr = ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:9000/v1", model: "one", apiKeyRef: "asr.openai")
        _ = try await data("models use", server)
        XCTAssertEqual(container.settings.asr.keyRef, "asr.openai")
        // Another server never gets it, and typing an address in Models follows the same rule.
        for (address, key) in [("http://localhost:9000/openai/v1", "asr.openai"), ("http://localhost:9100/v1", "asr.custom"),
                               ("http://studio.example:9000/v1", "asr.custom")] {
            let saved = ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:9000/v1", model: "one", apiKeyRef: "asr.openai")
            container.settings.asr = saved
            _ = try await data("models use", ["model": "custom/studio-speech", "base-url": .string(address)])
            XCTAssertEqual(container.settings.asr.keyRef, key, address)
            container.settings.asr = saved
            container.navigation.drafts.type(address, for: .speechAddress, in: container.settings)
            container.navigation.drafts.finish(.speechAddress, in: container.settings)
            XCTAssertEqual(container.settings.asr.keyRef, key, address)
        }
        container.settings.asr = ASRConfig()
        container.settings.asr.select(.groq)
        _ = try await data("models use", ["model": "custom/whisper-new", "base-url": "https://api.groq.com/openai/v1/"])
        XCTAssertEqual(container.settings.asr.keyRef, "asr.groq")
    }

    /// AD-455: a server set up in an earlier version keeps the provider's key; `doctor` says so.
    func testDoctorNamesTheProviderWhoseKeyGoesToOnesOwnServer() async throws {
        func checks() async throws -> [[String: JSONValue]] {
            (try await data("doctor")["checks"]?.arrayValue ?? []).compactMap(\.objectValue).filter { $0["id"] == "speech-key" }
        }
        container.settings.asr = ASRConfig(kind: .openAICompatible, baseURL: "http://studio.example:9000/v1", model: "one", apiKeyRef: "asr.groq")
        let found = try await checks()
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?["state"], "warning", "Dictation works")
        XCTAssertEqual(found.first?["message"], "Your own speech server, studio.example, uses the API key saved for Groq. Use a Separate Key in Models stops that.")
        XCTAssertEqual(found.first?["next"], "glyvox open models")
        // The server's own key can be saved before and after the change, never into Groq's place.
        var keys = try await data("keys list")["keys"]?.arrayValue ?? []
        XCTAssertEqual(keys.filter { $0["provider"] == "custom" }.map { $0["id"] }, ["asr.custom"])

        try XCTUnwrap(SharedServerKey.all(profiles: container.profiles, settings: container.settings).first)
            .separate(profiles: container.profiles, settings: container.settings)
        XCTAssertEqual(container.settings.asr.keyRef, "asr.custom")
        let left = try await checks()
        XCTAssertEqual(left, [])
        keys = try await data("keys list")["keys"]?.arrayValue ?? []
        XCTAssertEqual(keys.filter { $0["provider"] == "custom" }.map { $0["id"] }, ["asr.custom"])
    }
}
