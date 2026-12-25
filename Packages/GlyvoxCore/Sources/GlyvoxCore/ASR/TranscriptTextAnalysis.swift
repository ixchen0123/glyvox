import Foundation

/// Corrections the local speech output guards made to a transcript (AD-082).
/// Recorded on `Transcript.adjustments` and logged without any text.
public enum TranscriptAdjustment: String, Sendable, Equatable, Codable, CaseIterable {
    /// Copies of a block that a second hearing did not confirm were cut (AD-271).
    case repetitionTrimmed
    /// An Auto result in an unexpected language or script was replaced by an
    /// explicit-language decode of the same audio and model.
    case languageRetried
    /// An empty result on audible input was replaced by one relaxed second decode, or a blank
    /// window inside a longer recording had words when it was heard again (AD-376).
    case emptyRetried
    /// All-capitals English from SenseVoice/FireRedASR2 was given natural case.
    case casingNormalized
    /// Sentence-final punctuation was added to unpunctuated engine output.
    case punctuationAdded
}

/// Writing systems the language guard can map to languages. Latin is shared by
/// too many languages to judge from text, so it never marks a result implausible.
enum WritingScript: Hashable, Sendable, CaseIterable {
    case latin, han, kana, hangul, cyrillic, greek, arabic, hebrew, thai, devanagari, bengali, tamil
    case gurmukhi, gujarati, oriya, telugu, kannada, malayalam
    case georgian, armenian, ethiopic, khmer, lao, myanmar, sinhala, tibetan, other

    /// Languages normally written in this script; nil when text cannot decide.
    var languages: Set<String>? {
        switch self {
        case .latin, .other: return nil
        case .han: return ["zh", "yue", "ja", "zh-hk"]
        case .kana: return ["ja"]
        case .hangul: return ["ko"]
        case .cyrillic: return ["ru", "uk", "be", "bg", "mk", "sr", "kk", "ky", "mn", "tg", "tt", "ba"]
        case .greek: return ["el"]
        case .arabic: return ["ar", "fa", "ur", "ps", "sd", "ug"]
        case .hebrew: return ["he", "yi"]
        case .thai: return ["th"]
        case .devanagari: return ["hi", "mr", "ne", "sa"]
        case .bengali: return ["bn", "as"]
        case .tamil: return ["ta"]
        case .gurmukhi: return ["pa"]
        case .gujarati: return ["gu"]
        case .oriya: return ["or"]
        case .telugu: return ["te"]
        case .kannada: return ["kn"]
        case .malayalam: return ["ml"]
        case .georgian: return ["ka"]
        case .armenian: return ["hy"]
        case .ethiopic: return ["am"]
        case .khmer: return ["km"]
        case .lao: return ["lo"]
        case .myanmar: return ["my"]
        case .sinhala: return ["si"]
        case .tibetan: return ["bo"]
        }
    }

    static func of(_ scalar: Unicode.Scalar) -> WritingScript? {
        let v = scalar.value
        guard scalar.properties.isAlphabetic || (0x3400...0x9FFF).contains(v) else { return nil }
        switch v {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF, 0xFF21...0xFF3A, 0xFF41...0xFF5A: return .latin
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return .kana
        // 々 〆 〇 and the Hangzhou numerals are written with Han characters.
        case 0x3005...0x3007, 0x3021...0x3029, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: return .han
        case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: return .hangul
        case 0x0400...0x052F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F: return .cyrillic
        case 0x0370...0x03FF, 0x1F00...0x1FFF: return .greek
        case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: return .arabic
        case 0x0590...0x05FF, 0xFB1D...0xFB4F: return .hebrew
        case 0x0E00...0x0E7F: return .thai
        case 0x0900...0x097F, 0xA8E0...0xA8FF: return .devanagari
        case 0x0980...0x09FF: return .bengali
        case 0x0A00...0x0A7F: return .gurmukhi
        case 0x0A80...0x0AFF: return .gujarati
        case 0x0B00...0x0B7F: return .oriya
        case 0x0B80...0x0BFF: return .tamil
        case 0x0C00...0x0C7F: return .telugu
        case 0x0C80...0x0CFF: return .kannada
        case 0x0D00...0x0D7F: return .malayalam
        case 0x10A0...0x10FF: return .georgian
        case 0x0530...0x058F: return .armenian
        case 0x1200...0x139F: return .ethiopic
        case 0x1780...0x17FF: return .khmer
        case 0x0E80...0x0EFF: return .lao
        case 0x1000...0x109F: return .myanmar
        case 0x0D80...0x0DFF: return .sinhala
        case 0x0F00...0x0FFF: return .tibetan
        default: return .other
        }
    }
}

extension WritingScript {
    /// Thai, Lao, Khmer and Myanmar write words without spaces, like Chinese
    /// and Japanese, but form words from several letters, including tone and
    /// vowel marks that are not alphabetic. Covers the whole blocks.
    static func isUnspacedSoutheastAsian(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0E7F, 0x0E80...0x0EFF, 0x1780...0x17FF, 0x19E0...0x19FF, 0x1000...0x109F, 0xAA60...0xAA7F:
            return true
        default:
            return false
        }
    }

    /// The scripts other than Latin that a language is normally written in, from
    /// `languages`: Cyrillic for Russian, Devanagari for Hindi, Han and kana for
    /// Japanese. Korean also accepts Han (hanja). Empty for Latin-script languages
    /// and for codes Glyvox has no script for.
    static func nativeScripts(of language: String) -> Set<WritingScript> {
        let code = language == "cmn" ? "zh" : language
        var scripts = Set(allCases.filter { $0.languages?.contains(code) == true })
        if code == "ko" { scripts.insert(.han) }
        return scripts
    }
}

/// Letter counts per writing system. Japanese is recognised by kana: Han
/// characters inside text that also contains kana count as Japanese.
struct ScriptProfile: Sendable, Equatable {
    private(set) var counts: [WritingScript: Int] = [:]
    var letters: Int { counts.values.reduce(0, +) }

    init(_ text: String) {
        for scalar in text.unicodeScalars {
            if let script = WritingScript.of(scalar) { counts[script, default: 0] += 1 }
        }
        let kana = counts[.kana] ?? 0, han = counts[.han] ?? 0
        if kana > 0, Double(kana) >= 0.1 * Double(kana + han) {
            counts[.kana] = kana + han
            counts[.han] = nil
        }
    }

    func count(_ script: WritingScript) -> Int { counts[script] ?? 0 }

    func fraction(_ script: WritingScript) -> Double {
        letters == 0 ? 0 : Double(count(script)) / Double(letters)
    }

    /// True when every letter is Latin (and there is at least one).
    var isLatinOnly: Bool { letters > 0 && count(.latin) == letters }

    /// Share of letters written in scripts consistent with `expected` languages.
    /// Latin and unmapped scripts count as consistent: text alone cannot decide.
    func plausibility(expected: Set<String>) -> Double {
        guard letters > 0 else { return 0 }
        let consistent = counts.reduce(0) { sum, entry in
            guard let languages = entry.key.languages else { return sum + entry.value }
            return languages.isDisjoint(with: expected) ? sum : sum + entry.value
        }
        return Double(consistent) / Double(letters)
    }

    /// A substantial part of the text (30% of letters or more) is in a script
    /// none of the expected languages use, such as Cyrillic for a zh/en user.
    func isImplausible(expected: Set<String>) -> Bool {
        letters > 0 && plausibility(expected: expected) <= 0.7
    }
}

/// Finds one block of tokens repeated many times in a row: a decoder loop, as in
/// `克里克里克里…` from Qwen3-ASR on degraded audio, or a person who really said it that often.
/// The text alone cannot tell them apart, so `LocalASRRecovery` listens again before anything is
/// cut (AD-271). Ordinary emphasis (`對對對`, `哈哈哈哈`, `no no no`) stays below the thresholds.
enum TranscriptRepetition {
    struct Unit { let key: String; let range: Range<String.Index> }

    /// The longest block size checked, in tokens (Han characters or words).
    static let maximumPeriod = 10

    /// Repeats a block of `period` tokens must reach before it counts as a loop.
    static func minimumRepeats(period: Int) -> Int {
        switch period {
        case 1: return 8
        case 2: return 6
        default: return max(4, Int((12.0 / Double(period)).rounded(.up)))
        }
    }

    /// Han, kana and Hangul characters are one token each; other letter/digit
    /// runs are one case-insensitive word. Punctuation and spaces are skipped.
    static func units(_ text: String) -> [Unit] {
        var result: [Unit] = []
        var index = text.startIndex
        var wordStart: String.Index?
        func closeWord(at end: String.Index) {
            if let start = wordStart { result.append(Unit(key: text[start..<end].lowercased(), range: start..<end)) }
            wordStart = nil
        }
        while index < text.endIndex {
            let next = text.index(after: index)
            let character = text[index]
            let scalar = character.unicodeScalars.first!
            let script = WritingScript.of(scalar)
            if script == .han || script == .kana || script == .hangul {
                closeWord(at: index)
                result.append(Unit(key: String(character), range: index..<next))
            } else if character.isLetter || character.isNumber || character == "'" || character == "’" {
                if wordStart == nil { wordStart = index }
            } else {
                closeWord(at: index)
            }
            index = next
        }
        closeWord(at: text.endIndex)
        return result
    }

    /// The longest repeat: the range from its second occurrence to its end, if any.
    static func loop(in units: [Unit], minimumRepeats: (Int) -> Int = minimumRepeats(period:))
        -> (remove: Range<Int>, period: Int, repeats: Int)? {
        guard units.count >= 2 else { return nil }
        var best: (remove: Range<Int>, period: Int, repeats: Int, covered: Int)?
        for period in 1...min(maximumPeriod, units.count / 2) {
            var start = 0
            while start + period < units.count {
                var length = 0
                while start + length + period < units.count, units[start + length].key == units[start + length + period].key {
                    length += 1
                }
                if length == 0 { start += 1; continue }
                let covered = length + period
                let repeats = covered / period
                if repeats >= minimumRepeats(period), best == nil || covered > best!.covered {
                    best = ((start + period)..<(start + covered), period, repeats, covered)
                }
                start += length
            }
        }
        return best.map { ($0.remove, $0.period, $0.repeats) }
    }

    /// How often the most repeated block of `text` occurs in a row, from twice up. Zero without
    /// one, or when `seconds` of audio are too short for that many words.
    static func repeats(in text: String, seconds: Double) -> Int {
        guard let found = loop(in: units(text), minimumRepeats: { _ in 2 }), isSpeakable(found, seconds: seconds) else { return 0 }
        return found.repeats
    }

    /// Characters or words a person can say in a second. The fastest real repeats in the AD-271
    /// measurement reached 12 (kana); decoder loops went up to 84.
    static let speakableUnitsPerSecond = 13.0

    /// The limit where nothing is heard again, so a wrong cut could not be noticed. Voices pushed
    /// far beyond natural speech reached 17 with the engines that follow the audio frame by frame.
    static let impossibleUnitsPerSecond = 20.0

    static func isSpeakable(_ loop: (remove: Range<Int>, period: Int, repeats: Int), seconds: Double,
                            limit: Double = speakableUnitsPerSecond) -> Bool {
        Double(loop.remove.count + loop.period) <= limit * seconds
    }

    /// `text` with its longest repeat cut to `copies` occurrences.
    static func keeping(_ copies: Int, in text: String) -> String {
        let units = units(text)
        guard let found = loop(in: units), copies >= 1, copies < found.repeats else { return text }
        let first = found.remove.lowerBound + (copies - 1) * found.period
        var result = text
        result.removeSubrange(units[first - 1].range.upperBound..<units[found.remove.upperBound - 1].range.upperBound)
        return result.replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Coarse speech-energy checks. `isAudible` only decides whether an empty
/// result on this audio deserves one more decode; `isSilent` keeps recordings
/// with no speech energy at all away from recognizers.
enum AudioActivity {
    /// At least 0.25 s of 20 ms frames above about -40 dBFS RMS.
    static func isAudible(_ samples: [Float], sampleRate: Int = 16_000) -> Bool {
        loudFrames(samples, sampleRate: sampleRate, meanSquare: 0.0001, needed: 12)
    }

    /// AD-143: less than 0.16 s in total of 20 ms frames above about -50 dBFS
    /// RMS (`SpeechVocabulary.silenceRMS`). Measured quiet speech stays above
    /// -45 dBFS, while a quiet room's noise floor stays below this, so only a
    /// recording nobody spoke into is skipped. Whisper and Qwen3-ASR otherwise
    /// write subtitle lines and prompt continuations onto the noise floor.
    static func isSilent(_ samples: [Float], sampleRate: Int = 16_000) -> Bool {
        let rms = SpeechVocabulary.silenceRMS
        return !loudFrames(samples, sampleRate: sampleRate, meanSquare: rms * rms, needed: 8)
    }

    private static func loudFrames(_ samples: [Float], sampleRate: Int, meanSquare: Float, needed: Int) -> Bool {
        let frame = sampleRate / 50
        guard frame > 0, samples.count >= frame else { return false }
        var loud = 0
        var start = 0
        while start + frame <= samples.count {
            var energy: Float = 0
            for value in samples[start..<(start + frame)] { energy += value * value }
            if energy / Float(frame) > meanSquare {
                loud += 1
                if loud >= needed { return true }
            }
            start += frame
        }
        return false
    }
}

/// Phrases Whisper is known to invent on non-speech audio, by language: the
/// subtitle credits and channel sign-offs of the videos it was trained on. A
/// relaxed retry that returns only one of these keeps the original empty result.
/// Any language's phrase rejects a retry, since Auto can hallucinate in any of them.
enum KnownHallucination {
    static let phrasesByLanguage: [String: [String]] = [
        "en": ["thank you", "thanks for watching", "thank you for watching", "thank you so much for watching",
               "please subscribe", "subtitles by the amara.org community", "you"],
        "zh": ["字幕由amara.org社區提供", "字幕由amara.org社区提供", "請不吝點贊訂閱轉發打賞支持明鏡與點點欄目",
               "请不吝点赞订阅转发打赏支持明镜与点点栏目", "謝謝觀看", "谢谢观看", "謝謝大家", "谢谢大家"],
        "es": ["subtítulos realizados por la comunidad de amara.org", "subtítulos por la comunidad de amara.org",
               "gracias por ver el video", "gracias por ver el vídeo", "gracias por ver", "suscríbete al canal"],
        "fr": ["sous-titres réalisés para la communauté d'amara.org", "sous-titres réalisés par la communauté d'amara.org",
               "sous-titrage société radio-canada", "sous-titrage st' 501", "merci d'avoir regardé",
               "merci d'avoir regardé cette vidéo"],
        "de": ["untertitel der amara.org-community", "untertitel im auftrag des zdf, 2017",
               "untertitel im auftrag des zdf für funk, 2017", "untertitelung im auftrag des zdf, 2021",
               "vielen dank fürs zuschauen", "danke fürs zuschauen"],
        "pt": ["legendas pela comunidade amara.org", "legendas pela comunidade de amara.org", "obrigado por assistir",
               "inscreva-se no canal"],
        "it": ["sottotitoli creati dalla comunità amara.org", "sottotitoli e revisione a cura di qtss", "grazie per la visione"],
        "ru": ["продолжение следует", "спасибо за просмотр", "субтитры сделал dimatorzok", "субтитры создавал dimatorzok",
               "редактор субтитров а.синецкая корректор а.егорова", "подписывайтесь на канал"],
        "ar": ["ترجمة نانسي قنقر", "اشتركوا في القناة", "شكرا للمشاهدة", "شكراً للمشاهدة", "شكرا على المشاهدة"],
        "hi": ["देखने के लिए धन्यवाद", "सब्सक्राइब करें", "चैनल को सब्सक्राइब करें"],
        "id": ["terima kasih telah menonton", "terima kasih sudah menonton", "jangan lupa like dan subscribe"],
        "ja": ["ご視聴ありがとうございました", "ご視聴ありがとうございます", "チャンネル登録よろしくお願いします",
               "チャンネル登録お願いします"],
        "ko": ["시청해주셔서감사합니다", "시청해 주셔서 감사합니다", "구독과 좋아요 부탁드립니다", "mbc 뉴스 이덕영입니다"],
    ]

    /// Normalized phrases from every language, and the same without spaces
    /// (Korean and Japanese spacing varies between decodes).
    private static let phrases: Set<String> = Set(phrasesByLanguage.values.joined().map(normalized))
    private static let spaceless: Set<String> = Set(phrases.map { $0.replacingOccurrences(of: " ", with: "") })

    static func normalized(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    static func matches(_ text: String) -> Bool {
        let normalized = normalized(text)
        return phrases.contains(normalized) || spaceless.contains(normalized.replacingOccurrences(of: " ", with: ""))
    }
}
