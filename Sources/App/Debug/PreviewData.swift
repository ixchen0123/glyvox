#if DEBUG
import GlyvoxCore
import Foundation

/// Sample data for Xcode previews. Nothing here reads or writes the user's
/// settings, history or Keychain.
@MainActor
enum PreviewData {
    /// A container whose history lives in a throwaway directory.
    static let container: AppContainer = {
        let dir = DebugScratch.directory("preview")
        if let store = try? HistoryStore(directory: dir) { seed(store) }
        let defaults = DebugScratch.defaults("glyvox.preview.\(UUID().uuidString)")
        return AppContainer(settings: AppSettings(defaults: defaults), dataDirectory: dir)
    }()

    /// Leaves text that cannot be saved as it is on one page or editor, for its render.
    static func leaveUnsaved(on page: String, in container: AppContainer) {
        let drafts = container.navigation.drafts, store = container.profiles
        switch page {
        case "profiles":
            drafts.beginRename(store.activeProfile)
            drafts.typeName(store.profiles.first { $0.id != store.activeProfileID }?.displayName ?? "")
            drafts.commitName(in: store)
        case "base-prompt":
            drafts.type(store.baseRules + "\nKeep every product name in English.", for: .base, in: store)
            store.setBaseRules(store.baseRules + "\nWrite dates as 2026-01-31.")
        case "language-notes":
            let language = container.speechConfig.refinementLanguages().lazy.compactMap(PromptBuilder.languageNoteID).first ?? "en"
            drafts.type(store.languageNote(language) + "\n- Keep short sentences.", for: .note(language), in: store)
            store.setLanguageNotes([language: store.languageNote(language) + "\n- Keep lists."])
        case "vocabulary":
            if container.dictionary.entries.isEmpty { container.dictionary.add(spelling: "Glyvox", misheardAs: ["gly vox"]) }
            drafts.word = container.dictionary.entries.first?.term.lowercased() ?? ""
            drafts.addWord(to: container.dictionary)
        case "models", "refinement":
            for field in [EditingDrafts.ServerField.speechAddress, .refinementAddress] {
                drafts.type("http://office.example:1234/v1", for: field, in: container.settings)
            }
        default: break
        }
    }

    /// Words from another app, pasted but not added, and what would become of them.
    static func importList(on page: String, in container: AppContainer) -> WordList.Checked? {
        let store = container.dictionary, drafts = container.navigation.drafts
        if store.entries.isEmpty { _ = store.replaceAll(with: [DictionaryEntry(term: "PostgreSQL"), DictionaryEntry(term: "Glyvox", aliases: ["gly vox"])]) }
        let skipped = "postgresql\ngly vox → Clipbox\n誠 → 林育誠"
        switch page {
        case "vocabulary-import-empty": return nil
        case "vocabulary-import-json": drafts.typeList("{\"entries\": []}")
        case "vocabulary-import-skipped": drafts.typeList(skipped)
        default: drafts.typeList("super base → Supabase\nglee vox → Glyvox\n克勞德 → Claude\nTypeScript\n陳逸軒\ncube control → kubectl\nGrafana\n" + skipped)
        }
        guard !drafts.wordList.isJSON else { return nil }
        return (try? VocabularyImport(VocabularyList.lines(in: drafts.wordList.text), into: store.entries)).map { WordList.Checked(list: drafts.wordList, plan: $0) }
    }

    /// A word picked in the newest dictation, already corrected and checked, so its form opens with the page (AD-461).
    static func pickWord(in container: AppContainer) async {
        guard let id = try? container.history?.recent(limit: 1).first?.id else { return }
        let draft = container.navigation.drafts.beginCorrection(in: String(id), picked: "gly vox")
        draft.word = "Glyvox"
        await draft.check(against: container.dictionary.entries)
    }

    /// The Home overview for sample history, computed by the real query.
    static func overview(days: Int? = nil) -> HistoryStore.Overview {
        guard let store = try? HistoryStore(inMemory: true) else { return .empty }
        seed(store)
        return (try? store.overview(days: days)) ?? .empty
    }

    private static let apps: [(id: String, name: String)] = [
        ("com.apple.Notes", "Notes"),
        ("com.apple.mail", "Mail"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.apple.Safari", "Safari"),
        ("com.apple.dt.Xcode", "Xcode"),
    ]

    private static let phrases = [
        "Let's move the review to Thursday afternoon so the design team can join.",
        "Quick note: the build passes locally, but the release gate still needs the signed DMG.",
        "Thanks for the draft. I left a few comments on the pricing section and the hero copy.",
        "Remember to check the microphone route after the dock reconnects.",
        "Can you send me the latest numbers before the call? I want to compare them with last week.",
    ]

    private typealias StageModel = (id: String, name: String, onDevice: Bool, baseMs: Int, perWordMs: Int)
    private static let speechModels: [StageModel] = [
        ("preview.parakeet", "Parakeet TDT v2 · Core ML", true, 180, 6),
        ("preview.qwen3", "Qwen3-ASR 1.7B · MLX", true, 420, 14),
        ("preview.deepgram", "Nova-3 · Deepgram", false, 520, 4),
    ]
    private static let refinementModels: [StageModel] = [
        ("preview.lmstudio", "LM Studio · Gemma 4 26B A4B", true, 650, 32),
        ("preview.claude", "Anthropic · Claude Haiku 4.5", false, 900, 18),
    ]

    private static func seed(_ store: HistoryStore) {
        let now = Date()
        for index in 0..<42 {
            // Mostly recent, with a few older days, a streak and some long dictations.
            let daysAgo = Double(index / 6) + (index % 6 == 0 ? 0.5 : 0)
            let app = apps[(index * 7 + index / 3) % apps.count]
            let repeats = 1 + (index * 5) % 4 + (index % 9 == 0 ? 5 : 0)
            let text = Array(repeating: phrases[index % phrases.count], count: repeats).joined(separator: " ")
            let words = text.split(separator: " ").count
            // AD-142: a few speech and refinement models with their own speeds.
            let speech = speechModels[index % speechModels.count]
            let refinement = index % 4 == 3 ? nil : refinementModels[index % refinementModels.count]
            _ = try? store.save(DictationRecord(
                createdAt: now.addingTimeInterval(-daysAgo * 86_400 - Double(index) * 600),
                appBundleId: app.id, appName: app.name, mode: "Clean", family: "document",
                rawTranscript: text, refinedText: text, finalText: text, asrEngine: speech.id,
                llmEngine: refinement?.id,
                audioSeconds: Double(words) / Double(110 + (index * 13) % 70) * 60,
                asrMs: speech.baseMs + words * speech.perWordMs, llmMs: refinement.map { $0.baseMs + words * $0.perWordMs } ?? 0,
                // One paste into an editor that exposes no text to confirm it.
                inserted: index != 1, outputDestination: TextOutputDestination.cursor.rawValue, outputSucceeded: true,
                speechModel: speech.name, speechOnDevice: speech.onDevice,
                refinementModel: refinement?.name, refinementOnDevice: refinement?.onDevice
            ))
        }
    }
}
#endif
