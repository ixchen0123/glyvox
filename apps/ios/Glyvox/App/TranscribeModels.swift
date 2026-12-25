import GlyvoxCore
import Foundation

/// The speech models Transcribe can use on this iPhone now (AD-352). One that would first need a
/// download or a key is on the Speech Model page, not in Transcribe's menu, where it only failed later.
struct TranscribeModels: Equatable, Sendable {
    struct Choice: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
    }

    /// What the chosen model lacks.
    enum Missing: Equatable, Sendable { case download, key }

    /// The IDs of the models that can start now; nil until they are measured.
    private(set) var usable: Set<String>?

    init() {}

    /// Asks the file system and the Keychain, so never on the main thread. It never asks the person
    /// for a key: one that is locked counts, and the transcription says why it cannot start.
    init(measuring configuration: MediaConfiguration,
         isInstalled: (ASRConfig) -> Bool = { LocalModels.isInstalled($0) },
         hasKey: (String) -> Bool = { Keychain.presence($0) != .missing }) {
        usable = Set(Self.all(for: configuration).map(\.id).filter { id in
            let speech = Self.speech(id, in: configuration)
            return speech.kind.isLocal ? isInstalled(speech) : hasKey(speech.keyRef)
        })
    }

    /// The menu: what can start now and what is chosen, usable or not.
    func choices(for configuration: MediaConfiguration) -> [Choice] {
        let chosen = configuration.selectedModelID
        let all = Self.all(for: configuration)
        let listed = all.contains { $0.id == chosen } ? all : [Choice(id: chosen, title: configuration.selectedModelTitle)] + all
        return listed.filter { $0.id == chosen || usable?.contains($0.id) == true }
    }

    func missing(for configuration: MediaConfiguration) -> Missing? {
        guard let usable, !usable.contains(configuration.selectedModelID) else { return nil }
        return configuration.engine == .soniox ? .key : .download
    }

    /// Media models that suit an iPhone, plus Soniox with your own key.
    static func all(for configuration: MediaConfiguration) -> [Choice] {
        var choices = [Choice(id: MediaConfiguration.LocalModel.apple.rawValue, title: "Apple Speech")]
        choices += ["parakeet-v3-int4", "parakeet-v3", "parakeet-v2", "parakeet-ja"].compactMap { id in
            CoreMLSpeechModelCatalog.model(id).map { Choice(id: "coreml:\(id)", title: $0.title) }
        }
        let whisper = MediaConfiguration.LocalModel.whisperTurboCompressed
        choices.append(Choice(id: whisper.rawValue, title: whisper.title))
        choices += ["sensevoice-small", "whisper-small", "whisper-base"].compactMap { id in
            GGUFModelCatalog.model(id).map { Choice(id: "gguf:\(id)", title: $0.title) }
        }
        return choices + configuration.sonioxChoices.map { Choice(id: $0.id, title: $0.title) }
    }

    /// The configuration with another model chosen.
    static func choosing(_ id: String, in configuration: MediaConfiguration) -> MediaConfiguration {
        var changed = configuration
        changed.engine = .local
        changed.selectModelChoice(id)
        return changed
    }

    private static func speech(_ id: String, in configuration: MediaConfiguration) -> ASRConfig { choosing(id, in: configuration).asr }
}
