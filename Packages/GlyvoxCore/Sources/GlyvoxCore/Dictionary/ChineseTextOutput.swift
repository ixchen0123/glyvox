import Foundation

/// The Chinese script of text a person receives (AD-404).
///
/// ICU's transform reads its input as the other script. Text that is already in the chosen one
/// loses the characters both scripts have: the surname 范 became 範, 相片 became 像片 and 大阪
/// became 大坂. `convert` stays as it is for comparing texts, where both sides change alike.
extension ChineseScriptConverter {
    /// Converts `text` for delivery or display and leaves alone what is already right in `script`.
    /// `terms` are Vocabulary's preferred spellings. One that is written in `script` keeps its
    /// characters where it occurs; one written in the other script changes with the sentence.
    public static func written(_ text: String, in script: ChineseScript, keeping terms: [String] = []) -> String {
        guard convert(text, to: script) != text else { return text }
        let rules = script == .traditional ? OutputRules.traditional : .simplified
        let folded = text.lowercased()
        let kept = terms.filter { $0.count > 1 && containsHan($0) && folded.contains($0.lowercased()) && rules.isWritten($0, in: script) }
            .map { $0.map { $0.lowercased() } }
        return sentences(text).map { rules.written($0, in: script, keeping: kept) }.joined()
    }

    /// Each sentence is judged alone, so one in the other script says nothing about its neighbours.
    private static func sentences(_ text: String) -> [String] {
        var result: [String] = [], current = "", ended = false
        for character in text {
            let ends = character.isNewline || "。！？!?；;…".contains(character)
            if ended, !ends { result.append(current); current = "" }
            current.append(character)
            ended = ends
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// Characters that ICU changes although the chosen script writes them too. Any other character it
/// changes belongs to the other script alone. Measured on macOS's own Traditional and Simplified
/// texts; the work item has the numbers and what is still wrong.
private struct OutputRules {
    /// Right in every word of the chosen script.
    var always: Set<Character> = []
    /// The character that stays in each word.
    var words: [String: Character] = [:]
    /// Mostly names and whole words of the chosen script. They stay in a sentence that shows it.
    var names: Set<Character> = []
    /// Mostly what a recognizer or model left in the other script. They change, but alone they do
    /// not show that a sentence is written in it.
    var leftovers: Set<Character> = []
    /// Pairs in which a character of `always` or `names` changes all the same.
    var leftoverWords: Set<String> = []
    /// What the opposite transform changes although both scripts write it, so it shows nothing.
    var shared: Set<Character> = []

    static let traditional = OutputRules(
        always: ["沉", "寸", "相", "家"],
        words: ["佣金": "佣", "公里": "里"],
        names: Set("范于涂朴杰岳干斗征采布占佣舍丑夸了向杆彷淀松苹棱"),
        leftovers: Set("里后几只么听坏挂扑游制仆云愿虫表面卷欲伙喂户着温脱兑恒厘吓揾"),
        leftoverWords: ["關于", "對于", "由于", "屬于", "等于", "至于", "位于", "終于", "處于", "用于", "在于", "基于",
                        "低于", "高于", "小于", "大于", "優于", "限于", "便于", "善于", "敢于", "急于", "源于", "出于",
                        "過于", "介于", "鑑于", "適于", "多于", "少于", "早于", "晚于", "始于", "于是",
                        "范圍", "范例", "范本", "范疇", "規范", "模范", "示范", "典范", "師范", "防范"],
        shared: writtenInSimplified)

    /// Simplified text has few such characters, so whole words are enough and no sentence is judged.
    static let simplified = OutputRules(
        always: ["阪", "跤", "俱"],
        words: ["乾隆": "乾", "哪吒": "吒", "瞭望": "瞭", "慰藉": "藉", "蘊藉": "藉", "蕴藉": "藉"],
        leftovers: writtenInSimplified,
        leftoverWords: ["傢俱", "家俱"])

    private static let writtenInSimplified = Set<Character>("乾瞭吒阪藉跤俱著麽姊菸於徵夥摺後")

    func written(_ sentence: String, in script: ChineseScript, keeping terms: [[String]]) -> String {
        let converted = ChineseScriptConverter.convert(sentence, to: script)
        let source = Array(sentence)
        var result = Array(converted)
        // Characters are compared by place. ICU changes them one by one; if it ever does not, its text stands.
        guard converted != sentence, source.count == result.count else { return converted }
        let kept = places(of: terms, in: source)
        let showsScript = showsScript(source, result, script: script)
        for index in source.indices where source[index] != result[index] {
            let character = source[index]
            if kept.contains(index)
                || !isLeftover(at: index, in: source) && (always.contains(character) || showsScript && names.contains(character)) {
                result[index] = character
            }
        }
        return String(result)
    }

    /// Whether a term has no character that only the other script writes.
    func isWritten(_ term: String, in script: ChineseScript) -> Bool {
        let source = Array(term), result = Array(ChineseScriptConverter.convert(term, to: script))
        return source.count == result.count && !hasOtherScript(source, result)
    }

    /// Nothing that only the other script writes, and something that only this one does. Without
    /// `names` nothing depends on the answer.
    private func showsScript(_ source: [Character], _ result: [Character], script: ChineseScript) -> Bool {
        guard !names.isEmpty, !hasOtherScript(source, result) else { return false }
        let opposite = Array(ChineseScriptConverter.convert(String(source), to: script == .traditional ? .simplified : .traditional))
        return opposite.count == source.count
            && zip(source, opposite).contains { $0 != $1 && !shared.contains($0) }
    }

    private func hasOtherScript(_ source: [Character], _ result: [Character]) -> Bool {
        let own = places(of: [], in: source)
        return source.indices.contains { index in
            let character = source[index]
            return character != result[index] && !own.contains(index) && !always.contains(character)
                && !names.contains(character) && !leftovers.contains(character)
        }
    }

    private func isLeftover(at index: Int, in source: [Character]) -> Bool {
        index > 0 && leftoverWords.contains(String(source[(index - 1)...index]))
            || index + 1 < source.count && leftoverWords.contains(String(source[index...(index + 1)]))
    }

    /// The places of `terms`, and of the characters that stay in `words`.
    private func places(of terms: [[String]], in source: [Character]) -> Set<Int> {
        var places = Set<Int>()
        for (word, character) in words {
            let word = Array(word)
            for start in starts(of: word, in: source) {
                for offset in word.indices where word[offset] == character { places.insert(start + offset) }
            }
        }
        guard !terms.isEmpty else { return places }
        let folded = source.map { $0.lowercased() }
        for term in terms {
            for start in starts(of: term, in: folded) { places.formUnion(start..<(start + term.count)) }
        }
        return places
    }

    private func starts<Element: Equatable>(of part: [Element], in whole: [Element]) -> [Int] {
        guard !part.isEmpty, part.count <= whole.count else { return [] }
        return (0...(whole.count - part.count)).filter { start in
            part.indices.allSatisfy { whole[start + $0] == part[$0] }
        }
    }
}
