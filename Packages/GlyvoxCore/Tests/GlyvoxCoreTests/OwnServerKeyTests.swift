import XCTest
@testable import GlyvoxCore

/// AD-469: each server of one's own has its own key, and no other.
/// The Keychain here is a dictionary, and no request is sent.
@MainActor
final class OwnServerKeyTests: XCTestCase {
    private let studio = "http://studio.example:9000/v1"
    private let office = "https://office.example/v1"

    /// Setups as released versions saved them, each with a server at `studio`.
    private var savedSpeech: [ASRConfig] {
        [ASRConfig.customKeyRef, "asr.my-server"].map { ASRConfig(kind: .openAICompatible, baseURL: studio, model: "one", apiKeyRef: $0) }
    }
    private var savedRefinement: [LLMConfig] {
        ["llm.lmstudio", "llm.ollama", "llm.custom"].map { LLMConfig(kind: .openAICompatible, baseURL: studio, model: "one", apiKeyRef: $0) }
    }

    private func checkEachServerHasItsOwnKey<Setup: OwnServerSetup>(_ saved: Setup) {
        var setup = saved
        // Another path, the usual port written out and capital letters are still the same server.
        for address in ["http://studio.example:9000", "HTTP://Studio.example:9000/openai/v1/", "http://me:secret@studio.example:9000/v1", studio] {
            setup.changeServer(to: address)
            XCTAssertEqual(setup.apiKeyRef, saved.apiKeyRef, address)
        }
        XCTAssertEqual(setup.keyRefByServer, [:])

        var accounts = [studio: saved.apiKeyRef]
        for address in [office, "http://office.example/v1", "https://office.example:8443/v1", "http://studio.example:9100/v1", "http://[::1]:9000/v1"] {
            setup.changeServer(to: address)
            accounts[address] = setup.apiKeyRef
        }
        XCTAssertEqual(Set(accounts.values).count, accounts.count, "\(accounts)")
        // Back in any order, also through a half-typed address and with another path.
        for address in accounts.keys.sorted() + accounts.keys.sorted().reversed() {
            setup.changeServer(to: "http://")
            XCTAssertFalse(accounts.values.contains(setup.apiKeyRef), "No server, no key")
            setup.changeServer(to: address + "/extra")
            XCTAssertEqual(setup.apiKeyRef, accounts[address], address)
        }
    }

    func testAnotherServerNeverGetsTheKeyAndTheWayBackFindsIt() {
        savedSpeech.forEach(checkEachServerHasItsOwnKey)
        savedRefinement.forEach(checkEachServerHasItsOwnKey)
    }

    /// What a request would carry, through the factory every dictation uses.
    func testRequestsCarryOnlyTheKeyOfTheirServer() async throws {
        let keys = Locked([ASRConfig.customKeyRef: "studio-speech", "llm.lmstudio": "studio-refinement"])
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { account in keys.withLock { $0[account] } })
        var speech = savedSpeech[0], refinement = savedRefinement[0]
        func sent() async throws -> [String?] {
            let transcriber = await factory.transcriber(for: speech) as? OpenAICompatibleTranscriber
            let refiner = await factory.refiner(for: refinement) as? OpenAICompatibleRefiner
            XCTAssertEqual(transcriber?.baseURL.absoluteString, speech.baseURL)
            return [try XCTUnwrap(transcriber).apiKey, try XCTUnwrap(refiner).apiKey]
        }
        var found = try await sent()
        XCTAssertEqual(found, ["studio-speech", "studio-refinement"])
        speech.changeServer(to: office)
        refinement.changeServer(to: office)
        found = try await sent()
        XCTAssertEqual(found, [nil, nil], "A server without a key gets none")
        let accounts = [speech.keyRef, refinement.keyRef]
        keys.withLock { for account in accounts { $0[account] = "office \(account.prefix(3))" } }
        found = try await sent()
        XCTAssertEqual(found, ["office asr", "office llm"])
        speech.changeServer(to: studio)
        refinement.changeServer(to: studio)
        found = try await sent()
        XCTAssertEqual(found, ["studio-speech", "studio-refinement"])
    }

    /// The account is saved in settings and profiles and is part of a command people copy.
    func testAnAccountNamesTheServerAndNothingElseOfTheAddress() {
        for (address, name) in [
            ("https://me:secret@Studio.Example/private/v1?token=abc#part", "https:studio.example:443"),
            ("http://studio.example", "http:studio.example:80"), ("http://[FE80::1]:8000/v1", "http:fe80::1:8000"),
            ("http://a;b$(c)'&*/v1", "http:a%3Bb%24%28c%29%27%26%2A:80"),
        ] {
            XCTAssertEqual(OwnServerID.of(address), name, address)
            XCTAssertEqual(ASRConfig(kind: .openAICompatible).keyRef(ofServer: address), "asr.custom:\(name)")
            XCTAssertEqual(LLMConfig(kind: .openAICompatible).keyRef(ofServer: address), "llm.custom:\(name)")
        }
        for address in ["", "h", "studio:9000/v1", "localhost:1234/v1", "http://", "ftp://studio.example", "http://two words/"] {
            XCTAssertNil(OwnServerID.of(address), address)
            XCTAssertEqual(ASRConfig(kind: .openAICompatible).keyRef(ofServer: address), "asr.custom:", address)
        }
    }

    /// iPhone saves the address letter by letter.
    func testTypingAnAddressLeavesNothingBehind() {
        var setup = savedRefinement[0]
        for length in (0...studio.count).reversed() { setup.changeServer(to: String(studio.prefix(length))) }
        for length in 0...office.count { setup.changeServer(to: String(office.prefix(length))) }
        XCTAssertEqual(setup.apiKeyRef, "llm.custom:https:office.example:443")
        XCTAssertEqual(setup.keyRefByServer, ["http:studio.example:9000": "llm.lmstudio"])
    }

    // MARK: Earlier and older versions

    func testASetupFromAnEarlierVersionIsReadAndKeptAsItIs() throws {
        let speech = Data(#"{"kind":"openAICompatible","baseURL":"http://studio.example:9000/v1","model":"one","apiKeyRef":"asr.custom"}"#.utf8)
        let refinement = Data(#"{"kind":"openAICompatible","baseURL":"http://studio.example:9000/v1","model":"one","apiKeyRef":"llm.lmstudio"}"#.utf8)
        let defaults = TestScratch.defaults("glyvox-own-server-\(UUID().uuidString)")
        defaults.set(speech, forKey: "settings.asr")
        defaults.set(refinement, forKey: "settings.llm")
        // The conversions of earlier versions are behind it.
        for key in [AppSettings.speechModelsKeptKey, AppSettings.soleSpeechModelsNamedKey] { defaults.set(true, forKey: key) }
        for _ in 1...2 {
            let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
            XCTAssertEqual([settings.asr.keyRef, settings.llm.keyRef], ["asr.custom", "llm.lmstudio"])
            XCTAssertEqual(defaults.data(forKey: "settings.asr"), speech, "Nothing is moved or rewritten")
            XCTAssertEqual(defaults.data(forKey: "settings.llm"), refinement)
        }
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.asr.changeServer(to: office)
        settings.llm.changeServer(to: office)
        let reopened = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        XCTAssertEqual([reopened.asr, settings.asr].map(\.keyRef), Array(repeating: "asr.custom:https:office.example:443", count: 2))
        reopened.asr.changeServer(to: studio)
        reopened.llm.changeServer(to: studio)
        XCTAssertEqual([reopened.asr.keyRef, reopened.llm.keyRef], ["asr.custom", "llm.lmstudio"])
    }

    /// An older version keeps the account when the address changes and saves no other servers.
    func testAnOlderVersionUsedInBetweenMixesNoKeys() throws {
        func changedByAnOlderVersion<Setup: OwnServerSetup & Codable>(_ setup: Setup, to address: String) throws -> Setup {
            var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(setup)) as? [String: Any])
            saved["keyRefByServer"] = nil
            saved["baseURL"] = address
            return try JSONDecoder().decode(Setup.self, from: JSONSerialization.data(withJSONObject: saved))
        }
        func check<Setup: OwnServerSetup & Codable>(_ saved: Setup) throws {
            var setup = saved
            setup.changeServer(to: office)
            let account = setup.apiKeyRef
            // That account now holds whatever was saved for the third server there.
            var later = try changedByAnOlderVersion(setup, to: "http://third.example/v1")
            XCTAssertEqual(later.apiKeyRef, account)
            later.changeServer(to: office)
            let own = later.apiKeyRef
            XCTAssertNotEqual(own, account)
            later.changeServer(to: "http://third.example/v1")
            XCTAssertEqual(later.apiKeyRef, account)
            later.changeServer(to: office)
            XCTAssertEqual(later.apiKeyRef, own)
        }
        try check(savedSpeech[0])
        try check(savedRefinement[0])
    }

    // MARK: Providers and ready-made servers

    func testChoosingAProviderInBetweenKeepsTheServersKey() {
        var setup = savedSpeech[0]
        for preset in EndpointPreset.asr {
            setup.select(preset.kind)
            XCTAssertEqual(setup.keyRef, preset.keyRef)
            setup.select(.openAICompatible)
            XCTAssertEqual(setup.keyRef, preset.keyRef, "Still at \(preset.name)'s address")
            setup.changeServer(to: office)
            XCTAssertEqual(setup.keyRef, "asr.custom:https:office.example:443", preset.name)
            setup.changeServer(to: studio)
            XCTAssertEqual(setup.keyRef, ASRConfig.customKeyRef, preset.name)
        }
        setup.select(.whisperKit)
        setup.select(.openAICompatible)
        XCTAssertEqual(setup.keyRef, ASRConfig.customKeyRef)
        XCTAssertFalse(setup.keyRefByServer.contains { entry in
            EndpointPreset.asr.contains { $0.keyRef == entry.value && OwnServerID.of($0.baseURL) != entry.key }
        })

        var refinement = savedRefinement[0]
        for kind in LLMProviderKind.allCases where kind != .openAICompatible {
            refinement.select(kind)
            refinement.select(.openAICompatible)
            XCTAssertEqual(refinement.keyRef, "llm.lmstudio", "\(kind)")
        }
    }

    /// LM Studio, Ollama and Custom keep the accounts they had, unless another server took one over when
    /// its address was typed over theirs in an earlier version.
    func testReadyMadeServersKeepTheirKeysButNeverGetAnothers() {
        var setup = LLMConfig(kind: .openAICompatible)
        for server in EndpointPreset.llm + EndpointPreset.llm.reversed() {
            setup.select(server)
            XCTAssertEqual(setup.keyRef, server.keyRef, server.name)
            setup.changeServer(to: studio)
            XCTAssertEqual(setup.keyRef, "llm.custom:http:studio.example:9000")
        }
        for (taken, server) in zip(savedRefinement, EndpointPreset.llm) {
            XCTAssertEqual(taken.keyRef, server.keyRef)
            var setup = taken
            for other in EndpointPreset.llm {
                setup.select(other)
                XCTAssertNotEqual(setup.keyRef, taken.keyRef, "\(other.name) after a server with the key of \(server.name)")
                if other != server { XCTAssertEqual(setup.keyRef, other.keyRef) }
            }
            setup.changeServer(to: studio)
            XCTAssertEqual(setup.keyRef, taken.keyRef)
        }
        // From the first versions, where Groq was one of these servers and another address kept its key.
        var groq = LLMConfig(kind: .openAICompatible, baseURL: studio, model: "one", apiKeyRef: "llm.groq")
        groq.changeServer(to: office)
        groq.changeServer(to: studio)
        XCTAssertEqual(groq.keyRef, "llm.custom:http:studio.example:9000")
    }

    // MARK: Profiles

    func testProfilesWithDifferentServersHaveDifferentKeys() throws {
        let folder = TestScratch.directory.appendingPathComponent("glyvox-own-server-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = AppSettings(defaults: TestScratch.defaults("glyvox-own-server-\(UUID().uuidString)"), preferredLanguages: ["en-US"])
        let profiles = ProfileStore(directory: folder)
        func known() -> [String: String] { SpeechServerKey.known(profiles: profiles, settings: settings) }
        func bindAppDefault() {
            var profile = profiles.addNew()
            profile.speechModel = ProfileSpeechModel(config: settings.asr)
            profiles.update(profile)
        }
        settings.asr = savedSpeech[0]
        bindAppDefault()
        settings.asr.changeServer(to: office, known: known())
        bindAppDefault()
        settings.asr.select(.groq)
        let bound = ProfileStore(directory: folder).profiles.compactMap { $0.speechModel?.applying(to: settings.asr) }
        XCTAssertEqual(bound.map(\.baseURL), [studio, office])
        XCTAssertEqual(bound.map(\.keyRef), ["asr.custom", "asr.custom:https:office.example:443"])
        XCTAssertEqual(SpeechServerKey.all(profiles: profiles, settings: settings).map(\.servers), [["studio.example:9000"], ["office.example"]])

        // The app default never used this server, but a profile has a key for it.
        settings.asr = ASRConfig(kind: .openAICompatible, baseURL: "http://third.example/v1", model: "one")
        settings.asr.changeServer(to: studio, known: known())
        XCTAssertEqual(settings.asr.keyRef, "asr.custom")
        XCTAssertEqual(SpeechServerKey.all(profiles: profiles, settings: settings).map(\.account), ["asr.custom", "asr.custom:https:office.example:443"])
    }

    /// Separating a server from a provider's key (AD-455) gives each server its own, the same everywhere.
    func testSeparatingFindsTheServersOwnKey() throws {
        let folder = TestScratch.directory.appendingPathComponent("glyvox-own-server-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = AppSettings(defaults: TestScratch.defaults("glyvox-own-server-\(UUID().uuidString)"), preferredLanguages: ["en-US"])
        let profiles = ProfileStore(directory: folder)
        for account in ["asr.groq", "asr.custom"] {
            var profile = profiles.addNew()
            profile.speechModel = ProfileSpeechModel(config: ASRConfig(kind: .openAICompatible, baseURL: studio, model: "one", apiKeyRef: account))
            profiles.update(profile)
        }
        settings.asr = ASRConfig(kind: .openAICompatible, baseURL: studio, model: "one", apiKeyRef: "asr.groq")
        try XCTUnwrap(SharedServerKey.all(profiles: profiles, settings: settings).first).separate(profiles: profiles, settings: settings)
        XCTAssertEqual(SharedServerKey.all(profiles: profiles, settings: settings), [])
        XCTAssertEqual(SpeechServerKey.all(profiles: profiles, settings: settings).map(\.account), ["asr.custom"])
    }
}
