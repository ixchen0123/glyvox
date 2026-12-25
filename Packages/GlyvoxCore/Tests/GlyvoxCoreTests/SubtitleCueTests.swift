import XCTest
@testable import GlyvoxCore

final class SubtitleCueTests: XCTestCase {
    private func document(_ words: [TranscriptWord]) -> TranscriptDocument {
        var document = TranscriptDocument(recordingID: "fixture", title: "Subtitles", configuration: .init())
        document.words = words
        document.rebuildTurns()
        return document
    }

    private func segment(_ text: String, _ start: Double, _ end: Double, pauses: [(Double, Double)]? = nil, speaker: String? = nil) -> TranscriptWord {
        .init(start: start, end: end, text: text, speaker: speaker, timing: .segment,
              pauses: pauses?.map { .init(start: $0.0, end: $0.1) })
    }

    /// Cues must increase, never overlap, stay inside the turns and keep every visible character in order.
    @discardableResult
    private func check(_ document: TranscriptDocument, maximumSeconds: Double = 7.5, file: StaticString = #filePath, line: UInt = #line) -> [SubtitleCue] {
        let cues = SubtitleCues.make(document)
        var end = 0
        for cue in cues {
            XCTAssertGreaterThanOrEqual(cue.start, end, cue.text, file: file, line: line)
            XCTAssertGreaterThan(cue.end, cue.start, cue.text, file: file, line: line)
            XCTAssertLessThanOrEqual(Double(cue.end - cue.start) / 1000, maximumSeconds, cue.text, file: file, line: line)
            XCTAssertLessThanOrEqual(cue.text.reduce(0) { $0 + SubtitleText.width($1) }, SubtitleText.maximumWidth, cue.text, file: file, line: line)
            XCTAssertEqual(cue.text, cue.text.trimmingCharacters(in: .whitespacesAndNewlines), file: file, line: line)
            end = cue.end
        }
        let visible = { (text: String) in text.filter { !$0.isWhitespace } }
        if Set(document.turns.map(\.speaker)).count < 2 {
            XCTAssertEqual(visible(cues.map(\.text).joined()), visible(document.turns.map(\.text).joined()), file: file, line: line)
        }
        if let first = document.turns.map(\.start).min(), let last = document.turns.map(\.end).max(), let cue = cues.first {
            XCTAssertGreaterThanOrEqual(Double(cue.start), (first * 1000).rounded(), file: file, line: line)
            XCTAssertLessThanOrEqual(Double(end), max((last * 1000).rounded(), (first * 1000).rounded() + 1), file: file, line: line)
        }
        return cues
    }

    func testALongTurnBecomesShortCuesInEveryScript() {
        let english = "Good morning everyone, and thanks for joining the call. We grew 3.5 percent to 12,500 users, according to Dr. Chen. "
            + "The design team finished the new onboarding screens last Friday, and engineering will begin the integration work on Monday."
        let chinese = "大家早安，我們今天要討論第三季的產品規劃。首先請看一下目前的進度，登入功能已經完成了。不過付款流程還有兩個問題需要處理，使用者不知道發生了什麼事。"
        let mixed = "我們用 React 重寫了整個 dashboard，載入時間從 3.5 秒降到 1.2 秒。接下來要處理的是 API 的 rate limit，昨天有三個客戶回報 login 失敗。"
        let japanese = "おはようございます、今日の会議を始めます。まず、先週の売り上げについて報告します。大阪の店舗では少し減っているので、原因を調べる必要があります。"
        let korean = "안녕하세요, 오늘 회의를 시작하겠습니다. 먼저 지난주 매출에 대해 말씀드리겠습니다. 부산 매장은 조금 줄었기 때문에 원인을 확인해야 합니다."
        for (text, seconds) in [(english, 22.0), (chinese, 22), (mixed, 22), (japanese, 20), (korean, 17)] {
            let cues = check(document([segment(text, 10, 10 + seconds)]))
            XCTAssertGreaterThanOrEqual(cues.count, 3, text)
            // Cuts fall on punctuation where there is enough of it.
            for cue in cues { XCTAssertTrue(",.，。、".contains(cue.text.last!), cue.text) }
        }
        let cues = check(document([segment(english, 0, 22)])).map(\.text)
        XCTAssertTrue(cues.contains { $0.contains("3.5 percent") })
        XCTAssertTrue(cues.contains { $0.contains("12,500") })
        XCTAssertTrue(cues.contains { $0.contains("Dr. Chen") })
    }

    func testTextWithoutPunctuationIsCutBetweenWords() {
        let chinese = String(repeating: "我們今天要討論第三季的產品規劃還有目前的進度", count: 4)
        let japanese = String(repeating: "今日の会議では先週の売り上げについて報告します", count: 4)
        let korean = String(repeating: "오늘 회의에서 지난주 매출에 대해 말씀드리겠습니다 ", count: 4)
        let english = String(repeating: "we will talk about the plan for the next quarter and the open questions ", count: 5)
        for text in [chinese, japanese, korean, english] { XCTAssertGreaterThanOrEqual(check(document([segment(text, 0, 24)])).count, 4) }
        let words = Set(english.split(separator: " ").map(String.init))
        for cue in check(document([segment(english, 0, 24)])) {
            XCTAssertTrue(cue.text.split(separator: " ").allSatisfy { words.contains(String($0)) }, cue.text)
        }
        // No punctuation and no spaces, spoken slowly: still no cue over seven seconds.
        check(document([segment("嗯這個問題我想一下然後再回答你", 0, 28)]))
    }

    func testNumbersWordsGraphemesAndPunctuationStayWhole() {
        let family = "👩‍👩‍👧‍👦", flag = "🇹🇼", accent = "e\u{301}"
        let text = Array("版本3.5和１，０００元在10:30開始\(family)\(flag)「好」caf\(accent) don't U.S. ok")
        let breaks = SubtitleText.breaks(in: text)
        for (index, kind) in breaks.enumerated() where kind != nil {
            let before = text[index - 1], next = text[index]
            XCTAssertFalse(before.isNumber && next.isNumber)
            XCTAssertFalse(".,:，".contains(next) || before == "「" || next == "」", "\(before)|\(next)")
            XCTAssertFalse(before.isASCII && before.isLetter && next.isLetter && next.isASCII, "\(before)|\(next)")
        }
        XCTAssertNil(breaks[text.firstIndex(of: ".")! + 1], "3.5 stays whole")
        XCTAssertNil(breaks[text.firstIndex(of: "，")! + 1], "１，０００ stays whole")
        XCTAssertNil(breaks[text.firstIndex(of: ":")! + 1], "10:30 stays whole")
        let long = document([segment(String(repeating: "\(family)\(flag)\(accent)很好", count: 20), 0, 20)])
        let parts = Set("\(family)\(flag)\(accent)很好")
        for cue in check(long) { XCTAssertTrue(cue.text.allSatisfy(parts.contains), cue.text) }
        // A single word over the limit is never cut.
        let address = "https://example.com/" + String(repeating: "a", count: 120)
        XCTAssertEqual(SubtitleCues.make(document([segment(address, 0, 5)])).map(\.text), [address])
    }

    func testNativeWordTimesSetTheCuts() throws {
        // One turn with 1.4 seconds of silence after its first sentence.
        let words: [TranscriptWord] = [
            .init(start: 1.0, end: 1.4, text: "We"), .init(start: 1.4, end: 1.9, text: " agreed"), .init(start: 1.9, end: 2.6, text: " yesterday."),
            .init(start: 4.0, end: 4.3, text: " Now"), .init(start: 4.3, end: 4.6, text: " the"), .init(start: 4.6, end: 5.2, text: " budget"),
            .init(start: 5.2, end: 5.9, text: " review.")
        ]
        let cues = check(document(words))
        XCTAssertEqual(cues.map(\.text), ["We agreed yesterday.", "Now the budget review."])
        XCTAssertEqual(cues.map(\.start), [1000, 4000])
        XCTAssertEqual(cues.map(\.end), [2600, 5900])
    }

    func testSegmentTimesSkipThePausesAndEndSentencesOnThem() throws {
        let text = "我們先看進度。付款流程還有兩個問題需要處理。謝謝大家。"
        // Speech from 10.4 to 12, 13.2 to 16.4 and 17.6 to 18.8.
        let pauses = [(10.0, 10.4), (12.0, 13.2), (16.4, 17.6), (18.8, 20.0)]
        let cues = check(document([segment(text, 10, 20, pauses: pauses)]))
        XCTAssertEqual(cues.map(\.text), ["我們先看進度。", "付款流程還有兩個問題需要處理。", "謝謝大家。"])
        XCTAssertEqual(cues.map(\.start), [10_400, 13_200, 17_600])
        XCTAssertEqual(cues.map(\.end), [12_000, 16_400, 18_800])
        // Documents saved before pauses were measured share the window in proportion.
        let old = check(document([segment(text, 10, 20)]))
        XCTAssertEqual(old.map(\.text), cues.map(\.text))
        XCTAssertEqual(old.first?.start, 10_000)
        XCTAssertEqual(old.last?.end, 20_000)
    }

    func testEditedAndConvertedTextKeepsTheWordTimes() throws {
        let texts = ["这个", "项目", "的", "数据。", "头发", "很长。"]
        let starts = [0.0, 0.5, 1.0, 1.2, 2.6, 3.2]
        var timed = document(zip(texts, starts).map { .init(start: $1, end: $1 + 0.5, text: $0) })
        timed.turns[0].editedText = "這個項目的數據。頭髮很長。"
        var cues = check(timed)
        XCTAssertEqual(cues.map(\.text), ["這個項目的數據。", "頭髮很長。"])
        XCTAssertEqual(cues.map(\.start), [0, 2600])
        XCTAssertEqual(cues.map(\.end), [1700, 3700])

        // Words added to the first sentence leave the second one's times alone.
        timed.turns[0].editedText = "這個新的大項目的數據。头发很长。"
        cues = check(timed)
        XCTAssertEqual(cues.last, .init(start: 2600, end: 3700, speaker: nil, text: "头发很长。"))
        // Two replaced names leave the sentences between them alone, also in another script (AD-394).
        let pieces = ["请格利福斯", "看这个项目的数据。", "头发很长也很好看。", "再告诉陈小明。"]
        var named = document(zip(pieces, [0.0, 2.5, 5, 7.5]).map { .init(start: $1, end: $1 + 1.5, text: $0) })
        named.turns[0].editedText = "請Glyvox看這個項目的數據。頭髮很長也很好看。再告訴Anna。"
        cues = check(named)
        XCTAssertEqual(cues.first { $0.text.hasPrefix("頭髮") }?.start, 5000)
        XCTAssertEqual(cues.first { $0.text.hasPrefix("頭髮") }?.end, 6500)
        XCTAssertEqual(cues.last?.start, 7500)
        // Replaced, shortened and emptied text stays inside the turn.
        for edited in ["Completely different words, in another language. And a second sentence.", "好", "  \n "] {
            timed.turns[0].editedText = edited
            XCTAssertEqual(check(timed).isEmpty, edited.allSatisfy(\.isWhitespace))
        }
        // The original export ignores the edit.
        let original = String(decoding: try TranscriptExport.data(timed, format: .srt, original: true), as: UTF8.self)
        XCTAssertTrue(original.contains("1\n00:00:00,000 --> 00:00:01,700\n这个项目的数据。\n\n2\n00:00:02,600 --> 00:00:03,700\n头发很长。\n\n"), original)
    }

    func testSpeakersStayOnEveryCueAndOverlappingTurnsDoNotOverlap() throws {
        let long = "First we look at the plan for the next quarter. Then we talk about the budget and the open questions."
        var talk = document([
            segment(long, 0, 12, speaker: "1"), segment("Yes, I agree with that.", 5, 7, speaker: "2"),
            segment("One more thing.", 11.9, 13, speaker: "2"), segment("Sure.", 11.95, 13, speaker: "1")
        ])
        talk.speakerNames = ["1": "Alex"]
        let cues = check(talk)
        XCTAssertEqual(Set(cues.map(\.speaker)), ["1", "2"])
        let vtt = String(decoding: try TranscriptExport.data(talk, format: .vtt), as: UTF8.self)
        let blocks = vtt.components(separatedBy: "\n\n").dropFirst().filter { !$0.isEmpty }
        XCTAssertEqual(blocks.count, cues.count)
        XCTAssertTrue(blocks.allSatisfy { $0.contains("\nAlex: ") || $0.contains("\n\(TranscriptDocument.defaultSpeakerName("2")): ") }, vtt)
        // Identical and zero-length turns still give separate, readable cues.
        check(document([segment("一", 3, 3, speaker: "1"), segment("二", 3, 3, speaker: "2"), segment("三", 3, 4, speaker: "1")]).self, maximumSeconds: 1.1)
    }

    func testVeryShortTurnsAndTheOtherFormatsStayAsTheyWere() throws {
        XCTAssertEqual(check(document([segment("好。", 4, 4.05)])), [.init(start: 4000, end: 4050, speaker: nil, text: "好。")])
        XCTAssertTrue(check(document([])).isEmpty)
        XCTAssertTrue(check(document([segment("   ", 0, 1)])).isEmpty)

        let text = "We start now. Then we go on with the second part of the meeting."
        let measured = document([segment(text, 0, 9, pauses: [(2, 3)])])
        var plain = measured
        plain.words[0].pauses = nil
        XCTAssertEqual(measured.turns, plain.turns)
        for format in [TranscriptExport.Format.txt, .json] {
            XCTAssertEqual(try TranscriptExport.data(measured, format: format), try TranscriptExport.data(plain, format: format), format.rawValue)
        }
        XCTAssertNotEqual(try TranscriptExport.data(measured, format: .srt), try TranscriptExport.data(plain, format: .srt))

        // Saved documents keep the pauses; earlier ones decode without them.
        let stored = try JSONEncoder().encode(measured.words)
        XCTAssertEqual(try JSONDecoder().decode([TranscriptWord].self, from: stored), measured.words)
        let old = Data(#"[{"start":0,"end":9,"text":"We start now.","overlapping":false,"timing":"segment"}]"#.utf8)
        let decoded = try JSONDecoder().decode([TranscriptWord].self, from: old)
        XCTAssertNil(decoded[0].pauses)
        check(document(decoded), maximumSeconds: 9)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(plain.words), as: UTF8.self).contains("pauses"))
    }

    func testPausesFollowTheRecordingsOwnLevels() {
        func signal(_ parts: [(seconds: Double, level: Float)]) -> [Float] {
            var generator = SystemRandomNumberGenerator()
            return parts.flatMap { part in (0..<Int(part.seconds * 16_000)).map { _ in Float.random(in: -1...1, using: &generator) * part.level } }
        }
        for (speech, room) in [(Float(0.2), Float(0.0005)), (0.2, 0.01), (0.02, 0)] {
            let pauses = TranscriptPause.find(in: signal([(0.5, room), (2, speech), (0.8, room), (1, speech), (0.1, room), (1, speech), (0.4, room)]), offset: 100)
            XCTAssertEqual(pauses.count, 3, "\(speech) \(room)")
            for (pause, expected) in zip(pauses, [(100.0, 100.5), (102.5, 103.3), (105.4, 105.8)]) {
                XCTAssertEqual(pause.start, expected.0, accuracy: 0.03)
                XCTAssertEqual(pause.end, expected.1, accuracy: 0.03)
            }
        }
        XCTAssertEqual(TranscriptPause.find(in: signal([(3, 0.1)]), offset: 0), [], "Steady sound has no pause")
        XCTAssertEqual(TranscriptPause.find(in: [], offset: 0), [])
        XCTAssertEqual(TranscriptPause.find(in: [0.1, 0.2], offset: 0), [])
    }
}
