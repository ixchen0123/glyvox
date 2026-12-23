import GlyvoxCore
import SwiftUI

extension SpeechModelRetirementNotice {
    /// Home's sentence: the model, the day and the page that changes it.
    func message(at now: Date) -> String {
        let model = retirement.title, date = retirement.dateText(.long)
        switch use {
        case .appDefault:
            if retirement.hasPassed(at: now) {
                return String(localized: "\(model) was due to stop working on \(date). Choose another model in Models.")
            }
            return retirement.isAnnounced
                ? String(localized: "\(model) stops working on \(date). Choose another model in Models.")
                : String(localized: "\(model) may stop working on \(date). Choose another model in Models.")
        case .profiles(let names):
            let profiles = names.formatted(.list(type: .and))
            if retirement.hasPassed(at: now) {
                return String(localized: "\(model), used by \(profiles), was due to stop working on \(date). Choose another model in Profiles.")
            }
            return retirement.isAnnounced
                ? String(localized: "\(model), used by \(profiles), stops working on \(date). Choose another model in Profiles.")
                : String(localized: "\(model), used by \(profiles), may stop working on \(date). Choose another model in Profiles.")
        }
    }
}

/// Home's reminder that a speech model in use is being retired (AD-269). The model
/// still works, so it is not a setup step and never holds dictation back.
struct ModelRetirementNotices: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        ForEach(SpeechModelRetirementNotice.current(profiles: container.profiles, settings: container.settings)) { notice in
            InlineNotice(notice.message(at: .now)) {
                if notice.use == .appDefault {
                    Button("Open Models") { container.navigation.page = .models }
                } else {
                    Button("Open Profiles") { container.navigation.page = .profiles }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.model-retirement")
        }
    }
}

/// The date below a Models row's languages, worded to read right before and after it.
struct ModelRetirementTag: View {
    let retirement: SpeechModelRetirement

    static func label(_ retirement: SpeechModelRetirement) -> String {
        let date = retirement.dateText(.abbreviated)
        return retirement.isAnnounced ? String(localized: "Retirement: \(date)") : String(localized: "Expected retirement: \(date)")
    }

    static func detail(_ retirement: SpeechModelRetirement) -> String {
        String(localized: "The provider may change this date. Checked on \(retirement.checkedText(.long)).")
    }

    var body: some View {
        Text("\(Image(systemName: "calendar")) \(Self.label(retirement))")
            .appFont(.supporting, weight: .medium)
            .fixedSize(horizontal: false, vertical: true)
            .mutedForeground(0.75)
            .padding(.horizontal, 6)
            .frame(minHeight: 18)
            .background(SoftControl.shape.fill(Color.primary.opacity(0.05)))
            .help(Self.detail(retirement))
    }
}
