import Foundation
import NaturalLanguage

/// Where subtitle text may be cut and how much room and speaking time it takes.
enum SubtitleText {
    /// From the best place to cut to the worst. A missing break means the two
    /// characters stay together: inside a spaced-script word, a number or before
    /// punctuation that cannot open a line.
    enum Break: Int { case sentence, clause, space, word, character }

    /// Text widths are counted in Latin characters: 84 of them, or 32 wide ones, fill a cue.
    static let maximumWidth = 84.0
    static func width(_ character: Character) -> Double { isWide(character) ? maximumWidth / 32 : 1 }

    /// `result[i]` is the break before character `i`; the line before it ends
    /// with any punctuation and spaces that precede it.
    static func breaks(in text: [Character]) -> [Break?] {
        var result = [Break?](repeating: nil, count: text.count)
        guard text.count > 1 else { return result }
        lazy var words = wordStarts(in: text)
        for index in 1..<text.count where !text[index].isWhitespace {
            var last = index - 1
            while last >= 0, text[last].isWhitespace { last -= 1 }
            guard last >= 0 else { continue }
            let next = text[index], spaced = last < index - 1
            if closers.contains(next) || sentenceMarks.contains(next) || clauseMarks.contains(next) || openers.contains(text[last]) { continue }
            if straightQuotes.contains(next) || straightQuotes.contains(text[last]), !spaced { continue }
            var mark = last
            while mark > 0, closers.contains(text[mark]) || straightQuotes.contains(text[mark]) { mark -= 1 }
            if let kind = punctuation(at: mark, in: text, next: next, separated: spaced || mark < last) {
                result[index] = kind
            } else if spaced {
                result[index] = .space
            } else if isUnspaced(text[last]) || isUnspaced(next) {
                if sentenceMarks.contains(text[mark]) || clauseMarks.contains(text[mark]) || smallKana.contains(next) { continue }
                // A number stays with the counter or unit after it when there is another choice.
                result[index] = text[last].isNumber || !words.contains(index) ? .character : .word
            } else if isHangul(text[last]), isHangul(next), words.contains(index) {
                result[index] = .character
            }
        }
        return result
    }

    /// Models that leave out punctuation still start a sentence with a capital, or
    /// put a space between two runs of Chinese or Japanese.
    static func newSentenceSign(at index: Int, in text: [Character]) -> NewSentenceSign? {
        guard index > 1, index + 1 < text.count, text[index - 1].isWhitespace else { return nil }
        // Names have a capital too, so it says less than the space does.
        if text[index].isUppercase { return text[index - 2].isLowercase ? .capital : nil }
        guard index > 2 else { return nil }
        return [index - 3, index - 2, index, index + 1].allSatisfy { isUnspaced(text[$0]) } ? .space : nil
    }
    enum NewSentenceSign { case space, capital }

    /// A rough share of the speaking time: a Chinese character or a digit takes
    /// about as long as three Latin letters, an initial about as long as two, and
    /// punctuation takes none.
    static func speakingWeights(_ text: String) -> [Double] {
        let scalars = Array(text.unicodeScalars)
        return scalars.indices.map { index in
            let scalar = scalars[index]
            switch scalar.properties.generalCategory {
            case .decimalNumber, .letterNumber, .otherNumber: return 3
            case .currencySymbol, .mathSymbol: return 3
            case .nonspacingMark, .enclosingMark, .format: return 0
            default: break
            }
            if scalar == "%" { return 3 }
            guard scalar.properties.isAlphabetic else { return 0 }
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return 2
            case 0xAC00...0xD7A3: return 2.5
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3134F: return 3
            default: break
            }
            guard scalar.properties.isUppercase else { return 1 }
            let neighbours = [index - 1, index + 1].filter(scalars.indices.contains)
            return neighbours.contains { scalars[$0].properties.isUppercase } ? 2 : 1
        }
    }

    private static func punctuation(at index: Int, in text: [Character], next: Character, separated: Bool) -> Break? {
        let mark = text[index]
        let isSentence = sentenceMarks.contains(mark)
        guard isSentence || clauseMarks.contains(mark) else { return nil }
        // 3.5, 1,000 and 10:30, in either width, and addresses such as glyvox.com.
        if !separated, index > 0, text[index - 1].isNumber, next.isNumber { return nil }
        if mark.isASCII, !separated, !isUnspaced(next) { return nil }
        guard mark == "." else { return isSentence ? .sentence : .clause }
        var start = index
        while start > 0, !text[start - 1].isWhitespace, !isUnspaced(text[start - 1]) { start -= 1 }
        let token = String(text[start..<index]).lowercased().trimmingCharacters(in: .punctuationCharacters)
        let isInitial = token.count == 1 && token.first?.isLetter == true && token != "i"
        if next.isLowercase || isInitial || token.contains(".") && !token.contains(where: \.isNumber) || abbreviations.contains(token) { return nil }
        return .sentence
    }

    private static func wordStarts(in text: [Character]) -> Set<Int> {
        let string = String(text)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = string
        var starts: Set<Int> = [], position = string.startIndex, index = 0
        tokenizer.enumerateTokens(in: string.startIndex..<string.endIndex) { range, _ in
            for boundary in [range.lowerBound, range.upperBound] {
                while position < boundary { position = string.index(after: position); index += 1 }
                if position == boundary { starts.insert(index) }
            }
            return true
        }
        return starts
    }

    static func isUnspaced(_ character: Character) -> Bool {
        character.unicodeScalars.first.map(AudioChunker.isUnspacedScript) ?? false
    }
    private static func isHangul(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0xAC00...0xD7A3).contains(value) || (0x1100...0x11FF).contains(value) || (0x3130...0x318F).contains(value)
    }
    private static func isWide(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        if WritingScript.isUnspacedSoutheastAsian(scalar) || (0xFF61...0xFF9F).contains(scalar.value) { return false }
        return isUnspaced(character) || isHangul(character) || (0xFF01...0xFF60).contains(scalar.value)
            || scalar.properties.isEmojiPresentation
    }

    private static let sentenceMarks = Set<Character>("。！？｡．.!?؟۔।॥።")
    private static let clauseMarks = Set<Character>("，、；：､,;:،؛…⋯—–")
    private static let openers = Set<Character>("「『（【《〈〔［｛“‘([{¿¡«")
    private static let closers = Set<Character>("」』）】》〉〕］｝”’)]}»")
    private static let straightQuotes = Set<Character>("\"'")
    private static let smallKana = Set<Character>("ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶーゝゞヽヾ々")
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "jr", "sr", "vs", "no", "fig", "approx", "inc", "ltd", "co", "dept", "sra", "srta", "núm"
    ]
}
