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

    init(_ container: AppContainer) { base = container.settings.asr }

    var choices: [Choice] {
        let local = ModelCatalogue.entries.map { Choice(id: $0.id, config: $0.config(from: base), entry: $0) }
        let cloud = EndpointPreset.asr.flatMap { preset in
            SpeechModelInfo.models(for: preset.kind).map { model in
                var config = base
                config.select(preset.kind)
                config.selectModel(model.id)
                return Choice(id: "\(preset.kind.rawValue)/\(model.id)", config: config, entry: nil)
            }
        }
        return local + cloud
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

    static func id(of config: ASRConfig) -> String {
        if config.kind == .openAICompatible { return "custom/\(config.model)" }
        if !config.kind.isLocal { return "\(config.kind.rawValue)/\(config.model)" }
        return ModelCatalogue.entries.first { $0.isSelected(config) }?.id ?? config.engineID
    }
}
