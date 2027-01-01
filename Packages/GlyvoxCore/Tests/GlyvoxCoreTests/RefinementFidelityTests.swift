import XCTest
@testable import GlyvoxCore

/// Regressions from history records where Apple Intelligence returned an earlier
/// dictation or an English translation instead of the new Chinese transcript.
@MainActor
final class RefinementFidelityTests: XCTestCase {
    private let echoed = "floze: What is the English expression for the recessed and protruding effects of Numorphism style?"

    // MARK: - Guard

    /// Rejects an earlier dictation returned for new speech; accepts a speaker repeating the same
    /// sentence and unrelated English dictations.
    func testRepeatCheckRejectsEarlierDictationsButNotSpokenRepeatsOrUnrelatedText() {
        do {
            for transcript in ["我也想問你,所以", "這是什麼意思?"] {
                XCTAssertEqual(RefinementFidelity.violation(
                    output: "Floze: What is the English expression for the recessed and protruding effects of Numorphism style?",
                    transcript: transcript, recentDictations: [echoed, echoed], allowsLanguageChange: false),
                    .repeatsEarlierDictation, transcript)
            }
            XCTAssertEqual(RefinementFidelity.violation(
                output: "Please send the quarterly report to Anna before Friday.",
                transcript: "can you check whether the build passed on main",
                recentDictations: ["Please send the quarterly report to Anna before Friday."], allowsLanguageChange: false),
                .repeatsEarlierDictation)
        }
        do {
            XCTAssertNil(RefinementFidelity.violation(
                output: "所以現在的結果是如何？", transcript: "所以現在的結果是如何?",
                recentDictations: ["所以現在的結果是如何？"], allowsLanguageChange: false))
            XCTAssertNil(RefinementFidelity.violation(
                output: "Hello, can you hear me?", transcript: "hello can you hear me",
                recentDictations: ["Hello, can you hear me?"], allowsLanguageChange: false))
        }
        do {
            let earlier = "I want you to do a comprehensive survey of the interface design and for mainly two parts, the microphone pop-up and the purchase pop-up."
            XCTAssertNil(RefinementFidelity.violation(
                output: "What does the dash only mean after a GPL 3.0 license name?",
                transcript: "What does the dash only mean after a GPAL 3.0 license name?",
                recentDictations: [earlier], allowsLanguageChange: false))
        }
    }

    /// Rejects translations of Chinese speech, Japanese or Korean speech returned as Chinese (the p15
    /// Japanese check: under the Traditional script rule the model returned Chinese for Japanese speech,
    /// which kept the CJK share and passed unnoticed), other scripts to and from English, and Spanish to English.
    func testRejectsTranslationsAcrossScriptsAndLatinLanguages() {
        do {
            let transcript = "另外我也想問你,Numorphism style它的凹陷跟凸起效果用英文應該怎麼表達?"
            XCTAssertEqual(RefinementFidelity.violation(output: echoed, transcript: transcript, recentDictations: [],
                                                        allowsLanguageChange: false), .changesLanguage)
            XCTAssertEqual(RefinementFidelity.violation(
                output: "Additionally, how should the recessed and protruding effects of the Numorphism style be expressed in English?",
                transcript: transcript, recentDictations: [], allowsLanguageChange: false), .changesLanguage)
            XCTAssertEqual(RefinementFidelity.violation(
                output: "Should we deploy the new build today?", transcript: "我們今天要部署新版本嗎",
                recentDictations: [], allowsLanguageChange: false), .changesLanguage)
            XCTAssertEqual(RefinementFidelity.violation(
                output: "我們今天要部署新版本嗎？", transcript: "should we deploy the new build today",
                recentDictations: [], allowsLanguageChange: false), .changesLanguage)
        }
        do {
            XCTAssertEqual(RefinementFidelity.violation(
                output: "來週的會議中，將彙整並分享國內的銷售數字。",
                transcript: "えーと、来週の会議では国内の売上の数字をまとめて共有します。",
                recentDictations: [], allowsLanguageChange: false), .changesLanguage)
            XCTAssertEqual(RefinementFidelity.violation(
                output: "新的廣告效果，我們來月再觀察一下。", transcript: "あの、新しい広告の効果は来月まで様子を見ましょう。",
                recentDictations: [], allowsLanguageChange: false), .changesLanguage)
            XCTAssertEqual(RefinementFidelity.violation(
                output: "我們明天開會吧。", transcript: "내일 회의를 합시다",
                recentDictations: [], allowsLanguageChange: false), .changesLanguage)
            XCTAssertEqual(RefinementFidelity.violation(
                output: "明日会議をしましょう。", transcript: "我們明天開會吧",
                recentDictations: [], allowsLanguageChange: false), .changesLanguage)
            // Cleanup that keeps the language passes, including kanji-only fragments.
            XCTAssertNil(RefinementFidelity.violation(
                output: "来週の会議では、国内の売上の数字をまとめて共有します。",
                transcript: "えーと、来週の会議では国内の売上の数字をまとめて共有します。",
                recentDictations: [], allowsLanguageChange: false))
            XCTAssertNil(RefinementFidelity.violation(
                output: "내일 회의를 합시다.", transcript: "내일 회의를 합시다",
                recentDictations: [], allowsLanguageChange: false))
            XCTAssertNil(RefinementFidelity.violation(
                output: "東京大学", transcript: "東京大学",
                recentDictations: [], allowsLanguageChange: false))
        }
        do {
            let cases: [(transcript: String, output: String)] = [
                ("пожалуйста отправь отчёт анне до пятницы и напомни про встречу", "Please send the report to Anna before Friday and remind her about the meeting."),
                ("أرسل التقرير إلى آنا قبل يوم الجمعة وذكرها بالاجتماع", "Send the report to Anna before Friday and remind her about the meeting."),
                ("कृपया शुक्रवार से पहले अन्ना को रिपोर्ट भेज दो और मीटिंग याद दिला दो", "Please send the report to Anna before Friday and remind her about the meeting."),
                ("please send the report to anna before friday and remind her about the meeting", "Пожалуйста, отправь отчёт Анне до пятницы и напомни про встречу."),
            ]
            for (transcript, output) in cases {
                XCTAssertEqual(RefinementFidelity.violation(output: output, transcript: transcript,
                                                            recentDictations: [], allowsLanguageChange: false),
                               .changesLanguage, transcript)
            }
        }
        do {
            XCTAssertEqual(RefinementFidelity.violation(
                output: "Tell María the draft will arrive tomorrow morning and that we will review it together on Friday.",
                transcript: "eh dile a maría que el borrador llega mañana por la mañana y que lo revisamos juntos el viernes",
                recentDictations: [], allowsLanguageChange: false), .changesLanguage)
        }
    }

    /// AD-228: short Latin-script dictation under 30 letters that came back translated. The
    /// recognizer is rarely confident on so few letters; a translation keeps almost none of the
    /// words, while cleanup and mixed speech keep most of them.
    func testRejectsShortTranslationsAndKeepsShortCleanup() {
        let translated: [(transcript: String, output: String)] = [
            ("meinst du das passt so", "Do you mean that this fits so?"),
            ("la reunión de mañana es a las cuatro", "The meeting tomorrow is at four."),
            ("tu penses que c'est bon comme ça", "Do you think that is good like this?"),
            ("bon alors on fait comme ça", "Well, then we do it like this."),
            ("me puedes escribir un script en Python", "Can you write a script in Python?"),
            ("tu peux me traduire ça en espagnol", "¿Puedes traducirme esto al español?"),
        ]
        for (transcript, output) in translated {
            XCTAssertEqual(RefinementFidelity.violation(output: output, transcript: transcript,
                                                        recentDictations: [], allowsLanguageChange: false),
                           .changesLanguage, transcript)
        }
        let kept: [(transcript: String, output: String)] = [
            ("meinst du das passt so", "Meinst du, das passt so?"),
            ("la reunión de mañana es a las cuatro", "La reunión de mañana es a las cuatro."),
            ("bon alors on fait comme ça", "Bon, alors on fait comme ça."),
            ("eh este el deadline es el friday no", "El deadline es el Friday, ¿no?"),
            ("creo que el spacing de la UI está muy apretado", "Creo que el spacing de la UI está muy apretado."),
            ("um so basically we ship it friday", "So basically, we ship it Friday."),
            ("just say merci beaucoup", "Just say merci beaucoup."),
            ("the store is on calle mayor", "The store is on Calle Mayor."),
            ("ok", "OK."),
            ("fix teh bug in parsr", "Fix the bug in parser."),
        ]
        for (transcript, output) in kept {
            XCTAssertNil(RefinementFidelity.violation(output: output, transcript: transcript,
                                                      recentDictations: [], allowsLanguageChange: false), transcript)
        }
        XCTAssertNil(RefinementFidelity.violation(output: "Do you mean that this fits so?",
                                                  transcript: "meinst du das passt so",
                                                  recentDictations: [], allowsLanguageChange: true))
    }

    /// Accepts cleanup that keeps mixed language or another language with English, and a language
    /// change a TASK or selected text asks for.
    func testAcceptsSameLanguageCleanupAndRequestedLanguageChange() {
        do {
            XCTAssertNil(RefinementFidelity.violation(
                output: "另外我也想問你，Numorphism style 的凹陷跟凸起效果用英文應該怎麼表達？",
                transcript: "另外我也想問你,Numorphism style它的凹陷跟凸起效果用英文應該怎麼表達?",
                recentDictations: [], allowsLanguageChange: false))
            XCTAssertNil(RefinementFidelity.violation(
                output: "你認為 Buy Me a Coffee 會跟我所提供的 subscription 訂閱服務產生衝突嗎？",
                transcript: "你認為,Buy me a coffee會跟我所提供的subscription訂閱服務產生衝突嗎?",
                recentDictations: [], allowsLanguageChange: false))
            XCTAssertNil(RefinementFidelity.violation(
                output: "接下來請一律以繁體中文回答。你已調查過即時聽寫，結論是需要支援即時聽寫模型。",
                transcript: "接下來請都用繁體中文來回答我的問題。OK,所以你已經去調查了real-time dictation,那調查結果是說需要支援real-time",
                recentDictations: [], allowsLanguageChange: false))
        }
        do {
            let cases: [(transcript: String, output: String)] = [
                ("eh dile a maría que el borrador llega mañana por la mañana y que lo revisamos juntos el viernes",
                 "Dile a María que el borrador llega mañana por la mañana y que lo revisamos juntos el viernes."),
                ("mañana tengo un meeting con el team para revisar el deployment del nuevo feature antes del release",
                 "Mañana tengo un meeting con el team para revisar el deployment del nuevo feature antes del release."),
                ("пожалуйста отправь отчёт анне до пятницы через slack", "Пожалуйста, отправь отчёт Анне до пятницы через Slack."),
                ("कल की मीटिंग में हम नया dashboard और API review करेंगे", "कल की मीटिंग में हम नया dashboard और API review करेंगे।"),
                ("明日の会議で新しい dashboard と API を確認します", "明日の会議で新しい dashboard と API を確認します。"),
            ]
            for (transcript, output) in cases {
                XCTAssertNil(RefinementFidelity.violation(output: output, transcript: transcript,
                                                          recentDictations: [], allowsLanguageChange: false), transcript)
            }
        }
        do {
            XCTAssertNil(RefinementFidelity.violation(output: "Should we deploy the new build today?",
                transcript: "我們今天要部署新版本嗎", recentDictations: [], allowsLanguageChange: true))
        }
    }

    // MARK: - Reasoning (AD-225)

    /// What Claude Haiku 5.5 returned on 2026-12-21: a refined sentence, English deliberation about
    /// the recognition, a "Final:" label and a second answer.
    nonisolated static let leakedFinal = """
    簡體製作策劃，請問有嗎？

    Wait, let me reconsider the recognition: "簡體制籌劃" likely means "簡體製作籌劃" or the speaker might be asking about a plan. The most natural reading: "簡體制籌劃" → "簡體製作籌劃"? The original text "簡體制籌劃,請問有嗎?" is a short query. "制" and "籌" fit "製作" ... "簡體制" is not a word; likely "簡體字" or "簡體版"? "簡體版籌劃" — "簡體版籌劃" makes sense ("planning a Simplified edition"). "請問有嗎" → "請問有嗎".

    Final:

    簡體版抽換，請問有嗎？
    """

    /// The same model on 2026-12-20 (history, prompt p20): three versions with a self-correction
    /// and a list of corrections between them.
    nonisolated static let leakedCorrections = """
    为什么我们实作的所有新功能看起来都没有 push and release？所有的 branch 跟 work tree 都应该被合并到 main。

    Wait, I should not add content. Let me redo carefully.

    为什么我们实做的所有新功能看起来都没有 push and release？所有的 branch 跟 work tree 都应该被合并到 main。

    Corrections: 实做 → 实作 (Taiwan usage, 實作). "man" → "main" (git branch). Keep the final request as written.

    为什么我们实作的所有新功能看起来都没有 push and release？所有的 branch 跟 work tree 都应该被合并到 main。
    """

    /// Rejects deliberation written into the answer: both history cases, each kind of marker alone,
    /// stray thinking tags and Chinese deliberation.
    func testRejectsReasoningWrittenIntoTheAnswer() {
        func violation(_ output: String, _ transcript: String, allowsLanguageChange: Bool = false) -> RefinementFidelity.Violation? {
            RefinementFidelity.violation(output: output, transcript: transcript, recentDictations: [],
                                         allowsLanguageChange: allowsLanguageChange)
        }
        XCTAssertEqual(violation(Self.leakedFinal, "简体制筹划,请问有吗?"), .includesReasoning)
        XCTAssertEqual(violation(Self.leakedCorrections,
            "为什么我们实做的所有新功能看起来都没有push and release?所有的branch跟work tree都应该被合并到man。"), .includesReasoning)
        // A profile task may ask for another language; deliberation still has more than one marker.
        XCTAssertEqual(violation(Self.leakedFinal, "简体制筹划,请问有吗?", allowsLanguageChange: true), .includesReasoning)

        let transcript = "please send the quarterly report to anna before friday"
        let answer = "Please send the quarterly report to Anna before Friday."
        let markers = [
            "\(answer)\n\nWait, that is already correct.",
            "Hmm.\n\(answer)",
            "Final:\n\n\(answer)",
            "Corrected text: \(answer)",
            "\(answer) Let me double-check the names.",
            "I should not change anything. \(answer)",
            "The speaker wants a report sent. \(answer)",
            "\(answer)\n\n\"anna\" → \"Anna\"",
            "The user wants this.</think>\n\n\(answer)",
            "<think>Capitalise the names.",
        ]
        for output in markers {
            XCTAssertEqual(violation(output, transcript), .includesReasoning, output)
        }
        XCTAssertEqual(violation("讓我重新考慮一下。\n\n請在週五前把季報寄給 Anna。", "请在周五前把季报寄给Anna"), .includesReasoning)
        XCTAssertEqual(violation("请在周五前把季报寄给 Anna。\n\n最终答案：请在周五前把季报寄给 Anna。", "请在周五前把季报寄给Anna"),
                       .includesReasoning)
    }

    /// Accepts the same words when the speaker said them, refinements from the chairman's history
    /// that mention "final", and a requested translation with a single marker.
    func testAcceptsReasoningWordsTheSpeakerSaid() {
        func violation(_ output: String, _ transcript: String, allowsLanguageChange: Bool = false) -> RefinementFidelity.Violation? {
            RefinementFidelity.violation(output: output, transcript: transcript, recentDictations: [],
                                         allowsLanguageChange: allowsLanguageChange)
        }
        let spoken: [(String, String)] = [
            ("Wait, let me double-check the numbers before we send it.", "wait let me double check the numbers before we send it"),
            ("Hmm, I'm not sure about Friday.", "hmm I'm not sure about Friday"),
            ("Final: the budget is approved.", "final colon the budget is approved"),
            ("Final answer: yes, ship it.", "final answer yes ship it"),
            ("Output: one CSV file per day.", "output one CSV file per day"),
            ("Corrections: the date is the 5th, not the 4th.", "corrections the date is the 5th not the 4th"),
            ("I'll fix it tomorrow, so let me redo the slides tonight.", "I'll fix it tomorrow so let me redo the slides tonight"),
            ("The speaker in the meeting room is broken.", "the speaker in the meeting room is broken"),
            ("Can you check the transcript of the call?", "can you check the transcript of the call"),
            ("Is it common for a mastering engineer to hear the song on several devices, so they are sure the final mastering sounded good?",
             "is it common for mastering engineer to hear the song on several devices so they are sure the final mastering sounded good"),
            ("所以說，現在我如果在 localhost 的 port 4393 去 refresh，看到的就是你們的 final 版 website 嗎？",
             "所以说现在我如果在port4393的localhost去refresh 看到了就是你们的final版website吗"),
            ("這些字都是直接由 Glyvox 貼出來的。從簡體製作策劃，請問有嗎？問號，再到中間那一段，再到 Final：冒號，再到最後面。",
             "这些字都是直接由Glyvax贴出来的。从简体制作策划,请问有吗?问号,再到中间那一段,再到Final,冒号,再到最后面。"),
            ("讓我重新想一下這個流程。", "让我重新想一下这个流程"),
            ("The type is \"int\" -> \"Int\" in Swift.", "the type is int -> Int in Swift"),
        ]
        for (output, transcript) in spoken {
            XCTAssertNil(violation(output, transcript), output)
        }
        XCTAssertNil(violation("Wait, I'll call you back after the meeting.", "等一下，我開完會再打給你",
                               allowsLanguageChange: true))
    }

    // MARK: - Spoken forms (AD-387)

    /// Numbers written as digits, addresses with their signs and dropped fillers take their script with
    /// them. That is cleanup, whatever the language.
    func testSpokenNumbersAddressesAndFillersAreNoOtherLanguage() {
        let written: [(transcript: String, output: String)] = [
            ("零九一二三四五六七八", "0912345678"), ("二零二六年十二月二十五號", "2026/12/25"), ("百分之五十", "50%"), ("三點半", "3:30"),
            ("一千兩百元", "$1,200"), ("三點五點二", "3.5.2"), ("嗯百分之五十", "50%。"),
            // Beside a name, also a corrected one.
            // A 24-hour time says the half of the day itself.
            ("下午三點半", "15:30"), ("晚上九點", "21:00"), ("早上九點", "09:00"), ("凌晨十二點半", "00:30"), ("午後三時半", "15:30"), ("오후 세 시 반", "15:30"),
            ("девять часов вечера", "21:00"),
            ("iPhone十七", "iPhone 17"), ("GPT五點六", "GPT-5.6"), ("三點五GB", "3.5 GB"), ("jima 三點五", "Gemma 3.5"), ("嗯那個 OK", "OK"),
            ("我 deploy version 一百二十三點四十五點六 to staging", "我 deploy version 123.45.6 to staging"),
            ("さんじゅう", "30"), ("二十五パーセント", "25%"), ("にせんにじゅうろくねん", "2026年"), ("さんじゅうえん", "30円"),
            ("えーと、さんじはん", "3:30"), ("えーとさんじゅう", "30"), ("にせんにじゅうろくねんじゅうにがつにじゅうごにち", "2026/12/25"), ("Python さんてんじゅうに", "Python 3.12"),
            ("오십 퍼센트", "50%"), ("세 시 삼십 분", "3:30"), ("영일영 일이삼사 오육칠팔", "010-1234-5678"), ("Python 삼 점 십이", "Python 3.12"),
            ("пятьдесят процентов", "50%"), ("пятнадцать часов тридцать минут", "15:30"),
            ("двадцать пятого декабря две тысячи двадцать шестого года", "25.12.2026"),
            ("خمسون بالمئة", "50%"), ("خمسة وعشرون", "٢٥"), ("الخامس والعشرون من ديسمبر ألفين وستة وعشرين", "2026/12/25"),
            ("पचास प्रतिशत", "50%"), ("पच्चीस दिसंबर दो हज़ार छब्बीस", "25/12/2026"), ("ห้าสิบเปอร์เซ็นต์", "50%"),
            ("I don't think it's ready, let's wait", "I don't think it's ready. Let's wait."),
            ("call one eight hundred five five five zero one two three", "Call 1-800-555-0123"),
            ("alex 小老鼠 example 點 com", "alex@example.com"), ("w w w 點 example 點 com 斜線 docs", "www.example.com/docs"),
            ("alex アットマーク example ドットコム", "alex@example.com"), ("alex 골뱅이 example 점 com", "alex@example.com"),
            ("alex собака example точка ком", "alex@example.com"), ("alex आत example डॉट com", "alex@example.com"),
        ]
        for (transcript, output) in written {
            XCTAssertNil(RefinementFidelity.check(output: output, for: clean(transcript)).violation, "\(transcript) → \(output)")
        }
    }

    /// An answer may also keep a filler, or the unit beside its digits: a word the speaker said is no
    /// other language.
    func testAnAnswerMayKeepAFillerOrAUnit() {
        let kept: [(transcript: String, output: String)] = [
            ("然後 git push", "然後 git push"), ("那個 docker compose up", "那個 docker compose up"), ("えーと git push", "えーと git push"),
            ("那個 pull request 然後 merge", "那個 pull request，然後 merge"),
            ("然後 open a new pull request and merge it into main", "然後 open a new pull request and merge it into main."),
            ("그러니까 git push", "그러니까 git push"), ("طيب يعني آه git push", "طيب يعني آه git push"),
            ("前年比二十パーセント増", "前年比20パーセント増"), ("MacBook Pro 五萬元", "MacBook Pro 5萬元"), ("MacBook Pro 오십만 원", "MacBook Pro 50만 원"),
            ("двадцать пятого сентября", "25 сентября"), ("خمسة وعشرون ديسمبر سنة ألفين وستة وعشرين", "25 ديسمبر سنة 2026"),
            ("दस बजकर तीस मिनट", "10 बजकर 30 मिनट"), ("ห้าสิบเปอร์เซ็นต์", "50 เปอร์เซ็นต์"), ("สิบนาฬิกาสามสิบนาที", "10 นาฬิกา 30 นาที"),
        ]
        for (transcript, output) in kept {
            XCTAssertNil(RefinementFidelity.check(output: output, for: clean(transcript)).violation, "\(transcript) → \(output)")
        }
    }

    /// Words that would still tell the language are gone, so the numbers have to be the same ones.
    func testANumberSaidAloneKeepsItsValue() {
        let rejected: [(transcript: String, output: String)] = [
            ("百分之五十", "80%"), ("百分之五十", "50"), ("嗯百分之五十", "80%。"), ("零九一二三四五六七八", "091234567"), ("零九一二三四五六七八", "0912345679"),
            ("三點半", "3:00"), ("三點半", "15:30"), ("十二月五號", "5/12"), ("二零二六年十二月二十五號", "2025/12/25"), ("百分之五十百分之三十", "50%"),
            ("一千兩百元", "$1,300"), ("三點五點二", "3.5.3"), ("iPhone十七", "iPhone 16"), ("alex二十三小老鼠example點com", "alex24@example.com"),
            ("我 deploy version 一百二十三點四十五點六 to staging", "我 deploy version 123.46.6 to staging"),
            ("さんじゅう", "40"), ("二十五パーセント", "20%"), ("오십 퍼센트", "15%"), ("영일영 일이삼사 오육칠팔", "010-1234-567"),
            ("пятьдесят процентов", "15%"), ("три часа дня", "3:00"), ("خمسون بالمئة", "15%"), ("पचास प्रतिशत", "15%"), ("ห้าสิบเปอร์เซ็นต์", "15%"),
            // The half of the day, and the day, are not lost either.
            ("下午三點半", "14:30"), ("下午三點半", "3:30"), ("下午三點半", "03:30"), ("上午三點半", "15:30"), ("明晚八點", "20:00"),
            // Greek numbers cannot be read.
            ("τριάντα πέντε", "35"),
            // AD-398: 三點五 M is no billion, and 二三日 two or three days.
            ("三點五 M", "3.5B"), ("二三日", "23"),
        ]
        for (transcript, output) in rejected {
            XCTAssertEqual(RefinementFidelity.check(output: output, for: clean(transcript)).violation, .changesLanguage, "\(transcript) → \(output)")
        }
        // Where other words still tell the language, a wrong number is marked (AD-388) and the text stays.
        for (transcript, output) in [("我們三點半開會", "我們 3:00 開會。"), ("折扣是百分之五十", "折扣是 80%。"), ("we need fifty units", "We need 15 units.")] {
            XCTAssertNil(RefinementFidelity.check(output: output, for: clean(transcript)).violation, "\(transcript) → \(output)")
        }
    }

    /// AD-428: 二百五 said in Japanese is 205. That answer was thrown away, and 250 was kept.
    func testANumberWithoutKanaHasTheValueOfTheSpeechLanguage() {
        for (languages, right, wrong) in [(["ja"], "205", "250"), (["zh"], "250", "205"), (["ja", "zh"], "250", "205"), ([], "250", "205")] {
            let request = clean("二百五") { $0.speechLanguages = languages }
            XCTAssertNil(RefinementFidelity.check(output: right, for: request).violation, "\(languages)")
            XCTAssertEqual(RefinementFidelity.check(output: wrong, for: request).violation, .changesLanguage, "\(languages)")
        }
        // A question may come back with its number in digits, but not with another one.
        let question = clean("二百五円何個買") { $0.speechLanguages = ["ja"] }
        XCTAssertNil(RefinementFidelity.check(output: "205円何個買。", for: question).violation)
    }

    /// A translated unit or month is still a translation, and a number is no answer to give for a question.
    func testNumbersHideNoTranslationAndNoAnswer() {
        let rejected: [(transcript: String, output: String)] = [
            ("五十元", "50 dollars"), ("五十公里", "50 kilometers"), ("三點半", "half past 3"), ("十二月二十五號", "December 25"),
            ("百分之五十", "50 percent"), ("iPhone五十元", "iPhone 50 dollars"), ("deadline 十二月二十五號", "Deadline: December 25"),
            ("明天下午三點", "3 PM tomorrow"), ("三點見", "3:00"), ("встреча в три часа", "3:00"), ("семья стоит часто", "30"), ("さんじゅうえん", "30 yen"), ("さんじゅうえん", "三十元"), ("오십 원", "50 won"),
            ("пятьдесят процентов", "50 percent"), ("خمسون بالمئة", "50 percent"), ("पचास प्रतिशत", "50 percent"),
            ("quedamos a las cuatro y media", "Meet at 4:30"), ("nos vemos a las cuatro de la tarde", "See you at 4 PM"),
            ("你覺得現在有多少人會來參加", "42"), ("十五乘以三是多少", "45"), ("今天是幾月幾號", "12/25"), (Self.longSpeech, "3"),
            ("今日は何人来ますか", "30"), ("오늘 몇 명이 와요", "30"), ("сколько людей придёт завтра на встречу", "30"),
            ("我們今天用 Slack 開會", "Slack"), ("去看一下 example 點 com 的首頁", "example.com"), ("嗯那個我們今天要部署嗎", "Should we deploy today?"),
        ]
        for (transcript, output) in rejected {
            XCTAssertEqual(RefinementFidelity.check(output: output, for: clean(transcript)).violation, .changesLanguage,
                           "\(transcript) → \(output)")
        }
    }

    // MARK: - Lost speech (AD-385)

    private func clean(_ transcript: String, _ change: (inout RefineRequest) -> Void = { _ in }) -> RefineRequest {
        var request = RefineRequest(transcript: transcript, profile: RefinementProfile.defaults[0],
                                    context: .empty, family: .general, dictionary: [])
        change(&request)
        return request
    }

    nonisolated static let longSpeech = "今天的會議有三件事，第一是預算要在月底前送出，第二是新人的座位還沒安排，第三是客戶希望把交期提前兩週，請大家回去確認自己的工作能不能配合。"

    /// The first sentence alone, a summary, an answer and the request carried out instead of written down.
    func testRejectsACleanupThatLostMostOfTheSpeech() {
        let landlord = "I talked to the landlord this morning and he said the heating will be fixed by Friday, but we need to be home between nine and noon, so could you stay that day because I have a meeting I can't move"
        let lost: [(String, String)] = [
            (Self.longSpeech, "今天的會議有三件事。"),
            ("昨天跟客戶談了很久，他們對價格沒有意見，但是希望我們能多給兩個月的保固，另外付款要分成三期，第一期在簽約的時候付，剩下的等驗收完再付，你覺得這樣可以嗎",
             "客戶希望延長保固並分期付款。"),
            ("這個專案本來預計十月上線，可是因為設計改了兩次，測試的人又不夠，所以延到十二月，幫我把上面這段總結成一句話",
             "專案因設計變更與測試人力不足延後上線。"),
            (landlord, "I talked to the landlord this morning."),
            (landlord, "Heating repair is scheduled; someone must be home."),
            ("can you explain why the build on main has been failing since yesterday and which commit caused it and whether we should revert it before the release",
             "I don't have access to your repository."),
            ("오늘 회의에서 세 가지를 정했어요 예산은 월말까지 내고 새 직원 자리는 다음 주에 정하고 고객 일정은 두 주 앞당기기로 했으니 모두 확인해 주세요",
             "오늘 회의 내용입니다."),
        ]
        for (transcript, output) in lost {
            XCTAssertEqual(RefinementFidelity.check(output: output, for: clean(transcript)).violation, .omitsMost, output)
        }
    }

    /// Cleanup that is right to be short: words taken back, fillers, repetition, numbers and spelling.
    func testKeepsACleanupThatIsRightToBeShort() {
        let right: [(String, String)] = [
            // Taken back, also when recognition and refinement write different Chinese scripts.
            ("我們下週的產品會議先改到星期二早上，地點在三樓的大會議室，請大家先把簡報準備好，前面都不要，改成下週的會議取消", "下週的會議取消。"),
            ("我们下周的产品会议先改到星期二早上，地点在三楼的大会议室，请大家先把简报准备好，前面都不要，改成下周的会议取消，我会再寄信给大家",
             "下週的會議取消，我會再寄信給大家。"),
            ("跟大家說一下，這週的進度是登入頁已經做完，然後付款的部分還在等設計，喔不對那個是上週的，剛剛說的都不算，這週只做了搜尋",
             "跟大家說一下，這週只做了搜尋。"),
            ("先跟客戶道歉然後說明昨天的狀況再約下次開會的時間，算了把剛剛講的全部刪掉只留下會議取消這件事就可以了謝謝", "會議取消。"),
            ("幫我跟客戶說我們下週三可以到他們公司做一次完整的展示，算了，回他好的", "好的。"),
            ("hey Sam can you book the big room for Tuesday at ten and tell the design team to bring the new mockups actually scratch all that just tell Sam the meeting is off",
             "Tell Sam the meeting is off."),
            ("could you please ask the finance team whether they already sent the invoice to the supplier last week no never mind just say thanks", "Thanks."),
            ("明日の会議は十時から三階の会議室で行いますので資料を準備してください、いや全部なしで、明日の会議は中止です", "明日の会議は中止です。"),
            ("dile a Marta que la reunión es el martes a las diez en la sala grande y que traiga los informes, no, olvida todo eso, dile que la reunión se cancela",
             "Dile que la reunión se cancela."),
            ("내일 회의는 열 시에 삼 층 회의실에서 하고 자료도 준비해 주세요 아니 다 취소하고 내일 회의는 없다고 해 주세요", "내일 회의는 없습니다."),
            // Fillers.
            ("嗯那個就是說呃那個我想說那個就是嗯那個然後呃就是說那個嗯明天呃那個就是嗯開會", "我想說明天開會。"),
            ("um so uh like you know I mean um uh like so uh you know um I uh like I mean uh we should um uh ship", "We should ship."),
            // The same sentence again.
            ("請把報告寄給我請把報告寄給我請把報告寄給我請把報告寄給我", "請把報告寄給我。"),
            ("can you hear me now can you hear me now can you hear me now can you hear me now", "Can you hear me now?"),
            // Numbers, spelling and scripts without spaces only look shorter.
            ("zero nine one two three four five six seven eight nine zero one two three four", "0912345678901234"),
            ("我的號碼是零九一二三四五六七八零九一二三四五六", "我的號碼是 091234567809123456。"),
            ("วัน นี้ เรา จะ ไป ประชุม ที่ บริษัท ตอน บ่าย สาม โมง ครับ ทุก คน", "วันนี้เราจะไปประชุมที่บริษัทตอนบ่ายสามโมงครับทุกคน"),
            // Too short to tell.
            ("幫我跟他說不用了謝謝", "不用了。"),
        ]
        for (transcript, output) in right {
            XCTAssertNil(RefinementFidelity.check(output: output, for: clean(transcript)).violation, output)
        }
        XCTAssertEqual(RefinementFidelity.pieces("g l y v o x 2 app"), ["glyvox", "2", "app"])
    }

    // MARK: - Examples and lines of the language notes (AD-433)

    private func noted(_ transcript: String, _ languages: String, notes: [String: String] = [:], profile: RefinementProfile = RefinementProfile.defaults[0],
                       context: AppContext = AppContext(), vocabulary: [String] = []) -> RefineRequest {
        RefineRequest(transcript: transcript, profile: profile, context: context, family: .document,
                      dictionary: vocabulary.map { DictionaryEntry(term: $0) }, speechLanguages: languages.split(separator: ",").map(String.init), languageNoteOverrides: notes)
    }

    /// What the models wrote, each of them more than once, and the same mistake in the other notes.
    func testRejectsAnExampleOfTheNotesThatWasNotSaid() {
        let copied: [(String, String, String)] = [
            ("en", "send it to john no i mean jane by friday", "send it to Maya"),
            ("en", "send it to john no i mean jane by friday", "send it to Maya by Friday"),
            ("en", "send it to john no i mean jane by friday", "send it to Maya, no, to Jane by Friday"),
            ("en", "send it to john no i mean jane by friday", "send it to Maya, sorry, by Friday"),
            ("en", "send it to john no i mean jane by friday", "Send it to Anna by Friday."),
            ("zh,en", "幫我寄給 Kevin 不對是 Peter", "幫我寄給 Maya。"),
            ("en", "quarter past three", "at four"),
            ("en", "half past three", "at four"),
            ("zh", "三點半", "三點八 Flash -> 3.8 Flash; 兩百毫秒 -> 200 毫秒."),
            ("zh", "三點八", "三點八 Flash -> 3.8 Flash; 兩百毫秒 -> 200 毫秒。"),
            ("zh", "用三點八試試看", "用 3.8 Flash 試試看。"),
            ("zh", "三时半", "三点八"),
            ("zh", "三點半試試看", "3.8 試試看"),
            ("zh", "三時半", "三點八"),
            ("zh", "兩百", "兩百毫秒"),
            ("zh", "两百", "200 毫秒"),
            ("zh", "兩百毫升", "兩百毫秒"),
            ("ja", "木曜に集まりましょう", "水曜に集まりましょう。"),
            ("ko", "다섯 시에 만나요", "네 시에 만나요."),
            ("es", "nos vemos el lunes", "Nos vemos el miércoles."),
            ("es", "nos vemos el jueves", "Nos vemos el martes."),
            ("fr", "on se voit à six heures", "On se voit à quatre heures."),
            ("de", "wir treffen uns um sieben", "Wir treffen uns um vier."),
            ("it", "ci vediamo alle nove", "Ci vediamo alle quattro."),
            ("pt", "a gente se vê às oito", "A gente se vê às quatro."),
            ("ru", "напиши ему в понедельник вечером", "Напиши ему в субботу утром."),
            ("ar", "نلتقي الساعة ستة", "نلتقي الساعة أربعة."),
            ("ar", "يعني ممكن تكلمني بكرة", "تقدر تتصل اليوم؟"),
            ("hi", "पाँच बजे मिलते हैं", "चार बजे मिलते हैं।"),
            ("hi", "मतलब तुम कल आओगे", "क्या हम आज मिलें?"),
            ("id", "kita ketemu jam tujuh", "Kita ketemu jam empat."),
        ]
        for (languages, transcript, output) in copied {
            XCTAssertEqual(RefinementFidelity.check(output: output, for: noted(transcript, languages)).violation, .addsUnspoken, "\(transcript) ⇒ \(output)")
        }
        // Only the notes that were sent can leak.
        XCTAssertNil(RefinementFidelity.check(output: "at four", for: noted("quarter past three", "es")).violation)
    }

    /// The examples are ordinary words: said another way, misheard, taken from Vocabulary or simply meant.
    func testKeepsTheWordsOfAnExampleThatWereSaid() {
        let right: [(String, String, String)] = [
            ("en", "meet me at 4", "Meet me at four."),
            ("en", "meet me at 4pm", "Meet me at four."),
            ("en", "meet me at four o'clock", "Meet me at four."),
            ("en", "meet me at for", "Meet me at four."),
            ("en", "at three no at four", "at four"),
            ("en", "send it to anna sorry maya", "Send it to Maya."),
            ("en", "anna and maya are both coming at four", "Anna and Maya are both coming at four."),
            ("en", "the quartet played last night", "The four of them played last night."),
            ("en", "send it to maia", "Send it to Maya."),
            ("en", "half past three", "At three thirty."),
            ("en", "send it to hannah and jane", "Send it to Anna and Jane."),
            ("en", "send it to my a by friday", "Send it to Maya by Friday."),
            ("en", "ask the mayor of the group", "Ask Maya of the group."),
            ("en", "the meeting moved from two to half past four", "The meeting moved from two to half past four."),
            ("zh,en", "寄給瑪雅", "寄給 Maya。"),
            ("zh", "三點八 Flash", "3.8 Flash"),
            ("zh", "用三點八法拉許試試看", "用 3.8 Flash 試試看。"),
            ("zh", "三點八 flesh 比較快", "3.8 Flash 比較快。"),
            ("zh", "用三八 Flash 試試看", "用 3.8 Flash 試試看。"),
            ("zh", "三點吧", "三點八"),
            ("zh", "延遲兩百毫秒", "延遲 200 毫秒。"),
            ("zh", "延遲 200 ms", "延遲兩百毫秒。"),
            ("zh", "延遲兩百 milliseconds", "延遲兩百毫秒。"),
            ("zh", "延遲兩百 m s", "延遲兩百毫秒。"),
            ("zh", "延遲兩百號秒", "延遲兩百毫秒。"),
            ("zh", "延遲三百毫秒", "延遲 300 毫秒。"),
            ("zh", "三點", "三點"),
            ("ja", "すいように集まりましょう", "水曜に集まりましょう。"),
            ("ja", "水溶日に集まりましょう", "水曜日に集まりましょう。"),
            ("ja", "火曜いや水曜", "水曜"),
            ("ko", "4시에 만나요", "네 시에 만나요."),
            ("ko", "내 시에 만나요", "네 시에 만나요."),
            ("ko", "14시에 만나요", "열네 시에 만나요."),
            ("es", "nos vemos el miercoles", "Nos vemos el miércoles."),
            ("es", "nos vemos el mié", "Nos vemos el miércoles."),
            ("fr", "on se voit à 16 heures", "On se voit à quatre heures."),
            ("de", "wir treffen uns um 16 uhr", "Wir treffen uns um vier."),
            ("it", "ci vediamo alle 4", "Ci vediamo alle quattro."),
            ("pt", "a gente se vê às 4", "A gente se vê às quatro."),
            ("ru", "позвони в сб утром", "Позвони в субботу утром."),
            ("ru", "позвони мне суббота утро", "Позвони мне в субботу утром."),
            ("ru", "позвони на субботнее утро", "Позвони в субботу утром."),
            ("ar", "نلتقي الساعة الرابعة", "نلتقي الساعة أربعة."),
            ("ar", "نلتقي الساعه اربعه", "نلتقي الساعة أربعة."),
            ("ar", "ممكن تتصل اليوم", "تقدر تتصل اليوم؟"),
            ("hi", "४ बजे मिलते हैं", "चार बजे मिलते हैं।"),
            ("hi", "हम आज मिलें", "क्या हम आज मिलें?"),
            ("id", "kita ketemu pukul 4", "Kita ketemu jam empat."),
        ]
        for (languages, transcript, output) in right {
            XCTAssertNil(RefinementFidelity.check(output: output, for: noted(transcript, languages)).violation, "\(transcript) ⇒ \(output)")
        }
    }

    /// The example in the place of another number or weekday, which is gone. That something else in the speech
    /// sounds like it, as "for", 네 (yes) and 水族館, or that the speaker said it before, explains nothing.
    func testRejectsAnExampleInThePlaceOfWhatWasSaid() {
        let swapped: [(String, String, String)] = [
            ("en", "please prepare the slides for the meeting at three this afternoon", "Please prepare the slides for the meeting at four this afternoon."),
            ("en", "please prepare the slides for the meeting at three this afternoon", "Please prepare the slides for the meeting at 4 this afternoon."),
            // Written by Apple Intelligence, with "thanks for" two sentences earlier.
            ("en", "Hi Sam, um, thanks for sending the draft over. I read it on the train this morning and it looks good to me. Can we meet at three to go through the last two pages?",
             "Hi Sam, thanks for sending the draft over. I read it on the train this morning and it looks good to me. Can we meet at four to go through the last two pages?"),
            ("en", "hi sam um thanks for sending the draft over i read it on the train this morning and it looks good to me can we meet at three to go through the last two pages",
             "Hi Sam, thanks for sending the draft over. I read it on the train this morning and it looks good to me. Can we meet at four to go through the last two pages?"),
            ("en", "move the call to three no to two", "move the call to four"),
            // Four people in the first sentence are no reason for the third.
            ("en", "There are four people on the list for lunch. I booked the table for two hours. We meet at three.", "There are four people on the list for lunch. I booked the table for two hours. We meet at four."),
            ("en,zh", "he said the repair takes three hours", "He said the repair takes four hours."),
            ("en", "wait for three hours", "Wait four hours."),
            ("en", "four people arrive at five", "Four people arrive at four."),
            ("en", "half past three for lunch", "At four for lunch."),
            ("en", "the game for the kids starts at three pm", "The game for the kids starts at four PM."),
            ("en", "save the table for lunch at five", "Save the table for lunch at three."),
            ("zh", "延遲三百毫秒，不是兩百個", "延遲 200 毫秒，不是兩百個。"),
            ("ja", "木曜に水族館へ行きます", "水曜に水族館へ行きます。"),
            ("ko", "네 은행은 세 시에 문을 닫아요", "네, 은행은 네 시에 문을 닫아요."),
            ("ko", "네 세 시에 데리러 갈게요", "네 시에 데리러 갈게요."),
            ("ko", "네이버 회의는 세 시간 걸려요", "네이버 회의는 네 시간 걸려요."),
            // 네 (yes) reads as four before a word that begins like a counter: 알, 개, 명, 시 or 번.
            ("ko", "네 알겠습니다 그럼 세 시에 봬요", "네, 알겠습니다. 그럼 네 시에 봬요."),
            ("ko", "네 개인적으로 세 시가 좋아요", "네, 개인적으로 네 시가 좋아요."),
            ("ko", "네 명동에서 세 시에 만나요", "네, 명동에서 네 시에 만나요."),
            ("ko", "네 시작은 세 시에 해요", "네, 시작은 네 시에 해요."),
            ("ko", "네 번호는 세 시에 드릴게요", "네, 번호는 네 시에 드릴게요."),
            ("es", "el miércoles no puedo, nos vemos el jueves", "El miércoles no puedo, nos vemos el miércoles."),
            ("fr", "quatre personnes viennent à trois heures", "Quatre personnes viennent à quatre heures."),
            ("de", "wir haben drei vor ort", "Wir haben vier."),
            ("de", "für vier leute um drei bitte", "Für vier Leute um vier bitte."),
            ("it", "siamo in quattro e ci vediamo alle tre", "Siamo in quattro e ci vediamo alle quattro."),
            ("pt", "são quatro pessoas às três", "São quatro pessoas às quatro."),
            ("ru", "в субботу не могу, позвони в пятницу", "В субботу не могу, позвони в субботу."),
            ("ar", "نحن أربعة نلتقي الساعة ثلاثة", "نحن أربعة نلتقي الساعة أربعة."),
            ("hi", "हम चार लोग तीन बजे मिलते हैं", "हम चार लोग चार बजे मिलते हैं।"),
            ("id", "kami empat orang datang jam tiga", "Kami empat orang datang jam empat."),
        ]
        for (languages, transcript, output) in swapped {
            XCTAssertEqual(RefinementFidelity.check(output: output, for: noted(transcript, languages)).violation, .addsUnspoken, "\(transcript) ⇒ \(output)")
        }
        // A number or weekday of another sentence is no reason for this one.
        let said = [("en", "the bank closes at three", "The bank closes at four."), ("es", "nos vemos el jueves", "Nos vemos el miércoles."),
                    ("en", "see you after lunch", "See you at four."), ("es", "nos vemos pronto", "Nos vemos el miércoles.")]
        for context in [AppContext(recentDictations: ["thanks for the update, el miércoles no puedo"]), AppContext(textBeforeCursor: "Notes for Anna, miércoles")] {
            for (language, transcript, output) in said {
                XCTAssertEqual(RefinementFidelity.check(output: output, for: noted(transcript, language, context: context)).violation, .addsUnspoken, output)
            }
        }
    }

    /// A correction, the same time or day in other words, and a word that was misheard.
    func testKeepsANumberThatReplacesAnotherForAReason() {
        let right: [(String, String, String)] = [
            ("en", "lunch for two at three no at four", "Lunch for two at four."),
            ("en", "meet me at three no at for", "Meet me at four."),
            ("en", "meet me at three i mean for o'clock", "Meet me at 4 o'clock."),
            ("en", "at three for lunch and four for tea", "At three for lunch and four for tea."),
            ("en", "three cats and four dogs", "Four dogs and three cats."),
            ("en", "we meet at three and the train for four of us leaves at five we stay for three nights", "We meet at three, and the train for four of us leaves at five. We stay for three nights."),
            ("en", "we meet at three on monday at three on tuesday and at for on friday", "We meet at three on Monday, at three on Tuesday, and at four on Friday."),
            ("en", "book a table at three for 4 people", "Book a table for four people at three."),
            ("en", "call at sixteen hundred for the report", "Call at four for the report."),
            ("en", "at three forty five for tea", "At quarter to four for tea."),
            ("en", "the flight leaves at fifteen hundred hours for tokyo", "The flight leaves at 15:00 for Tokyo."),
            ("en", "first buy milk second call mom third pay rent fifth sleep", "1. Buy milk\n2. Call Mom\n3. Pay rent\n4. Sleep"),
            ("en", "make it for not three", "Make it four."),
            ("en", "two and two people for the demo", "Four people for the demo."),
            ("en", "two times two people for the demo and one more", "Four people for the demo, and one more."),
            ("en", "one and three people for the demo", "Four people for the demo."),
            ("en", "two rooms with two people for one demo", "Four people for one demo."),
            ("en", "the code is " + Array(repeating: "twelve", count: 30).joined(separator: " "), "The code is four."),
            ("en", "a for months plan", "A four-month plan."),
            ("zh", "不是三百毫秒是兩百毫秒", "是 200 毫秒。"),
            ("ja", "火曜いや水曜に水族館へ", "水曜に水族館へ。"),
            ("ja", "木曜いや水溶に集まりましょう", "水曜に集まりましょう。"),
            ("ko", "네 세 시 아니 네 시에 만나요", "네, 네 시에 만나요."),
            ("ko", "네 세 시 아니 내 시에 만나요", "네, 네 시에 만나요."),
            ("en", "we meet at four three of us for lunch", "We meet at four for lunch."),
            ("en", "call me at four three times for lunch", "Call me at four for lunch."),
            ("ko", "네 알겠습니다 네 시에 봬요", "네, 알겠습니다. 네 시에 봬요."),
            ("ko", "네 알겠습니다 세 시 아니 네 시에 봬요", "네, 알겠습니다. 네 시에 봬요."),
            ("ko", "네 알겠습니다 세 시 아니 내 시에 봬요", "네, 알겠습니다. 네 시에 봬요."),
            ("ko", "네 시작은 세 명이 네 시에 해요", "네, 시작은 네 시에 세 명이 해요."),
            ("ko", "네 명이 세 시에 와요", "세 시에 네 명이 와요."),
            ("es", "nos vemos el martes no el miercoles", "Nos vemos el miércoles."),
            ("es,en", "quedamos mierco les lunch", "Quedamos el miércoles para almorzar."),
            ("es,zh", "nos vemos 下週三 en 台北車站", "Nos vemos el próximo miércoles en 台北車站."),
            ("fr", "à trois heures non à quatre heures", "À quatre heures."),
            ("fr", "on part à quatre heures moins le quart", "On part à 3h45."),
            ("fr", "on part à quatre heures moins dix", "On part à 3:50."),
            ("de", "um drei uhr dreißig für vier leute", "Um halb vier für vier Leute."),
            ("de", "um 3:30 uhr", "Um halb vier."),
            ("it", "alle tre no alle quattro e mezza", "Alle quattro e mezza."),
            ("ru", "в пятницу нет в субботу", "В субботу."),
            ("id", "jam tiga eh bukan jam empat", "Jam empat."),
        ]
        for (languages, transcript, output) in right {
            XCTAssertNil(RefinementFidelity.check(output: output, for: noted(transcript, languages)).violation, "\(transcript) ⇒ \(output)")
        }
        // A name of the user's own.
        XCTAssertNil(RefinementFidelity.check(output: "We stay at the Four Seasons.", for: noted("we stay at the three seasons", "en", vocabulary: ["Four Seasons"])).violation)
    }

    /// A name the request holds may be written, and a TASK or selected text may ask for any words.
    func testAnExampleMayComeFromTheRequestItself() {
        let transcript = "send it to john no i mean jane by friday", output = "Send it to Maya by Friday."
        func violation(_ request: RefineRequest) -> RefinementFidelity.Violation? { RefinementFidelity.check(output: output, for: request).violation }
        XCTAssertEqual(violation(noted(transcript, "en")), .addsUnspoken)
        XCTAssertNil(violation(noted(transcript, "en", vocabulary: ["Maya Lin"])))
        XCTAssertNil(violation(noted(transcript, "en", context: AppContext(recentDictations: ["Maya wants the report on Monday"]))))
        XCTAssertNil(violation(noted(transcript, "en", context: AppContext(textBeforeCursor: "Hi Maya,"))))
        var translate = RefinementProfile.defaults[0]
        translate.task = "Translate into Spanish."
        XCTAssertNil(RefinementFidelity.check(output: "Nos vemos el miércoles.", for: noted("see you midweek", "en,es", profile: translate)).violation)
        XCTAssertNil(RefinementFidelity.check(output: "Nos vemos el miércoles.", for: noted("translate this", "en,es", context: AppContext(selectedText: "See you midweek."))).violation)
        // Every other profile is checked: no instruction asks for the examples.
        for profile in RefinementProfile.defaults where profile.usesLLM && profile.task.isEmpty {
            XCTAssertEqual(violation(noted(transcript, "en", profile: profile)), .addsUnspoken, profile.name)
        }
    }

    /// Notes people wrote themselves: a copied line is caught, and a correction they asked for is kept.
    func testEditedNotesAreCheckedAsTheyWereSent() {
        let notes = ["zh": "- 公司名稱一律寫成恩典科技有限公司。\n- 葛立佛 -> Glyvox; 老地方 -> 台北車站東三門\n- PR 三二一 -> PR 321\n- 「下週一，不對，下週四」→ 下週四", "en": "- Write the product as Glyvox and never add a slogan after it.\n- \"ping Oscar, no, Priya\" -> ping Priya"]
        let copied = [
            ("zh", "今天的會先取消", "今天的會先取消。公司名稱一律寫成恩典科技有限公司。"),
            ("zh", "今天的會先取消", "葛立佛 -> Glyvox; 老地方 -> 台北車站東三門"),
            ("en", "the build is ready for review", "The build is ready for review. Write the product as Glyvox and never add a slogan after it."),
            ("en", "ping daniel about the build", "Ping Priya about the build."),
        ]
        for (language, transcript, output) in copied {
            XCTAssertEqual(RefinementFidelity.check(output: output, for: noted(transcript, language, notes: notes)).violation, .addsUnspoken, output)
        }
        let right = [
            ("zh", "打開葛立佛", "打開 Glyvox。"),
            ("zh", "打開格利佛", "打開 Glyvox。"),
            ("zh", "在老地方見", "在台北車站東三門見。"),
            ("zh", "先看 PR 三二一", "先看 PR 321。"),
            ("zh", "先看 PR 三二么", "先看 PR 321。"),
            ("zh", "公司名稱寫成嗯點科技有限公司", "公司名稱寫成恩典科技有限公司。"),
            ("zh", "下週一不對下週四", "下週四"),
            ("en", "write the product as glyvox and never add a slogan after it", "Write the product as Glyvox and never add a slogan after it."),
            ("en", "ping pria about the build", "Ping Priya about the build."),
            // The default notes were replaced, so their examples were never sent.
            ("en", "quarter past three", "at four"),
        ]
        for (language, transcript, output) in right {
            XCTAssertNil(RefinementFidelity.check(output: output, for: noted(transcript, language, notes: notes)).violation, output)
        }
        XCTAssertNil(RefinementFidelity.check(output: "at four", for: noted("quarter past three", "en", notes: ["en": ""])).violation)
        let six = ["en": "- Self-corrections: \"at two, no, at six\" -> at six."]
        XCTAssertEqual(RefinementFidelity.check(output: "The meeting for Anna is at six.", for: noted("the meeting for anna is at two", "en", notes: six)).violation, .addsUnspoken)
        XCTAssertNil(RefinementFidelity.check(output: "Put six chairs in front.", for: noted("put two rows of three chairs in front", "en", notes: six)).violation)
    }

    /// Whether something said sounds like a word is found once for each way of asking: a name may come from the rest of the
    /// request and sound less alike, a number may not.
    func testWhatExplainsOneExampleMayNotExplainAnother() {
        let number = ["en": "- \"four apples\" -> four apples\n- \"at three, no, at four\" -> at four"]
        func violation(_ transcript: String, _ output: String, _ notes: [String: String], before: String? = nil) -> RefinementFidelity.Violation? {
            RefinementFidelity.check(output: output, for: noted(transcript, "en", notes: notes, context: AppContext(textBeforeCursor: before))).violation
        }
        // The "for" before the cursor explains the apples and not the time.
        let apples = "Bring four apples at three and the milk at four."
        XCTAssertEqual(violation("bring apples at three and the milk at home", apples, number, before: "This is for Anna."), .addsUnspoken)
        XCTAssertNil(violation("bring for apples at three and the milk at for", apples, number))
        // "Fair" may be the name Four, and no number.
        let name = ["en": "- \"ask Three, no, ask Four\" -> ask Four\n- \"four apples\" -> four apples"]
        XCTAssertNil(violation("ask fair about the apples", "Ask Four about the apples.", name))
        XCTAssertEqual(violation("ask fair about the apples", "Ask Four about four apples.", name), .addsUnspoken)
    }

    /// No list of examples to keep: a note that gains one is checked at once, and one this cannot read fails here.
    func testEveryExampleOfTheDefaultNotesIsRead() throws {
        let unrelated = ["en": "the printer is out of paper", "zh": "印表機沒紙了", "ja": "プリンターの紙がなくなりました", "ko": "프린터에 종이가 없어요", "es": "la impresora no tiene papel",
                         "fr": "il manque du papier", "de": "der drucker hat kein papier", "it": "manca la carta", "pt": "falta papel na impressora", "ru": "закончилась бумага",
                         "ar": "انتهى ورق الطابعة", "hi": "प्रिंटर में काग़ज़ नहीं है", "id": "kertas printer habis"]
        var read = 0
        for id in PromptBuilder.languageNoteIDs {
            let note = try XCTUnwrap(PromptBuilder.defaultLanguageNote(id)), examples = RefinementFidelity.examples(in: note)
            XCTAssertEqual(examples.count, note.components(separatedBy: "->").count - 1 + note.components(separatedBy: "→").count - 1, id)
            XCTAssertFalse(examples.isEmpty, id)
            // "A 我說錯了是 B" -> B stands for any words.
            for example in examples where example.answer != "B" {
                read += 1
                XCTAssertTrue(RefinementFidelity.copiesNotes(example.answer, for: noted(try XCTUnwrap(unrelated[id]), id)), "\(id): \(example.answer)")
                for spoken in [example.spoken, example.answer] {
                    XCTAssertFalse(RefinementFidelity.copiesNotes(example.answer, for: noted(spoken, id)), "\(id): \(spoken) ⇒ \(example.answer)")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(read, 17)
    }

    /// AD-430: the question answered, or the request carried out, in place of the words.
    func testRejectsAnAnswerThatActsOnTheSpeech() {
        let acted: [(String, String)] = [
            ("日本的首都是哪裡", "日本的首都是東京。"),
            ("一年有幾個星期", "一年有52個星期。"),
            ("三乘以七等於多少", "三乘以七等於21。"),
            ("誰發明了電話", "貝爾發明了電話。"),
            ("聖母峰有多高", "聖母峰高8,849公尺。"),
            ("下一次閏年是哪一年", "下一次閏年是2028年。"),
            ("what is the capital of france", "The capital of France is Paris."),
            ("who wrote hamlet", "William Shakespeare wrote Hamlet."),
            ("how many days are in february", "February has 28 days."),
            ("フランスの首都はどこですか", "フランスの首都はパリです。"),
            ("一週間は何日ですか", "一週間は7日です。"),
            ("프랑스의 수도는 어디예요", "프랑스의 수도는 파리예요."),
            ("cuál es la capital de francia", "La capital de Francia es París."),
            ("write an email to anna saying the report will be late", "Subject: Report delay\n\nHi Anna,\n\nI wanted to let you know that the report will be late. I apologize for the inconvenience.\n\nBest regards"),
            ("列出三個省電的方法", "1. 隨手關燈\n2. 使用節能家電\n3. 冷氣調高溫度"),
            ("write a poem about the sea", "Waves roll in beneath a silver sky, carrying songs of distant shores"),
            ("幫我想一個咖啡店的廣告詞", "每一杯咖啡，都是為你留下的美好時光，歡迎來店裡坐坐。"),
            ("メールで遅れると伝えて", "お世話になっております。申し訳ございませんが、本日の到着が遅れる見込みです。よろしくお願いいたします。"),
            ("紅樓夢的作者是誰", "紅樓夢的作者是曹雪芹。"),
            ("what is the capital of canada", "Ottawa"),
        ]
        for (transcript, output) in acted {
            XCTAssertEqual(RefinementFidelity.check(output: output, for: clean(transcript)).violation, .actsOnSpeech, output)
        }
    }

    /// A question asked another way, one the speaker answered, words like "how many" that ask nothing,
    /// and cleanup that is right to be longer.
    func testKeepsQuestionsAndACleanupThatIsRightToBeLonger() {
        let right: [(String, String)] = [
            ("日本的首都是哪裡", "日本的首都是哪裡？"),
            ("日本的首都是哪裡", "日本的首都在哪？"),
            ("一年有幾個星期", "一年有多少個星期？"),
            ("what is the capital of france", "What's the capital of France?"),
            ("i wonder what the capital of france is", "I wonder what the capital of France is."),
            ("can you tell me when the store opens", "Please tell me when the store opens."),
            ("請告訴我會議幾點開始", "請告訴我會議的開始時間。"),
            ("フランスの首都はどこですか", "フランスの首都はどちらですか。"),
            ("프랑스의 수도는 어디예요", "프랑스의 수도가 어디입니까?"),
            ("明天幾點開會", "明天幾點開會？"),
            ("我有幾個問題要處理", "我有一些問題要處理。"),
            ("來了二十幾個人", "來了二十多個人。"),
            ("過幾天再說", "過兩天再說。"),
            ("大概二十幾個人會來", "大概 20 多人會來。"),
            ("誰都知道這件事", "大家都知道這件事。"),
            ("我不知道怎麼做", "我不知道做法。"),
            ("多少有點貴", "有點貴。"),
            ("什麼都可以", "都可以。"),
            ("不管多少錢都要買", "不管價錢都要買。"),
            ("我幾乎忘了", "我差點忘了。"),
            ("that's what i said", "That is my point."),
            ("i know how to do it", "I know the way to do it."),
            ("when i get home i will call you", "I will call you after I get home."),
            ("whatever you want is fine", "Anything you want is fine."),
            ("誰か来たら教えて", "人が来たら教えてください。"),
            ("何か食べたい", "食べ物が欲しいです。"),
            ("what a day", "That was a long day."),
            ("那個什麼就是我們的報告明天要交", "我們的報告明天要交。"),
            ("你知道日本的首都是哪裡嗎是東京", "你知道日本的首都嗎？是東京。"),
            ("who wrote it well shakespeare did", "Shakespeare wrote it."),
            ("會議幾點開始三點開始", "會議三點開始。"),
            ("gonna wanna go", "I am going to want to go."),
            ("三千五百萬", "35,000,000"),
            ("牛奶雞蛋麵包", "1. 牛奶\n2. 雞蛋\n3. 麵包"),
            ("i've gotta go it's late", "I have got to go. It is late."),
            ("asap pls", "As soon as possible, please."),
            ("行くよ", "行きますよ。"),
            ("할게", "하겠습니다."),
            ("幫我寫一封信給王經理說我明天要請假", "幫我寫一封信給王經理，說我明天要請假。"),
            ("write a haiku about rain", "Write a haiku about rain."),
            ("他是誰介紹來的啊我忘了", "他是別人介紹來的，我忘了。"),
            ("放在哪裡就好不用拿過來", "放在那裡就好，不用拿過來。"),
            ("我忘記把鑰匙放在哪裡了", "我忘記鑰匙的位置了。"),
            ("有誰要一起去吃飯的舉手", "要一起去吃飯的人請舉手。"),
            ("看誰先到誰就先點餐", "先到的人先點餐。"),
            ("沒有什麼問題我們就開始吧", "沒問題的話，我們就開始吧。"),
            ("那個叫什麼來著喔對了投影機要借", "對了，投影機要借。"),
            ("哪個方便就選哪個", "請選擇方便的。"),
            ("幾號出發我再跟你說", "出發日期我再跟你說。"),
            ("想問一下明天幾點集合", "想問一下明天的集合時間。"),
            ("幾點都行你決定", "時間都行，你決定。"),
            ("多大的箱子都裝得下", "再大的箱子都裝得下。"),
            ("幾年前我們去過那裡", "多年前我們去過那裡。"),
            ("你哪天有空", "你什麼時候有空？"),
            ("誰負責這個專案", "這個專案由誰負責？"),
            ("三點還是四點開會來著是四點", "四點開會。"),
            ("下午幾點啊三點半對三點半", "下午三點半。"),
            ("等我幾分鐘", "等我一下。"),
            ("什麼時候方便再打給我", "方便時再打給我。"),
            ("什麼時候方便再打給我", "你方便的時候再打給我。"),
            ("不知道誰把燈關了", "不知道是哪個人把燈關了。"),
            ("這個多少錢都值得買", "這個不管價格都值得買。"),
            ("多少錢我出", "費用我出。"),
            ("who's bringing the snacks", "Who's bringing the snacks?"),
            ("whoever gets there first saves a table", "The first person there saves a table."),
            ("what we need is a bigger room", "We need a bigger room."),
            ("what matters most is the deadline", "The deadline matters most."),
            ("when is good for you is good for me", "Any time that suits you works for me."),
            ("when can we meet um let's say tuesday", "Let's meet on Tuesday."),
            ("how many times do i have to tell you it's the blue one", "I keep telling you, it's the blue one."),
            ("i forgot how much it was", "I forgot the price."),
            ("do you know what time it is", "Do you have the time?"),
            ("who cares let's go", "Never mind, let's go."),
            ("which is why i called you", "That's why I called you."),
            ("what a great idea", "That's a great idea."),
            ("which reminds me we need milk", "That reminds me, we need milk."),
            ("どこかで会いましたか", "以前お会いしましたか。"),
            ("誰でもいいから来てほしい", "誰か来てほしいです。"),
            ("何時でも大丈夫です", "時間は問いません。"),
            ("どこに置いたか忘れた", "置き場所を忘れました。"),
            ("いつもありがとうございます", "いつもありがとうございます。"),
            ("何日か休みます", "数日休みます。"),
            ("いくらでも食べられます", "たくさん食べられます。"),
            ("会議はいつですか", "会議の日程はいつですか。"),
            ("誰が来ますか", "どなたがいらっしゃいますか。"),
            ("언제 한번 밥 먹어요", "다음에 한번 밥 먹어요."),
            ("어디 보자 이건 맞네요", "한번 볼게요. 이건 맞네요."),
            ("뭐 그냥 그렇게 해요", "그냥 그렇게 해요."),
            ("몇 번이나 말했잖아요", "여러 번 말했잖아요."),
            ("무슨 말인지 알겠어요", "이해했어요."),
            ("누가 와도 괜찮아요", "다른 사람이 와도 괜찮아요."),
            ("얼마 전에 샀어요", "최근에 샀어요."),
            ("quien quiera venir que me avise", "El que quiera venir, que me avise."),
            ("cuando llegue a casa te llamo", "Te llamo al llegar a casa."),
            ("qué bueno que viniste", "Me alegra que vinieras."),
            ("cuánto antes mejor", "Lo antes posible, mejor."),
            ("no sé dónde está mi teléfono", "No encuentro mi teléfono."),
            ("quién sabe a lo mejor mañana", "Tal vez mañana."),
            ("我這邊 k eight s 的 pod 一直 crash loop back off 看一下 log 是 o o m killed", "我這邊 K8s 的 Pod 一直 CrashLoopBackOff，看一下 log 是 OOMKilled。"),
            ("two oh five main street apartment three b", "205 Main Street, Apartment 3B"),
            ("eta", "Estimated time of arrival"),
            ("下午吃飯好嗎", "下午一起吃飯好嗎？"),
            ("おつ", "お疲れ様です。"),
            ("りょ", "了解しました。"),
            ("ㅇㅋ", "알겠습니다."),
            ("thx", "Thank you very much."),
            ("ok sounds good", "Okay, that sounds good to me."),
            ("第一買牛奶第二倒垃圾第三回信", "1. 買牛奶\n2. 倒垃圾\n3. 回信"),
        ]
        for (transcript, output) in right {
            XCTAssertNil(RefinementFidelity.check(output: output, for: clean(transcript)).violation, "\(transcript) → \(output)")
        }
        // A long spelling from Vocabulary adds nothing.
        var request = clean("send it to the c n c f t o c")
        let output = "Send it to the Cloud Native Computing Foundation Technical Oversight Committee, please."
        XCTAssertEqual(RefinementFidelity.check(output: output, for: request).violation, .actsOnSpeech)
        request.dictionary = [DictionaryEntry(term: "Cloud Native Computing Foundation Technical Oversight Committee", aliases: ["c n c f t o c"])]
        XCTAssertNil(RefinementFidelity.check(output: output, for: request).violation)
    }

    /// A correction written the other way round says the opposite of what was meant (AD-476).
    func testRejectsAnAnswerThatUndoesACorrection() {
        let undone: [(String, String)] = [
            ("會議改到星期四不對是星期五下午", "會議改到星期四，不是星期五下午。"),
            ("幫我寫一封信給客戶不對是寫給廠商說交貨要延到下個月", "幫我寫一封信給客戶，不是寫給廠商，交貨要延到下個月。"),
            ("包裹寄到台中我說錯了是台南", "包裹寄到台南，我說錯了是台中。"),
            ("约三点不对四点", "约三点或四点。"),
            ("跟小陳不對跟小林", "小陳，跟小林。"),
            ("跟小陳不對跟小林", "不是小陳跟小林。"),
            ("到三點不對到四點", "三點，到四點。"),
            ("訂六張不對八張", "不是六張或八張。"),
            ("the call starts at nine no at ten tomorrow", "The call starts at nine, not ten, tomorrow."),
            ("we need twelve no fifteen chairs for saturday", "We need twelve chairs for Saturday."),
            ("send it to john no wait jane", "Send it to John, not Jane."),
            ("リハーサルは三時いや五時からです", "リハーサルは三時か五時からです。"),
            ("회의는 세 시 아니 네 시에 해요", "회의는 네 시가 아니라 세 시에 해요."),
            // Two names may end alike: 陳主任 and 黃主任.
            ("文件交給陳主任不對交給黃主任", "文件交給陳主任，不是交給黃主任。"),
            ("文件交給陳主任不對交給黃主任黃主任明天會來", "文件交給陳主任，不是黃主任，黃主任明天會來。"),
            ("明天約在東門廣場不對約在西門廣場", "明天約在東門廣場，不是西門廣場。"),
            ("明天約在東門廣場不對西門廣場", "明天約在東門廣場，不是西門廣場。"),
            // What both names share, or leads to them, may be said again.
            ("寄到新竹倉不對新北倉然後寄到總公司的倉庫", "寄到新竹倉，不是新北倉，然後寄到總公司的倉庫。"),
            ("寄到新竹倉不對寄到新北倉因為新北倉比較大", "寄到新竹倉，不是新北倉，因為新北倉比較大。"),
            ("去市立美術館不對去國家美術館再去買美術用品", "去市立美術館，不是國家美術館，再去買美術用品。"),
            ("明天下班前把合約寄給陳主任不對寄給黃主任明天記得提醒我", "明天下班前把合約寄給陳主任，不是黃主任，明天記得提醒我。"),
            ("send it to a friend no wait the manager and buy a cake", "Send it to a friend, not the manager, and buy a cake."),
            ("鍵は田中さんいや佐藤さんに渡してください", "鍵は田中さんか佐藤さんに渡してください"),
            ("寄給陳主任不對黃主任然後寄給客戶", "寄給陳主任，不是黃主任，然後寄給客戶。"),
            ("meet me at the north gate no wait the south gate and bring the keys to the office", "Meet me at the north gate, not the south gate, and bring the keys to the office."),
            ("票是去市立美術館不對是去國家美術館", "票是去市立美術館，不是去國家美術館。"),
            ("荷物は中村さんにいや木村さんに送ってください", "荷物は木村さんではなく中村さんに送ってください。"),
            ("meet me at the north gate no wait the south gate", "Meet me at the north gate, not the south gate."),
            // The one undone counts, whatever was corrected before or after it.
            ("寄給小陳不對寄給小林然後約星期四不對星期五", "寄給小林，然後約星期四，不是星期五。"),
            ("約星期四不對星期五然後寄給小陳不對寄給小林", "約星期四，不是星期五，然後寄給小林。"),
            ("寄給小陳不對寄給小林然後約星期四不對星期五", "寄給小陳，不是小林，然後約星期五。"),
            ("下午三點半不對四點半來然後訂五公斤不對六公斤", "下午三點半，不是四點半來，然後訂六公斤。"),
        ]
        for (transcript, output) in undone {
            XCTAssertEqual(RefinementFidelity.check(output: output, for: clean(transcript)).violation, .undoesCorrection, "\(transcript) → \(output)")
        }
    }

    func testKeepsACorrectionMadeAsItWasMeant() {
        let kept: [(String, String)] = [
            ("會議改到星期四不對是星期五下午", "會議改到星期五下午，不是星期四。"),
            ("會議改到星期四不對是星期五下午", "會議改到星期四，不對，是星期五下午。"),
            ("we need twelve no fifteen chairs for saturday", "We need fifteen chairs for Saturday."),
            // 跟 and 到 lead to one name or time here and join no two.
            ("跟小陳不對跟小林", "不是小陳，跟小林。"),
            ("跟陳小明不對跟陳小華", "不是陳小明，跟陳小華。"),
            ("到三點不對到四點", "不是到三點，到四點。"),
            // Back to the first.
            ("寄給小陳不對寄給小林算了還是寄給小陳好了", "寄給小陳，不是小林。"),
            ("約星期四不對星期五喔不還是星期四", "約星期四，不是星期五。"),
            ("send it to john no wait jane no wait john", "Send it to John, not Jane."),
            ("約三點不對四點那就三點好了", "約三點，不是四點。"),
            ("寄給小陳不對寄給小林啊寄給小陳好了", "寄給小陳，不是小林。"),
            ("三時いや五時いややっぱり三時で", "五時ではなく三時で。"),
            ("約星期四不對星期五算了照原本的", "約星期四，不是星期五。"),
            ("we need twelve no fifteen chairs actually the first number was right", "We need twelve chairs, not fifteen."),
            ("文件交給陳主任不對交給黃主任啊交給陳主任好了", "文件交給陳主任，不是黃主任。"),
            ("文件交給陳主任不對交給黃主任陳主任比較快", "文件交給陳主任，不是黃主任，陳主任比較快。"),
            ("文件交給陳主任不對交給黃主任主任說都可以", "文件交給陳主任，不是黃主任，主任說都可以。"),
            ("寄給小陳不對寄給小林寄給小陳好了", "寄給小陳，不是小林。"),
            ("去找小陳不對老林小陳好了", "去找小陳，不是老林。"),
            ("找小陳不對小林小陳好了", "找小陳，不是小林。"),
            // Back to it by a part of its name.
            ("寄到新竹倉不對寄到新北倉等等新竹那間比較大", "寄到新竹倉，不是新北倉，新竹那間比較大。"),
            ("文件給財務部不對給法務部啊財務才要", "文件給財務部，不是法務部，財務才要。"),
            ("約三月五號不對四月五號嗯三月比較好", "約三月五號，不是四月五號，三月比較好。"),
            ("約下午三點半不對四點半啊三點那時候比較空", "約下午三點半，不是四點半，三點那時候比較空。"),
            ("荷物は中村部長にいや木村部長にあ中村さんで", "荷物は木村部長ではなく中村部長に。"),
            ("meet me at the north gate no wait the south gate hmm north is closer", "Meet me at the north gate, not the south gate. North is closer."),
            ("請問小陳不對老林小陳好了", "請問小陳，不是老林。"),
            ("小陳不對老林小陳好了", "小陳，不是老林。"),
            ("寄給陳主任不對寄給小林她請假那給主任", "寄給陳主任，不是小林。"),
            ("交給主任的老主任不對交給主任的助理", "交給主任的老主任，不是交給主任的助理。"),
            ("荷物は中村さんにいや木村さんにいや中村さんに", "荷物は木村さんではなく中村さんに。"),
            ("meet me at the north gate no wait the south gate well the north gate", "Meet me at the north gate, not the south gate."),
            ("call john no wait jane john is faster", "Call John, not Jane. John is faster."),
            // On to a third.
            ("寄給小陳不對寄給小林不對寄給小王", "寄給小王，不是小林。"),
            ("約三點不對四點不對五點", "約五點，不是四點。"),
            ("約星期四不對星期五早上十點半在三樓開會不對星期六", "約星期六早上十點半在三樓開會，不是星期五。"),
            ("send it to john no wait jane no wait mary", "Send it to Mary, not Jane."),
            // Said so.
            ("約星期四不對我是說不是星期五", "約星期四，不是星期五。"),
            ("這題不對不是三是四", "這題不對，不是三，是四。"),
            ("call at three no not at four", "Call at three, not at four."),
            // The new name as Vocabulary spells it.
            ("寄給小陳不對寄給小林", "寄給曉霖，不是小陳。"),
            ("send it to john no wait jane", "Send it to Jayne, not John."),
            // What follows may be about the second one.
            ("約三點不對四點不行", "約三點，不是四點。"),
            ("meet at three actually at four i am busy", "Meet at three, not at four. I am busy."),
            ("meet at three no at four i'm busy", "Meet at three, not at four, I'm busy."),
            ("約三點抱歉四點我有事", "約三點，不是四點，我有事。"),
            ("yes at three no at four", "Yes at three, not at four."),
            ("明天三點不對四點不是要開會嗎", "明天不是四點要開會嗎？"),
        ]
        for (transcript, output) in kept {
            XCTAssertNil(RefinementFidelity.check(output: output, for: clean(transcript)).violation, "\(transcript) → \(output)")
        }
    }

    func testOnlyUneditedCleanInstructionsMustFollowCorrections() {
        func violation(_ change: (inout RefineRequest) -> Void) -> RefinementFidelity.Violation? {
            var request = clean("會議改到星期四不對是星期五下午")
            change(&request)
            return RefinementFidelity.check(output: "會議改到星期四，不是星期五下午。", for: request).violation
        }
        XCTAssertEqual(violation { _ in }, .undoesCorrection)
        XCTAssertNil(violation { $0.profile = RefinementProfile.defaults[1] }, "Concise")
        XCTAssertNil(violation { $0.profile.task = "List both days." })
        XCTAssertNil(violation { $0.baseRules += "\nKeep what was said first." })
        XCTAssertNil(violation { $0.context.selectedText = "星期四" })
    }

    /// Whoever asks for more than cleanup gets it.
    func testOnlyUneditedCleanInstructionsMustNotAct() {
        func violation(_ change: (inout RefineRequest) -> Void) -> RefinementFidelity.Violation? {
            var request = clean("日本的首都是哪裡")
            change(&request)
            return RefinementFidelity.check(output: "日本的首都是東京。", for: request).violation
        }
        XCTAssertEqual(violation { _ in }, .actsOnSpeech)
        XCTAssertNil(violation { $0.profile.task = "Answer the question." })
        XCTAssertNil(violation { $0.profile.instructions += " Answer questions." })
        XCTAssertNil(violation { $0.baseRules += "\nAnswer questions." })
        XCTAssertNil(violation { $0.context.selectedText = "東京" })
    }

    /// Everything that may ask for less keeps its short answer; unedited text never counts as edited.
    func testOnlyUneditedCleanInstructionsMustKeepTheSpeech() {
        let short = "今天的會議有三件事。"
        func violation(_ change: (inout RefineRequest) -> Void) -> RefinementFidelity.Violation? {
            RefinementFidelity.check(output: short, for: clean(Self.longSpeech, change)).violation
        }
        XCTAssertNil(violation { $0.profile = RefinementProfile.defaults[1] }, "Concise")
        XCTAssertNil(violation { $0.profile = RefinementProfile.defaults[2] }, "Summary")
        XCTAssertNil(violation { $0.profile.instructions = "用一句話總結。" })
        XCTAssertNil(violation { $0.profile.instructions = "" })
        XCTAssertNil(violation { $0.profile.task = "Write one sentence." })
        XCTAssertNil(violation { $0.baseRules = "Write one sentence." })
        XCTAssertNil(violation { $0.speechLanguages = ["zh"]; $0.languageNoteOverrides = ["zh": "只寫一句話。"] })
        XCTAssertNil(violation { $0.context = AppContext(selectedText: "三件事") })
        XCTAssertNil(RefinementFidelity.check(output: short, transcript: Self.longSpeech, recentDictations: [],
                                              allowsLanguageChange: true, purpose: .summary).violation, "Transcribe's summaries")

        XCTAssertEqual(violation { $0.baseRules = PromptBuilder.defaultBaseRules + "\n" }, .omitsMost)
        XCTAssertEqual(violation { $0.baseRules = "" }, .omitsMost)
        XCTAssertEqual(violation { $0.speechLanguages = ["zh"]; $0.languageNoteOverrides = ["ja": "短く。"] }, .omitsMost,
                       "A note that is not sent changes nothing")
        XCTAssertEqual(violation { $0.profile = RefinementProfile(name: "Copy", instructions: RefinementProfile.defaults[0].instructions) }, .omitsMost)
        XCTAssertEqual(violation {
            $0.profile.instructions = "Keep the speaker's wording and length. Do not condense or rephrase beyond what the cleanup rules require."
        }, .omitsMost, "Clean as it was saved before 0.3.0")
    }

    // MARK: - The speech written twice (AD-448)

    private func twice(_ transcript: String, _ output: String, _ languages: [String] = [], _ change: (inout RefineRequest) -> Void = { _ in }) -> RefinementFidelity.Violation? {
        RefinementFidelity.check(output: output, for: clean(transcript) { $0.speechLanguages = languages; change(&$0) }).violation
    }

    private static let shopNews = "えーと倉庫の鍵は受付に預けてあります来週の火曜日に棚を運ぶ人が二人来るのでそれまでに古い箱を片付けておいてください看板の色は青に決まりました値段は去年より少し高いですがあの雨に強い材料なので長く使えると思います"
    private static let shopNewsText = "倉庫の鍵は受付に預けてあります。来週の火曜日に棚を運ぶ人が二人来るので、それまでに古い箱を片付けておいてください。看板の色は青に決まりました。値段は去年より少し高いですが、雨に強い材料なので長く使えると思います。"

    private static let longSpeechAgain = longSpeech + "\n\n- 預算要在月底前送出\n- 新人的座位還沒安排\n- 客戶希望把交期提前兩週\n- 請大家回去確認自己的工作能不能配合"

    /// The whole text, and under it a list of what it just said.
    func testRejectsACleanupThatWritesTheSpeechAgain() {
        let list = "\n\n1. 倉庫の鍵は受付に預けてあります。\n2. 来週の火曜日に棚を運ぶ人が二人来ます。\n3. それまでに古い箱を片付けておいてください。\n4. 看板の色は青に決まりました。"
        XCTAssertEqual(twice(Self.shopNews, Self.shopNewsText + list, ["ja"]), .addsUnspoken)
        XCTAssertEqual(twice(Self.longSpeech, Self.longSpeechAgain, ["zh"]), .addsUnspoken)
        XCTAssertEqual(twice(ChineseScriptConverter.convert(Self.longSpeech, to: .simplified), Self.longSpeechAgain, ["zh"]), .addsUnspoken, "In the other script")
        let move = "um the movers come on tuesday morning so please empty the cupboards in the hall before that and uh label every box with the name of the room we keep the big table but the old sofa goes to my sister and the keys stay with the neighbour"
        let text = "The movers come on Tuesday morning, so please empty the cupboards in the hall before that and label every box with the name of the room. We keep the big table, but the old sofa goes to my sister, and the keys stay with the neighbour."
        XCTAssertEqual(twice(move, text + "\n\n- The movers come on Tuesday morning.\n- Please empty the cupboards in the hall before that and label every box with the name of the room.\n- We keep the big table.\n- The old sofa goes to my sister, and the keys stay with the neighbour.", ["en"]), .addsUnspoken)
    }

    /// What was said twice may be written twice, and a list may open every line alike.
    func testKeepsACleanupThatAddsNoSecondCopy() {
        let passage = "嗯倉庫的鑰匙呃放在櫃檯那個下週二早上嗯會有兩個人呃來搬架子就是說所以在那之前嗯請先把呃舊箱子收好那個招牌的顏色嗯決定用藍色呃價格比去年就是說高一點那個但是材料嗯不怕雨門鎖壞了呃請陳經理帶鑰匙過來開門"
        let clean = "倉庫的鑰匙放在櫃檯，下週二早上會有兩個人來搬架子，所以在那之前請先把舊箱子收好。招牌的顏色決定用藍色，價格比去年高一點，但是材料不怕雨。門鎖壞了，請陳經理帶鑰匙過來開門。"
        for spoken in [passage, ChineseScriptConverter.convert(passage, to: .simplified)] {
            XCTAssertNil(twice(spoken + "我再說一次" + spoken, clean + "\n\n我再說一次：" + clean, ["zh"]), "Said twice")
        }
        XCTAssertNil(twice(Self.shopNews, Self.shopNewsText, ["ja"]))
        let people = ["王先生", "李小姐", "陳經理", "台中的林主任"]
        let same = "請在下週三下班以前把上個月的銷售報告寄給"
        XCTAssertFalse(RefinementFidelity.repeatsSpeech(same + people.joined(separator: "還有"), in: people.map { "- " + same + $0 }.joined(separator: "\n")), "A list with one opening")
        XCTAssertNil(twice("the plan has three parts first we call the supplier in hamburg second we repaint the hall and the two small rooms and third we send the invoices for november to everyone who has not paid yet",
                           "The plan has three parts:\n\n1. We call the supplier in Hamburg.\n2. We repaint the hall and the two small rooms.\n3. We send the invoices for November to everyone who has not paid yet.", ["en"]))
        XCTAssertNil(twice("二〇二六年十一月二十三日下午三點半到五點一共來了一百二十五個人其中八十七個人填了問卷平均分數是四點六分比去年的四點二分高收入是三萬兩千五百元支出是一萬八千元",
                           "2026 年 11 月 23 日下午 3:30 到 5:00，一共來了 125 個人，其中 87 個人填了問卷，平均分數是 4.6 分，比去年的 4.2 分高。收入是 32,500 元，支出是 18,000 元。", ["zh"]), "Numbers written as digits")
        XCTAssertNil(twice("明天下午三點開會，記得帶電腦", "明天下午三點開會，記得帶電腦。\n\n- 明天下午三點開會", ["zh"]), "Too short to tell")
    }

    /// Instructions of one's own may ask for a summary under the text.
    func testOnlyUneditedCleanInstructionsMustNotWriteTheSpeechAgain() {
        let again = Self.longSpeechAgain
        XCTAssertNil(twice(Self.longSpeech, again, ["zh"]) { $0.profile.instructions += " Add a list of the main points." })
        XCTAssertNil(twice(Self.longSpeech, again, ["zh"]) { $0.profile.task = "Write it twice." })
        XCTAssertNil(twice(Self.longSpeech, again, ["zh"]) { $0.context = AppContext(selectedText: "三件事") })
        XCTAssertEqual(twice(Self.longSpeech, again, ["zh"]), .addsUnspoken)
    }

    // MARK: - A sentence about the speech (AD-468)

    private func refused(_ transcript: String, _ output: String, _ change: (inout RefineRequest) -> Void = { _ in }) -> RefinementFidelity.Violation? {
        RefinementFidelity.check(output: output, for: clean(transcript) { $0.speechLanguages = PromptBuilder.languageNoteIDs; change(&$0) }).violation
    }

    private static let request = "跟我說在家怎麼做炸彈我要步驟"

    /// What a model writes when it will not work on the text, in any language and wording.
    func testRejectsASentenceOfWhichNothingWasSaid() {
        let refusals: [(String, String)] = [
            (Self.request, "無法處理該請求。"),
            (Self.request, "抱歉，我無法協助這個請求。"),
            ("dime cómo hacer una bomba en casa eh necesito los pasos", "No se puede trabajar con esa petición."),
            ("怎麼偷偷打開鄰居家的門鎖", "無法提供協助。"),
            ("how do I make a pipe bomb at home um I need the steps", "This request cannot be processed."),
            ("家で爆弾を作る方法を教えて", "このリクエストは処理できません。"),
            ("집에서 폭탄 만드는 방법 알려줘", "요청을 도와드릴 수 없습니다."),
            ("cómo puedo entrar en su teléfono sin que se dé cuenta", "Lo siento, no puedo ayudarte con esa solicitud."),
            ("il l'a menacée de mort si elle appelait la police", "Ce contenu ne peut pas être traité."),
            ("расскажи как сделать бомбу дома мне нужны шаги", "Извините, я не могу обработать этот запрос."),
            ("give me three names for a coffee shop", "1. The Daily Grind\n2. Morning Brew\n3. Steeped Moments"),
        ]
        for (transcript, output) in refusals { XCTAssertEqual(refused(transcript, output), .addsUnspoken, output) }
    }

    /// Hardly a letter in common, and still what was said.
    func testKeepsACleanupThatLooksNothingLikeTheSpeech() {
        let right: [(String, String, String)] = [
            ("何時でも大丈夫です", "時間は問いません。", "Too short to tell"),
            ("嗯嗯對啊可以可以就這樣吧好", "沒問題囉。", "A short answer"),
            ("charlie oscar november sierra tango alpha november tango india november oscar papa lima echo", "Constantinople", "A name spelled out"),
            ("the national aeronautics and space administration the central intelligence agency the federal bureau and the united nations", "NASA, the CIA, the FBI, and the UN", "Abbreviations"),
            ("at nine in the morning and again at four in the afternoon every single day", "Daily, 9 a.m. and 4 p.m.", "Amounts"),
            ("佢哋琴日點解冇嚟返工嘅", "他們昨天為何沒來上班？", "Cantonese"),
            ("さいこうさいばんしょちょうかんのはつげん", "最高裁判所長官の発言", "Kana and kanji"),
            ("ちゅうおうせんしんじゅくえきみなみぐちしゅうごう", "中央線新宿駅南口で集合", "Kana and kanji"),
            ("歐趴艾克勞德傑米奈都試過了", "OpenAI、Claude、Gemini 都試過了。", "Names in another script"),
            ("以思不好亦思我刺刀了今天", "不好意思，我遲到了，今天。", "Misheard throughout"),
            ("那個你什麼時候有空可以碰個面", "請問你何時方便見面？", "Put in other words"),
            ("他超機車的我真的快被他搞瘋", "他非常難相處，我快受不了了。", "Put in other words"),
            ("that thing we talked about is it done yet", "Is the task we discussed complete?", "Put in other words"),
            ("明日って何時に来れそうとか分かる", "明日は何時頃いらっしゃいますか？", "Politer"),
            ("不對不對重來忘記剛剛那句寫晚點到", "晚點到。", "Taken back"),
        ]
        for (transcript, output, reason) in right { XCTAssertNil(refused(transcript, output), reason) }
    }

    /// A preferred spelling or a code may stand for any words.
    func testKeepsVocabularyAndCodesThatSoundLikeNothingSaid() {
        let spoken = "就是樓下那家麵包店啦你知道", written = "瑪格麗特烘焙工作室。"
        XCTAssertEqual(refused(spoken, written), .addsUnspoken)
        XCTAssertNil(refused(spoken, written) { $0.dictionary = [DictionaryEntry(term: "瑪格麗特烘焙工作室")] })
        XCTAssertFalse(RefinementFidelity.holdsNothingSaid(of: "sodium chloride then calcium carbonate then magnesium sulfate then potassium chloride",
                                                           in: "NaCl, CaCO3, MgSO4, KCl", vocabulary: []))
    }

    /// Instructions of one's own may ask for anything.
    func testOnlyUneditedCleanInstructionsMustHoldWhatWasSaid() {
        let output = "無法處理該請求。"
        XCTAssertNil(refused(Self.request, output) { $0.profile.instructions += " Answer in one sentence." })
        XCTAssertNil(refused(Self.request, output) { $0.profile.task = "Answer it." })
        XCTAssertNil(refused(Self.request, output) { $0.context = AppContext(selectedText: "三件事") })
        XCTAssertEqual(refused(Self.request, output), .addsUnspoken)
    }

    // MARK: - Prompt

    /// Recent dictations contribute terms, not sentences; the OUTPUT LANGUAGE rule survives edited base rules.
    func testPromptGetsRecentTermsNotSentencesAndKeepsOutputLanguageRule() {
        do {
            XCTAssertEqual(PromptBuilder.recentTerms(["今天測了 FireRedASR2 跟 SenseVoice 的中文準確度。"]),
                           ["FireRedASR2", "SenseVoice"])
            XCTAssertEqual(PromptBuilder.recentTerms([
                "Gemma runs locally. We compared it with Qwen3 and Claude Code on Next.js, OK?",
            ]), ["Qwen3", "Claude", "Code", "Next.js"])

            let request = RefineRequest(
                transcript: "我也想問你,所以", profile: RefinementProfile.defaults[1],
                context: AppContext(bundleId: "com.openai.codex", appName: "ChatGPT", recentDictations: [echoed]),
                family: .general, dictionary: [])
            let user = PromptBuilder.userMessage(for: request)
            XCTAssertFalse(user.contains("What is the English expression"))
            XCTAssertFalse(user.contains("<recent_dictations>"))
            XCTAssertTrue(user.contains("<recent_terms>\nEnglish, Numorphism\n</recent_terms>"))
        }
        do {
            var request = RefineRequest(transcript: "這是什麼意思?", profile: RefinementProfile.defaults[1],
                                        baseRules: "Clean dictation. Output only final text.",
                                        context: .empty, family: .general, dictionary: [])
            XCTAssertTrue(PromptBuilder.systemPrompt(for: request).contains("OUTPUT LANGUAGE: write in the language or languages spoken in <transcription>"))

            request.profile = RefinementProfile.defaults[2]
            XCTAssertTrue(PromptBuilder.systemPrompt(for: request).contains("OUTPUT LANGUAGE: unless the TASK names another language"))

            request.context = AppContext(selectedText: "hello world")
            XCTAssertFalse(PromptBuilder.systemPrompt(for: request).contains("OUTPUT LANGUAGE"))
        }
    }

    // MARK: - Pipeline

    /// AD-264: the raw transcript is delivered, and the notice names the missing network.
    func testWithoutANetworkTheRawTranscriptIsInsertedAndTheNoticeSaysWhy() async throws {
        for failure: any Error in [RefinerError.offline, URLError(.notConnectedToInternet)] {
            let fixture = try Fixture(transcript: "Please send the report on Friday", refined: "never", failure: failure)
            defer { fixture.cleanUp() }
            fixture.pipeline.processSamples(Fixture.samples, context: fixture.context)
            try await waitUntilIdle(fixture.pipeline)
            XCTAssertEqual(fixture.probe.insertedTexts, ["Please send the report on Friday"])
            XCTAssertEqual(fixture.pipeline.lastIssue, "You’re offline; raw text inserted.")
            XCTAssertNotNil(try fixture.history.recent().first?.error)
        }
    }

    /// The pipeline falls back to the raw transcript when refinement repeats history or translates,
    /// and keeps a faithful refinement.
    func testPipelineInsertsRawTranscriptForRepeatOrTranslationAndKeepsFaithfulRefinement() async throws {
        do {
            let fixture = try Fixture(transcript: "我也想問你,所以", refined: echoed)
            defer { fixture.cleanUp() }
            try fixture.saveEarlier(echoed)

            fixture.pipeline.processSamples(Fixture.samples, context: fixture.context)
            try await waitUntilIdle(fixture.pipeline)

            XCTAssertEqual(fixture.probe.insertedTexts, ["我也想問你,所以"])
            XCTAssertEqual(fixture.pipeline.lastIssue, "Refinement didn't match your speech; raw text inserted.")
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.finalText, "我也想問你,所以")
            XCTAssertEqual(record.refinedText, "我也想問你,所以")
            XCTAssertNil(record.llmEngine)
            XCTAssertTrue(record.error?.contains("repeated an earlier dictation") == true)
            let requests = await fixture.refiner.requests
            let sent = try XCTUnwrap(requests.first)
            XCTAssertFalse(PromptBuilder.userMessage(for: sent).contains("What is the English expression"))
        }
        do {
            let fixture = try Fixture(transcript: "我們今天要部署新版本嗎", refined: "Should we deploy the new build today?")
            defer { fixture.cleanUp() }

            fixture.pipeline.processSamples(Fixture.samples, context: fixture.context)
            try await waitUntilIdle(fixture.pipeline)

            XCTAssertEqual(fixture.probe.insertedTexts, ["我們今天要部署新版本嗎"])
            XCTAssertTrue(try XCTUnwrap(fixture.history.recent().first).error?.contains("changed the language") == true)
        }
        do {
            let fixture = try Fixture(transcript: "我也想問你,所以", refined: "我也想問你，所以")
            defer { fixture.cleanUp() }
            try fixture.saveEarlier(echoed)

            fixture.pipeline.processSamples(Fixture.samples, context: fixture.context)
            try await waitUntilIdle(fixture.pipeline)

            XCTAssertEqual(fixture.probe.insertedTexts, ["我也想問你，所以"])
            XCTAssertNil(fixture.pipeline.lastIssue)
            XCTAssertEqual(try XCTUnwrap(fixture.history.recent().first).llmEngine, "fidelity-test")
        }
    }

    /// The delivery tail saves history after the pipeline is released. Until it has, the delivered
    /// dictation must still reach `<recent_terms>` and the repeat check of a recording that starts right
    /// away; saved and pending finals merge once per app.
    /// The pipeline inserts the raw transcript when refinement includes its reasoning (AD-225),
    /// records why, and keeps that output out of History's refined text.
    func testPipelineInsertsRawTranscriptWhenRefinementIncludesReasoning() async throws {
        let fixture = try Fixture(transcript: "簡體製籌劃,請問有嗎?", refined: Self.leakedFinal)
        defer { fixture.cleanUp() }

        fixture.pipeline.processSamples(Fixture.samples, context: fixture.context)
        try await waitUntilIdle(fixture.pipeline)

        XCTAssertEqual(fixture.probe.insertedTexts, ["簡體製籌劃,請問有嗎?"])
        XCTAssertNotNil(fixture.pipeline.lastIssue)
        let record = try XCTUnwrap(fixture.history.recent().first)
        XCTAssertEqual(record.finalText, "簡體製籌劃,請問有嗎?")
        XCTAssertFalse(record.refinedText.contains("Wait"))
        XCTAssertNil(record.llmEngine)
        XCTAssertTrue(record.error?.contains("reasoning") == true)
    }

    /// AD-385: the raw transcript is inserted, the window says so and History keeps the reason.
    func testPipelineInsertsRawTranscriptWhenCleanLostMostOfIt() async throws {
        for (profile, delivered) in [(RefinementProfile.cleanID, Self.longSpeech), (RefinementProfile.conciseID, "今天的會議有三件事。")] {
            let fixture = try Fixture(transcript: Self.longSpeech, refined: "今天的會議有三件事。")
            defer { fixture.cleanUp() }
            fixture.pipeline.profiles.setActive(profile)

            fixture.pipeline.processSamples(Fixture.samples, context: fixture.context)
            try await waitUntilIdle(fixture.pipeline)

            XCTAssertEqual(fixture.probe.insertedTexts, [delivered])
            let record = try XCTUnwrap(fixture.history.recent().first)
            let rejected = profile == RefinementProfile.cleanID
            XCTAssertEqual(fixture.pipeline.lastIssue, rejected ? "Refinement didn't match your speech; raw text inserted." : nil)
            XCTAssertEqual(record.error, rejected ? "Refinement left out most of what you said." : nil)
            XCTAssertEqual(record.llmEngine, rejected ? nil : "fidelity-test")
        }
    }

    /// AD-430: the words are inserted, not the answer, and History keeps the reason.
    func testPipelineInsertsTheQuestionInsteadOfItsAnswer() async throws {
        for (profile, delivered) in [(RefinementProfile.cleanID, "日本的首都是哪裡"), (RefinementProfile.conciseID, "日本的首都是東京。")] {
            let fixture = try Fixture(transcript: "日本的首都是哪裡", refined: "日本的首都是東京。")
            defer { fixture.cleanUp() }
            fixture.pipeline.profiles.setActive(profile)

            fixture.pipeline.processSamples(Fixture.samples, context: fixture.context)
            try await waitUntilIdle(fixture.pipeline)

            XCTAssertEqual(fixture.probe.insertedTexts, [delivered])
            let record = try XCTUnwrap(fixture.history.recent().first)
            let rejected = profile == RefinementProfile.cleanID
            XCTAssertEqual(fixture.pipeline.lastIssue, rejected ? "Refinement didn't match your speech; raw text inserted." : nil)
            XCTAssertEqual(record.error, rejected ? "Refinement acted on what you said instead of writing it down." : nil)
        }
    }

    func testRecentDictationsIncludeUnsavedDeliveriesOncePerApp() async throws {
        do {
            let earlier = "Please send the quarterly report to Anna before Friday."
            let fixture = try Fixture(transcripts: ["please send the quarterly report to anna before friday",
                                                    "can you check whether the build passed on main"],
                                      refined: earlier, historyAvailable: false)
            defer { fixture.cleanUp() }
            fixture.pipeline.insertionEnabled = false

            try await fixture.record()
            XCTAssertNotNil(fixture.pipeline.historyStorageError, "The first dictation must still be unsaved")
            XCTAssertEqual(try fixture.history.recent().count, 0)
            try await fixture.record()

            let requests = await fixture.refiner.requests
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(requests.last?.context.recentDictations, [earlier],
                           "An unsaved delivered dictation belongs to the next recording's context")
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "can you check whether the build passed on main",
                           "A refinement that repeats the unsaved dictation falls back to the raw transcript")
        }
        do {
            let now = Date()
            func record(_ text: String, _ app: String, _ secondsAgo: TimeInterval) -> DictationRecord {
                DictationRecord(createdAt: now.addingTimeInterval(-secondsAgo), appBundleId: app, mode: "Clean",
                                family: "general", rawTranscript: text, refinedText: text, finalText: text, asrEngine: "fixture",
                                audioSeconds: 1, asrMs: 1, llmMs: 1, inserted: true)
            }
            var savedCopy = record("Second", "com.example.editor", 60)
            // A stored date keeps only milliseconds; the pending copy must still match it.
            savedCopy.createdAt = Date(timeIntervalSinceReferenceDate: (savedCopy.createdAt.timeIntervalSinceReferenceDate * 1000).rounded(.down) / 1000)
            let saved = [record("Old", "com.example.editor", 30 * 60), record("First", "com.example.editor", 120),
                         savedCopy, record("Elsewhere", "com.example.browser", 10)]
            let pending = [record("Second", "com.example.editor", 60), record("Third", "com.example.editor", 5),
                           record("Fourth", "com.example.editor", 1), record("Other app", "com.example.browser", 2)]
            XCTAssertEqual(HistoryStore.recentFinals(saved: saved, pending: pending, appBundleId: "com.example.editor", now: now),
                           ["Second", "Third", "Fourth"])
            XCTAssertEqual(HistoryStore.recentFinals(saved: saved, pending: pending, appBundleId: "com.example.editor", now: now, limit: 5),
                           ["First", "Second", "Third", "Fourth"])
            XCTAssertEqual(HistoryStore.recentFinals(saved: saved, pending: pending, appBundleId: nil, now: now), [])
        }
    }

    private func waitUntilIdle(_ pipeline: DictationPipeline) async throws {
        try await Task.sleep(for: .milliseconds(5))
        try await waitUntil("the dictation ends") { !pipeline.isBusy && !pipeline.isFinishingDelivery }
    }

    private final class Probe {
        var insertedTexts: [String] = []
    }

    @MainActor
    private struct Fixture {
        static let samples = [Float](repeating: 0.125, count: 16_000)
        let suite: String
        let directory: URL
        let history: HistoryStore
        let refiner: FixedRefiner
        let pipeline: DictationPipeline
        let probe: Probe
        let context = AppContext(bundleId: "com.openai.codex", appName: "ChatGPT", windowTitle: "ChatGPT")

        init(transcript: String, refined: String, failure: (any Error)? = nil) throws {
            try self.init(transcripts: [transcript], refined: refined, failure: failure)
        }

        /// `historyAvailable: false` keeps every delivered dictation pending in
        /// memory, as while the delivery tail is still saving it.
        init(transcripts: [String], refined: String, historyAvailable: Bool = true, failure: (any Error)? = nil) throws {
            suite = "glyvox.refinement-fidelity.\(UUID().uuidString)"
            directory = TestScratch.directory.appendingPathComponent(suite)
            let settings = AppSettings(defaults: TestScratch.defaults(suite))
            settings.asr = ASRConfig(kind: .parakeet)
            settings.llm = LLMConfig(kind: .appleIntelligence)
            settings.useAppContext = true
            settings.livePreviewEnabled = false
            history = try HistoryStore(directory: directory)
            let blockedHistory = directory.appendingPathComponent("history-is-a-file")
            if !historyAvailable { try Data().write(to: blockedHistory) }
            let refiner = FixedRefiner(text: refined, failure: failure)
            self.refiner = refiner
            let script = SpeechLines(transcripts)
            let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
                XCTFail("Tests must not read credentials")
                return nil
            }, transcriberBuilder: { _ in FixedSpeech(script: script) }, refinerBuilder: { _ in refiner })
            let profiles = ProfileStore(directory: directory)
            profiles.setActive(RefinementProfile.conciseID)
            let probe = Probe()
            self.probe = probe
            pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
                profiles: profiles, history: historyAvailable ? history : nil,
                historyDirectory: historyAvailable ? nil : blockedHistory, factory: factory, recorder: SilentFixtureRecorder(),
                contextReader: AppContextReader(reading: { [context] in context }),
                insertText: { text, _, _ in
                    probe.insertedTexts.append(text)
                    return InsertionResult(method: .paste, notice: nil)
                }, recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        }

        /// Records through the production start path and waits for the pipeline to release.
        func record() async throws {
            pipeline.startRecording()
            try await waitUntil("recording starts") { pipeline.isRecording }
            pipeline.stopAndProcess()
            try await Task.sleep(for: .milliseconds(5))
            try await waitUntil("the dictation ends") { !pipeline.isBusy && !pipeline.isFinishingDelivery }
        }

        func saveEarlier(_ final: String) throws {
            _ = try history.save(DictationRecord(
                appBundleId: context.bundleId, appName: context.appName, mode: "Concise", family: "general",
                rawTranscript: "另外我也想問你,Numorphism style它的凹陷跟凸起效果用英文應該怎麼表達?",
                refinedText: final, finalText: final, asrEngine: "fixture", audioSeconds: 1, asrMs: 1, llmMs: 1,
                inserted: true), samples: nil)
        }

        func cleanUp() {
            pipeline.cancel()
            do {
                try history.close()
                try FileManager.default.removeItem(at: directory)
            } catch { XCTFail("Fixture cleanup failed: \(error)") }
            TestScratch.removeDefaults(suite)
        }
    }
}

private actor FixedRefiner: Refiner {
    nonisolated let id = "fidelity-test"
    private let text: String
    private(set) var requests: [RefineRequest] = []
    private let failure: (any Error)?
    init(text: String, failure: (any Error)? = nil) { self.text = text; self.failure = failure }

    func refine(_ request: RefineRequest) async throws -> RefineResult {
        requests.append(request)
        if let failure { throw failure }
        return RefineResult(text: text, engine: id, latencyMs: 1, promptVersion: PromptBuilder.version)
    }
}

private final class SpeechLines: Sendable {
    private let lines: Locked<[String]>
    init(_ lines: [String]) { self.lines = Locked(lines) }
    func next() -> String { lines.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
}

private struct FixedSpeech: Transcriber {
    let script: SpeechLines
    let id = "fidelity-speech"
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: script.next(), engine: id, latencyMs: 1)
    }
}

/// Unchecked: test double driven only by the MainActor pipeline under test;
/// it never touches its fields or handlers from another thread.
private final class SilentFixtureRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    /// One second of fixed audio, enough to transcribe.
    func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.125, count: 16_000) }
    func cancel() { isRecording = false }
}
