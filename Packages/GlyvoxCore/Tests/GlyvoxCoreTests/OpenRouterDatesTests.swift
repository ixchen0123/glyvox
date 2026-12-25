import XCTest
@testable import GlyvoxCore

/// AD-342, AD-391: the day after which OpenRouter may remove a refinement or speech model. Every
/// answer here is made up.
@MainActor
final class OpenRouterDatesTests: XCTestCase {
    private struct Refused: Error {}

    /// Stands in for OpenRouter: counts what it is asked and answers as told.
    private final class List: Sendable {
        let asked = Locked<[String]>([])
        let answer = Locked<Result<Date?, any Error>>(.success(nil))
        let holds = Locked(false)
        @Sendable func fetch(_ model: String) async throws -> Date? {
            asked.withLock { $0.append(model) }
            // Goes on after a cancel, as an answer already on its way does.
            while holds.value { try? await Task.sleep(for: .milliseconds(2)) }
            return try answer.value.get()
        }
    }

    private let model = "openai/gpt-4.1-mini"
    private let start = RefinementModelRetirement.day(2027, 1, 1), lastDay = RefinementModelRetirement.day(2027, 1, 14)
    private var suite = "", list = List(), now = Date.distantPast

    override func setUp() async throws {
        suite = "glyvox.openrouter-dates.\(UUID().uuidString)"
        (list, now) = (List(), start)
    }
    override func tearDown() async throws { TestScratch.removeDefaults(suite) }

    private func dates() -> OpenRouterDates {
        let dates = OpenRouterDates(defaults: TestScratch.defaults(suite))
        dates.fetch = list.fetch
        dates.now = { [unowned self] in now }
        return dates
    }

    private func config(_ model: String? = nil, kind: LLMProviderKind = .openRouter) -> LLMConfig {
        var config = LLMConfig()
        config.select(kind)
        config.model = model ?? self.model
        return config
    }

    private let speechModel = "fish-audio/transcribe-1"

    private func speech(_ model: String? = nil, kind: ASRProviderKind = .openRouter) -> ASRConfig {
        var config = ASRConfig()
        config.select(kind)
        config.selectModel(model ?? speechModel)
        return config
    }

    private func deliver(_ dates: OpenRouterDates, _ config: LLMConfig? = nil, isWelcome: Bool = true) async {
        dates.delivered(refinedBy: config ?? self.config()) { isWelcome }
        await dates.request?.value
    }

    func testOnlyOpenRouterIsAskedAndNeverWithTextThatIsNoModelID() async {
        let dates = dates()
        for kind in LLMProviderKind.allCases where kind != .openRouter { await deliver(dates, config(kind: kind)) }
        for text in ["", "gpt-4.1-mini", "my notes/are private", "a/b/c", "a/b?key=1", "a/b#c", "../models", "a/..", "a%2Fb/c", "a/b:c:d",
                     "模型/名稱", "a/b\n", "https://example.com/a", String(repeating: "a", count: 200) + "/b"] {
            XCTAssertNil(OpenRouterDates.url(for: text), text)
            await deliver(dates, config(text))
        }
        await deliver(dates, isWelcome: false)
        XCTAssertEqual(list.asked.value, [])
        dates.fetch = nil
        await deliver(dates)
        XCTAssertNil(dates.request, "Isolated data never asks")

        for id in [model, "openai/gpt-4.1-mini:nitro", "~openai/gpt-latest", "z-ai/glm-4.5-air:free", "openrouter/auto"] {
            XCTAssertEqual(OpenRouterDates.url(for: id)?.absoluteString, "https://openrouter.ai/api/v1/model/\(id)")
        }
    }

    func testAModelIsAskedAboutOnceADayAlsoAfterARelaunch() async {
        list.answer.value = .success(lastDay)
        let first = dates()
        XCTAssertNil(first.notice(for: config(), at: now))
        await deliver(first)
        XCTAssertEqual(first.notice(for: config(), at: now)?.lastDay, lastDay)

        let second = dates()
        XCTAssertEqual(second.notice(for: config(), at: now)?.lastDay, lastDay, "Kept over a relaunch")
        now = start.addingTimeInterval(86_399)
        await deliver(second)
        XCTAssertEqual(list.asked.value, [model])

        // A model without a date is an answer too.
        list.answer.value = .success(nil)
        now = start.addingTimeInterval(86_400)
        await deliver(second)
        await deliver(second)
        XCTAssertEqual(list.asked.value, [model, model])
        XCTAssertNil(second.notice(for: config(), at: now), "OpenRouter withdrew the date")

        await deliver(second, config("google/gemini-3.6-flash"))
        XCTAssertEqual(list.asked.value.count, 3, "Another model has its own day")
        now = start.addingTimeInterval(-86_400 * 30)
        await deliver(second)
        XCTAssertEqual(list.asked.value.count, 4, "A clock set back does not stop the questions")
    }

    func testAFailureSaysNothingKeepsWhatWasKnownAndWaitsAnHour() async {
        list.answer.value = .failure(Refused())
        let dates = dates()
        await deliver(dates)
        XCTAssertNil(dates.notice(for: config(), at: now))
        now = start.addingTimeInterval(3_599)
        await deliver(dates)
        XCTAssertEqual(list.asked.value.count, 1)

        list.answer.value = .success(lastDay)
        now = start.addingTimeInterval(3_600)
        await deliver(dates)
        XCTAssertEqual(list.asked.value.count, 2)

        list.answer.value = .failure(Refused())
        now = start.addingTimeInterval(3_600 + 86_400)
        await deliver(dates)
        XCTAssertEqual(list.asked.value.count, 3)
        XCTAssertEqual(dates.notice(for: config(), at: now)?.lastDay, lastDay)
    }

    func testOneRequestAtATimeAndALateAnswerIsDropped() async throws {
        list.answer.value = .success(lastDay)
        list.holds.value = true
        let dates = dates()
        let isWelcome = Locked(true)
        dates.delivered(refinedBy: config()) { isWelcome.value }
        let request = try XCTUnwrap(dates.request)
        dates.delivered(refinedBy: config("google/gemini-3.6-flash")) { true }
        try await waitUntil { !self.list.asked.value.isEmpty }
        isWelcome.value = false // Glyvox began to clear its data.
        list.holds.value = false
        await request.value
        XCTAssertEqual(list.asked.value, [model])
        XCTAssertNil(dates.notice(for: config(), at: now))
        XCTAssertNil(dates.request)

        list.holds.value = true
        dates.delivered(refinedBy: config()) { true }
        let cancelled = try XCTUnwrap(dates.request)
        try await waitUntil { self.list.asked.value.count == 2 }
        dates.cancel()
        list.holds.value = false
        await cancelled.value
        XCTAssertNil(dates.notice(for: config(), at: now))
        XCTAssertNil(TestScratch.defaults(suite).data(forKey: OpenRouterDates.key))
    }

    func testADictationAsksAboutItsSpeechModelAndItsRefinementModelOnceEach() async {
        let dates = dates()
        func deliver(_ asr: ASRConfig?, _ llm: LLMConfig?) async {
            dates.delivered(transcribedBy: asr, refinedBy: llm) { true }
            await dates.request?.value
        }
        for kind in ASRProviderKind.allCases where kind != .openRouter { await deliver(speech(kind: kind), nil) }
        for text in ["", "whisper", "my notes/are private"] { await deliver(ASRConfig(kind: .openRouter, model: text), nil) }
        XCTAssertEqual(list.asked.value, [])

        // The first question failing does not cost the second its answer.
        let fetch = list.fetch, failing = speechModel
        dates.fetch = { model in
            let day = try await fetch(model)
            if model == failing { throw Refused() }
            return day
        }
        list.answer.value = .success(lastDay)
        await deliver(speech(), config())
        XCTAssertEqual(list.asked.value, [speechModel, model])
        XCTAssertNil(dates.notice(for: speech(), at: now))
        XCTAssertEqual(dates.notice(for: config(), at: now)?.lastDay, lastDay)

        dates.fetch = fetch
        now = start.addingTimeInterval(3_600)
        await deliver(speech(), config())
        await deliver(speech(), config())
        XCTAssertEqual(list.asked.value, [speechModel, model, speechModel], "Each model has its own day")
        XCTAssertEqual(dates.notice(for: speech(), at: now)?.lastDay, lastDay)
        XCTAssertNil(dates.notice(for: speech(kind: .openAI), at: now), "The date belongs to OpenRouter")
        XCTAssertEqual(self.dates().notice(for: speech(), at: now)?.lastDay, lastDay, "Kept over a relaunch")
    }

    /// Models reads OpenRouter's speech catalogue anyway, so its dates cost no question of their own.
    func testTheSpeechCatalogueAnswersForTheDayAndIsNotSaved() async {
        let dates = dates()
        var dated = OpenRouterSpeechCatalog.placeholder(id: speechModel), undated = OpenRouterSpeechCatalog.placeholder(id: "vendor/undated")
        let unread = OpenRouterSpeechCatalog.placeholder(id: "vendor/unread")
        dated.openRouterLastDay = .some(lastDay)
        undated.openRouterLastDay = .some(nil)
        dates.learned(from: [dated, undated, unread])
        XCTAssertEqual(dates.notice(for: speech(), at: now)?.lastDay, lastDay)
        XCTAssertEqual(dates.notice(for: speech(), at: now)?.askedAt, start)
        for id in [speechModel, "vendor/undated", "vendor/unread"] {
            dates.delivered(transcribedBy: speech(id)) { true }
            await dates.request?.value
        }
        XCTAssertEqual(list.asked.value, ["vendor/unread"])
        XCTAssertEqual(Array(dates.answers.keys), ["vendor/unread"], "Models nobody uses are not saved")

        // The newest answer counts, also one that withdraws the date.
        now = start.addingTimeInterval(86_400)
        dates.delivered(transcribedBy: speech()) { true }
        await dates.request?.value
        XCTAssertEqual(list.asked.value, ["vendor/unread", speechModel])
        XCTAssertNil(dates.notice(for: speech(), at: now))
    }

    /// The app default while a profile uses it, then every profile's own model, which covers app rules.
    func testSpeechNoticesNameEveryUseAndReplaceTheMakersDate() async throws {
        let folder = TestScratch.directory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = AppSettings(defaults: TestScratch.defaults(suite)), profiles = ProfileStore(directory: folder)
        let whisper = "openai/whisper-1"
        func uses() -> [String: SpeechModelRetirementNotice.Use] {
            Dictionary(uniqueKeysWithValues: settings.openRouterSpeechNotices(profiles: profiles, at: now).map { ($0.id, $0.use) })
        }
        func makers() -> [String] { SpeechModelRetirementNotice.current(profiles: profiles, settings: settings).map(\.retirement.model) }
        list.answer.value = .success(lastDay)
        settings.openRouterDates.fetch = list.fetch
        settings.openRouterDates.now = { [unowned self] in now }
        settings.asr = speech()
        XCTAssertTrue(uses().isEmpty)
        settings.openRouterDates.delivered(transcribedBy: settings.asr) { true }
        await settings.openRouterDates.request?.value
        XCTAssertEqual(uses(), ["default/\(speechModel)": .appDefault])

        var names: [String] = []
        for id in [RefinementProfile.cleanID, RefinementProfile.verbatimID] {
            var profile = try XCTUnwrap(profiles.profiles.first { $0.id == id })
            profile.speechModel = ProfileSpeechModel(config: speech())
            profiles.update(profile)
        }
        names = profiles.profiles.filter { $0.speechModel != nil }.map(\.displayName)
        XCTAssertEqual(names.count, 2)
        settings.asr = speech(whisper)
        XCTAssertEqual(uses(), ["profiles/\(speechModel)": .profiles(names)])
        XCTAssertEqual(makers(), [whisper], "OpenRouter has said nothing of its own yet")

        settings.openRouterDates.delivered(transcribedBy: settings.asr) { true }
        await settings.openRouterDates.request?.value
        XCTAssertEqual(uses(), ["default/\(whisper)": .appDefault, "profiles/\(speechModel)": .profiles(names)])
        XCTAssertEqual(makers(), [], "One model never shows two dates")
        now = lastDay.addingTimeInterval(86_400)
        XCTAssertTrue(uses().isEmpty)
        XCTAssertEqual(makers(), [])
    }

    func testAMissingSpeechModelIsNamedOnlyOnceItsDayIsOver() async {
        list.answer.value = .success(lastDay)
        let dates = dates()
        dates.delivered(transcribedBy: speech()) { true }
        await dates.request?.value
        func explained(_ error: any Error, _ config: ASRConfig) -> String { dates.explained(error, by: config).localizedDescription }
        let missing = TranscriberError.http(status: 404, body: "Model not found"), busy = TranscriberError.http(status: 503, body: "")
        now = lastDay.addingTimeInterval(86_399)
        XCTAssertEqual(explained(missing, speech()), missing.localizedDescription, "The account may not use it")
        now = lastDay.addingTimeInterval(86_400)
        XCTAssertEqual(explained(missing, speech()), TranscriberError.modelRetired(speechModel).localizedDescription)
        XCTAssertEqual(explained(busy, speech()), busy.localizedDescription)
        XCTAssertEqual(explained(TranscriberError.timedOut, speech()), TranscriberError.timedOut.localizedDescription)
        XCTAssertEqual(explained(missing, speech("vendor/other")), missing.localizedDescription)
        XCTAssertEqual(explained(missing, speech(kind: .openAI)), missing.localizedDescription)
    }

    func testADateIsAnnouncedOnlyUntilItsDayIsOver() async {
        list.answer.value = .success(lastDay)
        let dates = dates()
        await deliver(dates)
        XCTAssertEqual(dates.notice(for: config(), at: lastDay.addingTimeInterval(86_399))?.title, "GPT-4.1 Mini")
        XCTAssertNil(dates.notice(for: config(), at: lastDay.addingTimeInterval(86_400)), "OpenRouter may have found another host")
        XCTAssertNil(dates.notice(for: config(model, kind: .openAICompatible), at: start), "The date belongs to OpenRouter")
        XCTAssertNil(dates.notice(for: config("openai/gpt-5"), at: start))
    }

    /// Off, a profile that keeps exact words and practice send nothing to the model.
    func testOnlyAModelDictationRefinesWithIsMentioned() async throws {
        let folder = TestScratch.directory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = AppSettings(defaults: TestScratch.defaults(suite)), profiles = ProfileStore(directory: folder)
        list.answer.value = .success(lastDay)
        settings.openRouterDates.fetch = list.fetch
        settings.openRouterDates.now = { [unowned self] in now }
        settings.llm = config()
        await deliver(settings.openRouterDates)
        func isMentioned() -> Bool { settings.openRouterNotice(profiles: profiles, at: now) != nil }
        XCTAssertTrue(isMentioned())
        settings.beginOnboardingPractice()
        XCTAssertFalse(isMentioned())
        settings.endOnboardingPractice()
        profiles.setActive(RefinementProfile.verbatimID)
        XCTAssertFalse(isMentioned())
        profiles.addAppRule(.family(.email), profileID: RefinementProfile.cleanID)
        profiles.setChoosesProfileByApp(true)
        XCTAssertTrue(isMentioned())
        settings.llm.select(.none)
        XCTAssertFalse(isMentioned())
    }

    func testOnlyAPlainDayIsReadFromTheReply() throws {
        func read(_ value: String) throws -> Date? {
            try OpenRouterDates.decode(Data(#"{"data":{"id":"openai/gpt-4.1-mini","expiration_date":\#(value)}}"#.utf8))
        }
        XCTAssertEqual(try read(#""2027-01-14""#), lastDay)
        XCTAssertNil(try read("null"))
        for value in [#""soon""#, #""""#, #""2027-02-30""#, #""2027-1-4""#, #""2027-01-14T00:00:00Z""#, "1799884800", "{}"] {
            XCTAssertThrowsError(try read(value), value)
        }
        XCTAssertThrowsError(try OpenRouterDates.decode(Data("<html>".utf8)))
        XCTAssertThrowsError(try OpenRouterDates.decode(Data(#"{"error":{"message":"Model not found"}}"#.utf8)))
    }

    func testTheRequestNamesOnlyTheModel() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OpenRouterDatesProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let read = try await OpenRouterDates.lastDay(of: model, session: session)
        XCTAssertEqual(read, lastDay)
        let request = try XCTUnwrap(OpenRouterDatesProtocol.requests.value.first)
        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/model/openai/gpt-4.1-mini")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.httpBody)
        do {
            _ = try await OpenRouterDates.lastDay(of: "openai/missing", session: session)
            XCTFail("A refusal is no answer")
        } catch {}
    }
}

private final class OpenRouterDatesProtocol: URLProtocol {
    static let requests = Locked<[URLRequest]>([])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        let found = request.url!.lastPathComponent != "missing"
        let response = HTTPURLResponse(url: request.url!, statusCode: found ? 200 : 404, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":{"id":"openai/gpt-4.1-mini","expiration_date":"2027-01-14"}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
