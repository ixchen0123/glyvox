import XCTest
@testable import GlyvoxCore

/// AD-404: text that is already in the chosen Chinese script is not converted a second time.
final class ChineseTextOutputTests: XCTestCase {
    private func written(_ text: String, _ script: ChineseScript = .traditional, keeping terms: [String] = []) -> String {
        ChineseScriptConverter.written(text, in: script, keeping: terms)
    }

    func testTraditionalSentencesKeepTheirOwnCharacters() {
        for text in ["范老師明天會來開會", "于小姐請假兩天", "涂先生的簽證過期了", "這家店採用干貝和鮑魚", "斗六車站前面見",
                     "占卜結果準不準", "誇張的是他沒有準備", "家具還沒送到", "他沉默了一陣子才回答", "沉默", "手機裡有三千張相片",
                     "走了五公里外加爬山", "房仲佣金談好了嗎", "制度需要檢討", "茶几買哪一個比較好", "幾個月沒見了"] {
            XCTAssertEqual(written(text), text)
        }
    }

    func testSimplifiedSentencesStillChange() {
        for (text, expected) in ["我后天去": "我後天去", "这里没有人": "這裡沒有人", "你几点到": "你幾點到", "干杯": "乾杯",
                                 "只有一只猫": "只有一隻貓", "头发太长": "頭髮太長", "发给我": "發給我", "范围太大": "範圍太大",
                                 "关于这件事": "關於這件事", "征求意见": "徵求意見", "采购清单": "採購清單", "很沉重": "很沉重"] {
            XCTAssertEqual(written(text), expected)
        }
    }

    /// One character that only Simplified writes converts its sentence; a leftover that both write
    /// is changed as well, and neither says anything about the next sentence.
    func testMixedTextIsJudgedSentenceBySentence() {
        for (text, expected) in ["这个后面還有嗎": "這個後面還有嗎", "這個后面還有嗎": "這個後面還有嗎", "關于預算的問題": "關於預算的問題",
                                 "測試范圍不清楚": "測試範圍不清楚", "他說里面沒有電": "他說裡面沒有電", "我們几點出發": "我們幾點出發",
                                 "范老師說可以。这个范围太大！": "范老師說可以。這個範圍太大！",
                                 "这个范围太大\n范老師說可以": "這個範圍太大\n范老師說可以"] {
            XCTAssertEqual(written(text), expected)
        }
    }

    func testVocabularyKeepsASpellingWrittenInTheChosenScript() {
        // Nothing in these sentences shows their script, so only Vocabulary can tell.
        XCTAssertEqual(written("后小姐到了"), "後小姐到了")
        XCTAssertEqual(written("后小姐到了", keeping: ["后小姐"]), "后小姐到了")
        XCTAssertEqual(written("我问过林志杰后天的事", keeping: ["林志杰"]), "我問過林志杰後天的事")
        XCTAssertEqual(written("我问过wi-fi范先生", keeping: ["Wi-Fi范"]), "我問過wi-fi范先生")
        // Written in the other script, it changes with the sentence as it always did.
        XCTAssertEqual(written("张伟来了", keeping: ["张伟"]), "張偉來了")
        // One character is part of too many words, as in Vocabulary itself.
        XCTAssertEqual(written("后天见", keeping: ["后"]), "後天見")
        XCTAssertEqual(written("李乾来了", .simplified, keeping: ["李乾"]), "李乾来了")
    }

    func testVocabularyStillHasTheLastWord() {
        let entries = [DictionaryEntry(term: "后小姐", aliases: ["侯小姐"]), DictionaryEntry(term: "张伟", aliases: ["章偉"])]
        func final(_ text: String) -> String {
            DictionaryPostProcessor.apply(written(text, keeping: DictionaryPostProcessor.vocabulary(entries)), entries: entries)
        }
        XCTAssertEqual(final("侯小姐到了，后小姐也到了"), "后小姐到了，后小姐也到了")
        XCTAssertEqual(final("章偉到了"), "张伟到了", "A replaced word is written exactly as in Vocabulary")
        XCTAssertEqual(final("张伟到了"), "張偉到了")
    }

    func testSimplifiedKeepsTheWordsItWritesItself() {
        for (text, expected) in ["乾隆年间的瓷器": "乾隆年间的瓷器", "哪吒闹海": "哪吒闹海", "去大阪旅游": "去大阪旅游", "俱乐部活动": "俱乐部活动",
                                 "他学过摔跤": "他学过摔跤", "瞭望塔": "瞭望塔", "心灵的慰藉": "心灵的慰藉", "乾淨的俱樂部": "干净的俱乐部",
                                 "衣服晾乾了": "衣服晾干了", "藉口很多": "借口很多", "瞭解情況": "了解情况", "戶外傢俱": "户外家具"] {
            XCTAssertEqual(written(text, .simplified), expected)
        }
    }

    func testOtherTextIsLeftAlone() {
        for text in ["hello world", "参列者の数が多すぎて、全員が国境に参加した。", ""] {
            XCTAssertEqual(written(text), text)
            XCTAssertEqual(written(text, .simplified), text)
        }
        XCTAssertEqual(written("我们", .auto), "我们")
        XCTAssertEqual(written("這個 bug 修好了😀……还没"), "這個 bug 修好了😀……還沒")
        // Comparisons still fold both scripts completely.
        XCTAssertEqual(ChineseScriptConverter.convert("范老師", to: .traditional), "範老師")
    }

    func testLiveTextAndTimedTurnsUseIt() {
        let hints = TranscriptionHints(language: "zh", vocabulary: ["后小姐"], chineseScript: .traditional)
        XCTAssertEqual(ModelSpeechPreview.display(" 后小姐后天来 ", hints: hints), "后小姐後天來")

        var configuration = MediaConfiguration(identifySpeakers: false, localModel: .senseVoiceMultilingual)
        configuration.chineseScript = .traditional
        var document = TranscriptDocument(recordingID: "fixture", title: "Script", configuration: configuration)
        document.words = ["范老師說可以", "后小姐后天来"].enumerated().map { .init(start: Double($0 * 5), end: Double($0 * 5 + 1), text: $1) }
        var vocabulary = TranscriptVocabulary([DictionaryEntry(term: "后小姐")])
        for _ in 0..<2 { document.rebuildTurns(vocabulary: &vocabulary) }
        XCTAssertEqual(document.turns.map(\.text), ["范老師說可以", "后小姐後天來"])
        XCTAssertNil(document.turns[0].editedText)
        XCTAssertEqual(document.turns.map(\.originalText), ["范老師說可以", "后小姐后天来"])
    }

    /// All turns go through Vocabulary together (AD-482), and each comes out as it would alone.
    func testTurnsTogetherAreWrittenAsEachAlone() {
        let parts = ["glivox", "Glyvox", "GLYVOX ", "后小姐", "後小姐", "后天来", "范老師說", "范围很大", "「", "」", "。", "，", " ", "\n", "", "e\u{301}", "\u{301}",
                     "👩‍👩‍👧", "🇹", "🇼", "글리복스", "글리복스를", "トヨタ", "とよた", "new", "york", "New York", "C#", ".NET", "3.5", "台北101", "ß", "SS", "İ"]
        let entries = [DictionaryEntry(term: "Glyvox", aliases: ["glivox", "글리복스", "格力佛斯"]), DictionaryEntry(term: "后小姐", aliases: ["後天"]),
                       DictionaryEntry(term: "范围"), DictionaryEntry(term: "TOYOTA", aliases: ["とよた", "トヨタ"]),
                       DictionaryEntry(term: "New York", aliases: ["new york"]), DictionaryEntry(term: "é", aliases: ["ss"]),
                       DictionaryEntry(term: "", aliases: ["york"]), DictionaryEntry(term: "台北", aliases: ["101"], caseSensitive: true)]
        var random = SequenceGenerator(seed: 482), changed = 0
        for round in 0..<300 {
            let chosen = entries.filter { _ in Bool.random(using: &random) }
            // A turn or an entry that holds the mark itself goes the slow way.
            let marked = round % 10 == 0 ? [DictionaryEntry(term: "a\0b", aliases: ["york\0new"])] : []
            let texts = (0..<Int.random(in: 0...8, using: &random)).map { _ in
                (0..<Int.random(in: 0...5, using: &random)).map { _ in parts.randomElement(using: &random)! }.joined()
            } + (round % 15 == 0 ? ["new\0york"] : [])
            let all = chosen + marked
            for script in [nil, ChineseScript.traditional, .simplified] {
                var vocabulary = TranscriptVocabulary(all)
                let alone = texts.map { text in
                    DictionaryPostProcessor.apply(script.map { ChineseScriptConverter.written(text, in: $0, keeping: DictionaryPostProcessor.vocabulary(all)) } ?? text, entries: all)
                }
                // The second time with a turn that changed, as the next window brings it.
                XCTAssertEqual(vocabulary.apply(to: Array(texts.dropLast()), script: script).map(scalars), alone.dropLast().map(scalars), "\(texts)")
                XCTAssertEqual(vocabulary.apply(to: texts, script: script).map(scalars), alone.map(scalars), "\(texts)")
                changed += zip(texts, alone).filter { $0 != $1 }.count
            }
        }
        XCTAssertGreaterThan(changed, 500)
    }

    private func scalars(_ text: String) -> [UInt32] { text.unicodeScalars.map(\.value) }
}
