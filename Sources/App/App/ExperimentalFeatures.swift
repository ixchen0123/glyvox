import Foundation
import Observation

/// One local opt-in per capability. IDs belong to the saved format, never to translated copy.
enum ExperimentalFeature: String, CaseIterable, Identifiable {
    case speakerIdentification = "speaker-identification"

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .speakerIdentification: "Identify speakers"
        }
    }

    var detail: LocalizedStringResource {
        switch self {
        case .speakerIdentification:
            "Adds an option to transcriptions with timestamps. Speaker counts and labels may be wrong."
        }
    }
}

@MainActor @Observable
final class ExperimentalFeatures {
    static let storageKey = "experimentalFeatures.enabled"
    private let defaults: UserDefaults?
    private var enabled: Set<ExperimentalFeature>

    /// Isolated renders and fixtures pass nil. No shared preferences or network fallback.
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        let ids = defaults?.stringArray(forKey: Self.storageKey) ?? []
        enabled = Set(ids.compactMap(ExperimentalFeature.init(rawValue:)))
    }

    subscript(feature: ExperimentalFeature) -> Bool {
        get { enabled.contains(feature) }
        set {
            guard newValue != enabled.contains(feature) else { return }
            if newValue { enabled.insert(feature) } else { enabled.remove(feature) }
            if enabled.isEmpty {
                defaults?.removeObject(forKey: Self.storageKey)
            } else {
                defaults?.set(enabled.map(\.id).sorted(), forKey: Self.storageKey)
            }
        }
    }
}
