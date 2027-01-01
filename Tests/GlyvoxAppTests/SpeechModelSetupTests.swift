import GlyvoxControl
import GlyvoxCore
import Synchronization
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
        let own = "asr.custom:http:localhost:9000"
        for preset in EndpointPreset.asr {
            container.settings.asr = ASRConfig()
            container.settings.asr.select(preset.kind)
            container.settings.asr.selectModel(try XCTUnwrap(SpeechModelInfo.models(for: preset.kind).first?.id ?? "any/model"))
            _ = try await data("models use", server)
            XCTAssertEqual(container.settings.asr.baseURL, "http://localhost:9000/v1")
            XCTAssertEqual(container.settings.asr.keyRef, own, preset.name)
            let keys = try await data("keys list")["keys"]?.arrayValue ?? []
            XCTAssertTrue(keys.contains { $0["id"] == .string(own) && $0["provider"] == "custom" }, preset.name)
        }
        // The same after a model on this Mac, and in settings nobody has touched.
        container.settings.asr = ASRConfig(kind: .parakeet)
        _ = try await data("models use", server)
        XCTAssertEqual(container.settings.asr.keyRef, own)

        container.settings.asr = ASRConfig(kind: .parakeet, baseURL: "http://localhost:9000/v1", apiKeyRef: "asr.groq")
        _ = try await data("models use", server)
        XCTAssertEqual(container.settings.asr.keyRef, own, "The address alone was left from before")

        // A server in use keeps its key, and a provider's own address keeps the provider's.
        container.settings.asr = ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:9000/v1", model: "one", apiKeyRef: "asr.openai")
        _ = try await data("models use", server)
        XCTAssertEqual(container.settings.asr.keyRef, "asr.openai")
        // Another server never gets it, and typing an address in Models follows the same rule.
        for (address, key) in [("http://localhost:9000/openai/v1", "asr.openai"), ("http://localhost:9100/v1", "asr.custom:http:localhost:9100"),
                               ("http://studio.example:9000/v1", "asr.custom:http:studio.example:9000")] {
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
        XCTAssertEqual(found.first?["message"], "Your own speech server, studio.example:9000, uses the API key saved for Groq. Use a Separate Key in Models stops that.")
        XCTAssertEqual(found.first?["next"], "glyvox open models")
        // The server's own key can be saved before and after the change, never into Groq's place.
        var keys = try await data("keys list")["keys"]?.arrayValue ?? []
        XCTAssertEqual(keys.filter { $0["provider"] == "custom" }.map { $0["id"] }, ["asr.custom:http:studio.example:9000"])

        try XCTUnwrap(SharedServerKey.all(profiles: container.profiles, settings: container.settings).first)
            .separate(profiles: container.profiles, settings: container.settings)
        XCTAssertEqual(container.settings.asr.keyRef, "asr.custom:http:studio.example:9000")
        let left = try await checks()
        XCTAssertEqual(left, [])
        keys = try await data("keys list")["keys"]?.arrayValue ?? []
        XCTAssertEqual(keys.filter { $0["provider"] == "custom" }.map { $0["id"] }, ["asr.custom:http:studio.example:9000"])
    }

    // MARK: A key for each server of one's own (AD-469)

    private let studio = "http://studio.example:9000/v1"
    private let office = "https://office.example/v1"
    /// `refinement` commands ask the server for its state. Nothing answers at these ports of this Mac.
    private let first = "http://127.0.0.1:9/v1"
    private let second = "http://127.0.0.1:10/v1"

    private func noticed(_ command: String, _ args: [String: JSONValue]) async -> [String] {
        let notices = Mutex<[String]>([])
        let staging = ControlStaging(directory: ControlPaths(dataDirectory: container.dataDirectory).staging)
        _ = await ControlRouter(container: container, staging: staging)
            .perform(ControlRequest(v: ControlProtocol.version, command: command, args: args), cancellation: ControlCancellation()) { event in
                if event.event == "notice", let message = event.message { notices.withLock { $0.append(message) } }
            }
        return notices.withLock { $0 }
    }

    private func listedKeys() async throws -> [String: String] {
        let keys = try await data("keys list")["keys"]?.arrayValue ?? []
        XCTAssertEqual(Set(keys.compactMap { $0["id"]?.stringValue }).count, keys.count, "Each key is listed once")
        return Dictionary(uniqueKeysWithValues: keys.compactMap { key in key["id"]?.stringValue.map { ($0, key["state"]?.stringValue ?? "") } })
    }

    func testCommandsGiveEachServerItsOwnKey() async throws {
        let keychain = container.controlKeychain
        container.settings.asr = ASRConfig(kind: .openAICompatible, baseURL: studio, model: "one", apiKeyRef: "asr.custom")
        container.settings.llm = LLMConfig(kind: .openAICompatible, baseURL: first, model: "one", apiKeyRef: "llm.lmstudio")
        for account in ["asr.custom", "llm.lmstudio"] { XCTAssertTrue(keychain.write("studio", account)) }

        var notices = await noticed("models use", ["model": "custom/two", "base-url": .string(office)])
        XCTAssertEqual(notices, ["If your server needs a key, save it with: glyvox keys set asr.custom:https:office.example:443"])
        notices = await noticed("refinement set", ["base-url": .string(second), "model": "two"])
        XCTAssertEqual(notices, ["If your server needs a key, save it with: glyvox keys set llm.custom:http:127.0.0.1:10"])
        XCTAssertEqual(container.settings.asr.keyRef, "asr.custom:https:office.example:443")
        XCTAssertEqual(container.settings.llm.keyRef, "llm.custom:http:127.0.0.1:10")
        var refinement = try await data("refinement show")
        XCTAssertEqual(refinement["keySaved"], false)
        var keys = try await listedKeys()
        XCTAssertEqual(keys["asr.custom:https:office.example:443"], "missing")
        XCTAssertEqual(keys["asr.custom"], "saved", "The server before keeps its key, which can be removed")

        // The server in use has the plain name, and its key goes to its own place.
        _ = try await data("keys set", ["provider": "custom", "secret": "office"])
        _ = try await data("keys set", ["provider": "custom-server", "secret": "office"])
        for account in ["asr.custom:https:office.example:443", "llm.custom:http:127.0.0.1:10"] {
            XCTAssertEqual(try keychain.read(account), "office")
        }
        for account in ["asr.custom", "llm.lmstudio"] { XCTAssertEqual(try keychain.read(account), "studio") }
        refinement = try await data("refinement show")
        XCTAssertEqual(refinement["keySaved"], true)

        // LM Studio never used the key that another server has in its place.
        _ = try await data("keys set", ["provider": "lm-studio", "secret": "lm"])
        XCTAssertEqual(try keychain.read("llm.lmstudio"), "studio")
        XCTAssertEqual(try keychain.read("llm.custom:http:localhost:1234"), "lm")

        notices = await noticed("models use", ["model": "custom/one", "base-url": .string(studio)])
        notices += await noticed("refinement set", ["base-url": .string(first), "model": "one"])
        XCTAssertEqual(notices, [], "Both keys are found again")
        XCTAssertEqual([container.settings.asr.keyRef, container.settings.llm.keyRef], ["asr.custom", "llm.lmstudio"])
        keys = try await listedKeys()
        XCTAssertEqual(keys["asr.custom"], "saved")
    }

    /// Nobody chose a server, or its key is the provider's: a key saved under this name would go nowhere.
    func testAKeyIsSavedOnlyForAServerThatIsSetUp() async throws {
        for config in [ASRConfig(), ASRConfig(kind: .openAICompatible, model: "one"), ASRConfig(kind: .openAICompatible, baseURL: "http://", apiKeyRef: "asr.custom")] {
            container.settings.asr = config
            for name in ["custom", "asr.custom"] {
                let refusal = await error("keys set", ["provider": .string(name), "secret": "new"])
                XCTAssertEqual(refusal?.code, .setupRequired, name)
                XCTAssertEqual(refusal?.next, "glyvox models use custom/<model> --base-url <address>")
            }
            let keys = try await listedKeys()
            XCTAssertEqual(keys["asr.custom"], "missing")
            XCTAssertNil(keys["asr.custom:"])
        }
        // A key from an earlier version can still be removed.
        container.settings.asr = ASRConfig(kind: .openAICompatible, baseURL: office, model: "one", apiKeyRef: "asr.custom:https:office.example:443")
        var keys = try await listedKeys()
        XCTAssertNil(keys["asr.custom"])
        XCTAssertTrue(container.controlKeychain.write("old", "asr.custom"))
        keys = try await listedKeys()
        XCTAssertEqual(keys["asr.custom"], "saved")
        _ = try await data("keys remove", ["provider": "asr.custom", "yes": true])
        XCTAssertEqual(container.controlKeychain.state("asr.custom"), .missing)
    }

    /// Typing an address in Models and giving it to a command lead to the same key, also one a profile uses.
    func testPagesAndCommandsAgreeOnTheKeyOfAServer() async throws {
        var profile = container.profiles.addNew()
        profile.speechModel = ProfileSpeechModel(config: ASRConfig(kind: .openAICompatible, baseURL: studio, model: "one", apiKeyRef: "asr.my-server"))
        container.profiles.update(profile)
        let speech = ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:9000/v1", model: "one", apiKeyRef: "asr.custom")
        let refinement = LLMConfig(kind: .openAICompatible, baseURL: first, model: "one", apiKeyRef: "llm.lmstudio")
        let drafts = container.navigation.drafts, settings = container.settings
        for (address, other) in [(studio, second), (office, "https://127.0.0.1:9/v1"), ("http://localhost:9000", "http://127.0.0.1:9")] {
            (settings.asr, settings.llm) = (speech, refinement)
            _ = try await data("models use", ["model": "custom/one", "base-url": .string(address)])
            _ = try await data("refinement set", ["base-url": .string(other), "model": "one"])
            let byCommand = [settings.asr.keyRef, settings.llm.keyRef]
            (settings.asr, settings.llm) = (speech, refinement)
            for (field, typed) in [(EditingDrafts.ServerField.speechAddress, address), (.refinementAddress, other)] {
                drafts.type(typed, for: field, in: settings)
                drafts.finish(field, in: settings)
            }
            XCTAssertEqual([settings.asr.keyRef, settings.llm.keyRef], byCommand, address)
            XCTAssertEqual([settings.asr.baseURL, settings.llm.baseURL], [address, other])
            XCTAssertEqual(settings.asr.keyRef == "asr.my-server", address == studio)
        }
        // The profile's key has its own line while the app default has another server.
        settings.asr = speech
        let keys = try await listedKeys()
        XCTAssertNotNil(keys["asr.my-server"])
        _ = try await data("keys set", ["provider": "asr.my-server", "secret": "studio"])
        XCTAssertEqual(try container.controlKeychain.read("asr.my-server"), "studio")
        XCTAssertEqual(container.controlKeychain.state("asr.custom"), .missing)
    }
}
