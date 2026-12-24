import Foundation
import Observation

public enum HotkeyBehavior: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Hold to record, release to transcribe.
    case hold
    /// Press to start, press again to stop.
    case toggle
    public var id: String { rawValue }
    /// What the user does with the shortcut. A trigger delay makes even Toggle start
    /// with a hold, while its stop stays a single press.
    public func gesture(triggerDelayMilliseconds: Int) -> HotkeyGesture {
        switch self {
        case .hold: .hold
        case .toggle: triggerDelayMilliseconds > 0 ? .holdThenPress : .press
        }
    }
}

/// The shortcut gesture that instructions describe. Each gesture gets complete
/// sentences in the interface, never a verb joined to English-ordered fragments:
/// translators need the whole sentence to place the verb and the keys.
public enum HotkeyGesture: Sendable, Equatable, CaseIterable {
    /// Hold while speaking; letting go inserts.
    case hold
    /// Press to start; pressing again inserts.
    case press
    /// Hold past the trigger delay to start; pressing again inserts.
    case holdThenPress

    /// Whether dictation starts by holding the keys down.
    public var startsByHolding: Bool { self != .press }
}

/// Surface treatment is independent of the resolved light/dark appearance.
/// Declared in the order Settings offers them.
public enum InterfaceStyle: String, Codable, CaseIterable, Sendable {
    case flat, neumorphism

    /// Used while no readable choice is saved (AD-231).
    public static let standard = InterfaceStyle.flat
}

public enum AppearanceMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, light, dark
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .auto: return String(localized: "Auto", bundle: .module)
        case .light: return String(localized: "Light", bundle: .module)
        case .dark: return String(localized: "Dark", bundle: .module)
        }
    }
}

/// Interface text size. macOS gives SwiftUI no Dynamic Type for most text, so the
/// app scales its shared typography tokens itself. Titles are localized by the app.
public enum TextSizePreference: String, Codable, CaseIterable, Sendable, Identifiable {
    case standard, large, larger
    public var id: String { rawValue }
    /// Multiplier for every shared text style; `standard` keeps the design sizes.
    public var scale: Double {
        switch self {
        case .standard: return 1
        case .large: return 1.12
        case .larger: return 1.24
        }
    }
}

public enum HUDStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    /// The original scrolling waveform.
    case classic
    /// Audio-reactive, faceted rotating cube.
    case cube
    /// Flowing sonic ribbons.
    case sonic
    /// Interlocking silver gyroscope rings.
    case orbit
    /// A folded metallic ribbon.
    case silk
    /// No recording window.
    case none
    public var id: String { rawValue }
    public static var visibleStyles: [Self] { allCases.filter { $0 != .none } }
    public var title: String {
        switch self {
        case .classic: return String(localized: "Classic", bundle: .module)
        case .cube: return String(localized: "Cube", bundle: .module)
        case .sonic: return String(localized: "Sonic", bundle: .module)
        case .orbit: return String(localized: "Orbit", bundle: .module)
        case .silk: return String(localized: "Silk", bundle: .module)
        case .none: return String(localized: "None", bundle: .module)
        }
    }
}

public enum TextOutputDestination: String, Codable, CaseIterable, Sendable, Identifiable {
    case cursor, script
    public var id: String { rawValue }
    public var title: String { self == .cursor ? String(localized: "Insert at cursor", bundle: .module) : String(localized: "Send to script", bundle: .module) }
}

/// What a requested send does when the dictation has flagged words (AD-104).
public enum FlagHandling: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Paste, list the flagged words in the recording window and wait for the
    /// user to press Return or edit.
    case showAndWait
    /// Paste without sending and without listing the words; the user reads the text.
    case pasteOnly
    public var id: String { rawValue }
}

/// A shortcut that dictates with one profile, whatever the app rules choose (AD-104).
public struct ProfileHotkey: Codable, Sendable, Equatable, Hashable, Identifiable {
    public static let maximumCount = 2
    public var id: UUID
    public var profileID: UUID
    public var hotkey: Hotkey?

    public init(id: UUID = UUID(), profileID: UUID, hotkey: Hotkey? = nil) {
        self.id = id
        self.profileID = profileID
        self.hotkey = hotkey
    }
}

/// Audio retention is independent of text history; Off also removes saved audio.
public enum AudioRetention: String, Codable, CaseIterable, Sendable, Identifiable {
    case off, day, week, month, forever
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .off: return String(localized: "Off", bundle: .module)
        case .day: return String(localized: "1 day", bundle: .module)
        case .week: return String(localized: "7 days", bundle: .module)
        case .month: return String(localized: "30 days", bundle: .module)
        case .forever: return String(localized: "Until deleted", bundle: .module)
        }
    }
    public func cutoff(now: Date = Date()) -> Date? {
        switch self {
        case .off: return nil
        case .day: return now.addingTimeInterval(-86_400)
        case .week: return now.addingTimeInterval(-7 * 86_400)
        case .month: return now.addingTimeInterval(-30 * 86_400)
        case .forever: return .distantPast
        }
    }
}

/// UserDefaults-backed settings. Secrets live in Keychain, not here.
@MainActor
@Observable
public final class AppSettings {
    public let hadExistingSetup: Bool
    public let onboarding: OnboardingProgress
    public private(set) var isOnboardingPractice = false
    public var asr: ASRConfig { didSet { persist("asr", asr) } }
    public var llm: LLMConfig { didSet { persist("llm", llm) } }
    public var hotkey: Hotkey { didSet { persist("hotkey", hotkey) } }
    public var hotkeyBehavior: HotkeyBehavior { didSet { persist("hotkeyBehavior", hotkeyBehavior) } }
    /// Minimum hold before a shortcut starts dictation. Zero disables the gate.
    public var triggerDelayMilliseconds: Int {
        didSet {
            let clamped = HotkeyTriggerState.clampedDelay(triggerDelayMilliseconds)
            if triggerDelayMilliseconds != clamped {
                triggerDelayMilliseconds = clamped
                return
            }
            persist("triggerDelayMilliseconds", triggerDelayMilliseconds)
        }
    }
    public var insertionMethod: InsertionMethod { didSet { persist("insertionMethod", insertionMethod) } }
    public var outputDestination: TextOutputDestination { didSet { persist("outputDestination", outputDestination) } }
    public var outputScriptPath: String { didSet { persist("outputScriptPath", outputScriptPath) } }
    public var useAppContext: Bool { didSet { persist("useAppContext", useAppContext) } }
    /// AD-104: pressing Shift while recording asks to press Return after a
    /// confirmed paste. Off by default; never part of first-run setup.
    public var sendWithShift: Bool { didSet { persist("sendWithShift", sendWithShift) } }
    /// AD-104: what a requested send does when words are flagged.
    public var flagHandling: FlagHandling { didSet { persist("flagHandling", flagHandling) } }
    /// AD-104: code-like words keep a requested send from pressing Return.
    public var identifiersHoldSend: Bool { didSet { persist("identifiersHoldSend", identifiersHoldSend) } }
    /// AD-104: a Shift-locked send may press Return in editors that draw their
    /// own text and can never confirm the paste.
    public var sendsWhenUnconfirmed: Bool { didSet { persist("sendsWhenUnconfirmed", sendsWhenUnconfirmed) } }
    /// AD-104: list flagged words after every dictation, not only when a send is held.
    public var showsFlagsAfterDictation: Bool { didSet { persist("showsFlagsAfterDictation", showsFlagsAfterDictation) } }
    /// AD-104: at most `ProfileHotkey.maximumCount` extra shortcuts, each for one profile.
    public var profileHotkeys: [ProfileHotkey] {
        didSet {
            if profileHotkeys.count > ProfileHotkey.maximumCount {
                profileHotkeys = Array(profileHotkeys.prefix(ProfileHotkey.maximumCount))
                return
            }
            persist("profileHotkeys", profileHotkeys)
        }
    }
    /// AD-104: the Edit shortcut rewrites the current selection by voice. Unset by default.
    public var editHotkey: Hotkey? { didSet { persist("editHotkey", editHotkey) } }
    /// AD-081: offer Vocabulary terms to on-device speech models that support
    /// biasing. Cloud keyword fields always receive them.
    public var vocabularyBiasesOnDeviceSpeech: Bool {
        didSet { persist("vocabularyBiasesOnDeviceSpeech", vocabularyBiasesOnDeviceSpeech) }
    }
    public var maxRecordingSeconds: Int {
        didSet {
            let clamped = SpeechInputLimits.clampedRecordingSeconds(maxRecordingSeconds)
            if maxRecordingSeconds != clamped {
                maxRecordingSeconds = clamped
                return
            }
            persist("maxRecordingSeconds", maxRecordingSeconds)
        }
    }
    public var appearance: AppearanceMode { didSet { persist("appearance", appearance) } }
    public var interfaceStyle: InterfaceStyle { didSet { persist("interfaceStyle", interfaceStyle) } }
    public var appIcons: AppIconPreferences { didSet { persist("appIcons", appIcons) } }
    public var textSize: TextSizePreference { didSet { persist("textSize", textSize) } }
    /// Unload local speech models after this many idle minutes. 0 = keep loaded.
    public var idleUnloadMinutes: Int { didSet { persist("idleUnloadMinutes", idleUnloadMinutes) } }
    /// Ask LM Studio to unload the LLM when the app quits.
    public var unloadLLMOnQuit: Bool { didSet { persist("unloadLLMOnQuit", unloadLLMOnQuit) } }
    public var hudStyle: HUDStyle { didSet { persist("hudStyle", hudStyle) } }
    public var hudDiscoEnabled: Bool { didSet { persist("hudDiscoEnabled", hudDiscoEnabled) } }
    /// How vivid and extreme Disco colors are, from 0 (gentle) to 1 (vivid).
    /// The default is the original palette; unsaved setups and invalid values use it.
    public var hudDiscoIntensity: Double {
        didSet {
            let clamped = Self.clampedDiscoIntensity(hudDiscoIntensity)
            if hudDiscoIntensity != clamped {
                hudDiscoIntensity = clamped
                return
            }
            persist("hudDiscoIntensity", hudDiscoIntensity)
        }
    }
    public nonisolated static let defaultDiscoIntensity = 0.5

    public nonisolated static func clampedDiscoIntensity(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : defaultDiscoIntensity
    }
    public var hudTimer: HUDTimerOptions { didSet { persist("hudTimer", hudTimer) } }
    public var livePreviewEnabled: Bool { didSet { persist("livePreviewEnabled", livePreviewEnabled) } }
    public var livePreviewLocale: String { didSet { persist("livePreviewLocale", livePreviewLocale) } }
    /// Apple Speech or the recording's own local model (AD-084). Meetings use it too.
    public var livePreviewSource: LivePreviewSource { didSet { persist("livePreviewSource", livePreviewSource) } }
    /// Style, lines and text size of the recording window's live text (AD-108).
    public var liveText: LiveTextOptions { didSet { persist("liveText", liveText) } }
    public var audioRetention: AudioRetention { didSet { persist("audioRetention", audioRetention) } }
    /// What `HistoryStore.pruneAudio` may delete by age. Off without a saved choice usually means
    /// there are no recordings; if there are, the preferences were lost and nobody asked to delete
    /// them, so nothing expires (AD-319). A saved Off is still nil: every dictation's audio goes.
    public func savedAudioCutoff(now: Date = Date()) -> Date? {
        let chosen = audioRetention.cutoff(now: now)
        return defaults.object(forKey: "settings.audioRetention") == nil ? .distantPast : chosen
    }
    /// Whether to ask before choosing `retention`, since it deletes audio kept until now. Shortening
    /// a saved choice always asks. Without one, only recordings that would go do, so a new user sees
    /// no warning; when that cannot be checked, it asks.
    public func asksBeforeChoosing(_ retention: AudioRetention, history: HistoryStore?, now: Date = Date()) async -> Bool {
        let cutoff = retention.cutoff(now: now), wanted = cutoff ?? .distantFuture
        guard wanted > savedAudioCutoff(now: now) ?? .distantFuture else { return false }
        if wanted > audioRetention.cutoff(now: now) ?? .distantFuture { return true }
        guard let history else { return true }
        return await Task.detached { (try? history.dictationAudio(olderThan: cutoff).count) != 0 }.value
    }
    /// AD-211: lets the `glyvox` command, and any AI agent running it, control the
    /// app. Off by default; only a person changes it, in Settings.
    public var commandLineEnabled: Bool { didSet { persist("commandLineEnabled", commandLineEnabled) } }
    /// AD-211: the command may also start recordings. Turning command-line control
    /// off keeps this choice; `commandLineMayRecord` is the permission to check.
    public var commandLineRecordingEnabled: Bool {
        didSet { persist("commandLineRecordingEnabled", commandLineRecordingEnabled) }
    }
    public var commandLineMayRecord: Bool { commandLineEnabled && commandLineRecordingEnabled }
    public var microphone: MicrophonePreference { didSet { persist("microphone", microphone) } }
    /// The last template chosen from a meeting transcript's Summarize menu.
    public var meetingSummaryTemplate: MeetingSummaryTemplate { didSet { persist("meetingSummaryTemplate", meetingSummaryTemplate) } }
    /// AD-071: Models lists the whole local catalogue instead of the compact
    /// recommended set. A view preference, kept outside the `settings.` keys so
    /// it never counts as an existing setup.
    public var showsAllLocalModels: Bool {
        didSet { defaults.set(showsAllLocalModels, forKey: Self.showsAllLocalModelsKey) }
    }
    static let showsAllLocalModelsKey = "models.showsAllLocalModels"
    /// AD-288: whether Transcribe's setup sheet last started With timestamps. It opens
    /// that way again, and Transcribe on a recording then opens it instead of starting.
    /// A view preference outside the `settings.` keys, like the one above.
    public var transcribesWithTimestamps: Bool {
        didSet { defaults.set(transcribesWithTimestamps, forKey: Self.transcribesWithTimestampsKey) }
    }
    static let transcribesWithTimestampsKey = "transcribe.withTimestamps"
    /// AD-124: speech models pinned to the top of Models' lists, by stable ID:
    /// `ModelEntry.id` for local models, "<preset id>/<model id>" for cloud ones.
    /// A view preference outside the `settings.` keys, so it never counts as an
    /// existing setup; Reset All removes it with the preference domain. IDs
    /// Models no longer lists are ignored there.
    public var pinnedSpeechModels: Set<String> {
        didSet { defaults.set(pinnedSpeechModels.sorted(), forKey: Self.pinnedSpeechModelsKey) }
    }
    static let pinnedSpeechModelsKey = "models.pinnedSpeechModels"

    public func setSpeechModel(_ id: String, pinned: Bool) {
        if pinned { pinnedSpeechModels.insert(id) } else { pinnedSpeechModels.remove(id) }
    }
    /// The usage data answer saved by 0.13.0 through 0.26.x, removed at launch:
    /// Glyvox no longer collects usage data.
    static let retiredTelemetryConsentKey = "telemetry.consent"

    private let defaults: UserDefaults

    /// `preferredLanguages` only chooses defaults for settings that were never saved,
    /// such as the Chinese script of a new setup.
    public convenience init(defaults: UserDefaults = .standard, preferredLanguages: [String] = SystemLanguages.preferred) {
        self.init(defaults: defaults, preferredLanguages: preferredLanguages, launchedBefore: Self.launchedBefore(defaults))
    }

    /// `launchedBefore` tells an earlier version's setup from a new installation when nothing
    /// in Settings was ever changed.
    init(defaults: UserDefaults, preferredLanguages: [String] = SystemLanguages.preferred, launchedBefore: Bool) {
        self.defaults = defaults
        #if os(macOS)
        // The iPhone app never had the old identifier, and may read only its own defaults.
        if defaults === UserDefaults.standard, Bundle.main.bundleIdentifier == AppIdentity.bundleID {
            AppIdentity.importLegacyDefaults(into: defaults,
                legacy: defaults.persistentDomain(forName: AppIdentity.legacyBundleID) ?? [:])
        }
        #endif
        let existingSetup = defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("settings.") }
        hadExistingSetup = existingSetup
        onboarding = OnboardingProgress(defaults: defaults, existingSetup: existingSetup)
        let systemSpeech = ASRConfig.systemDefault(preferredLanguages: preferredLanguages)
        asr = Self.loadSpeech(from: defaults) ?? systemSpeech
        // Someone still in their first guided setup has not used refinement yet.
        let isSettingUp = defaults.data(forKey: "onboarding.progress") != nil && !onboarding.hasBeenDismissed && !onboarding.isComplete
        llm = Self.loadRefinement(from: defaults, usedBefore: existingSetup || (launchedBefore && !isSettingUp))
        hotkey = Self.load("hotkey", from: defaults) ?? .controlOption
        hotkeyBehavior = Self.load("hotkeyBehavior", from: defaults) ?? .hold
        triggerDelayMilliseconds = HotkeyTriggerState.clampedDelay(
            Self.load("triggerDelayMilliseconds", from: defaults) ?? 0)
        insertionMethod = Self.load("insertionMethod", from: defaults) ?? .auto
        outputDestination = Self.load("outputDestination", from: defaults) ?? .cursor
        outputScriptPath = Self.load("outputScriptPath", from: defaults) ?? ""
        useAppContext = Self.load("useAppContext", from: defaults) ?? false
        sendWithShift = Self.load("sendWithShift", from: defaults) ?? false
        flagHandling = Self.load("flagHandling", from: defaults) ?? .showAndWait
        identifiersHoldSend = Self.load("identifiersHoldSend", from: defaults) ?? true
        sendsWhenUnconfirmed = Self.load("sendsWhenUnconfirmed", from: defaults) ?? false
        showsFlagsAfterDictation = Self.load("showsFlagsAfterDictation", from: defaults) ?? false
        profileHotkeys = Array((Self.load("profileHotkeys", from: defaults) ?? [ProfileHotkey]()).prefix(ProfileHotkey.maximumCount))
        editHotkey = Self.load("editHotkey", from: defaults) ?? nil
        vocabularyBiasesOnDeviceSpeech = Self.load("vocabularyBiasesOnDeviceSpeech", from: defaults) ?? true
        let savedRecordingSeconds: Int = Self.load("maxRecordingSeconds", from: defaults) ?? SpeechInputLimits.defaultRecordingSeconds
        maxRecordingSeconds = SpeechInputLimits.clampedRecordingSeconds(savedRecordingSeconds)
        interfaceStyle = Self.load("interfaceStyle", from: defaults) ?? .standard
        appearance = Self.load("appearance", from: defaults) ?? .auto
        appIcons = Self.load("appIcons", from: defaults) ?? AppIconPreferences()
        textSize = Self.load("textSize", from: defaults) ?? .standard
        idleUnloadMinutes = Self.load("idleUnloadMinutes", from: defaults) ?? 30
        unloadLLMOnQuit = Self.load("unloadLLMOnQuit", from: defaults) ?? true
        let savedHUDStyle: String? = Self.load("hudStyle", from: defaults)
        hudStyle = savedHUDStyle.flatMap(HUDStyle.init(rawValue:)) ?? .classic
        hudDiscoEnabled = Self.load("hudDiscoEnabled", from: defaults) ?? false
        hudDiscoIntensity = Self.clampedDiscoIntensity(Self.load("hudDiscoIntensity", from: defaults) ?? Self.defaultDiscoIntensity)
        hudTimer = Self.load("hudTimer", from: defaults) ?? HUDTimerOptions()
        livePreviewEnabled = Self.load("livePreviewEnabled", from: defaults) ?? false
        livePreviewLocale = Self.load("livePreviewLocale", from: defaults) ?? systemSpeech.appleLocale
        livePreviewSource = Self.load("livePreviewSource", from: defaults) ?? .appleSpeech
        liveText = Self.load("liveText", from: defaults) ?? LiveTextOptions()
        // A choice this version cannot read keeps recordings: read as Off, it deleted them all at launch.
        audioRetention = Self.load("audioRetention", from: defaults)
            ?? (defaults.object(forKey: "settings.audioRetention") == nil ? .off : .forever)
        commandLineEnabled = Self.load("commandLineEnabled", from: defaults) ?? false
        commandLineRecordingEnabled = Self.load("commandLineRecordingEnabled", from: defaults) ?? false
        microphone = Self.load("microphone", from: defaults) ?? .systemDefault
        meetingSummaryTemplate = Self.load("meetingSummaryTemplate", from: defaults) ?? .default
        showsAllLocalModels = defaults.bool(forKey: Self.showsAllLocalModelsKey)
        transcribesWithTimestamps = defaults.bool(forKey: Self.transcribesWithTimestampsKey)
        pinnedSpeechModels = Set(defaults.stringArray(forKey: Self.pinnedSpeechModelsKey) ?? [])
        defaults.removeObject(forKey: Self.retiredTelemetryConsentKey)
        if savedHUDStyle == "mini" {
            Self.store(hudStyle, "settings.hudStyle", in: defaults)
        }
        if maxRecordingSeconds != savedRecordingSeconds {
            persist("maxRecordingSeconds", maxRecordingSeconds)
        }
        endOnboardingPractice()
    }

    /// Every version under this identifier leaves its import mark at the first launch, whatever
    /// the user does next, and earlier ones kept their preferences under the old identifier.
    private static func launchedBefore(_ defaults: UserDefaults) -> Bool {
        if defaults.data(forKey: "onboarding.progress") != nil { return true }
        #if os(macOS)
        guard defaults === UserDefaults.standard else { return false }
        return AppIdentity.importedLegacyDefaults(defaults)
            || defaults.persistentDomain(forName: AppIdentity.legacyBundleID)?.isEmpty == false
        #else
        return false
        #endif
    }

    /// Kept outside the `settings.` keys, so it never counts as an existing setup.
    nonisolated static let refinementStartsOffKey = "refinement.startsOff"

    /// AD-284: refinement starts off. Before that a setup without a saved choice ran LM Studio,
    /// so once, at the first launch of a version that starts off, that choice is written down.
    private static func loadRefinement(from defaults: UserDefaults, usedBefore: Bool) -> LLMConfig {
        let isFirstLaunch = !defaults.bool(forKey: refinementStartsOffKey)
        // Marked last: a launch that ends halfway converts again instead of never.
        defer { if isFirstLaunch { defaults.set(true, forKey: refinementStartsOffKey) } }
        guard let data = defaults.data(forKey: "settings.llm") else {
            guard isFirstLaunch, usedBefore else { return LLMConfig() }
            store(LLMConfig.beforeModelChoice, "settings.llm", in: defaults)
            return .beforeModelChoice
        }
        // Unreadable data stays as it is, and means what it meant before.
        guard var saved = try? JSONDecoder().decode(LLMConfig.self, from: data) else { return .beforeModelChoice }
        guard isFirstLaunch else { return saved }
        let before = saved
        saved.keepServerWithoutModel()
        if saved != before { store(saved, "settings.llm", in: defaults) }
        if let data = defaults.data(forKey: practiceRestoreKey), var practice = try? JSONDecoder().decode(PracticeSettings.self, from: data) {
            practice.llm.keepServerWithoutModel()
            store(practice, practiceRestoreKey, in: defaults)
        }
        return saved
    }

    /// Outside `settings.`, like `refinementStartsOffKey`: it never counts as an existing setup.
    nonisolated static let speechModelsKeptKey = "speech.modelsKept"

    /// The saved speech setup. The first launch since AD-289 writes down the model an older
    /// version was using, once; from then on nothing fills in or replaces a model.
    private static func loadSpeech(from defaults: UserDefaults) -> ASRConfig? {
        let isFirstLaunch = !defaults.bool(forKey: speechModelsKeptKey)
        defer { if isFirstLaunch { defaults.set(true, forKey: speechModelsKeptKey) } }
        guard var saved: ASRConfig = load("asr", from: defaults), isFirstLaunch else { return load("asr", from: defaults) }
        let before = saved
        saved.keepModelsBeforeChoice()
        if saved != before { store(saved, "settings.asr", in: defaults) }
        return saved
    }

    private static let practiceRestoreKey = "onboarding.restore"

    private struct PracticeSettings: Codable {
        var llm: LLMConfig
        var output: TextOutputDestination
    }

    private var practiceRestore: PracticeSettings? {
        defaults.data(forKey: Self.practiceRestoreKey).flatMap { try? JSONDecoder().decode(PracticeSettings.self, from: $0) }
    }

    /// Keep returning users' setup, including script destinations, recoverable
    /// even if the app quits during the exercise. New users keep the basic setup.
    public func beginOnboardingPractice() {
        if (hadExistingSetup || onboarding.hasBeenDismissed), defaults.data(forKey: Self.practiceRestoreKey) == nil,
           let data = try? JSONEncoder().encode(PracticeSettings(llm: llm, output: outputDestination)) {
            defaults.set(data, forKey: Self.practiceRestoreKey)
        }
        llm.select(.none)
        outputDestination = .cursor
        isOnboardingPractice = true
    }

    public func endOnboardingPractice() {
        isOnboardingPractice = false
        guard let saved = practiceRestore else { return }
        llm = saved.llm
        outputDestination = saved.output
        defaults.removeObject(forKey: Self.practiceRestoreKey)
    }

    /// The refinement provider the user chose, which practice switches off for a while.
    public var chosenRefinement: LLMProviderKind {
        access(keyPath: \.llm)
        return (practiceRestore?.llm ?? llm).kind
    }

    /// A refinement choice made in setup or the menu is the user's own saved setting. Practice
    /// keeps its raw transcript, so a choice made while it runs is applied when
    /// practice ends, including after a restart, instead of being overwritten.
    public func chooseRefinement(_ kind: LLMProviderKind) {
        guard isOnboardingPractice else {
            llm.select(kind)
            return
        }
        var saved = practiceRestore ?? PracticeSettings(llm: llm, output: outputDestination)
        saved.llm.select(kind)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        withMutation(keyPath: \.llm) { defaults.set(data, forKey: Self.practiceRestoreKey) }
    }

    /// Practice uses its explicitly chosen speech setup without changing the
    /// saved profile. Every consumer resolves the same temporary override.
    public func effectiveProfile(_ profile: RefinementProfile) -> RefinementProfile {
        guard isOnboardingPractice else { return profile }
        var practice = profile
        practice.speechModel = nil
        practice.usesLLM = false
        // Practice pastes into Try It and never sends or writes elsewhere.
        practice.output = nil
        practice.sendsAutomatically = false
        practice.reviewBeforePasting = false
        return practice
    }

    public func speechConfig(for profile: RefinementProfile) -> ASRConfig {
        effectiveProfile(profile).speechConfig(default: asr)
    }

    public nonisolated static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        // Downloaded models, history, dictionary and profiles.
        return base.appendingPathComponent("Glyvox", isDirectory: true)
    }

    /// A value this version cannot read, such as a newer version's choice, is copied to
    /// `unreadable.settings.<key>` before the user's new choice replaces it.
    private func persist<T: Codable>(_ key: String, _ value: T) {
        let name = "settings.\(key)"
        if let saved = defaults.data(forKey: name), (try? JSONDecoder().decode(T.self, from: saved)) == nil {
            defaults.set(saved, forKey: "unreadable.\(name)")
        }
        Self.store(value, name, in: defaults)
    }

    private static func store<T: Encodable>(_ value: T, _ key: String, in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ key: String, from defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: "settings.\(key)") else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
