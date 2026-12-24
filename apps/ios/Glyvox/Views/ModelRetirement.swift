import GlyvoxCore
import SwiftUI

/// Cloud models their provider retires (AD-349), by the Mac's rules: Glyvox says so and never
/// blocks, hides or replaces a model. Every date comes from Core's two lists. Home mentions only
/// a model in use that stops working; one its provider replaces by itself is explained on its page.
extension SpeechModelRetirement {
    /// The retiring speech model dictation uses, when its provider moves nobody to another.
    /// Profiles on the iPhone cannot choose a model of their own.
    @MainActor
    static func needingChoice(profiles: ProfileStore, settings: AppSettings) -> Self? {
        SpeechModelRetirementNotice.current(profiles: profiles, settings: settings)
            .first { $0.use == .appDefault && $0.retirement.replacement == nil }?.retirement
    }

    /// Home's sentences: the model, the day and what the provider offers instead.
    func message(at now: Date) -> String {
        let date = dateText(.long)
        let announcement = if hasPassed(at: now) {
            String(localized: "\(title) may have been retired on \(date). Choose another model.")
        } else if isAnnounced {
            String(localized: "\(title) stops working on \(date). Choose another model.")
        } else {
            String(localized: "\(title) may stop working on \(date). Choose another model.")
        }
        return FailureText.sentences(announcement, successorText)
    }

    /// Below the chosen model, which the row already names. The Mac keeps the source in a tooltip.
    func detail(at now: Date) -> String {
        let date = dateText(.long), checked = checkedText(.long)
        if let replacement {
            return String(localized: "\(replacement.title) takes over on \(date). You can choose it now or do nothing. Date as of \(checked). The provider may change it.")
        }
        let day = if hasPassed(at: now) {
            String(localized: "May have been retired on \(date).")
        } else if isAnnounced {
            String(localized: "Stops working on \(date).")
        } else {
            String(localized: "May stop working on \(date).")
        }
        // Only OpenRouter serves another company's model without a date of its own.
        let origin = if let announcedByMaker {
            String(localized: "\(announcedByMaker)’s date as of \(checked). OpenRouter hasn’t announced one.")
        } else {
            String(localized: "Date as of \(checked). The provider may change it.")
        }
        return FailureText.sentences(day, successorText, origin)
    }

    /// Under the model's name in the menu, worded to read right before and after the day.
    var label: String {
        let date = dateText(.abbreviated)
        if replacement != nil { return String(localized: "Switches automatically: \(date)") }
        return isAnnounced ? String(localized: "Retirement: \(date)") : String(localized: "Expected retirement: \(date)")
    }

    private var successorText: String {
        successor.map { String(localized: "The provider’s replacement, \($0.title), can be chosen now.") } ?? ""
    }
}

extension RefinementModelRetirement {
    /// The retiring refinement model dictation uses, when its provider moves nobody to another.
    @MainActor
    static func needingChoice(profiles: ProfileStore, settings: AppSettings) -> Self? {
        inUse(profiles: profiles, settings: settings).flatMap { $0.replacement == nil ? $0 : nil }
    }

    /// Home's sentences: the model, the day and what dictation does from then on.
    func message(at now: Date) -> String {
        let date = dateText(.long)
        return hasPassed(at: now)
            ? String(localized: "\(title) may have been retired on \(date). If so, dictation uses raw text without refinement. Choose another refinement model.")
            : String(localized: "\(title) stops working on \(date). Dictation will then use raw text without refinement. Choose another refinement model.")
    }

    /// Below the model's name on the Refinement page.
    func detail(at now: Date) -> String {
        let date = dateText(.long)
        if let replacementTitle { return String(localized: "From \(date), \(replacementTitle) answers instead. You don’t need to do anything.") }
        return hasPassed(at: now)
            ? String(localized: "May have been retired on \(date). If refinement fails, choose another model.")
            : String(localized: "Stops working on \(date). Dictation will then use raw text.")
    }
}

/// Home's reminders, inside the record card. The model still works, so this is no setup problem:
/// a neutral calendar instead of the orange triangle, and the status stays Ready to dictate.
struct ModelRetirementReminders: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileStore.self) private var profiles

    var body: some View {
        if let speech = SpeechModelRetirement.needingChoice(profiles: profiles, settings: settings) {
            reminder(speech.message(at: .now))
            NavigationLink("Speech Model") { SpeechModelsView() }
                .buttonStyle(.soft)
        }
        if let refinement = RefinementModelRetirement.needingChoice(profiles: profiles, settings: settings) {
            reminder(refinement.message(at: .now))
            NavigationLink("Refinement") { RefinementSettingsView() }
                .buttonStyle(.soft)
        }
    }

    /// The page's button follows below: beside these sentences it would leave a narrow column.
    @ViewBuilder
    private func reminder(_ message: String) -> some View {
        RowDivider()
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "calendar")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
    }
}
