import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-269: cloud speech models their provider retires. Dates are compared with an
/// injected time, and replies come from a fake network without any key.
@MainActor
final class SpeechModelRetirementTests: XCTestCase {
    private func date(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text)) }

    private func retirement(_ kind: ASRProviderKind, _ model: String) throws -> SpeechModelRetirement {
        try XCTUnwrap(SpeechModelRetirement.of(kind, model: model), "\(kind) \(model)")
    }

    func testEveryRetirementNamesAListedModelItsDateAndItsSource() throws {
        XCTAssertEqual(SpeechModelRetirement.all.map { "\($0.kind.rawValue)/\($0.model)" }, [
            "openAI/gpt-4o-transcribe", "openAI/gpt-4o-mini-transcribe",
            "openRouter/openai/whisper-1", "openRouter/openai/gpt-4o-transcribe", "openRouter/openai/gpt-4o-mini-transcribe",
            "openRouter/mistralai/voxtral-mini-transcribe",
            "mistral/voxtral-mini-latest", "soniox/stt-async-v5", "assemblyAI/universal-3-5-pro",
        ])
        for entry in SpeechModelRetirement.all {
            XCTAssertEqual(entry.source.scheme, "https")
            XCTAssertLessThan(entry.checkedOn, entry.date)
            // The model stays in the catalogue: a removed one would
            // read as not in the list for whoever chose it.
            if let listed = SpeechModelInfo.models(for: entry.kind).first(where: { $0.id == entry.model }) {
                XCTAssertEqual(listed.title, entry.title)
            } else {
                XCTAssertEqual(entry.kind, .openRouter, "\(entry.model) must stay listed")
            }
            // OpenRouter has announced nothing itself.
            XCTAssertEqual(entry.isAnnounced, entry.kind != .openRouter)
            if let maker = entry.announcedByMaker { XCTAssertTrue(entry.source.host?.contains(maker.lowercased()) == true, entry.model) }
            // Only these two providers announced that they switch by themselves.
            XCTAssertEqual(entry.replacement != nil, [.soniox, .assemblyAI].contains(entry.kind))
            // OpenRouter has named no model to change to, whatever the maker says.
            XCTAssertEqual(entry.successor != nil, [.openAI, .mistral].contains(entry.kind))
            // The reminders say that it can be chosen now, under the name the list uses.
            if let next = entry.replacement ?? entry.successor {
                XCTAssertEqual(SpeechModelInfo.offered(for: entry.kind).first { $0.id == next.model }?.title, next.title)
            }
        }
        for model in ["gpt-4o-transcribe", "gpt-4o-mini-transcribe"] {
            XCTAssertEqual(try retirement(.openAI, model).successor?.model, "gpt-transcribe")
        }
        XCTAssertNil(SpeechModelRetirement.of(.openAI, model: "gpt-transcribe"))
        XCTAssertNil(SpeechModelRetirement.of(.openRouter, model: "gpt-4o-transcribe"))
        XCTAssertNil(SpeechModelRetirement.of(.groq, model: "whisper-large-v3-turbo"))
    }

    func testDatePassesOnTheDayItselfAndReadsTheSameInEveryTimeZone() throws {
        let openAI = try retirement(.openAI, "gpt-4o-transcribe")
        XCTAssertFalse(openAI.hasPassed(at: try date("2027-02-25T23:59:59Z")))
        XCTAssertTrue(openAI.hasPassed(at: try date("2027-02-26T00:00:00Z")))
        XCTAssertTrue(openAI.hasPassed(at: try date("2027-03-01T12:00:00Z")))
        XCTAssertFalse(try retirement(.mistral, "voxtral-mini-latest").hasPassed(at: try date("2027-04-29T12:00:00Z")))
        XCTAssertTrue(try retirement(.mistral, "voxtral-mini-latest").hasPassed(at: try date("2027-04-30T12:00:00Z")))

        XCTAssertEqual(openAI.dateText(.long, locale: Locale(identifier: "en_US")), "February 26, 2027")
        XCTAssertEqual(openAI.dateText(.abbreviated, locale: Locale(identifier: "en_US")), "Feb 26, 2027")
        XCTAssertEqual(openAI.dateText(.long, locale: Locale(identifier: "zh_TW")), "2027年2月26日")
    }

    /// AD-283: the announced replacement always counts; another model only from the day on.
    func testOnlyTheAnnouncedSwitchIsAccepted() throws {
        let assembly = try retirement(.assemblyAI, "universal-3-5-pro")
        let before = try date("2027-02-28T23:59:59Z"), day = try date("2027-03-01T00:00:00Z")
        XCTAssertTrue(assembly.accepts("assemblyai-stt-3-7", at: before))
        XCTAssertFalse(assembly.accepts("universal-2", at: before))
        XCTAssertTrue(assembly.accepts("a-later-model", at: day))
        XCTAssertFalse(try retirement(.openAI, "gpt-4o-transcribe").accepts("gpt-transcribe", at: day))
    }

    /// The request always goes out. Only a reply that says the model is gone,
    /// on or after the date, is explained as a retirement.
    func testOnlyAMissingModelOnOrAfterTheDateIsExplainedAsRetired() async throws {
        let before = try date("2027-02-25T12:00:00Z"), day = try date("2027-02-26T12:00:00Z"), after = try date("2027-06-01T12:00:00Z")
        let missing = #"{"error":{"message":"The model `gpt-4o-transcribe` does not exist","code":"model_not_found"}}"#
        let named = #"{"error":{"message":"Invalid model: gpt-4o-transcribe"}}"#
        let cases: [(status: Int, body: String, now: Date, retired: Bool)] = [
            (404, missing, before, false), (404, missing, day, true), (404, missing, after, true), (410, "", after, true),
            (400, named, before, false), (400, named, day, true), (403, missing, after, true), (422, named, after, true),
            // Anything else keeps the provider's own message.
            (400, #"{"error":{"message":"Unsupported audio"}}"#, after, false),
            (401, missing, after, false), (429, named, after, false), (500, named, after, false),
        ]
        for item in cases {
            let requests = Locked(0)
            let session = session { requests.withLock { $0 += 1 }; return (item.status, item.body) }
            defer { session.invalidateAndCancel() }
            let http = TranscriptionHTTP(session: session, kind: .openAI, model: "gpt-4o-transcribe", now: { item.now })
            do {
                _ = try await http.send(URLRequest(url: URL(string: "https://example.invalid/transcriptions")!))
                XCTFail("Expected a failure")
            } catch TranscriberError.modelRetired(let title) {
                XCTAssertTrue(item.retired, "\(item)")
                XCTAssertEqual(title, "GPT-4o Transcribe")
                XCTAssertEqual(TranscriberError.modelRetired(title).errorDescription,
                               "GPT-4o Transcribe may have been retired. Choose another model.")
            } catch TranscriberError.http(let status, let body) {
                XCTAssertFalse(item.retired, "\(item)")
                XCTAssertEqual(status, item.status)
                XCTAssertEqual(body, item.body)
            }
            XCTAssertEqual(requests.value, 1)
        }

        // Mistral's own code for a model that is gone, without its name.
        let gone = #"{"object":"error","message":"Invalid model","type":"invalid_model","code":"1500"}"#
        for (kind, model) in [(ASRProviderKind.mistral, "voxtral-mini-latest"), (.openRouter, "mistralai/voxtral-mini-transcribe")] {
            let voxtral = try retirement(kind, model)
            for (now, retired) in [(voxtral.date.addingTimeInterval(-1), false), (voxtral.date, true)] {
                XCTAssertEqual(voxtral.explains(status: 400, body: gone, at: now), retired, model)
            }
            XCTAssertFalse(voxtral.explains(status: 400, body: #"{"message":"Invalid audio"}"#, at: voxtral.date))
        }

        // A postponed retirement keeps working after the date.
        let working = session { (200, #"{"text":"ok"}"#) }
        defer { working.invalidateAndCancel() }
        let http = TranscriptionHTTP(session: working, kind: .openAI, model: "gpt-4o-transcribe", now: { after })
        let data = try await http.send(URLRequest(url: URL(string: "https://example.invalid/transcriptions")!))
        XCTAssertFalse(data.isEmpty)

        // A model without a retirement date keeps the provider's message.
        let other = session { (404, missing) }
        defer { other.invalidateAndCancel() }
        do {
            _ = try await TranscriptionHTTP(session: other, kind: .openAI, model: "gpt-transcribe", now: { after })
                .send(URLRequest(url: URL(string: "https://example.invalid/transcriptions")!))
            XCTFail("Expected a failure")
        } catch TranscriberError.http(let status, _) { XCTAssertEqual(status, 404) }
    }

    /// Who used OpenRouter keeps their model, whether or not they ever chose one; whoever
    /// selects it for the first time chooses one (AD-289).
    @MainActor
    func testOpenRouterKeepsTheModelInUseAndChoosesNoneForNewUsers() throws {
        let inUse = "openai/whisper-1"
        var fresh = ASRConfig()
        fresh.select(.openRouter)
        XCTAssertTrue(fresh.needsModel)

        // Settings as earlier versions wrote them, read by the first launch since AD-289.
        func restored(_ json: String) throws -> ASRConfig {
            let suite = "glyvox-retirement-\(UUID().uuidString)"
            let defaults = TestScratch.defaults(suite)
            defer { TestScratch.removeDefaults(suite) }
            defaults.set(Data(json.utf8), forKey: "settings.asr")
            return AppSettings(defaults: defaults, preferredLanguages: ["en-US"]).asr
        }
        for json in [#"{"kind":"openRouter","model":"openai/whisper-1","modelByProvider":{"openRouter":"openai/whisper-1"}}"#,
                     #"{"kind":"openRouter","model":""}"#, #"{"kind":"openRouter","model":"  ","modelByProvider":{"openRouter":""}}"#] {
            let config = try restored(json)
            XCTAssertEqual(config.speechModelID, inUse, json)
            XCTAssertEqual(config.engineID, "openRouter:\(inUse)", json)
        }
        // 0.36.0 started new OpenRouter users on another model, which stays theirs.
        let newer = "openai/whisper-large-v3-turbo"
        XCTAssertEqual(try restored("{\"kind\":\"openRouter\",\"model\":\"\(newer)\"}").speechModelID, newer)

        // OpenRouter was used earlier; another provider is selected now.
        var earlier = try restored(#"{"kind":"groq","model":"whisper-large-v3-turbo","modelByProvider":{"openRouter":"openai/whisper-1"}}"#)
        earlier.select(.openRouter)
        XCTAssertEqual(earlier.speechModelID, inUse)

        // A profile bound to OpenRouter before it named its model.
        let binding = try JSONDecoder().decode(ProfileSpeechModel.self, from: Data(#"{"kind":"openRouter","model":""}"#.utf8))
        XCTAssertEqual(binding.applying(to: ASRConfig()).speechModelID, inUse)
    }

    /// Reading and saving settings never moves anyone off a retiring model.
    func testSavedRetiringModelsSurviveASettingsRoundTrip() throws {
        for entry in SpeechModelRetirement.all {
            var config = ASRConfig()
            config.select(entry.kind)
            config.selectModel(entry.model)
            let restored = try JSONDecoder().decode(ASRConfig.self, from: JSONEncoder().encode(config))
            XCTAssertEqual(restored, config)
            XCTAssertEqual(restored.speechModelID, entry.model)
            let binding = ProfileSpeechModel(config: restored)
            XCTAssertNil(binding.unavailableReason)
            XCTAssertEqual(binding.applying(to: ASRConfig()).speechModelID, entry.model)
        }
    }

    func testNoticesCoverTheAppDefaultAndEveryProfileThatBindsAModel() throws {
        let directory = TestScratch.directory.appendingPathComponent("glyvox-retirement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "glyvox.retirement.\(UUID().uuidString)"
        defer { TestScratch.removeDefaults(suite) }
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        let profiles = ProfileStore(directory: directory)
        func notices() -> [SpeechModelRetirementNotice] { SpeechModelRetirementNotice.current(profiles: profiles, settings: settings) }
        func bind(_ id: UUID, _ kind: ASRProviderKind, _ model: String) throws -> String {
            var config = settings.asr
            config.select(kind)
            config.selectModel(model)
            var profile = try XCTUnwrap(profiles.profiles.first { $0.id == id })
            profile.speechModel = ProfileSpeechModel(config: config)
            profiles.update(profile)
            return profile.displayName
        }

        settings.asr.select(.senseVoice)
        XCTAssertEqual(notices(), [])
        settings.asr.select(.openAI)
        XCTAssertEqual(notices(), [])

        // The app default.
        settings.asr.selectModel("gpt-4o-transcribe")
        let gpt = try retirement(.openAI, "gpt-4o-transcribe")
        XCTAssertEqual(notices(), [.init(retirement: gpt, use: .appDefault)])

        // Profiles that are not chosen, including one only an app rule uses.
        let concise = try bind(RefinementProfile.conciseID, .openAI, "gpt-4o-transcribe")
        let summary = try bind(RefinementProfile.summaryID, .openAI, "gpt-4o-transcribe")
        let verbatim = try bind(RefinementProfile.verbatimID, .mistral, "voxtral-mini-latest")
        profiles.setChoosesProfileByApp(true)
        profiles.addAppRule(.family(.terminal), profileID: RefinementProfile.verbatimID)
        let order = profiles.profiles.map(\.displayName).filter { [concise, summary].contains($0) }
        let found = notices()
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found.first, .init(retirement: gpt, use: .appDefault))
        XCTAssertTrue(found.contains(.init(retirement: gpt, use: .profiles(order))))
        XCTAssertTrue(found.contains(.init(retirement: try retirement(.mistral, "voxtral-mini-latest"), use: .profiles([verbatim]))))
        XCTAssertEqual(Set(found.map(\.id)).count, 3)

        // A binding saved without a model name uses OpenRouter's earlier default.
        var unnamed = try XCTUnwrap(profiles.profiles.first { $0.id == RefinementProfile.verbatimID })
        unnamed.speechModel = try JSONDecoder().decode(ProfileSpeechModel.self, from: Data(#"{"kind":"openRouter","model":""}"#.utf8))
        profiles.update(unnamed)
        XCTAssertTrue(notices().contains(.init(retirement: try retirement(.openRouter, "openai/whisper-1"), use: .profiles([verbatim]))))

        // An app default no profile uses needs no notice.
        for profile in profiles.profiles { _ = try bind(profile.id, .openAI, "gpt-transcribe") }
        XCTAssertEqual(notices(), [])
    }

    private func session(_ reply: @escaping @Sendable () -> (Int, String)) -> URLSession {
        RetirementReplyProtocol.reply.withLock { $0 = reply }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RetirementReplyProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class RetirementReplyProtocol: URLProtocol {
    static let reply = Locked<(@Sendable () -> (Int, String))?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let (status, body) = Self.reply.value?() else { client?.urlProtocol(self, didFailWithError: URLError(.unknown)); return }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
