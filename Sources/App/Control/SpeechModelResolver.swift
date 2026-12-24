import Foundation
import GlyvoxControl
import GlyvoxCore

/// The speech models commands name: every local catalogue entry, every cloud model as
/// `<provider>/<model>`, and the app's own custom server as `custom/<model>`.
@MainActor
struct SpeechModelResolver {
    struct Choice {
        let id: String
        let config: ASRConfig
        /// Nil for a cloud model.
        let entry: ModelEntry?

        @MainActor var summary: JSONValue { ["id": .string(id), "name": .string(config.displayName)] }
    }

    /// Shared language settings and the custom endpoint come from here.
    let base: ASRConfig

    /// Models saved in settings or a profile, which may no longer be listed.
    private let saved: [ASRConfig]

    init(_ container: AppContainer) {
        let base = container.settings.asr
        self.base = base
        saved = [base] + container.profiles.profiles.compactMap { $0.speechModel?.applying(to: base) }
    }

    var choices: [Choice] {
        let local = ModelCatalogue.entries.map { Choice(id: $0.id, config: $0.config(from: base), entry: $0) }
        let cloud = EndpointPreset.asr.flatMap { preset in
            SpeechModelInfo.offered(for: preset.kind).map { model in
                var config = base
                config.select(preset.kind)
                config.selectModel(model.id)
                return Choice(id: "\(preset.kind.rawValue)/\(model.id)", config: config, entry: nil)
            }
        }
        var choices = local + cloud
        for config in saved where config.kind.preset != nil && !config.needsModel {
            let id = Self.id(of: config)
            if !choices.contains(where: { $0.id == id }) { choices.append(Choice(id: id, config: config, entry: nil)) }
        }
        return choices
    }

    func resolve(_ query: String) throws(ControlError) -> Choice {
        if query.hasPrefix("custom/"), query.count > 7 {
            var config = base
            config.select(.openAICompatible)
            config.model = String(query.dropFirst(7))
            return Choice(id: query, config: config, entry: nil)
        }
        return try ControlMatch.one(query, in: choices, kind: "speech model", next: "glyvox models list", id: \.id,
                                    names: { [$0.config.displayName, $0.config.modelDisplayName] },
                                    describe: { choice in MainActor.assumeIsolated { choice.summary } })
    }

    /// Nil while a provider or custom server still needs a model (AD-289).
    static func chosenID(of config: ASRConfig) -> String? { config.needsModel ? nil : id(of: config) }

    /// Where to choose the model such a config needs.
    static func chooseCommand(_ config: ASRConfig) -> String {
        config.kind.preset == nil ? "glyvox models use custom/<model>" : "glyvox models list --provider \(config.kind.rawValue)"
    }

    static func id(of config: ASRConfig) -> String {
        if config.kind == .openAICompatible { return "custom/\(config.model)" }
        if !config.kind.isLocal { return "\(config.kind.rawValue)/\(config.speechModelID)" }
        return ModelCatalogue.entries.first { $0.isSelected(config) }?.id ?? config.engineID
    }
}
