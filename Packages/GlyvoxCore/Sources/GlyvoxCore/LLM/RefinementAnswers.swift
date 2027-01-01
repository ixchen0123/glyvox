import Foundation

/// Refinement that did what the speech asks for instead of writing it down (AD-430): "what is the capital
/// of France" came back as "The capital of France is Paris.", and a request for a letter as the letter.
///
/// Both checks let through whatever could be a cleanup. A question passes while anything in the answer
/// still asks, and when nothing was added that the speaker did not say.
extension RefinementFidelity {
    static func actsOnSpeech(_ transcript: String, in output: String, vocabulary: [String], speechLanguages: [String] = []) -> Bool {
        let heard = withoutNumerals(simplified(transcript))
        let produced = withoutNumerals(simplified(vocabulary.reduce(output) {
            $1.isEmpty ? $0 : $0.replacingOccurrences(of: $1, with: " ", options: .caseInsensitive)
        }))
        let added = added(produced, to: heard)
        return addsMost(added, in: produced, to: heard) || answersQuestion(transcript, in: output, added: added, speechLanguages: speechLanguages)
    }

    // MARK: - More than was said

    /// At least this much text the speaker did not say, and at least half of the answer.
    /// Numbers, list markers and punctuation never count.
    private static func addsMost(_ added: [String], in produced: String, to heard: String) -> Bool {
        let more = length(of: added), all = length(of: words(produced))
        return more >= 1 && more >= all / 2 && all > length(of: words(heard))
    }

    /// The share of what a short sentence takes in each script: 8 words or Chinese characters, 10 Korean
    /// syllables, 12 kana, 20 letters of a script written without spaces.
    private static func length(of words: [String]) -> Double {
        words.reduce(0) { total, word in
            guard let scalar = word.unicodeScalars.first else { return total }
            switch scalar.value {
            case 0x3040...0x30FF: return total + 1.0 / 12
            case 0xAC00...0xD7AF: return total + 1.0 / 10
            default: return total + (WritingScript.isUnspacedSoutheastAsian(scalar) ? 1.0 / 20 : 1.0 / 8)
            }
        }
    }

    /// Only digits are dropped here: 京 in 東京 is also a number to `isNumber`.
    private static func words(_ text: String) -> [String] {
        pieces(text).filter { !$0.unicodeScalars.allSatisfy { $0.properties.generalCategory == .decimalNumber } }
    }

    /// What the answer has and the transcript does not. A word recognition split, as in "note book", was said.
    private static func added(_ produced: String, to heard: String) -> [String] {
        let said = words(heard)
        let joined = said.filter { !$0.unicodeScalars.contains(where: isCJK) }.joined()
        var left = said.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return words(produced).filter { word in
            if let count = left[word], count > 0 {
                left[word] = count - 1
                return false
            }
            return word.unicodeScalars.contains(where: isCJK) || word.count < 3 || !joined.contains(word)
        }
    }

    // MARK: - An answer in place of the question

    /// A longer dictation is seldom one question, and what it adds may stand anywhere in it.
    private static let longestQuestion = 40

    private static func answersQuestion(_ transcript: String, in output: String, added: [String], speechLanguages: [String]) -> Bool {
        // First, since the patterns below look ahead to the end of the text.
        guard pieces(transcript).count <= longestQuestion else { return false }
        let heard = simplified(transcript).lowercased(), produced = simplified(output).lowercased()
        let asksAmount = matches(amountQuestion, heard), asksThing = matches(thingQuestion, heard)
        guard asksAmount || asksThing, !matches(stillAsks, produced), !matches(#"不管|无论|無論|不论|随便"#, heard) else { return false }
        // "how many are coming" → 42: the amount is new, and one the speaker said is not.
        // 一些 for 幾個 and 一下 for 幾分鐘 are no amounts.
        let numbers = SpokenNumbers.match(raw: transcript, final: output.replacingOccurrences(of: "一(?=[些下])", with: "", options: .regularExpression), speechLanguages: speechLanguages)
        if numbers.final.count > numbers.pairs.count { return true }
        guard asksThing, !stillReports(heard, produced),
              // 哪里 and 那里 sound alike, so one may be the other corrected.
              produced.filter({ $0 == "那" }).count <= heard.filter({ $0 == "那" }).count else { return false }
        let content = added.filter { !plainWords.contains($0) }
        let characters = content.filter { $0.unicodeScalars.contains(where: isCJK) && !plainCharacters.contains($0) }
        return characters.count >= 2 || content.contains { !$0.unicodeScalars.contains(where: isCJK) }
    }

    /// 告訴我公司在哪裡 → 告訴我公司的地址 still tells what is wanted.
    private static func stillReports(_ heard: String, _ produced: String) -> Bool {
        reports.contains { heard.contains($0) && produced.contains($0) }
    }

    private static let reports = [
        "告诉", "知道", "问", "想", "查", "看", "确认", "忘", "记", "决定", "讨论", "说", "选", "找", "晓得", "清楚", "了解",
        "教えて", "聞", "確認", "忘", "알려", "물어", "확인", "모르", "tell", "ask", "know", "check", "remember", "wonder",
        "dime", "pregunt", "sabe", "decir",
    ]

    /// Asked with an amount, a date or a time: only a number the speaker did not say answers it.
    private static let amountQuestion = [
        "(?<![十百千万好过這这那前后後第头数没隔0-9])几(?![乎何])", "多少(?!有点|都|也)", "多[高长大远重久深宽]", "哪一?[年天日月]",
        "何(?:日|人|個|时|時|分|年|月|歳|才|回|度|冊|枚|本|名|階|メートル|キロ|パーセント)(?![かも])", "いくら(?!でも|も|なん|か)",
        "いくつ(?![かも])", "ど(?:の|れ)くらい", "どれだけ",
        "몇(?!몇)", "얼마(?!나|든|전|안|간)",
        #"\bhow (?:many|much|old|long|far|tall|high|deep|big|fast|heavy)\b"#, #"\bcu[aá]nt[oa]s?\b(?! antes| m[aá]s| menos)"#,
    ].joined(separator: "|")

    /// Asked with who, what, where, when or which. Where a language also uses these words to report or to
    /// mean "someone", only the forms that ask count: at the start, or before the ending of a question.
    private static let thingQuestion: String = {
        let chinese = "谁(?![都也])|哪[里儿个位家间座国种些](?![都也])|(?<![没为有])[什甚]么(?![都也的样])"
        let japanese = "(?:どこ|どちら|どなた|誰|谁|だれ|いつ|なに|何|なん|どれ|どの|どんな)(?!か|も|でも|の間|の间)(?=.*(?:か|っけ|かな)[。？?\\s]*$)"
        let korean = "^(?!.*[는은인을할]지(?:\\s|$)).*(?:어디(?!든|나|서나|선가|론가| ?보자| ?봐)|누구(?![나든도])|누가|언제(?!나|든| ?한번)|무슨|무엇|뭐(?:예|에|야|죠|지|니|였)|어느)(?!\\S*(?:\\s\\S+)?도(?:\\s|$))"
        let start = #"(?:^|[.!?,;¿]\s*|\b(?:so|hey|ok|okay|and|um|uh|well|tell me|do you know|you know|oye|y|dime|sabes)\s+)"#
        let helper = "(?:is|are|was|were|do|does|did|can|could|will|would|should|has)"
        let english = start + "(?:(?:who|what|where|when|which)(?:'s|'re|\\s+\(helper)\\b)(?! (?:good|best|fine|convenient))|who\\s+(?!ever|cares|knows)[a-z]+"
            + "|(?:what|which|whose)\\s+(?!(?:a|an|i|we|you|they|he|she|it)\\b)[a-z]+\\s+\(helper)\\b)"
        let spanish = start + "(?:cu[aá]l(?:es)?\\s+(?:es|son|fue|era)\\b|quien(?:es)?\\s+(?:es|son|fue|era|eran|fueron|va)\\b|quién(?:es)?\\b(?! sabe)"
            + "|dónde\\b|cuándo\\b|qué\\s+(?!bien|buen|bonit|lind|pena|lástima|tal|ric|suerte|rar|alegr))"
        return [chinese, japanese, korean, english, spanish].joined(separator: "|")
    }()

    /// Anything that lets the answer still be a question, in any wording.
    private static let stillAsks = [
        "[?？¿؟;]", "谁|哪|几|多少|[什甚]么|啥|何|吗|呢|怎|多[高长大远重久深宽]",
        "どこ|どちら|どなた|誰|だれ|いつ|なに|なん|どれ|どの|どんな|どう|いくら|いくつ|か[。]?\\s*$",
        "어디|누구|누가|언제|몇|얼마|뭐|뭘|무엇|무슨|어느|어떤|어떻|까[.]?\\s*$",
        #"\b(?:who|whom|whose|what|where|when|which|how|why|whether)\b"#,
        #"\b(?:qu[eé]|cu[aá]l(?:es)?|qui[eé]n(?:es)?|d[oó]nde|cu[aá]ndo|cu[aá]nt[oa]s?|c[oó]mo)\b"#,
    ].joined(separator: "|")

    /// Words a cleanup may add to any English or Spanish sentence.
    private static let plainWords: Set<String> = [
        "the", "a", "an", "is", "are", "was", "were", "be", "been", "it", "its", "that", "this", "there", "of", "in", "on", "at", "to", "for",
        "and", "or", "but", "so", "i", "me", "my", "you", "your", "we", "us", "our", "they", "them", "he", "she", "please", "do", "does", "did",
        "have", "has", "had", "will", "would", "can", "could", "should", "not", "s", "re", "m", "ll", "ve", "d", "t",
        "el", "la", "los", "las", "un", "una", "es", "son", "de", "del", "en", "y", "o", "por", "para", "favor", "se", "lo", "le", "que", "está",
    ]

    /// Characters that only hold a sentence together, or end one: 看誰先到 may become 先到的人.
    private static let plainCharacters = Set("的地得你您我他她们人请是在了就也都还把会要可以将被让给有这个时候吧啊です。ますしただのはがを입니다습이에요예는은가를을".map(String.init))

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func simplified(_ text: String) -> String { ChineseScriptConverter.convert(text, to: .simplified) }
}
