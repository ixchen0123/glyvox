import GlyvoxCore
import SwiftUI

/// Another model to offer when the source of the chosen one cannot be reached, as on networks
/// that block Hugging Face (AD-252). SenseVoice has a second source on GitHub. Nothing changes
/// until the user presses the button, and the unfinished download stays on disk.
struct ModelDownloadAlternative: Equatable {
    let entry: ModelEntry
    /// Size of the copy on the second source, which is what will be downloaded.
    let bytes: Int64

    var size: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }

    static func == (a: Self, b: Self) -> Bool { a.entry.id == b.entry.id && a.bytes == b.bytes }

    /// Nil unless `failed` stopped because its only source cannot be reached and SenseVoice
    /// recognizes the language the user dictates.
    @MainActor
    static func offer(insteadOf failed: ASRConfig, in downloads: ModelDownloadStore,
                      systemLanguage: String? = ModelCatalogue.systemLanguage) -> Self? {
        guard let job = downloads.jobs[failed.engineID], job.progress == nil, job.isSourceUnreachable,
              // With a second source of its own, both were tried.
              ModelDownloader.backupBytes(for: failed) == nil,
              let entry = ModelCatalogue.entries.first(where: { $0.id == "sherpa:senseVoiceMultilingual" }) else { return nil }
        let config = entry.config(from: failed)
        // A chosen language SenseVoice lacks fails here; automatic detection follows the Mac.
        guard let bytes = ModelDownloader.backupBytes(for: config),
              let speech = try? SpeechLanguagePolicy.resolve(config),
              let language = speech.requestedLanguage ?? LocalSpeechRecommendation.normalized(systemLanguage),
              speech.capabilities.supportedLanguages?.contains(language) == true else { return nil }
        let own = downloads.jobs[config.engineID]
        guard own?.progress == nil, own?.failure == nil else { return nil }
        return Self(entry: entry, bytes: bytes)
    }
}

extension ModelDownloadAlternative {
    /// The one row of Models that shows the button, however many downloads failed: the model
    /// dictation uses, otherwise the first one listed. Nil when dictation already uses the
    /// model on offer. Setup shows one model at a time and needs no such choice.
    @MainActor
    static func host(among listed: [ModelEntry], selected: ASRConfig, in downloads: ModelDownloadStore,
                     systemLanguage: String? = ModelCatalogue.systemLanguage) -> (rowID: String, alternative: Self)? {
        let failed = listed.compactMap { entry in
            offer(insteadOf: entry.config(from: selected), in: downloads, systemLanguage: systemLanguage).map { (entry: entry, alternative: $0) }
        }
        guard let host = failed.first(where: { $0.entry.isSelected(selected) }) ?? failed.first,
              !host.alternative.entry.isSelected(selected) else { return nil }
        return (host.entry.id, host.alternative)
    }
}

/// One line under a failed download: why the other model may work, and the button that uses it.
struct ModelDownloadAlternativeRow: View {
    let alternative: ModelDownloadAlternative
    /// Told whether the model is already installed, so nothing is downloaded again.
    let use: (_ installed: Bool) -> Void
    @State private var installed = false

    private var title: String { alternative.entry.title }

    var body: some View {
        HStack(spacing: Theme.controlSpacing) {
            Text(installed ? String(localized: "\(title) is already on this Mac.")
                 : String(localized: "\(title) can be downloaded from another source."))
                .supportingText()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            // Keyed apart from the model list's "Use": this one replaces the model chosen before.
            Button(installed ? String(localized: "DownloadAlternativeUse", defaultValue: "Use \(title)",
                                      comment: "Button: switches to this model instead of the one that could not be downloaded")
                   : String(localized: "Use \(title) (\(alternative.size))", comment: "Button: model name and download size")) { use(installed) }
                .buttonStyle(SoftButtonStyle())
                .accessibilityIdentifier("download.alternative")
        }
        .task(id: alternative.entry.id) {
            guard !RenderMode.isActive else { return }
            let config = alternative.entry.config(from: ASRConfig())
            let result = await Task.detached(priority: .utility) { LocalModels.isInstalled(config) }.value
            if !Task.isCancelled { installed = result }
        }
    }
}

extension AppContainer {
    /// Downloads a model and makes it the app default, unless another was chosen meanwhile, the
    /// active profile brings its own or the speech language changed to one it does not support.
    func downloadAndUse(_ entry: ModelEntry, fromBackup: Bool = false) {
        let config = entry.config(from: settings.asr)
        let originalSelection = settings.asr
        let followedAppDefault = profiles.activeProfile.speechModel == nil
        languageBlockedModels.remove(config.engineID)
        downloads.start(config, fromBackup: fromBackup) { [weak self] in
            guard let self else { return }
            // Completing a background download must not override a newer choice.
            if followedAppDefault, profiles.activeProfile.speechModel == nil {
                useDownloaded(entry, insteadOf: originalSelection)
            }
            if speechConfig.engineID == config.engineID { models.loadSpeechModel() }
        }
    }

    /// Switches from the model chosen when the download began. Another language or Chinese script
    /// since then is no other model: the switch goes ahead unless the language rules it out.
    func useDownloaded(_ entry: ModelEntry, insteadOf original: ASRConfig) {
        var chosen = settings.asr
        (chosen.language, chosen.chineseScript, chosen.appleLocale) = (original.language, original.chineseScript, original.appleLocale)
        guard chosen == original else { return }
        if settings.asr.language != original.language, languageBlock(of: entry) != nil {
            languageBlockedModels.insert(entry.config(from: settings.asr).engineID)
        } else {
            entry.select(&settings.asr)
        }
    }

    /// Why Models did not switch to a downloaded model, for as long as that is the reason.
    func languageBlockNotice(for entry: ModelEntry, installed: Bool) -> String? {
        let id = entry.config(from: settings.asr).engineID
        guard installed, downloads.jobs[id]?.progress == nil, languageBlockedModels.contains(id),
              !entry.isSelected(settings.asr) else { return nil }
        return languageBlock(of: entry)
    }

    private func languageBlock(of entry: ModelEntry) -> String? {
        do { _ = try SpeechLanguagePolicy.resolve(entry.config(from: settings.asr)); return nil }
        catch SpeechLanguageError.automaticUnavailable {
            return String(localized: "Downloaded, but it can’t detect the language automatically. To use it, choose a speech language, then choose this model.")
        } catch {
            return String(localized: "Downloaded, but it doesn’t support \(SpeechLanguagePolicy.languageName(settings.asr.language)). To use it, change the speech language, then choose this model.")
        }
    }
}

extension OnboardingSpeechChoice {
    /// Setup's answer to the button: the same as choosing the model and pressing the main
    /// button, but straight from its second source.
    func use(_ alternative: ModelDownloadAlternative, in container: AppContainer) {
        localChoice = alternative.entry.id
        refreshInstalled()
        let config = localConfig
        container.settings.onboarding.chooseSpeech(config)
        if localInstalled {
            container.applyOnboardingSpeechIfReady()
        } else {
            container.downloads.start(config, fromBackup: true) { [weak container] in container?.applyOnboardingSpeechIfReady() }
        }
    }
}
