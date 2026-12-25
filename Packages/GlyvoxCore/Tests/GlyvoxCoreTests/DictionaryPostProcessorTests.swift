import XCTest
@testable import GlyvoxCore

final class DictionaryPostProcessorTests: XCTestCase {
    /// Canonical terms, longer aliases, literal replacement text, word boundaries, casing, CJK aliases and the vocabulary the prompt receives.
    func testAliasReplacementRulesAndVocabularyLines() {
        // CanonicalTermContainingItsAliasIsNotExpandedAgain
        do {
            let latin = [DictionaryEntry(term: "Acme Studio", aliases: ["Acme"])]
            XCTAssertEqual(DictionaryPostProcessor.apply("Acme Studio and Acme", entries: latin), "Acme Studio and Acme Studio")
            let cjk = [DictionaryEntry(term: "長谷川", aliases: ["長谷"])]
            XCTAssertEqual(DictionaryPostProcessor.apply("長谷川和長谷", entries: cjk), "長谷川和長谷川")
        }
        // LongerAliasWinsAndReplacementIsNotProcessedAgain
        do {
            let entries = [DictionaryEntry(term: "Acme Studio", aliases: ["Acme", "Acme Corporation"])]
            XCTAssertEqual(DictionaryPostProcessor.apply("Acme Corporation and Acme", entries: entries), "Acme Studio and Acme Studio")
        }
        // LiteralReplacementCharactersAndMixedScriptCaseArePreserved
        do {
            let entries = [DictionaryEntry(term: "$1 \\ final", aliases: ["alias", "中文Test"])]
            XCTAssertEqual(DictionaryPostProcessor.apply("alias 中文Test 中文test", entries: entries), "$1 \\ final $1 \\ final 中文test")
        }
        // LatinAliasReplacedOnWordBoundary
        do {
            let entries = [DictionaryEntry(term: "Floze", aliases: ["flows", "flow's"])]
            XCTAssertEqual(DictionaryPostProcessor.apply("open flows now", entries: entries), "open Floze now")
            XCTAssertEqual(DictionaryPostProcessor.apply("workflows", entries: entries), "workflows")
        }
        // TermCasingIsFixed
        do {
            let entries = [DictionaryEntry(term: "Floze")]
            XCTAssertEqual(DictionaryPostProcessor.apply("I use floze daily", entries: entries), "I use Floze daily")
        }
        // CaseSensitiveEntryLeavesOtherCasing
        do {
            let entries = [DictionaryEntry(term: "iOS", aliases: ["IOS"], caseSensitive: true)]
            XCTAssertEqual(DictionaryPostProcessor.apply("IOS and ios", entries: entries), "iOS and ios")
        }
        // CJKAliasLiteralReplacement
        do {
            let entries = [DictionaryEntry(term: "浮洛茲", aliases: ["浮落資", "福洛斯"])]
            XCTAssertEqual(DictionaryPostProcessor.apply("今天用浮落資寫故事", entries: entries), "今天用浮洛茲寫故事")
        }
        // SingleCJKCharacterAliasIsIgnored
        do {
            let entries = [DictionaryEntry(term: "陳", aliases: ["成"])]
            XCTAssertEqual(DictionaryPostProcessor.apply("完成了", entries: entries), "完成了")
        }
        // VocabularyOnly: the prompt gets preferred spellings, never aliases (p20)
        do {
            let entries = [DictionaryEntry(term: "Printage", aliases: ["print age"])]
            XCTAssertEqual(DictionaryPostProcessor.vocabulary(entries), ["Printage"])
            let prompt = PromptBuilder.systemPrompt(for: RefineRequest(
                transcript: "", profile: RefinementProfile.defaults[0], context: .empty, family: .general, dictionary: entries))
            XCTAssertTrue(prompt.contains("Printage"))
            XCTAssertFalse(prompt.contains("print age"))
            XCTAssertEqual(DictionaryPostProcessor.apply("open print age now", entries: entries), "open Printage now")
        }
    }

    private func replaced(_ text: String, _ entries: [DictionaryEntry]) -> String {
        let result = DictionaryPostProcessor.apply(text, entries: entries)
        XCTAssertEqual(DictionaryPostProcessor.apply(text, entries: entries.reversed()), result, "The order of the list changed “\(text)”")
        return result
    }

    /// AD-393: entries were applied one after another, so each could change what another had written or protected.
    func testOneEntryNeverChangesAnothersWords() {
        let cloud = [DictionaryEntry(term: "Claude", aliases: ["cloud"]), DictionaryEntry(term: "Google Cloud Run")]
        XCTAssertEqual(replaced("Deploy it on google cloud run, not on cloud.", cloud), "Deploy it on Google Cloud Run, not on Claude.")
        let names = [DictionaryEntry(term: "王曉明", aliases: ["王小明"]), DictionaryEntry(term: "王小明設計")]
        XCTAssertEqual(replaced("這是王小明設計的，王小明說。", names), "這是王小明設計的，王曉明說。")

        // The longest wins wherever it starts, also over a preferred spelling within it.
        let overlapping = [DictionaryEntry(term: "Mine", aliases: ["my Google"]), DictionaryEntry(term: "Google Cloud Run")]
        XCTAssertEqual(replaced("my Google Cloud Run", overlapping), "my Google Cloud Run")
        let within = [DictionaryEntry(term: "Claude Code", aliases: ["cloud code"]), DictionaryEntry(term: "Cloud")]
        XCTAssertEqual(replaced("cloud code in the cloud", within), "Claude Code in the Cloud")

        // What was replaced is not replaced again.
        let chain = [DictionaryEntry(term: "Beta", aliases: ["alpha"]), DictionaryEntry(term: "Gamma", aliases: ["beta test", "Beta one"])]
        XCTAssertEqual(replaced("alpha one, alpha test", chain), "Beta one, Beta test")
    }

    func testEntriesThatClaimTheSameWords() {
        // The same alias twice: the earlier entry.
        let kay = DictionaryEntry(term: "Kay", aliases: ["kei"]), kei = DictionaryEntry(term: "Quay", aliases: ["Kei"])
        XCTAssertEqual(DictionaryPostProcessor.apply("kei", entries: [kay, kei]), "Kay")
        XCTAssertEqual(DictionaryPostProcessor.apply("kei", entries: [kei, kay]), "Quay")
        // One entry's alias is another's preferred spelling, which stays.
        XCTAssertEqual(replaced("cloud", [DictionaryEntry(term: "Claude", aliases: ["cloud"]), DictionaryEntry(term: "Cloud")]), "Cloud")
        // Case-sensitive and other entries side by side.
        let mixed = [DictionaryEntry(term: "IT", caseSensitive: true), DictionaryEntry(term: "Italy", aliases: ["it"]),
                     DictionaryEntry(term: "iOS", aliases: ["IOS"], caseSensitive: true), DictionaryEntry(term: "Ios Island", aliases: ["ios"])]
        XCTAssertEqual(replaced("IT, it, It, IOS, ios, iOS", mixed), "IT, Italy, Italy, iOS, Ios Island, iOS")
    }

    /// Scripts written with spaces were matched letter by letter, inside words and in one case only.
    func testScriptsWrittenWithSpacesMatchWholeWordsInAnyCase() {
        for (term, alias, text, expected) in [
            ("Рим", "рим", "примерно так, рим и РИМ", "примерно так, Рим и Рим"),
            ("Glyvox", "глювокс", "Глювокс работает, глювокс.", "Glyvox работает, Glyvox."),
            ("Glyvox", "γλύβοξ", "Γλύβοξ, ΓΛΎΒΟΞ, γλύβοξα", "Glyvox, Glyvox, γλύβοξα"),
            ("Νίκος Α.", "νίκος", "ΝΊΚΟΣ και Νίκος", "Νίκος Α. και Νίκος Α."),
            ("سلمى", "سلمي", "قالت سلمي إن سلميات", "قالت سلمى إن سلميات"),
            ("राम", "रम", "रम ने कहा, गरम रमन", "राम ने कहा, गरम रमन"),
            ("Huế", "huệ", "Huệ và thuệ, HUỆ", "Huế và thuệ, Huế"),
            ("Huế", "huệ", "Huệ".decomposedStringWithCanonicalMapping, "Huế"),
        ] {
            XCTAssertEqual(replaced(text, [DictionaryEntry(term: term, aliases: [alias])]), expected)
        }
        let exact = [DictionaryEntry(term: "Рим", aliases: ["рим"], caseSensitive: true)]
        XCTAssertEqual(replaced("рим РИМ", exact), "Рим РИМ")
    }

    /// Korean attaches particles, so only the start of a word is checked and a longer word that
    /// begins with the alias still changes.
    func testKoreanChecksOnlyTheStartOfAWord() {
        let seoul = [DictionaryEntry(term: "Seoul", aliases: ["서울"])]
        XCTAssertEqual(replaced("서울에서, 남서울 서울", seoul), "Seoul에서, 남서울 Seoul")
        XCTAssertEqual(replaced("서울대학교와 서울", seoul), "Seoul대학교와 Seoul")
        XCTAssertEqual(replaced("서울대학교와 서울", seoul + [DictionaryEntry(term: "서울대학교")]), "서울대학교와 Seoul")
    }

    func testScriptsWrittenWithoutSpacesStillMatchLiterally() {
        for (term, alias, text, expected) in [
            ("สมชาย", "สมชัย", "คุณสมชัยมาแล้ว", "คุณสมชายมาแล้ว"),
            ("グリボックス", "栗ボックス", "この栗ボックスを開く", "このグリボックスを開く"),
            ("浮洛茲", "浮落資", "用浮落資寫", "用浮洛茲寫"),
        ] {
            XCTAssertEqual(replaced(text, [DictionaryEntry(term: term, aliases: [alias])]), expected)
        }
        for alias in ["成", " 成 ", "あ", "성"] { XCTAssertTrue(DictionaryPostProcessor.isTooShort(alias), alias) }
        for alias in ["", "a", "я", "完成", "+"] { XCTAssertFalse(DictionaryPostProcessor.isTooShort(alias), alias) }
        XCTAssertEqual(replaced("성공", [DictionaryEntry(term: "송", aliases: ["성"])]), "성공")
    }

    /// Chinese and Japanese put no space around a name in another script, and Korean attaches
    /// particles to it, so vocabulary did nothing there.
    func testANameNeedsNoSpaceBesideChineseJapaneseOrKorean() {
        let entries = [DictionaryEntry(term: "Glyvox", aliases: ["glivox", "глювокс"]), DictionaryEntry(term: "C++", aliases: ["c plus plus"])]
        for (text, expected) in [
            ("打開glivox看看，用c plus plus寫", "打開Glyvox看看，用C++寫"), ("glivoxを開く", "Glyvoxを開く"), ("เปิดglivoxแล้ว", "เปิดGlyvoxแล้ว"),
            ("glivox를 열어, 새glivox에서", "Glyvox를 열어, 새Glyvox에서"), ("用глювокс寫", "用Glyvox寫"),
            // Letters and numbers of its own kind still belong to the word.
            ("myglivox看, glivox2號, 第3glivox", "myglivox看, glivox2號, 第3glivox"),
        ] {
            XCTAssertEqual(replaced(text, entries), expected)
        }
    }

    func testSignsAtTheEdgeOfASpelling() {
        let entries = [DictionaryEntry(term: "C++", aliases: ["c plus plus"]), DictionaryEntry(term: ".NET", aliases: ["dot net"]),
                       DictionaryEntry(term: "@glyvox", aliases: ["at glyvox"]), DictionaryEntry(term: "🙂", aliases: ["smiley"])]
        XCTAssertEqual(replaced("c plus plus, c++17, asp.net, dot net, at glyvox, a smiley🙂", entries),
                       "C++, C++17, asp.net, .NET, @glyvox, a 🙂🙂")
        XCTAssertEqual(replaced("Line one\r\nwith dot net\r\n", entries), "Line one\r\nwith .NET\r\n")
    }

    /// 500 entries over about two hours of speech, where each entry used to read the whole text again.
    func testALargeVocabularyIsFastOnALongTranscript() {
        let entries = (0..<500).map { DictionaryEntry(term: "Term\($0)", aliases: ["alias \($0)", "誤聽\($0)號", "термин\($0)"]) }
        let sentence = "We talked about alias 7 and 誤聽42號 again, then термин499 came up in the meeting. "
        let expected = "We talked about Term7 and Term42 again, then Term499 came up in the meeting. "
        let text = String(repeating: sentence, count: 1_500)
        let started = ContinuousClock.now
        XCTAssertEqual(DictionaryPostProcessor.apply(text, entries: entries), String(repeating: expected, count: 1_500))
        // Well under a second in a Release build; the limit leaves room for a slow Debug machine.
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(20))
    }

    func testChineseScriptConversionKeepsJapaneseKanji() {
        // ChineseScriptConversion
        do {
            XCTAssertEqual(ChineseScriptConverter.convert("我们今天要讨论三件事", to: .traditional), "我們今天要討論三件事")
            XCTAssertEqual(ChineseScriptConverter.convert("軟體測試", to: .simplified), "软体测试")
            XCTAssertEqual(ChineseScriptConverter.convert("hello world", to: .traditional), "hello world")
            XCTAssertEqual(ChineseScriptConverter.convert("我们", to: .auto), "我们")
        }
        // JapaneseTextKeepsItsKanji
        // AD-083: Japanese kanji are not Simplified Chinese. With the default
        // Traditional script, ICU rewrote 国 as 國 in 59% of FLEURS Japanese sentences.
        do {
            for text in ["参列者の数が多すぎて、全員が国境に参加した。", "パリジャンは横柄で失礼だ", "ｶﾀｶﾅの国", "ㇰの学校"] {
                XCTAssertEqual(ChineseScriptConverter.convert(text, to: .traditional), text)
                XCTAssertEqual(ChineseScriptConverter.convert(text, to: .simplified), text)
            }
            // The katakana middle dot also separates Chinese names, so it still converts.
            XCTAssertEqual(ChineseScriptConverter.convert("马丁・路德说过这个", to: .traditional), "馬丁・路德說過這個")
            // Korean Hangul and mixed Chinese-English are unaffected.
            XCTAssertEqual(ChineseScriptConverter.convert("국가 国家", to: .traditional), "국가 國家")
            XCTAssertEqual(ChineseScriptConverter.convert("这个 bug 修好了", to: .traditional), "這個 bug 修好了")
        }
    }

    func testWhisperPromptCarriesOnlyTheChineseScriptHint() {
        // WhisperPromptLeadsWithScriptHint
        do {
            let hints = TranscriptionHints(language: "zh", vocabulary: ["Floze"], chineseScript: .traditional)
            XCTAssertEqual(hints.contextText, "以下是繁體中文的內容。 Floze")
            XCTAssertEqual(TranscriptionHints(language: "zh-TW", chineseScript: .simplified).promptText, "以下是简体中文的内容。")
            XCTAssertNil(TranscriptionHints().promptText)
            XCTAssertNil(TranscriptionHints().contextText)
        }
        // ScriptHintRequiresChineseLanguage
        // Groq Whisper transcribed 33 s of English speech as a Chinese translation
        // when auto-detect received the Traditional Chinese script prompt.
        do {
            for language in [nil, "", "en", "ja"] {
                let hints = TranscriptionHints(language: language, vocabulary: ["Floze"], chineseScript: .traditional)
                XCTAssertNil(hints.promptText, "language \(language ?? "nil")")
                XCTAssertEqual(hints.contextText, "Floze")
            }
        }
        // WhisperPromptOmitsDictionaryTerms
        // Groq Whisper returned "floze" for short clips and appended it after long
        // recordings when the bare term was part of its prompt.
        do {
            let hints = TranscriptionHints(language: "zh", vocabulary: ["floze"], chineseScript: .traditional)
            XCTAssertEqual(hints.promptText, "以下是繁體中文的內容。")
            XCTAssertNil(TranscriptionHints(vocabulary: ["floze"]).promptText)
            XCTAssertEqual(TranscriptionHints(vocabulary: ["floze"]).contextText, "floze")
        }
    }

}
