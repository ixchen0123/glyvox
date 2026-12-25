import GlyvoxCore
import SwiftUI

extension SpeechModelRetirementNotice {
    /// Home's sentences: the model, the day and what the provider offers instead. The button
    /// beside them names the page.
    func message(at now: Date) -> String {
        FailureText.sentences(announcement(at: now), retirement.successorText)
    }

    private func announcement(at now: Date) -> String {
        let model = retirement.title, date = retirement.dateText(.long)
        switch use {
        case .appDefault:
            if retirement.hasPassed(at: now) {
                return String(localized: "\(model) may have been retired on \(date). Choose another model.")
            }
            return retirement.isAnnounced
                ? String(localized: "\(model) stops working on \(date). Choose another model.")
                : String(localized: "\(model) may stop working on \(date). Choose another model.")
        case .profiles(let names):
            // Each name keeps its own quotation marks: “Email” and “Notes” are two profiles.
            let profiles = names.map { String(localized: "“\($0)”") }.formatted(.list(type: .and))
            if retirement.hasPassed(at: now) {
                return String(localized: "\(model), used by \(profiles), may have been retired on \(date). Choose another model.")
            }
            return retirement.isAnnounced
                ? String(localized: "\(model), used by \(profiles), stops working on \(date). Choose another model.")
                : String(localized: "\(model), used by \(profiles), may stop working on \(date). Choose another model.")
        }
    }
}

extension SpeechModelRetirement {
    /// Empty when the provider names no other model, or switches to it by itself.
    var successorText: String {
        successor.map { String(localized: "The provider’s replacement, \($0.title), is already in Models.") } ?? ""
    }
}

extension RefinementModelRetirement {
    /// Home's sentence: the model, the day and what dictation does from then on.
    func message(at now: Date) -> String {
        let date = dateText(.long)
        return hasPassed(at: now)
            ? String(localized: "\(title) may have been retired on \(date). If so, dictation uses raw text without refinement. Choose another refinement model.")
            : String(localized: "\(title) stops working on \(date). Dictation will then use raw text without refinement. Choose another refinement model.")
    }

    /// Below the model chosen in Models, which already names it.
    func detail(at now: Date) -> String {
        let date = dateText(.long)
        // Reads right before and after the day.
        if let replacementTitle { return String(localized: "From \(date), \(replacementTitle) answers instead. You don’t need to do anything.") }
        return hasPassed(at: now)
            ? String(localized: "May have been retired on \(date). If refinement fails, choose another model.")
            : String(localized: "Stops working on \(date). Dictation will then use raw text.")
    }
}

extension OpenRouterDates.Notice {
    /// Home's sentence. It names OpenRouter: the model's maker may well keep it longer.
    var message: String {
        String(localized: "OpenRouter may remove \(title) after \(dateText()). Dictation would then use raw text without refinement. Choose another refinement model.")
    }

    /// Below the model chosen in Models, which already names it.
    var detail: String {
        String(localized: "OpenRouter may remove this model after \(dateText()). Dictation would then use raw text.")
    }
}

/// Home's reminder that a model in use is being retired (AD-269, AD-342). The model
/// still works, so it is not a setup step and never holds dictation back.
struct ModelRetirementNotices: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        // A model its provider replaces by itself leaves nothing to do here.
        ForEach(SpeechModelRetirementNotice.current(profiles: container.profiles, settings: container.settings)
            .filter { $0.retirement.replacement == nil }) { notice in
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
        if let refinement = RefinementModelRetirement.inUse(profiles: container.profiles, settings: container.settings),
           refinement.replacement == nil {
            InlineNotice(refinement.message(at: .now)) {
                Button("Open Models") { container.navigation.page = .models }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.refinement-retirement")
        }
        if let notice = container.settings.openRouterNotice(profiles: container.profiles, at: .now) {
            InlineNotice(notice.message) {
                Button("Open Models") { container.navigation.page = .models }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.openrouter-date")
        }
    }
}

/// The date below a Models row's languages, worded to read right before and after it.
struct ModelRetirementTag: View {
    let retirement: SpeechModelRetirement

    static func label(_ retirement: SpeechModelRetirement) -> String {
        let date = retirement.dateText(.abbreviated)
        if retirement.replacement != nil { return String(localized: "Switches automatically: \(date)") }
        return retirement.isAnnounced ? String(localized: "Retirement: \(date)") : String(localized: "Expected retirement: \(date)")
    }

    static func detail(_ retirement: SpeechModelRetirement) -> String {
        let checked = retirement.checkedText(.long)
        if let replacement = retirement.replacement {
            return String(localized: "\(replacement.title) takes over on \(retirement.dateText(.long)). You can choose it now or do nothing. Date as of \(checked). The provider may change it.")
        }
        // Only OpenRouter serves another company's model without a date of its own.
        if let maker = retirement.announcedByMaker {
            return String(localized: "\(maker)’s date as of \(checked). OpenRouter hasn’t announced one.")
        }
        return FailureText.sentences(retirement.successorText, String(localized: "Date as of \(checked). The provider may change it."))
    }

    /// The label with a date that never breaks inside: the narrow column wraps before it.
    private var text: String {
        let date = retirement.dateText(.abbreviated)
        return Self.label(retirement).replacingOccurrences(of: date, with: date.unbroken)
    }

    var body: some View {
        Text("\(Image(systemName: "calendar")) \(text)")
            .accessibilityLabel(Self.label(retirement))
            .appFont(.supporting, weight: .medium)
            .fixedSize(horizontal: false, vertical: true)
            .mutedForeground(0.75)
            .padding(.horizontal, 6)
            .frame(minHeight: 18)
            .background(SoftControl.shape.fill(Color.primary.opacity(0.05)))
            .help(Self.detail(retirement))
    }
}
