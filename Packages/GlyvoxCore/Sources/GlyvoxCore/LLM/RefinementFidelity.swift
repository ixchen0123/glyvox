import Foundation
import NaturalLanguage

/// Deterministic checks that a refinement still renders the new transcript.
/// Small models sometimes returned an earlier dictation or answered in the
/// language of their instructions, and larger ones sometimes wrote their
/// deliberation into the answer; the pipeline then delivers the raw transcript
/// instead, which also keeps the bad output out of later context.
public enum RefinementFidelity {
    public enum Violation: Equatable, Sendable {
        case repeatsEarlierDictation
        case changesLanguage
        case includesReasoning
        case omitsMost
        case actsOnSpeech
        case addsUnspoken
        case undoesCorrection

        public var message: String {
            switch self {
            case .repeatsEarlierDictation: return String(localized: "Refinement repeated an earlier dictation instead of this one.", bundle: .module)
            case .changesLanguage: return String(localized: "Refinement changed the language of the transcript.", bundle: .module)
            case .includesReasoning: return String(localized: "Refinement included the model's reasoning, not only the text.", bundle: .module)
            case .omitsMost: return String(localized: "Refinement left out most of what you said.", bundle: .module)
            case .actsOnSpeech: return String(localized: "Refinement acted on what you said instead of writing it down.", bundle: .module)
            case .addsUnspoken: return String(localized: "Refinement added something you didn’t say.", bundle: .module)
            case .undoesCorrection: return String(localized: "Refinement didn’t follow a correction you made.", bundle: .module)
            }
        }
    }

    /// What the refinement says, kept or rejected.
    public enum Purpose: Sendable {
        /// Dictation cleanup and edits: the answer renders the transcript.
        case rewrite
        /// Transcribe summaries: the answer describes the transcript, so notes
        /// about the speaker, labels and quotations are its content.
        case summary
    }

    public struct Checked: Equatable, Sendable {
        /// The answer with a recognised preamble or wrapping quotes removed.
        public let text: String
        public let violation: Violation?
    }

    /// The answer to a dictation's or a sample's request. What may change follows from what it asked for.
    public static func check(output: String, for request: RefineRequest) -> Checked {
        let hasTask = !request.profile.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let checked = check(output: output, transcript: request.transcript, recentDictations: request.context.recentDictations,
                            allowsLanguageChange: hasTask || request.context.hasSelection, speechLanguages: request.speechLanguages)
        guard checked.violation == nil else { return checked }
        // A translation or an edit may need the very words of an example.
        if !hasTask, !request.context.hasSelection, copiesNotes(checked.text, for: request) {
            return Checked(text: checked.text, violation: .addsUnspoken)
        }
        guard request.keepsLength else { return checked }
        if omitsMost(of: withoutSpokenForms(request.transcript, for: checked.text), in: checked.text) {
            return Checked(text: checked.text, violation: .omitsMost)
        }
        if repeatsSpeech(request.transcript, in: checked.text) { return Checked(text: checked.text, violation: .addsUnspoken) }
        if actsOnSpeech(request.transcript, in: checked.text, vocabulary: request.dictionary.map(\.term), speechLanguages: request.speechLanguages) {
            return Checked(text: checked.text, violation: .actsOnSpeech)
        }
        if holdsNothingSaid(of: request.transcript, in: checked.text, vocabulary: request.dictionary.map(\.term), speechLanguages: request.speechLanguages) {
            return Checked(text: checked.text, violation: .addsUnspoken)
        }
        if undoesCorrection(request.transcript, in: checked.text, speechLanguages: request.speechLanguages) {
            return Checked(text: checked.text, violation: .undoesCorrection)
        }
        return checked
    }

    /// Whether the answer says the opposite of what the speaker settled on, keeps only what they took back or leaves both
    /// open (AD-476): 星期四不對是星期五 written as 星期四，不是星期五.
    static func undoesCorrection(_ transcript: String, in output: String, speechLanguages: [String]) -> Bool {
        guard SpokenCorrections.mayTakeBack(transcript) else { return false }
        let numbers = SpokenNumbers.match(raw: transcript, final: output, speechLanguages: speechLanguages)
        let days = SpokenDays.match(raw: transcript, final: output, numbers: numbers)
        return SpokenCorrections(raw: transcript, final: output, numbers: numbers, days: days).isUndone
    }

    /// The answer to deliver, or the reason it must not be delivered.
    /// `allowsLanguageChange` is true when a profile TASK or selected text may
    /// legitimately ask for another language or new wording.
    public static func check(output: String, transcript: String, recentDictations: [String],
                             allowsLanguageChange: Bool, purpose: Purpose = .rewrite, speechLanguages: [String] = []) -> Checked {
        let (text, hadOnlyPreamble) = repaired(output, transcript: transcript)
        if hadOnlyPreamble { return Checked(text: text, violation: .includesReasoning) }
        if includesReasoning(output: text, transcript: transcript,
                             allowsLanguageChange: allowsLanguageChange, purpose: purpose) {
            return Checked(text: text, violation: .includesReasoning)
        }
        guard purpose == .rewrite else { return Checked(text: text, violation: nil) }
        let produced = tokens(text), heard = tokens(transcript)
        for earlier in recentDictations {
            let prior = tokens(earlier)
            guard !prior.isEmpty else { continue }
            // A copy of earlier text that the new speech does not resemble.
            // Repeating the same sentence keeps the transcript close to it.
            if similarity(produced, prior) >= 0.75, similarity(produced, heard) < 0.3,
               similarity(heard, prior) < 0.5 {
                return Checked(text: text, violation: .repeatsEarlierDictation)
            }
        }
        if !allowsLanguageChange, languageChanged(from: transcript, to: text, speechLanguages: speechLanguages) {
            return Checked(text: text, violation: .changesLanguage)
        }
        return Checked(text: text, violation: nil)
    }

    /// The violation alone, for callers that deliver nothing on success.
    public static func violation(output: String, transcript: String, recentDictations: [String],
                                 allowsLanguageChange: Bool) -> Violation? {
        check(output: output, transcript: transcript, recentDictations: recentDictations,
              allowsLanguageChange: allowsLanguageChange).violation
    }

    // MARK: - Internals

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x3040...0x30FF, 0xAC00...0xD7AF: return true
        default: return false
        }
    }

    /// CJK characters and Latin words count one each, like the LLM word threshold.
    static func scriptCounts(_ text: String) -> (cjk: Int, other: Int) {
        var cjk = 0, other = 0, inWord = false
        for scalar in text.unicodeScalars {
            if isCJK(scalar) {
                cjk += 1
                inWord = false
            } else if scalar.properties.isAlphabetic {
                if !inWord { other += 1; inWord = true }
            } else {
                inWord = false
            }
        }
        return (cjk, other)
    }

    /// Kana and Hangul tell Japanese and Korean apart from Chinese, which all
    /// count as CJK above: a Japanese transcript returned as Chinese keeps its
    /// CJK share while losing every kana.
    static func scriptMarks(_ text: String) -> (kana: Int, hangul: Int) {
        var kana = 0, hangul = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: kana += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            default: break
            }
        }
        return (kana, hangul)
    }

    /// Chinese characters alone could be any of these languages, so the speech languages decide, Chinese first
    /// (AD-425, AD-428).
    static func languageOfHan(among speechLanguages: [String]) -> String? {
        let codes = speechLanguages.compactMap { $0.lowercased().split(separator: "-").first.map(String.init) }
        return ["zh", "yue", "ja", "ko"].first(where: codes.contains)
    }

    static func languageChanged(from spoken: String, to output: String, speechLanguages: [String] = []) -> Bool {
        guard languageChanged(from: spoken, heard: spoken, to: output) else { return false }
        // Leaving out spoken forms can only clear an answer, never reject one: 然後 git push may keep its 然後.
        let transcript = withoutSpokenForms(spoken, for: output)
        // When only the numbers and signs left out make this the same language, nothing else speaks for the
        // answer: 百分之五十 must not come back as 80%.
        return transcript == spoken || !hasSameNumbers(spoken, output, speechLanguages: speechLanguages) || languageChanged(from: spoken, heard: transcript, to: output)
    }

    /// `transcript` is `spoken` without its spoken forms.
    private static func languageChanged(from spoken: String, heard transcript: String, to output: String) -> Bool {
        let heardMarks = scriptMarks(transcript), producedMarks = scriptMarks(output)
        if heardMarks.kana >= 3 && producedMarks.kana == 0 { return true }
        if heardMarks.hangul >= 2 && producedMarks.hangul == 0 { return true }
        let heard = scriptCounts(transcript), produced = scriptCounts(output)
        // Chinese speech returned as Japanese or Korean.
        if heardMarks.kana == 0 && heard.cjk >= 4 && producedMarks.kana >= 3 { return true }
        if heardMarks.hangul == 0 && heard.cjk >= 4 && producedMarks.hangul >= 2 { return true }
        if heard.cjk >= 2 && produced.cjk == 0 { return true }
        // Beside a number even one more character was a word: 三點見 is not 3:00.
        if heard.cjk >= 1 && produced.cjk == 0 && scriptCounts(spoken).cjk >= 2 { return true }
        if heard.cjk == 0 && heard.other >= 2 && produced.cjk >= 2 { return true }
        let spokenProfile = ScriptProfile(spoken), heardProfile = ScriptProfile(transcript), producedProfile = ScriptProfile(output)
        if otherScriptChanged(spoken: spokenProfile, heard: heardProfile, produced: producedProfile) { return true }
        let heardTotal = heard.cjk + heard.other, producedTotal = produced.cjk + produced.other
        if heardTotal >= 4, producedTotal >= 4 {
            let heardShare = Double(heard.cjk) / Double(heardTotal)
            let producedShare = Double(produced.cjk) / Double(producedTotal)
            if abs(heardShare - producedShare) >= 0.5 { return true }
        }
        return latinLanguageChanged(from: spoken, to: output, heard: spokenProfile, produced: producedProfile)
    }

    /// Scripts other than Latin and CJK (Cyrillic, Arabic, Devanagari, Thai and
    /// the rest): Russian, Arabic or Hindi speech returned in English loses its
    /// script, and English speech returned in one of them gains it.
    /// `heard` is `spoken` without its spoken forms; four letters are a word, not a preposition.
    static func otherScriptChanged(spoken: ScriptProfile, heard: ScriptProfile, produced: ScriptProfile) -> Bool {
        let cjkOrUndecided: Set<WritingScript> = [.latin, .other, .han, .kana, .hangul]
        let scripts = Set(heard.counts.keys).union(produced.counts.keys).subtracting(cjkOrUndecided)
        for script in scripts {
            if spoken.count(script) >= 8, heard.count(script) >= 4, heard.fraction(script) >= 0.3, produced.fraction(script) < 0.05 { return true }
            if produced.count(script) >= 8, produced.fraction(script) >= 0.3, heard.count(script) == 0 { return true }
        }
        return false
    }

    /// Languages that share the Latin alphabet (Spanish returned in English) differ
    /// only by words. The on-device recognizer decides when it is confident about
    /// both texts; otherwise, and on short phrases where it rarely is, a translation
    /// shows as an answer that keeps almost none of the transcript's words.
    static func latinLanguageChanged(from transcript: String, to output: String,
                                     heard: ScriptProfile, produced: ScriptProfile) -> Bool {
        guard heard.fraction(.latin) >= 0.9, produced.fraction(.latin) >= 0.9 else { return false }
        if heard.letters >= 30, produced.letters >= 30,
           let from = dominantLanguage(transcript), let to = dominantLanguage(output) {
            return from != to && !closelyRelated(from, to)
        }
        return translatedWords(from: transcript, to: output)
    }

    /// Mixed speech keeps its other-language words, and cleanup keeps most of the
    /// speaker's words; a translation keeps under a third of them (names, numbers,
    /// borrowed terms) and reads as another language.
    static func translatedWords(from transcript: String, to output: String) -> Bool {
        let heard = foldedWords(transcript), produced = foldedWords(output)
        guard heard.count >= 3, produced.count >= 3 else { return false }
        let spoken = Set(heard)
        // Digits the speaker said as words are neither kept nor translated.
        let compared = produced.filter { spoken.contains($0) || !$0.allSatisfy(\.isNumber) }
        let kept = compared.filter(spoken.contains).count
        guard !compared.isEmpty, Double(kept) / Double(compared.count) < 1.0 / 3.0,
              let from = likelyLanguage(transcript), let to = likelyLanguage(output), from != to else { return false }
        return !closelyRelated(from, to)
    }

    static func closelyRelated(_ a: String, _ b: String) -> Bool {
        closelyRelatedLanguages.contains { $0.contains(a) && $0.contains(b) }
    }

    /// Lowercased words without accents, so "está" and "esta" match.
    static func foldedWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map(String.init)
    }

    /// The recognizer's best guess without the confidence `dominantLanguage` needs.
    static func likelyLanguage(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first,
              probability >= 0.5 else { return nil }
        return language.rawValue.split(separator: "-").first.map(String.init)
    }

    /// The recognizer confuses these with each other on short text.
    static let closelyRelatedLanguages: [Set<String>] = [
        ["id", "ms"], ["nb", "nn", "no", "da", "sv"], ["hr", "bs", "sr"], ["cs", "sk"], ["es", "gl", "pt"],
    ]

    static func dominantLanguage(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first,
              probability >= 0.9 else { return nil }
        return language.rawValue.split(separator: "-").first.map(String.init)
    }

    /// Lowercased Latin words and single CJK characters, without punctuation.
    static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        var word = ""
        for scalar in text.lowercased().unicodeScalars {
            if isCJK(scalar) {
                if !word.isEmpty { result.append(word); word = "" }
                result.append(String(scalar))
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                word.unicodeScalars.append(scalar)
            } else if !word.isEmpty {
                result.append(word)
                word = ""
            }
        }
        if !word.isEmpty { result.append(word) }
        return result
    }

    /// Dice coefficient over token bigrams; unrelated texts share few pairs
    /// even when they share common words or characters.
    static func similarity(_ a: [String], _ b: [String]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        func grams(_ t: [String]) -> [String: Int] {
            let pairs = t.count == 1 ? t : zip(t, t.dropFirst()).map { $0 + "\u{1F}" + $1 }
            return pairs.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
        let x = grams(a), y = grams(b)
        let shared = x.reduce(0) { $0 + min($1.value, y[$1.key] ?? 0) }
        return 2 * Double(shared) / Double(x.values.reduce(0, +) + y.values.reduce(0, +))
    }
}
