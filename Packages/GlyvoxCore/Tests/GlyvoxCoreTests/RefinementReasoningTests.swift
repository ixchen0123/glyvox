import XCTest
@testable import GlyvoxCore

/// AD-225 beyond Claude: reasoning that any provider or local server can leave in
/// the answer, in every language with a writing note, and the ordinary refinements
/// the check must keep. All samples are synthetic.
final class RefinementReasoningTests: XCTestCase {
    private func check(_ output: String, _ transcript: String, allowsLanguageChange: Bool = false,
                       purpose: RefinementFidelity.Purpose = .rewrite) -> RefinementFidelity.Checked {
        RefinementFidelity.check(output: output, transcript: transcript, recentDictations: [],
                                 allowsLanguageChange: allowsLanguageChange, purpose: purpose)
    }

    // MARK: - Structure (ModelReply)

    /// Harmony channels (gpt-oss), think blocks whose opening tag the chat template
    /// already wrote (DeepSeek R1, QwQ, Qwen3 thinking), empty think blocks (Qwen3
    /// /no_think), fences and quotes are cut by structure; an unclosed opening tag
    /// is left for the reasoning check.
    func testModelReplyKeepsOnlyTheFinalAnswer() {
        let answer = "Please send the report to Anna before Friday."
        let cases: [(String, String)] = [
            ("<|channel|>analysis<|message|>We need to capitalise Anna.<|end|><|start|>assistant<|channel|>final<|message|>\(answer)<|return|>", answer),
            ("<|start|>assistant<|channel|>final<|message|>\(answer)<|end|>", answer),
            ("analysisWe need to capitalise Anna and add a period.assistantfinal\(answer)", answer),
            ("The user wants Anna capitalised.\n</think>\n\n\(answer)", answer),
            ("<think>\n\n</think>\n\n\(answer)", answer),
            ("<THINK>Check the name.</THINK>\(answer)", answer),
            ("<thinking>Names first.</thinking>\n<reflection>Looks right.</reflection>\n\(answer)", answer),
            ("```\n\(answer)\n```", answer),
            ("```text\n\(answer)\n```", answer),
            ("\"\(answer)\"", answer),
            ("<think>\n\n</think>\n\n来週の会議は午後3時からです。", "来週の会議は午後3時からです。"),
            ("<think>Capitalise the names.", "<think>Capitalise the names."),
            ("Use <think> tags in the prompt.", "Use <think> tags in the prompt."),
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(ModelReply.finalText(raw), expected, raw)
            XCTAssertEqual(PromptBuilder.sanitize(raw), expected, raw)
        }
    }

    // MARK: - Rejected

    /// Deliberation in each language with a writing note, the forms gpt-oss and
    /// Qwen3 write without tags, Markdown labels, quoting the transcript and a
    /// second version of the answer.
    func testRejectsReasoningInEveryLanguage() {
        let cases: [(transcript: String, output: String)] = [
            // Japanese
            ("らいしゅうのかいぎはごごさんじからです",
             "来週の会議は午後3時からです。\n\n待って、「さんじ」は3時で合っています。\n\n最終的な回答：来週の会議は午後3時からです。"),
            ("らいしゅうのかいぎはごごさんじからです", "最終的な回答：来週の会議は午後3時からです。"),
            ("らいしゅうのかいぎはごごさんじからです", "来週の会議は午後3時からです。もう一度考え直します。"),
            ("らいしゅうのかいぎはごごさんじからです", "話者は「さんじ」と言っているので3時です。\n\n来週の会議は午後3時からです。"),
            // Korean
            ("내일 회의는 오후 세시에 시작합니다",
             "내일 회의는 오후 3시에 시작합니다.\n\n잠깐, 화자는 세시라고 말했으니 3시가 맞습니다.\n\n최종 답변: 내일 회의는 오후 3시에 시작합니다."),
            ("내일 회의는 오후 세시에 시작합니다", "최종 답변: 내일 회의는 오후 3시에 시작합니다."),
            ("내일 회의는 오후 세시에 시작합니다", "내일 회의는 오후 3시에 시작합니다. 다시 생각해 보면 맞습니다."),
            // Chinese, both scripts
            ("明天下午三點開會請大家準時",
             "明天下午三點開會，請大家準時。\n\n等等，說話者應該是指下午三點。\n\n修正後：明天下午三點開會，請大家準時。"),
            ("明天下午三点开会请大家准时", "明天下午三点开会，请大家准时。\n\n说话人可能是指下午三点。"),
            ("明天下午三点开会请大家准时", "让我重新检查一下。明天下午三点开会，请大家准时。"),
            ("明天下午三點開會請大家準時", "輸出：明天下午三點開會，請大家準時。"),
            // Spanish, French, German, Portuguese, Italian, Russian
            ("mañana enviamos el informe a maría antes de las cinco",
             "Mañana enviamos el informe a María antes de las cinco.\n\nEspera, la transcripción dice \"maría\", así que es un nombre.\n\nRespuesta final: Mañana enviamos el informe a María antes de las cinco."),
            ("mañana enviamos el informe a maría antes de las cinco", "Texto corregido: Mañana enviamos el informe a María antes de las cinco."),
            ("demain nous envoyons le rapport à marie avant cinq heures", "Texte corrigé : Demain, nous envoyons le rapport à Marie avant cinq heures."),
            ("demain nous envoyons le rapport à marie avant cinq heures", "Demain, nous envoyons le rapport à Marie avant cinq heures. Laisse-moi revoir la ponctuation."),
            ("morgen schicken wir den bericht an maria vor fünf uhr", "Morgen schicken wir den Bericht an Maria vor fünf Uhr.\n\nWarte, der Sprecher meint fünf Uhr."),
            ("morgen schicken wir den bericht an maria vor fünf uhr", "Korrigierter Text: Morgen schicken wir den Bericht an Maria vor fünf Uhr."),
            ("amanhã enviamos o relatório para maria antes das cinco", "Resposta final: Amanhã enviamos o relatório para Maria antes das cinco."),
            ("domani inviamo il rapporto a maria prima delle cinque", "Risposta finale: Domani inviamo il rapporto a Maria prima delle cinque."),
            ("завтра отправим отчёт марии до пяти часов", "Исправленный текст: Завтра отправим отчёт Марии до пяти часов."),
            // English forms seen from gpt-oss, Qwen3 and DeepSeek without a reasoning parser
            ("please send the report to anna before friday",
             "We need to output the cleaned transcript with Anna capitalised.\n\nPlease send the report to Anna before Friday."),
            ("please send the report to anna before friday",
             "Okay, the user wants me to clean this up.\n\nPlease send the report to Anna before Friday."),
            ("please send the report to anna before friday", "Thinking...\nPlease send the report to Anna before Friday."),
            ("please send the report to anna before friday", "Reasoning: Anna is a name.\n\nPlease send the report to Anna before Friday."),
            ("please send the report to anna before friday", "**Cleaned transcript:**\nPlease send the report to Anna before Friday."),
            ("please send the report to anna before friday", "**Output**: Please send the report to Anna before Friday."),
            ("please send the report to anna before friday",
             "Please send the report to Anna before Friday.\n\nPlease send the Report to Anna before Friday."),
            ("please send the report to anna before friday",
             "The sentence \"please send the report to anna before friday\" needs capitals.\n\nPlease send the report to Anna before Friday."),
            // A cut-off DeepSeek R1 reply: the think block never closed.
            ("please send the report to anna before friday", "<think>\nThe user wants capitals. Anna is a name"),
            // gpt-oss Harmony tokens a server passed through unparsed and unfinished.
            ("please send the report to anna before friday", "<|channel|>analysis<|message|>We need to capitalise Anna."),
        ]
        for (transcript, output) in cases {
            XCTAssertEqual(check(output, transcript).violation, .includesReasoning, output)
        }
    }

    /// What Claude Haiku 5.5 returned to a synthetic Japanese homophone sentence on
    /// 2026-12-21 through `glyvox refine`: English deliberation, then the answer.
    func testRejectsEnglishDeliberationAroundAJapaneseAnswer() {
        let output = """
        This is Japanese written in kana with no punctuation. The homophone 記者 (journalist) / 汽車 (train) / 帰社 (return to the office) / 騎射 is the likely intent here. The sentence "きしゃのきしゃがきしゃできしゃした" reads naturally as: 記者の記者が汽車で帰社した, meaning "The reporter's reporter returned to the company by train." Keeping the kanji for each word that fits:

        記者の記者が汽車で帰社した。
        """
        XCTAssertEqual(check(output, "きしゃのきしゃがきしゃできしゃした").violation, .includesReasoning)
        XCTAssertEqual(check(output, "きしゃのきしゃがきしゃできしゃした", allowsLanguageChange: true).violation, .includesReasoning)
    }

    /// An introduction with nothing after it is not an answer.
    func testRejectsAnIntroductionWithoutAnAnswer() {
        XCTAssertEqual(check("Here is the cleaned text:", "please send the report").violation, .includesReasoning)
        XCTAssertEqual(check("以下是整理後的文字：", "請寄報告").violation, .includesReasoning)
    }

    // MARK: - Repaired

    /// An introduction line or quotes wrapping the whole answer are removed, and
    /// the answer is delivered.
    func testRemovesIntroductionsAndWrappingQuotes() {
        let cases: [(transcript: String, output: String, expected: String)] = [
            ("please send the report to anna before friday", "Sure! Here's the cleaned up version:\n\nPlease send the report to Anna before Friday.",
             "Please send the report to Anna before Friday."),
            ("please send the report to anna before friday", "Here is the corrected text:\n\"Please send the report to Anna before Friday.\"",
             "Please send the report to Anna before Friday."),
            ("請在週五前把報告寄給安娜", "以下是整理後的文字：\n請在週五前把報告寄給安娜。", "請在週五前把報告寄給安娜。"),
            ("请在周五前把报告寄给安娜", "以下是修正后的文本：\n\n请在周五前把报告寄给安娜。", "请在周五前把报告寄给安娜。"),
            ("らいしゅうのかいぎはごごさんじからです", "以下が修正したテキストです：\n来週の会議は午後3時からです。", "来週の会議は午後3時からです。"),
            ("내일 회의는 오후 세시에 시작합니다", "다음은 수정된 텍스트입니다:\n내일 회의는 오후 3시에 시작합니다.", "내일 회의는 오후 3시에 시작합니다."),
            ("mañana enviamos el informe", "Aquí está el texto corregido:\nMañana enviamos el informe.", "Mañana enviamos el informe."),
            ("demain nous envoyons le rapport", "Voici le texte corrigé :\nDemain, nous envoyons le rapport.", "Demain, nous envoyons le rapport."),
            ("morgen schicken wir den bericht", "Hier ist der korrigierte Text:\nMorgen schicken wir den Bericht.", "Morgen schicken wir den Bericht."),
            ("あしたはあめです", "「明日は雨です。」", "明日は雨です。"),
            ("明天會下雨", "“明天會下雨。”", "明天會下雨。"),
        ]
        for (transcript, output, expected) in cases {
            let result = check(output, transcript)
            XCTAssertNil(result.violation, output)
            XCTAssertEqual(result.text, expected, output)
        }
    }

    // MARK: - Accepted

    /// Ordinary refinements in every language stay as they are, including ones that
    /// use the same words as deliberation because the speaker said them, lists the
    /// refinement laid out over several lines, and quotations the speaker made.
    func testKeepsOrdinaryRefinementsInEveryLanguage() {
        let cases: [(transcript: String, output: String)] = [
            ("please send the report to anna before friday", "Please send the report to Anna before Friday."),
            ("here's the summary we shipped the build on monday", "Here's the summary: we shipped the build on Monday."),
            ("note the office is closed on monday", "Note: the office is closed on Monday."),
            ("we need to output the csv file before the demo", "We need to output the CSV file before the demo."),
            ("okay so the user asked for dark mode can we add it this week",
             "Okay, so the user asked for dark mode. Can we add it this week?"),
            ("the speaker said quote ship it on friday unquote", "The speaker said, \"Ship it on Friday.\""),
            ("things to do tomorrow first send the report second call anna third book the room",
             "Things to do tomorrow:\n1. Send the report\n2. Call Anna\n3. Book the room"),
            ("the output looks fine and the answer is yes", "The output looks fine, and the answer is yes."),
            ("らいしゅうのかいぎはごごさんじからです", "来週の会議は午後3時からです。"),
            ("わしゃはたなかさんです", "話者は田中さんです。"),
            ("うーんちょっとかんがえさせてください", "うーん、ちょっと考えさせてください。"),
            ("내일 회의는 오후 세시에 시작합니다", "내일 회의는 오후 3시에 시작합니다."),
            ("음 좋아요 내일 봐요", "음, 좋아요. 내일 봐요."),
            ("明天下午三點開會請大家準時", "明天下午三點開會，請大家準時。"),
            ("明天要做三件事第一寄報告第二開會第三檢查原始文字的翻譯",
             "明天要做三件事：\n1. 寄報告\n2. 開會\n3. 檢查原始文字的翻譯"),
            ("等一下我開完會再打給你", "等一下，我開完會再打給你。"),
            ("說話者要先登記才能上台", "說話者要先登記才能上台。"),
            ("让我重新想一下这个流程", "让我重新想一下这个流程。"),
            ("mañana enviamos el informe a maría antes de las cinco", "Mañana enviamos el informe a María antes de las cinco."),
            ("espera aquí ya vuelvo", "Espera aquí, ya vuelvo."),
            ("demain nous envoyons le rapport à marie avant cinq heures", "Demain, nous envoyons le rapport à Marie avant cinq heures."),
            ("morgen schicken wir den bericht an maria vor fünf uhr", "Morgen schicken wir den Bericht an Maria vor fünf Uhr."),
            ("amanhã enviamos o relatório para maria antes das cinco", "Amanhã enviamos o relatório para Maria antes das cinco."),
            ("domani inviamo il rapporto a maria prima delle cinque", "Domani inviamo il rapporto a Maria prima delle cinque."),
            ("завтра отправим отчёт марии до пяти часов", "Завтра отправим отчёт Марии до пяти часов."),
            ("请把 readme 里的 build 步骤改成 moon run glyvox build", "请把 README 里的 build 步骤改成 `moon run glyvox:build`。"),
        ]
        for (transcript, output) in cases {
            let result = check(output, transcript)
            XCTAssertNil(result.violation, output)
            XCTAssertEqual(result.text, output, output)
        }
        // A profile task may rewrite freely; one marker is not enough there.
        XCTAssertNil(check("**Subject:** Friday report\n\nHi Anna, please send the report before Friday.",
                           "write an email asking anna to send the report before friday", allowsLanguageChange: true).violation)
    }

    // MARK: - Summaries

    /// A summary describes the transcript, so speakers, labels, Markdown and
    /// quotations are its content; deliberation and tags are still rejected.
    func testSummariesKeepTheirContentAndRejectDeliberation() {
        let transcript = "Alex: We ship on Friday.\nSam: I will write the release notes.\nAlex: The speaker for the demo is Kim."
        let accepted = [
            "Action items:\n- Alex ships on Friday.\n- Sam writes the release notes.",
            "**Decisions:**\n- Ship on Friday.\n\n**Follow-ups:**\n- Sam: release notes",
            "The speaker for the demo is Kim. Alex said \"We ship on Friday.\"",
            "決定事項：\n- 金曜日にリリース\n- サムがリリースノートを書く",
            "最終決定：週五發布。\n說話者 Alex 負責發布，Sam 撰寫發布說明。",
        ]
        for output in accepted {
            let result = check(output, transcript, allowsLanguageChange: true, purpose: .summary)
            XCTAssertNil(result.violation, output)
            XCTAssertEqual(result.text, output, output)
        }
        let rejected = [
            "Wait, let me reconsider who ships.\n\n- Alex ships on Friday.",
            "<think>Who ships?</think>- Alex ships on Friday.".replacingOccurrences(of: "</think>", with: ""),
            "- Alex ships on Friday.\n\n待って、もう一度考え直します。\n\n- Alex ships on Friday.",
        ]
        for output in rejected {
            XCTAssertEqual(check(output, transcript, allowsLanguageChange: true, purpose: .summary).violation, .includesReasoning, output)
        }
        let introduced = check("Here is the summary:\n\n- Alex ships on Friday.", transcript, allowsLanguageChange: true, purpose: .summary)
        XCTAssertNil(introduced.violation)
        XCTAssertEqual(introduced.text, "- Alex ships on Friday.")
    }
}
