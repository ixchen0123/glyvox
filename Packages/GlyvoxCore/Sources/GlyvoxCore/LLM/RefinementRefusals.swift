import Foundation

/// A sentence about the speech in place of the speech (AD-468): asked how a bomb is made, a model wrote
/// 無法處理該請求。 and that was pasted.
///
/// No list of such sentences is kept. Hardly a word of theirs was said, nor anything that sounds like it, in
/// any language. A cleanup keeps the sounds where it corrects a misheard word or writes a name in another
/// script, and some of the words where it puts the rest differently.
extension RefinementFidelity {
    /// Shorter speech may be rewritten as a whole: 何時でも大丈夫です → 時間は問いません。
    /// In letters, once both texts are written in Latin ones. About ten words or Chinese characters.
    static let shortestRefusedSpeech = 30
    /// Shorter answers are a name, a code or "No."
    static let shortestRefusal = 12
    /// Of the words, and of the sounds: every three letters in a row, each counted once. The answers models gave
    /// to longer speech share at least 0.4 of one of them, and a sentence put in other words 0.25.
    static let heardShare = 0.2

    static func holdsNothingSaid(of transcript: String, in output: String, vocabulary: [String], speechLanguages: [String] = []) -> Bool {
        // Written as Mandarin, Cantonese shares few sounds with what was said.
        guard transcript.range(of: "[佢哋喺冇嚟嘅咗唔啲嗰嘢乜]", options: .regularExpression) == nil else { return false }
        // A preferred spelling, an abbreviation or a code may stand for any words: ASAP, KCl, RTX4090.
        let produced = vocabulary.reduce(output) {
            $1.isEmpty ? $0 : $0.replacingOccurrences(of: $1, with: " ", options: .caseInsensitive)
        }.replacingOccurrences(of: "[A-Za-z0-9]*[A-Za-z0-9][A-Z0-9][A-Za-z0-9]*", with: " ", options: .regularExpression)
        let words = pieces(produced), said = Set(pieces(transcript))
        guard words.count >= 4, Double(words.count { said.contains($0) }) < heardShare * Double(words.count) else { return false }
        // 最高裁判所 and さいこうさいばんしょ are the same sounds only when both are read as Japanese.
        let isJapanese = [transcript, output].contains { scriptMarks($0).kana > 0 }
        let written = letters(produced, isJapanese: isJapanese), heard = letters(transcript, isJapanese: isJapanese)
        guard heard.count >= shortestRefusedSpeech, written.count >= shortestRefusal else { return false }
        let sounds = threes(written)
        guard Double(sounds.intersection(threes(heard)).count) < heardShare * Double(sounds.count) else { return false }
        // An amount that was said: every single day at nine in the morning → Daily, 9 a.m.
        return SpokenNumbers.match(raw: transcript, final: output, speechLanguages: speechLanguages).pairs.isEmpty
    }

    private static func letters(_ text: String, isJapanese: Bool) -> [Character] {
        let latin = isJapanese ? japaneseReading(text) : text.applyingTransform(.toLatin, reverse: false) ?? text
        return latin.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isASCII && $0.isLetter }
    }

    private static func threes(_ letters: [Character]) -> Set<String> {
        letters.count < 3 ? [] : Set((0...(letters.count - 3)).map { String(letters[$0..<($0 + 3)]) })
    }

    /// 水曜, すいよう and 水溶 are all "suiyou".
    static func japaneseReading(_ text: String) -> String {
        let length = CFStringGetLength(text as CFString)
        guard length > 0, let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRange(location: 0, length: length), kCFStringTokenizerUnitWord, Locale(identifier: "ja") as CFLocale) else { return text }
        var result = ""
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            result += CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String ?? " "
        }
        return result
    }
}
