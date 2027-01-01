import Foundation

/// One setting the command line reads and, when `writable`, changes.
public struct SettingSpec: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case boolean
        case choice([String])
        case integer(ClosedRange<Int>)
        case number(ClosedRange<Double>)
        case text
        /// Keys joined by plus signs, such as `control+option+space`; `none` where it may be unset.
        case shortcut(optional: Bool)
        /// A profile's name or ID, or `none`.
        case profile
        /// A language code, such as `en` or `zh-TW`.
        case language

        public var name: String {
            switch self {
            case .boolean: "boolean"
            case .choice: "choice"
            case .integer: "integer"
            case .number: "number"
            case .text: "text"
            case .shortcut: "shortcut"
            case .profile: "profile"
            case .language: "language"
            }
        }

        /// How a person would say what the setting takes.
        public var accepts: String {
            switch self {
            case .boolean: "on or off"
            case .choice(let values): values.joined(separator: ", ")
            case .integer(let range): "\(range.lowerBound) to \(range.upperBound)"
            case .number(let range): "\(SettingSpec.text(.double(range.lowerBound))) to \(SettingSpec.text(.double(range.upperBound)))"
            case .text: "text"
            case .shortcut(let optional): "a shortcut such as control+option+space" + (optional ? ", or none" : "")
            case .profile: "a profile name or ID, or none"
            case .language: "a language code"
            }
        }
    }

    public let key: String
    public let summary: String
    public let kind: Kind
    /// nil when it follows the Mac, such as its languages.
    public let defaultValue: JSONValue?
    /// Only a person changes the others, in the window.
    public let writable: Bool
    /// The new value applies the next time Glyvox opens.
    public let needsRestart: Bool

    init(_ key: String, _ summary: String, _ kind: Kind, _ defaultValue: JSONValue?, writable: Bool = true,
         needsRestart: Bool = false) {
        self.key = key
        self.summary = summary
        self.kind = kind
        self.defaultValue = defaultValue
        self.writable = writable
        self.needsRestart = needsRestart
    }

    /// The value as `settings set` takes it.
    public static func text(_ value: JSONValue) -> String {
        switch value {
        case .null: "none"
        case .bool(let on): on ? "on" : "off"
        case .string(let text): text.isEmpty ? "(empty)" : text
        default: value.doubleValue.map { $0.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX"))) } ?? ""
        }
    }
}

/// Every setting, as data. The app binds each key to its store (`SettingsHandlers`),
/// and its tests keep both sides and the stored properties in step. Keys are public:
/// add, never rename or remove.
public enum SettingsCatalog {
    public static func setting(_ key: String) -> SettingSpec? { all.first { $0.key == key } }

    public static let all: [SettingSpec] = [
        // Appearance
        SettingSpec("appearance.theme", "Light or dark windows; auto follows the Mac.", .choice(["auto", "light", "dark"]), "auto"),
        SettingSpec("appearance.style", "Surface style of the window.", .choice(["flat", "neumorphism"]), "flat"),
        SettingSpec("appearance.text-size", "Text size in the window.", .choice(["standard", "large", "larger"]), "standard"),
        SettingSpec("appearance.language", "Interface language. Speech languages are separate.",
                    .choice(["system", "en", "es", "ja", "zh-Hans", "zh-Hant"]), "system", needsRestart: true),
        SettingSpec("appearance.light-icon", "App icon in light mode.", .choice(appIcons), "carved-wave"),
        SettingSpec("appearance.dark-icon", "App icon in dark mode.", .choice(appIcons), "night-wave"),
        // Recording window
        SettingSpec("recording-window.style", "Animation in the recording window; none shows only errors and messages that need attention.",
                    .choice(["classic", "cube", "sonic", "orbit", "silk", "none"]), "classic"),
        SettingSpec("recording-window.disco", "Color the animation with your voice.", .boolean, false),
        SettingSpec("recording-window.disco-intensity", "How vivid Disco's colors are.", .number(0...1), 0.5),
        SettingSpec("recording-window.timer", "Show the recording time.", .boolean, false),
        SettingSpec("recording-window.timer-position", "Side of the recording time.", .choice(["left", "right"]), "right"),
        // Shortcuts
        SettingSpec("shortcut.dictation", "Shortcut that dictates.", .shortcut(optional: false), "control+option"),
        SettingSpec("shortcut.behavior", "Hold the shortcut while speaking, or press it to start and stop.",
                    .choice(["hold", "toggle"]), "hold"),
        SettingSpec("shortcut.delay", "Milliseconds to hold a shortcut before it starts; 0 starts at once.", .integer(0...1000), 0),
        SettingSpec("shortcut.edit", "Shortcut that edits the selected text by voice.", .shortcut(optional: true), .null),
        SettingSpec("shortcut.profile-one", "Shortcut that dictates with the first shortcut profile.", .shortcut(optional: true), .null),
        SettingSpec("shortcut.profile-one-profile", "The first shortcut profile. Set it before its shortcut; none removes both.",
                    .profile, .null),
        SettingSpec("shortcut.profile-two", "Shortcut that dictates with the second shortcut profile.", .shortcut(optional: true), .null),
        SettingSpec("shortcut.profile-two-profile", "The second shortcut profile. Set it before its shortcut; none removes both.",
                    .profile, .null),
        // Behavior
        SettingSpec("behavior.open-at-login", "Open Glyvox in the menu bar at login. macOS keeps this setting.", .boolean, false),
        SettingSpec("behavior.read-app-context",
                    "Send the app, window title and nearby text to the refinement provider; selected text is then edited.", .boolean, false),
        SettingSpec("behavior.vocabulary-in-speech", "Offer Vocabulary terms to local speech models that take them.", .boolean, true),
        SettingSpec("behavior.mute-while-dictating", "Mute the Mac's other sounds while a dictation records.", .boolean, false),
        SettingSpec("behavior.maximum-recording", "Seconds before a dictation stops and is transcribed.", .integer(10...600), 600),
        // Output
        SettingSpec("output.destination", "Where dictated text goes: the cursor, or a script's standard input.",
                    .choice(["cursor", "script"]), "cursor"),
        SettingSpec("output.script", "Full path of the executable script.", .text, ""),
        // Send after pasting
        SettingSpec("send.with-shift", "Press Shift while recording to press Return after the paste.", .boolean, false),
        SettingSpec("send.flagged-words", "When words need a look: list them and wait, or only paste.",
                    .choice(["show-and-wait", "paste-only"]), "show-and-wait"),
        SettingSpec("send.hold-for-code-words", "Don't send if there are code-like words outside Vocabulary.", .boolean, true),
        SettingSpec("send.when-unconfirmed", "Send in terminals that cannot confirm a paste. Needs send.with-shift.", .boolean, false),
        SettingSpec("send.show-flags-after-dictation", "List flagged words after every dictation.", .boolean, false),
        // Live preview
        SettingSpec("preview.enabled", "Show text while speaking.", .boolean, false),
        SettingSpec("preview.source", "What writes the live text: Apple Speech or the selected speech model.",
                    .choice(["apple-speech", "speech-model"]), "apple-speech"),
        SettingSpec("preview.language", "Apple Speech language of the live text.", .language, nil),
        SettingSpec("preview.style", "Look of the live text.", .choice(["glass", "solid", "frost", "subtitle", "text-only"]), "glass"),
        SettingSpec("preview.lines", "Lines of live text.", .integer(1...4), 2),
        SettingSpec("preview.text-size", "Size of the live text.", .choice(["small", "medium", "large"]), "medium"),
        SettingSpec("preview.animation", "How new words appear.",
                    .choice(["fade", "rise", "focus", "pop", "typewriter", "wave", "glow", "none"]), "fade"),
        // Speech
        SettingSpec("speech.language", "Language you speak; auto detects it.", .language, "auto"),
        SettingSpec("speech.apple-locale", "Fixed language of Apple Speech.", .language, nil),
        SettingSpec("speech.chinese-script", "Script of Chinese text.", .choice(["auto", "traditional", "simplified"]), nil),
        // Models
        SettingSpec("models.unload-after", "Minutes without dictation before a speech model leaves memory.",
                    .choice(["5", "10", "30", "never"]), "30"),
        SettingSpec("models.unload-refinement-on-quit", "Unload the LM Studio models Glyvox used when it quits.", .boolean, true),
        SettingSpec("models.show-all", "Show every local model on the Models page.", .boolean, false),
        // Audio and transcripts
        SettingSpec("audio.keep", "How long dictation recordings are kept. A shorter time deletes older ones.",
                    .choice(["off", "day", "week", "month", "forever"]), "off"),
        SettingSpec("transcribe.summary-template", "Summary offered first for transcripts.",
                    .choice(["brief", "action-items", "decisions", "minutes"]), "brief"),
        // Kept outside the settings store
        SettingSpec("experiments.speaker-identification", "Experimental: offer to tell speakers apart in transcripts with timestamps.", .boolean, false),
        SettingSpec("updates.automatic-checks", "Check for updates once a day.", .boolean, nil),
        SettingSpec("updates.automatic-downloads", "Download updates and install them when Glyvox quits.", .boolean, nil),
        // Only a person turns these on, so they show here and never change here.
        SettingSpec("command-line.enabled", "Allow command-line control.", .boolean, false, writable: false),
        SettingSpec("command-line.recording", "Allow commands to start recordings.", .boolean, false, writable: false),
    ]

    private static let appIcons = ["pure-wave", "carved-wave", "night-wave"]

    /// Stored properties without a key, by path, with where they change instead.
    public static let excluded: [String: String] = [
        "asr.kind": "models use",
        "asr.whisperModel": "models use",
        "asr.qwen3Model": "models use",
        "asr.cohereModel": "models use",
        "asr.elevenLabsModel": "models use",
        "asr.model": "models use",
        "asr.modelByProvider": "models use",
        "asr.baseURL": "models use --base-url",
        "newestSpeechChoice": "Which choice of a speech model came last, never saved.",
        "asr.apiKeyRef": "A Keychain account name, never a choice.",
        "asr.keyRefByServer": "Keychain account names, never a choice.",
        "llm.kind": "refinement set --provider",
        "llm.baseURL": "refinement set --base-url",
        "llm.model": "refinement set --model",
        "llm.modelByProvider": "refinement set --model",
        "llm.serverWithoutModel": "mark left by settings from before 0.35.2, not a choice",
        "llm.cliPaths": "refinement set",
        "llm.apiKeyRef": "A Keychain account name, never a choice.",
        "llm.keyRefByServer": "Keychain account names, never a choice.",
        "llm.temperature": "refinement set --temperature",
        "llm.timeoutSeconds": "refinement set --timeout",
        "llm.minWordsForLLM": "refinement set --minimum-words",
        "llm.thinkingEffort": "refinement set --effort",
        "llm.effortByProvider": "refinement set --effort",
        "llm.fastMode": "refinement set --fast-mode",
        "llm.fastModeByProvider": "refinement set --fast-mode",
        "llm.openRouterRoutingByModel": "refinement set --routing",
        "microphone": "microphones use",
        "pinnedSpeechModels": "models pin",
        "transcribesWithTimestamps": "The window's last choice; a command states its own: transcribe --timestamps",
        "insertionMethod": "Both saved values paste the same way, and the window no longer offers them.",
        "hadExistingSetup": "A fact about this launch.",
        "onboarding": "Guided setup belongs to a person.",
        "openRouterDates": "Days OpenRouter states for its models, never a choice; doctor reports them.",
        "isOnboardingPractice": "Guided setup belongs to a person.",
    ]
}
