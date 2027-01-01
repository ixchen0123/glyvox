import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-289: Glyvox chooses no provider's speech model and never replaces a saved one. A setup from
/// before keeps the model it has been using.
@MainActor
final class SpeechModelChoiceTests: XCTestCase {
    private let several: Set<ASRProviderKind> = [.openAI, .openRouter, .groq, .elevenLabs, .deepgram, .assemblyAI,
                                                .soniox, .mistral, .gemini]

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
        for (kind, model) in [(ASRProviderKind.soniox, "stt-async-v4"), (.soniox, ""), (.mistral, ""), (.gemini, ""), (.groq, ""), (.openAI, "gpt-next"), (.openAICompatible, "")] {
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

    /// AD-344: three providers had a single model, which ran without being named. The stored JSON is
    /// what 0.36 and 0.37 wrote, whose own conversion is behind them.
    func testABlankSoleModelIsNamedOnceAsTheOneThatRan() throws {
        for (kind, model) in [(ASRProviderKind.soniox, "stt-async-v5"), (.mistral, "voxtral-mini-latest"), (.gemini, "gemini-3.5-transcribe")] {
            for blank in [["kind": kind.rawValue], ["kind": kind.rawValue, "model": ""], ["kind": kind.rawValue, "model": "  "]] {
                try withDefaults { defaults in
                    defaults.set(true, forKey: AppSettings.speechModelsKeptKey)
                    defaults.set(try JSONSerialization.data(withJSONObject: blank), forKey: "settings.asr")
                    XCTAssertEqual(settings(defaults).asr.model, model)
                    let saved = try XCTUnwrap(defaults.data(forKey: "settings.asr"))
                    XCTAssertEqual(try JSONDecoder().decode(ASRConfig.self, from: saved).model, model, "It is written down, not only read so")
                    XCTAssertTrue(defaults.bool(forKey: AppSettings.soleSpeechModelsNamedKey))
                    XCTAssertEqual(settings(defaults).asr.model, model)
                }
            }
        }
        try withDefaults { defaults in
            defaults.set(true, forKey: AppSettings.speechModelsKeptKey)
            let saved: [String: Any] = ["kind": "groq", "model": "",
                                        "modelByProvider": ["soniox": "", "mistral": "voxtral-own", "deepgram": "", "assemblyAI": "universal-3-6-pro-preview"]]
            defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: "settings.asr")
            var asr = settings(defaults).asr
            XCTAssertTrue(asr.needsModel, "A provider with several models was already waiting for a choice")
            for (kind, model) in [(ASRProviderKind.soniox, "stt-async-v5"), (.mistral, "voxtral-own"), (.assemblyAI, "universal-3-6-pro-preview"),
                                  (.deepgram, ""), (.gemini, "")] {
                asr.select(kind)
                XCTAssertEqual(asr.speechModelID, model, "\(kind)")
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
        let defaults = TestScratch.defaultsOnDisk(suite)
        defer { TestScratch.removeDefaults(suite) }
        AppResetAdapters.resetPreferences(in: defaults, domains: [TestScratch.domain(suite)])
        XCTAssertTrue(defaults.bool(forKey: AppSettings.speechModelsKeptKey))
        XCTAssertTrue(defaults.bool(forKey: AppSettings.soleSpeechModelsNamedKey))
        // A provider picked after Reset All waits for a choice: the next launch must not take the
        // blank model for an earlier version's and name the old one (AD-344).
        for kind in [ASRProviderKind.soniox, .mistral, .gemini] {
            settings(defaults).asr = ASRConfig(kind: kind)
            let data = try XCTUnwrap(defaults.data(forKey: "settings.asr"))
            let asr = settings(defaults).asr
            XCTAssertEqual(asr.kind, kind)
            XCTAssertTrue(asr.needsModel, "\(kind)")
            XCTAssertEqual(defaults.data(forKey: "settings.asr"), data, "\(kind)")
        }
        #endif
    }

    // MARK: The person's own server and its key (AD-455)

    private let server = "http://studio.example:9000/v1"
    private let serverKey = "asr.custom:http:studio.example:9000"
    private let officeKey = "asr.custom:https:office.example:443"

    func testOnesOwnServerNeverTakesOverTheKeyOfTheProviderBefore() throws {
        for preset in EndpointPreset.asr {
            var config = ASRConfig(kind: .parakeet, baseURL: server, apiKeyRef: preset.keyRef)
            config.select(.openAICompatible)
            XCTAssertEqual(config.keyRef, serverKey, "\(preset.name): the address was left from before")

            // Chosen after the provider, the address is still the provider's, and so is the key.
            config = ASRConfig()
            config.select(preset.kind)
            config.select(.openAICompatible)
            XCTAssertEqual(config.keyRef, preset.keyRef, preset.name)
            XCTAssertNil(config.providerOfSharedKey, preset.name)
            config.changeServer(to: preset.baseURL + "/")
            XCTAssertEqual(config.keyRef, preset.keyRef, preset.name)
            // Any other address leaves the key behind.
            for address in ["h", "http://s", preset.baseURL.replacing("https:", with: "http:"), server] {
                var moved = config
                moved.changeServer(to: address)
                XCTAssertTrue(moved.keyRef.hasPrefix(ASRConfig.customKeyRef), "\(preset.name): \(address)")
            }
        }
        // A key of the server's own stays, whatever its account is called.
        var own = ASRConfig(kind: .openAICompatible, baseURL: server, model: "one", apiKeyRef: "asr.my-server")
        own.select(.whisperKit)
        own.select(.openAICompatible)
        XCTAssertEqual(own.keyRef, "asr.my-server")
    }

    /// The place may hold the server's own key, so nothing changes until the person decides.
    func testAServerThatGetsAProvidersKeyKeepsItUntilThePersonDecides() throws {
        let saved = ASRConfig(kind: .openAICompatible, baseURL: server, model: "one", apiKeyRef: "asr.groq")
        XCTAssertEqual(saved.providerOfSharedKey?.kind, .groq)
        XCTAssertEqual(try JSONDecoder().decode(ASRConfig.self, from: JSONEncoder().encode(saved)), saved)
        var config = saved
        config.select(.openAICompatible)
        // Another path is the same server; another scheme, host or port is not.
        config.changeServer(to: "HTTP://Studio.example:9000/openai/v1/")
        XCTAssertEqual(config.keyRef, "asr.groq")
        for address in ["http://studio.example:9100/v1", "https://studio.example:9000/v1", "http://office.example:9000/v1", ""] {
            var moved = saved
            moved.changeServer(to: address)
            XCTAssertTrue(moved.keyRef.hasPrefix(ASRConfig.customKeyRef), address)
        }
        var noPort = ASRConfig(kind: .openAICompatible, baseURL: "https://studio.example/v1", apiKeyRef: "asr.groq")
        noPort.changeServer(to: "https://studio.example:443/v1")
        XCTAssertEqual(noPort.keyRef, "asr.groq")
        XCTAssertEqual(ProfileSpeechModel(config: saved).applying(to: ASRConfig(kind: .parakeet)).keyRef, "asr.groq")
        config.leaveProviderKey()
        XCTAssertEqual(config.keyRef, serverKey)
        XCTAssertNil(config.providerOfSharedKey)
        XCTAssertNil(ASRConfig(kind: .groq, baseURL: server, apiKeyRef: "asr.openai").providerOfSharedKey, "A provider uses its own address")
    }

    func testEveryServerWithAProvidersKeyIsListedOnceAndSeparatedWhereverItIsUsed() throws {
        let suite = "glyvox-server-key-\(UUID().uuidString)"
        let folder = TestScratch.directory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            TestScratch.removeDefaults(suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let settings = settings(TestScratch.defaults(suite)), profiles = ProfileStore(directory: folder)
        func all() -> [SharedServerKey] { SharedServerKey.all(profiles: profiles, settings: settings) }
        XCTAssertEqual(all(), [])

        let studio = ASRConfig(kind: .openAICompatible, baseURL: server, model: "one", apiKeyRef: "asr.groq")
        let office = ASRConfig(kind: .openAICompatible, baseURL: "https://office.example/v1", model: "two", apiKeyRef: "asr.openai")
        settings.asr = studio
        for config in [studio, office] {
            var profile = profiles.addNew()
            profile.speechModel = ProfileSpeechModel(config: config)
            profiles.update(profile)
        }
        XCTAssertEqual(all().map(\.server), ["studio.example:9000", "office.example"])
        XCTAssertEqual(all().map(\.provider.kind), [.groq, .openAI])

        try XCTUnwrap(all().first).separate(profiles: profiles, settings: settings)
        XCTAssertEqual(all().map(\.server), ["office.example"], "Each server is its own decision")
        XCTAssertEqual(settings.asr.keyRef, serverKey)
        XCTAssertEqual(settings.asr.baseURL, server)
        XCTAssertEqual(settings.asr.model, "one")

        // A profile's server is found while the app default is something else.
        settings.asr.select(.soniox)
        try XCTUnwrap(all().first).separate(profiles: profiles, settings: settings)
        XCTAssertEqual(all(), [])
        XCTAssertEqual(settings.asr.keyRef, "asr.soniox")
        let bound = ProfileStore(directory: folder).profiles.compactMap(\.speechModel)
        XCTAssertEqual(bound.map(\.apiKeyRef), [serverKey, officeKey], "Saved with the profiles")
        XCTAssertEqual(bound.map(\.baseURL), [server, "https://office.example/v1"])
        XCTAssertEqual(bound.map(\.model), ["one", "two"])
    }

    /// The field for a key went away with the notice while only a profile had a server of its own,
    /// so its key could not be saved anywhere.
    func testEveryServerHasAPlaceForItsKey() throws {
        let suite = "glyvox-server-place-\(UUID().uuidString)"
        let folder = TestScratch.directory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            TestScratch.removeDefaults(suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let settings = settings(TestScratch.defaults(suite)), profiles = ProfileStore(directory: folder)
        func places() -> [[String]] { SpeechServerKey.all(profiles: profiles, settings: settings).map { [$0.account] + $0.servers } }
        func bind(_ address: String, _ account: String) {
            var profile = profiles.addNew()
            profile.speechModel = ProfileSpeechModel(config: ASRConfig(kind: .openAICompatible, baseURL: address, model: "one", apiKeyRef: account))
            profiles.update(profile)
        }
        settings.asr.select(.soniox)
        XCTAssertEqual(places(), [])

        // While the server gets Groq's key, a key typed for it would replace Groq's.
        bind(server, "asr.groq")
        XCTAssertEqual(places(), [])
        try XCTUnwrap(SharedServerKey.all(profiles: profiles, settings: settings).first).separate(profiles: profiles, settings: settings)
        XCTAssertEqual(SharedServerKey.all(profiles: profiles, settings: settings), [])
        XCTAssertEqual(places(), [[serverKey, "studio.example:9000"]])

        // One field for each place, the app default's first. Earlier versions let servers share one.
        bind("http://studio.example:9100/v1", ASRConfig.customKeyRef)
        bind("https://office.example/v1", ASRConfig.customKeyRef)
        bind("https://office.example/v2", ASRConfig.customKeyRef)
        settings.asr = ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:9000/v1", model: "one", apiKeyRef: "asr.my-server")
        let others = [[serverKey, "studio.example:9000"], [ASRConfig.customKeyRef, "studio.example:9100", "office.example"]]
        XCTAssertEqual(places(), [["asr.my-server", "localhost:9000"]] + others)

        // Only the server that borrows a key goes without, not the others, nor one at the provider's own address.
        settings.asr.apiKeyRef = "asr.openai"
        XCTAssertEqual(places(), others)
        settings.asr = ASRConfig(kind: .openAICompatible, baseURL: "https://api.openai.com/v1", model: "one", apiKeyRef: "asr.openai")
        XCTAssertEqual(places().first, ["asr.openai", "api.openai.com"])
        // Without an address there is no server to keep a key for.
        for address in ["", "http://", "studio:9000"] {
            settings.asr = ASRConfig(kind: .openAICompatible, baseURL: address, model: "one", apiKeyRef: ASRConfig.customKeyRef)
            XCTAssertEqual(places(), others, address)
        }
    }

    // MARK: Fixtures

    private func settings(_ defaults: UserDefaults) -> AppSettings {
        AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "glyvox-speech-choice-\(UUID().uuidString)"
        let defaults = TestScratch.defaults(name)
        defer { TestScratch.removeDefaults(name) }
        try body(defaults)
    }
}
