import Foundation

/// The sentence onboarding's Try It asks the user to read aloud. It follows the
/// language the speech setup will recognize, not only the interface language:
/// someone with an English interface who dictates Spanish reads Spanish, and a
/// model that cannot recognize the interface language gets one it can.
/// Sentences are data in the speech language, not interface copy, so they are
/// not localized; the interface catalog's translation is used whenever the
/// spoken language is the interface language.
public enum PracticeSentence {
    /// An everyday meeting reminder with no brand names to pronounce.
    static let sentences: [String: String] = [
        "en": "We have a meeting tomorrow at three. I’ll send everyone the notes today.",
        "zh-Hant": "明天下午三點開會，我今天會先把資料寄給大家。",
        "zh-Hans": "明天下午三点开会，我今天会先把资料发给大家。",
        "ja": "明日の午後三時から会議です。今日中に皆さんに資料を送ります。",
        "ko": "내일 오후 세 시에 회의가 있어요. 자료는 미리 보내 드릴게요.",
        "es": "Mañana tenemos una reunión a las tres de la tarde. Les enviaré los documentos hoy.",
        "fr": "On se réunit demain à quinze heures. Je vous envoie les documents aujourd’hui.",
        "de": "Wir treffen uns morgen um drei. Ich schicke euch heute noch die Unterlagen.",
        "pt": "A reunião é amanhã às três da tarde. Vou enviar o material hoje.",
        "it": "La riunione è domani alle tre del pomeriggio. Vi mando i documenti oggi.",
        "nl": "We vergaderen morgen om drie uur. Ik stuur jullie vandaag de stukken.",
        "ru": "Завтра в три часа дня у нас встреча. Я заранее отправлю всем материалы.",
        "uk": "Завтра о третій у нас зустріч. Я заздалегідь надішлю всім матеріали.",
        "ar": "لدينا اجتماع غدًا في الثالثة عصرًا. سأرسل لكم الملفات اليوم.",
        "hi": "कल दोपहर तीन बजे हमारी बैठक है। मैं आज ही सबको दस्तावेज़ भेज दूँगा।",
        "id": "Besok kita rapat jam tiga sore. Saya akan mengirim materinya hari ini.",
        "tr": "Yarın öğleden sonra üçte toplantımız var. Belgeleri bugün herkese göndereceğim.",
        "vi": "Ngày mai chúng ta họp lúc ba giờ chiều. Tôi sẽ gửi tài liệu cho mọi người hôm nay.",
        "el": "Αύριο έχουμε συνάντηση στις τρεις το απόγευμα. Θα σας στείλω τα έγγραφα σήμερα.",
        "pl": "Jutro o trzeciej mamy spotkanie. Dziś wyślę wszystkim materiały.",
    ]

    /// - Parameters:
    ///   - interfaceLanguage: the localization the interface is shown in
    ///     (`Bundle.main.preferredLocalizations.first`).
    ///   - localized: the interface catalog's sentence in that language.
    public static func sentence(for config: ASRConfig, interfaceLanguage: String, localized: String,
                                preferredLanguages: [String] = SystemLanguages.preferred) -> String {
        let interface = family(canonical(interfaceLanguage) ?? "en")
        let spoken = spokenLanguage(for: config, interface: interface, preferredLanguages: preferredLanguages)
        if family(spoken) == interface { return localized }
        if family(spoken) == "zh" {
            let simplified = config.effectiveChineseScript == .simplified
                || (config.effectiveChineseScript == .auto && ChineseScript.systemDefault(preferredLanguages: preferredLanguages) == .simplified)
            return sentences[simplified ? "zh-Hans" : "zh-Hant"]!
        }
        return sentences[spoken] ?? localized
    }

    /// The selected speech language (Apple Speech: its locale's language). Under
    /// Auto: the interface language when the model recognizes it, otherwise the
    /// first of the user's languages it recognizes, then English, then its first.
    static func spokenLanguage(for config: ASRConfig, interface: String, preferredLanguages: [String]) -> String {
        let selected = config.kind == .apple ? config.effectiveAppleLocale : config.language
        if let explicit = canonical(selected) { return explicit }
        guard let supported = SpeechLanguagePolicy.capabilities(for: config).supportedLanguages, !supported.isEmpty else {
            return interface
        }
        let recognizes = { (code: String) in supported.contains(code) || (family(code) == "zh" && supported.contains("zh")) }
        if recognizes(interface) { return interface }
        if let preferred = preferredLanguages.lazy.compactMap(canonical).first(where: recognizes) { return preferred }
        return supported.contains("en") ? "en" : supported[0]
    }

    static func canonical(_ identifier: String) -> String? {
        (try? SpeechLanguagePolicy.canonicalLanguage(identifier)) ?? nil
    }

    /// Mandarin, Cantonese and Hong Kong Chinese read the same written sentence.
    static func family(_ code: String) -> String {
        ["zh", "yue", "zh-hk"].contains(code) ? "zh" : code
    }
}
