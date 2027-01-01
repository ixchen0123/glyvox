import XCTest
@testable import GlyvoxCore

/// AD-466: every word of Vocabulary went into every refinement request. A long list made the answers worse,
/// then slow, and then did not fit. Only the request gets fewer words.
final class PromptVocabularyTests: XCTestCase {
    /// Words nobody says here: 陳冠宇, Brandolfer and the like.
    private static let others: [String] = {
        let chinese = "陳黃張李王吳劉蔡楊許".flatMap { family in "冠怡俊佩宗淑".flatMap { first in "宇霖廷蓉翰君".map { "\(family)\(first)\($0)" } } }
        let latin = ["Brand", "Stork", "Flem", "Grund", "Whit", "Kless", "Drov", "Plum", "Skarn", "Twel"].flatMap { head in
            ["olfer", "imbeck", "ushka", "andrel", "epford", "oskin"].map { head + $0 }
        }
        return latin + chinese
    }()

    private func request(_ said: String, _ words: [String], selected: String? = nil) -> RefineRequest {
        var context = AppContext.empty
        context.selectedText = selected
        return RefineRequest(transcript: said, profile: RefinementProfile.defaults[0], context: context, family: .general,
                             dictionary: words.map { DictionaryEntry(term: $0) }, speechLanguages: ["zh", "en"])
    }

    /// What the system model is told, with a stand-in for the model.
    private func told(_ request: RefineRequest, room: AppleIntelligenceRefiner.Room? = nil) async throws -> (instructions: String, prompt: String) {
        let sent = Locked<[(String, String)]>([])
        let refiner = AppleIntelligenceRefiner(timeout: 60, availability: { nil }, generate: { instructions, prompt in
            sent.withLock { $0.append((instructions, prompt)) }
            return "Done"
        }, room: { room })
        _ = try await refiner.refine(request)
        return try XCTUnwrap(sent.withLock { $0.count == 1 ? $0[0] : nil })
    }

    private func named(_ instructions: String) -> [String] {
        instructions.components(separatedBy: "\n\n").first { $0.hasPrefix("DICTIONARY") }?
            .components(separatedBy: "like this): ").last?.components(separatedBy: ", ") ?? []
    }

    func testUpToTheLimitTheSystemModelIsToldTheSameAsBeforeAndBeyondItTheWordsThatSoundLikeTheSpeech() async throws {
        let said = "請通知林雅庭把資料庫搬到 Super base"
        XCTAssertEqual(PromptVocabulary.limit(for: .appleIntelligence), 50)
        for count in [0, 1, 50] {
            let request = request(said, Array(Self.others.prefix(count)))
            let sent = try await told(request)
            XCTAssertEqual(sent.instructions, AppleIntelligenceRefiner.languageDirective(for: request) + PromptBuilder.systemPrompt(for: request), "\(count)")
            XCTAssertEqual(sent.prompt, PromptBuilder.userMessage(for: request))
            XCTAssertEqual(named(sent.instructions).count, count)
        }
        // One more, and the words added last are still the ones that matter.
        for words in [Array(Self.others.prefix(49)) + ["林雅婷", "Supabase"], Self.others + ["林雅婷", "Supabase"], ["Supabase", "林雅婷"] + Self.others] {
            let first = try await told(request(said, words)), again = try await told(request(said, words))
            XCTAssertEqual(first.instructions, again.instructions, "The same words and speech give the same list")
            let names = named(first.instructions)
            XCTAssertEqual(names.first, "林雅婷")
            XCTAssertTrue(names.contains("Supabase"))
            XCTAssertLessThanOrEqual(names.count, 50)
            var few = request(said, [])
            few.dictionary = names.map { DictionaryEntry(term: $0) }
            XCTAssertEqual(first.instructions, AppleIntelligenceRefiner.languageDirective(for: few) + PromptBuilder.systemPrompt(for: few),
                           "The list stands where it always did")
        }
    }

    func testAWordIsNamedOnlyWhereItSoundsLikeTheSpeech() async throws {
        func names(_ said: String, _ words: [String], selected: String? = nil, count: Int = 50) async throws -> [String] {
            try await PromptVocabulary.closest(count, in: request(said, words, selected: selected)).dictionary.map(\.term)
        }
        for (said, word) in [("Run cube cuddle to see which services are pending", "kubectl"), ("we use post hog for that", "PostHog"),
                             ("請把報價寄給蕭玉珍", "蕭郁蓁"), ("すずきさんに送ってください", "スズキ"), ("김민중 씨에게 보내 주세요", "김민준")] {
            let found = try await names(said, Array(Self.others.suffix(100)) + [word])
            XCTAssertEqual(found.first, word, said)
        }
        var found = try await names("今天天氣很好，我想去公園走走。", ["林雅婷", "Supabase", "Wojciech"])
        XCTAssertEqual(found, [])
        found = try await names("…", ["林雅婷", "Supabase", "🙂"])
        XCTAssertEqual(found, [])
        // Part of a word is no place for a name.
        found = try await names("the understanding was clear", ["Stan"])
        XCTAssertEqual(found, [])
        // The name that was said leaves out those that are only close to it, wherever it stands in the list.
        found = try await names("請通知林雅涵", ["林雅婷", "林雅涵"])
        XCTAssertEqual(found, ["林雅涵"])
        // An edit names what is in the selected text too.
        found = try await names("make it shorter", ["Supabase"], selected: "We moved to super base last week")
        XCTAssertEqual(found, ["Supabase"])
        found = try await names("post hog and super base", ["Supabase", "PostHog"], count: 1)
        XCTAssertEqual(found, ["PostHog"], "The closest comes first, not the first in the list")
    }

    func testWordsGiveWayOnlyWhereTheAnswerWouldNotFit() async throws {
        let said = "請通知林雅庭下午三點開會"
        let words = Array(Self.others.prefix(49)) + ["林雅婷"]
        let request = request(said, words)
        let counted = Locked(0)
        @Sendable func tokens(_ text: String) -> Int { MeetingSummaryPrompt.tokenThirds(text) / 3 }
        func room(_ size: Int) -> AppleIntelligenceRefiner.Room {
            .init(size: size, tokens: { text in counted.withLock { $0 += 1 }; return tokens(text) })
        }
        let whole = tokens(AppleIntelligenceRefiner.languageDirective(for: request) + PromptBuilder.systemPrompt(for: request)
            + PromptBuilder.userMessage(for: request) + said)
        var sent = try await told(request, room: room(whole * 2))
        XCTAssertEqual(named(sent.instructions), words)
        XCTAssertEqual(counted.value, 0, "A usual dictation does not wait for the system to count")
        sent = try await told(request, room: room(whole * 20 / 19 + 2))
        XCTAssertEqual(named(sent.instructions), words, "What fits is left as it is")
        XCTAssertEqual(counted.value, 1)
        sent = try await told(request, room: room(whole))
        XCTAssertEqual(named(sent.instructions).first, "林雅婷")
        XCTAssertLessThan(named(sent.instructions).count, 26)
        sent = try await told(request, room: room(10))
        XCTAssertEqual(named(sent.instructions), [], "The speech matters more than the list")
        XCTAssertEqual(sent.prompt, PromptBuilder.userMessage(for: request))
    }

    func testChoosingStopsWhenCancelled() async throws {
        let request = request("請通知林雅庭", Self.others)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PromptVocabulary.chosen(for: request, by: .appleIntelligence)
        }
        do { _ = try await task.value; XCTFail("Cancelled") } catch is CancellationError {}
    }

    func testVocabularyAndThePreviewKnowWhichWordsAreLeftOut() {
        let fifty = Self.others.prefix(50).map { DictionaryEntry(term: $0) }
        XCTAssertNil(PromptVocabulary.exceededLimit(fifty + [DictionaryEntry(term: "  ")], for: .appleIntelligence))
        XCTAssertEqual(PromptVocabulary.exceededLimit(fifty + [DictionaryEntry(term: "Supabase")], for: .appleIntelligence), 50)
        XCTAssertNil(PromptVocabulary.exceededLimit(Self.others.map { DictionaryEntry(term: $0) }, for: .none))
        let few = request("<transcription>", Array(Self.others.prefix(50)))
        XCTAssertEqual(PromptBuilder.systemPrompt(for: PromptVocabulary.preview(few, by: .appleIntelligence)), PromptBuilder.systemPrompt(for: few))
        let many = PromptBuilder.systemPrompt(for: PromptVocabulary.preview(request("<transcription>", Self.others), by: .appleIntelligence))
        XCTAssertTrue(many.contains("like this): <up to 50 words of Vocabulary"))
        XCTAssertFalse(many.contains(Self.others[0]))
    }
}
