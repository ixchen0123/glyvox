import XCTest
@testable import GlyvoxCore

final class AppleIntelligenceTests: XCTestCase {
    private let request = RefineRequest(transcript: "um meet tomorrow", profile: RefinementProfile.defaults[0],
                                        context: .empty, family: .general, dictionary: [])

    @MainActor
    func testFactoryNeverReadsCredentialsForAppleIntelligence() async throws {
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
            XCTFail("On-device cleanup must not read any credentials")
            throw CocoaError(.fileReadNoPermission)
        })
        var config = LLMConfig()
        config.select(.appleIntelligence)
        config.baseURL = "invalid endpoint"
        let engine = await factory.refiner(for: config)
        XCTAssertTrue(engine is AppleIntelligenceRefiner)
        XCTAssertFalse(config.kind.isCloud)
        XCTAssertFalse(config.kind.requiresKey)
        XCTAssertEqual(try JSONDecoder().decode(LLMConfig.self, from: JSONEncoder().encode(config)), config)
    }

    /// Availability agrees with its reason, prompts are reused, empty output falls back, unavailable never generates, late output times out.
    func testRefinerAvailabilityPromptEmptyOutputAndDeadline() async throws {
        // AvailabilityAgreesWithTheUnavailableReason
        do {
            let availability = AppleIntelligenceRefiner.availability
            XCTAssertEqual(availability == .available, AppleIntelligenceRefiner.unavailableReason == nil)
            for value in AppleIntelligenceRefiner.Availability.allCases {
                XCTAssertEqual(AppleIntelligenceRefiner.Availability(rawValue: value.rawValue), value)
            }
        }
        // UsesExistingPromptAndRejectsEmptyOutput
        do {
            let expectedSystem = PromptBuilder.systemPrompt(for: request)
            let expectedUser = PromptBuilder.userMessage(for: request)
            let engine = AppleIntelligenceRefiner(timeout: 2, availability: { nil }) { instructions, prompt in
                XCTAssertEqual(instructions, expectedSystem)
                XCTAssertEqual(prompt, expectedUser)
                return "  Meet tomorrow.  "
            }
            let result = try await engine.refine(request)
            XCTAssertEqual(result.text, "Meet tomorrow.")
            XCTAssertEqual(result.promptVersion, PromptBuilder.version + "+ai1")
            let empty = AppleIntelligenceRefiner(timeout: 2, availability: { nil }) { _, _ in " " }
            do { _ = try await empty.refine(request); XCTFail("Empty output must fall back") }
            catch RefinerError.emptyOutput {}
        }
        // UnavailableDoesNotStartGeneration
        do {
            let engine = AppleIntelligenceRefiner(timeout: 2, availability: { "Enable Apple Intelligence" }) { _, _ in
                XCTFail("Unavailable model must not be invoked"); return ""
            }
            do { _ = try await engine.refine(request); XCTFail("Must report availability") }
            catch { XCTAssertEqual(error.localizedDescription, "Enable Apple Intelligence") }
        }
        // DeadlineRejectsLateGeneration
        do {
            let engine = AppleIntelligenceRefiner(timeout: 0.01, availability: { nil }) { _, _ in
                try await Task.sleep(for: .seconds(5)); return "Late text"
            }
            do { _ = try await engine.refine(request); XCTFail("Must time out") }
            catch { XCTAssertTrue(error is RefinerError) }
        }
    }

    /// AD-228: the system model translated short non-English dictation into
    /// English, so a request in another language opens with a line naming it.
    func testLanguageDirectiveNamesTheSpokenLanguage() async throws {
        func request(_ transcript: String, _ languages: [String], task: String = "",
                     selection: String? = nil) -> RefineRequest {
            var profile = RefinementProfile.defaults[0]
            profile.task = task
            let context = selection.map { AppContext(selectedText: $0) } ?? .empty
            return RefineRequest(transcript: transcript, profile: profile, context: context,
                                 family: .general, dictionary: [], speechLanguages: languages)
        }
        let directive = { (r: RefineRequest) in AppleIntelligenceRefiner.languageDirective(for: r) }
        // SelectedLanguage
        XCTAssertTrue(directive(request("meinst du das passt so", ["de"])).hasPrefix("LANGUAGE: the speaker is speaking German."))
        XCTAssertTrue(directive(request("我們明天開會", ["zh"])).contains("speaking Chinese"))
        XCTAssertTrue(directive(request("明日の会議は十時からです", ["ja"])).contains("speaking Japanese"))
        XCTAssertTrue(directive(request("내일 회의는 열 시예요", ["ko"])).contains("speaking Korean"))
        // AutoPicksTheLanguageOfTheTranscript
        XCTAssertTrue(directive(request("tu penses que c'est bon comme ça", ["fr", "en"])).contains("speaking French"))
        XCTAssertTrue(directive(request("我們今天要把 branch push 到 main", ["zh-Hant", "en"])).contains("speaking Chinese"))
        XCTAssertTrue(directive(request("この feature は次の sprint でやりましょう", ["ja", "en"])).contains("speaking Japanese"))
        XCTAssertTrue(directive(request("我哋聽日開會", ["yue"])).contains("Cantonese"))
        // ChineseCharactersAloneFollowTheSpeechLanguages (AD-425)
        for transcript in ["三時半", "来週月曜日午前十時会議室", "十二月二十五日午後三時半東京駅集合"] {
            for (languages, name) in [
                (["ja"], "Japanese"), (["en", "ja"], "Japanese"), (["ja", "ko"], "Japanese"), (["ko"], "Korean"),
                (["zh"], "Chinese"), (["zh-hk"], "Chinese"), (["yue"], "Cantonese"), (["zh", "yue"], "Chinese"),
                // Nothing tells these apart, so Chinese stays first in either order.
                (["ja", "zh"], "Chinese"), (["zh", "en", "ja"], "Chinese"), (["ja", "yue"], "Cantonese"), (["ko", "zh"], "Chinese"),
                (["en"], "Chinese"), ([], "Chinese"),
            ] {
                XCTAssertTrue(directive(request(transcript, languages)).hasPrefix("LANGUAGE: the speaker is speaking \(name)"),
                              "\(transcript) \(languages)")
            }
        }
        // KanaAndHangulDecideBeforeTheSpeechLanguages
        XCTAssertTrue(directive(request("三時半に会議室", ["zh"])).contains("speaking Japanese"))
        XCTAssertTrue(directive(request("會議는 세 시 반", ["zh", "ja"])).contains("speaking Korean"))
        // NoDirectiveForEnglishTaskOrSelection
        XCTAssertEqual(directive(request("can you write this down", ["en", "fr"])), "")
        XCTAssertEqual(directive(request("um meet tomorrow", [])), "")
        XCTAssertEqual(directive(request("la reunión es mañana", ["es"], task: "Translate into English.")), "")
        XCTAssertEqual(directive(request("tradúcelo", ["es"], selection: "Hello there")), "")
        // TheDirectiveLeadsTheSharedInstructions
        let spanish = request("la reunión de mañana es a las cuatro", ["es"])
        let expected = directive(spanish) + PromptBuilder.systemPrompt(for: spanish)
        let engine = AppleIntelligenceRefiner(timeout: 2, availability: { nil }) { instructions, prompt in
            XCTAssertEqual(instructions, expected)
            XCTAssertEqual(prompt, PromptBuilder.userMessage(for: spanish))
            return "La reunión de mañana es a las cuatro."
        }
        let result = try await engine.refine(spanish)
        XCTAssertEqual(result.text, "La reunión de mañana es a las cuatro.")
    }
}
