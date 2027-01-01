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

    private func system(_ body: [String: Any]) -> String {
        if let system = body["system"] as? String { return system }
        if let system = body["systemInstruction"] as? [String: [[String: String]]] { return system["parts"]?.first?["text"] ?? "" }
        return (body["messages"] as? [[String: String]])?.first?["content"] ?? ""
    }

    func testOtherProvidersAreToldTheSameUpTo300WordsAndTheClosest300Beyond() async throws {
        XCTAssertEqual(LLMProviderKind.allCases.filter { PromptVocabulary.limit(for: $0) != 300 }, [.appleIntelligence, .none])
        for wire in ["chat", "anthropic", "gemini"] {
            for count in [0, 1, 300, 301, 420] {
                let fixture = RefinerCompatibilityFixture(mode: .supported, wire: wire)
                defer { fixture.close() }
                let refiner: any Refiner = switch wire {
                case "anthropic": AnthropicRefiner(baseURL: fixture.url, model: "fixture", apiKey: "k", session: fixture.session)
                case "gemini": GeminiRefiner(baseURL: fixture.url, model: "fixture", apiKey: "k", session: fixture.session)
                default: fixture.chat()
                }
                let words = Array((count == 0 ? [] : Self.others.prefix(count - 1) + ["Supabase"]))
                let request = request("請把資料庫搬到 Super base", words)
                _ = try await refiner.refine(request)
                let sent = system(try XCTUnwrap(fixture.bodies.first)), names = named(sent)
                if count <= 300 {
                    XCTAssertEqual(sent, PromptBuilder.systemPrompt(for: request), "\(wire) \(count)")
                } else {
                    XCTAssertEqual(names.count, 300)
                    XCTAssertEqual(Set(names).count, 300)
                    XCTAssertEqual(names.first, "Supabase")
                    var few = request
                    few.dictionary = names.map { DictionaryEntry(term: $0) }
                    XCTAssertEqual(sent, PromptBuilder.systemPrompt(for: few), "The list stands where it always did")
                }
            }
        }
    }

    /// The prompt that is read while a person speaks cannot hold words that are chosen by what is said.
    func testAnOpenChoiceOfWordsIsNotPreparedWhilePeopleSpeak() async throws {
        let fixture = RefinerCompatibilityFixture(mode: .supported, loopback: true)
        defer { fixture.close() }
        for count in [300, 301] {
            let words = Array(Self.others.prefix(count)), before = fixture.bodies.count
            try await fixture.chat().prewarmPrompt(request("", words), backend: .lmStudio)
            _ = try await fixture.chat().refine(request("請開會", words))
            XCTAssertEqual(fixture.bodies.count, before + 2)
            let warm = system(fixture.bodies[before]), sent = system(fixture.bodies[before + 1])
            XCTAssertEqual(fixture.bodies[before]["max_tokens"] as? Int, 1)
            XCTAssertEqual(named(sent).count, 300)
            XCTAssertEqual(warm == sent, count == 300)
            XCTAssertEqual(named(warm).count, count == 300 ? 300 : 0)
            XCTAssertTrue(warm.hasPrefix(sent.components(separatedBy: "DICTIONARY (")[0]), "The rules are read only once")
        }
        #if os(macOS)
        for tool in [CLIRefiner.Tool.claudeCode, .codex] {
            for count in [300, 301] {
                let cli = TestScratch.directory.appendingPathComponent("glyvox-fake-cli-\(UUID().uuidString)")
                let seen = cli.appendingPathExtension("seen")
                defer { for url in [cli, seen] { try? FileManager.default.removeItem(at: url) } }
                try """
                #!/bin/sh
                { printf '%s\n' "$@"; cat * 2>/dev/null; } > '\(seen.path)'
                read line
                previous=""
                for arg in "$@"; do
                  if [ "$previous" = -o ]; then printf 'Done.' > "$arg"; fi
                  previous="$arg"
                done
                echo '{"type":"result","subtype":"success","is_error":false,"result":"Done."}'
                """.write(to: cli, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
                let words = Array(Self.others.prefix(count)), owner = UUID()
                let prepared = try await CLIRefiner(tool: tool, executable: cli.path, model: "gpt-6-astra")
                    .prepare(request("", words), backend: .unmanaged, owner: owner)
                XCTAssertEqual((prepared as? CLIRefiner)?.warmSystemPrompt.isEmpty, count > 300, "A process that starts without the speech would go unused")
                let result = try await prepared.refine(request("請開會", words))
                XCTAssertEqual(result.text, "Done.")
                let told = try String(contentsOf: seen, encoding: .utf8)
                XCTAssertEqual(words.filter { told.contains($0) }.count, 300, "\(tool) \(count)")
                await CLIRefiner.discardPrewarm(owner: owner)
            }
        }
        #endif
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
        for said in ["the understanding was clear", "we deal with Pakistan", "those are standing orders"] {
            found = try await names(said, ["Stan"])
            XCTAssertEqual(found, [], said)
        }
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
        sent = try await told(request, room: room((whole - tokens(said)) * 20 / 19 + 2))
        XCTAssertLessThan(named(sent.instructions).count, 26, "The answer needs its room too")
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
        XCTAssertEqual(PromptVocabulary.exceededLimit(Self.others.map { DictionaryEntry(term: $0) }, for: .claudeCode), 300)
        let few = request("<transcription>", Array(Self.others.prefix(50)))
        XCTAssertEqual(PromptBuilder.systemPrompt(for: PromptVocabulary.preview(few, by: .appleIntelligence)), PromptBuilder.systemPrompt(for: few))
        let many = PromptBuilder.systemPrompt(for: PromptVocabulary.preview(request("<transcription>", Self.others), by: .appleIntelligence))
        XCTAssertTrue(many.contains("like this): <up to 50 words of Vocabulary"))
        XCTAssertFalse(many.contains(Self.others[0]))
    }
}
