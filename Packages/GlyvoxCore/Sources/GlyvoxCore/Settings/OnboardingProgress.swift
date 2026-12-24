import Foundation
import Observation

/// First-use progress belongs to this installation, not the model.
/// Skipping is remembered separately from completing a real dictation.
@MainActor @Observable
public final class OnboardingProgress {
    public enum Step: String, CaseIterable, Codable, Sendable {
        case welcome, speech, permissions, shortcut, practice, done

        public var index: Int { Self.allCases.firstIndex(of: self)! }
        public var previous: Step? { index > 0 ? Self.allCases[index - 1] : nil }
        public var next: Step? { index + 1 < Self.allCases.count ? Self.allCases[index + 1] : nil }

        /// Shortcut practice never records, and Try It waits until the chosen engine
        /// is usable, so a press can never start dictation with the wrong model.
        public func pausesDictation(speechReady: Bool) -> Bool {
            self == .shortcut || (self == .practice && !speechReady)
        }
    }

    private struct Saved: Codable {
        var step: Step = .welcome
        var dismissed = false
        var completed = false
        /// Set Up Later was the answer to what is missing now. Cleared once nothing is,
        /// so permissions or a model lost later open setup again.
        var skippedMissing = false
        /// The speech setup chosen in onboarding while its model still downloads.
        var chosenSpeech: ASRConfig?
        /// A new installation until its first setup is finished or skipped.
        var firstSetup = false

        init(existingSetup: Bool = false) {
            dismissed = existingSetup
            firstSetup = !existingSetup
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if let step = try? values.decode(Step.self, forKey: .step) {
                self.step = step
            } else if let legacy = try? values.decode(Int.self, forKey: .step) {
                // The original three-step flow stored permissions, speech, practice as 0...2.
                self.step = [.permissions, .speech, .practice][min(max(legacy, 0), 2)]
            }
            dismissed = try values.decodeIfPresent(Bool.self, forKey: .dismissed) ?? false
            completed = try values.decodeIfPresent(Bool.self, forKey: .completed) ?? false
            // Older versions did not record it: a skipped setup stays skipped.
            skippedMissing = try values.decodeIfPresent(Bool.self, forKey: .skippedMissing) ?? (dismissed && !completed)
            chosenSpeech = try? values.decodeIfPresent(ASRConfig.self, forKey: .chosenSpeech)
            firstSetup = try values.decodeIfPresent(Bool.self, forKey: .firstSetup) ?? false
        }
    }

    private let defaults: UserDefaults
    private var saved: Saved
    /// Settings from before guided setup existed, with no answer about setup yet.
    private var hasUnansweredSetup: Bool
    public private(set) var isPresented = false
    /// Real pipeline deliveries during this practice visit. Typed text never counts.
    public private(set) var practiceDeliveries = 0
    public var deliveredDuringPractice: Bool { practiceDeliveries > 0 }
    public var step: Step { saved.step }
    public var isComplete: Bool { saved.completed }
    /// Setup may suggest choices to someone who has never used Glyvox, never to anyone else.
    public var isFirstSetup: Bool { saved.firstSetup }
    public var hasBeenDismissed: Bool { saved.dismissed }
    private var isUnfinished: Bool { !hasUnansweredSetup && !saved.dismissed && !saved.completed }
    /// A new installation and an unfinished setup always open. Everyone else, with
    /// settings or an earlier success, sees it only while something dictation needs is
    /// missing (a reinstall that lost its permissions), unless they already answered
    /// Set Up Later to that.
    public func shouldPresentOnLaunch(missingEssentials: Bool) -> Bool {
        isUnfinished || (missingEssentials && (hasUnansweredSetup || !saved.skippedMissing))
    }
    /// Whether `shouldPresentOnLaunch` depends on what is missing, so others skip measuring it.
    public var launchDependsOnEssentials: Bool { !isUnfinished }
    /// A launch with everything in place: whatever goes missing next is news.
    public func noteNothingMissing() {
        guard saved.skippedMissing else { return }
        saved.skippedMissing = false
        persist()
    }
    public var chosenSpeech: ASRConfig? { saved.chosenSpeech }

    public init(defaults: UserDefaults, existingSetup: Bool) {
        self.defaults = defaults
        if let data = defaults.data(forKey: "onboarding.progress"),
           let value = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = value
            hasUnansweredSetup = false
        } else {
            // Do not interrupt a working setup or overwrite its engine choices.
            saved = Saved(existingSetup: existingSetup)
            hasUnansweredSetup = existingSetup
        }
    }

    /// Opens setup at launch, where the missing part is, and keeps it open across
    /// launches until it is finished or skipped.
    public func presentOnLaunch(at step: Step? = nil) {
        guard !isPresented else { return }
        // An unfinished setup resumes where it was; the others open at what is missing.
        if saved.step == .done { saved.chosenSpeech = nil }
        if !isUnfinished, let step { saved.step = step }
        saved.dismissed = false
        hasUnansweredSetup = false
        present()
    }

    /// Replaying finished setup starts again from the welcome step.
    public func present() {
        guard !isPresented else { return }
        practiceDeliveries = 0
        let replaying = saved.step == .done
        if replaying {
            saved.step = .welcome
            saved.firstSetup = false
            // Older versions kept the choice when the last step was closed without its button. By
            // now it would undo a later one.
            saved.chosenSpeech = nil
        }
        // Saved at once: settings written before the first step change must not make
        // the next launch mistake a new installation for an existing one.
        if replaying || !saved.dismissed { persist() }
        isPresented = true
    }

    public func move(to step: Step) {
        if step != .practice { practiceDeliveries = 0 }
        saved.step = step
        persist()
    }

    public func noteDelivery() {
        guard isPresented, step == .practice else { return }
        practiceDeliveries += 1
    }

    /// Remember the speech choice until its model is ready to become the app default. The app goes
    /// through `AppSettings.noteSpeechChoice`, which also ends every earlier wait.
    public func chooseSpeech(_ config: ASRConfig?) {
        guard config != saved.chosenSpeech else { return }
        saved.chosenSpeech = config
        persist()
    }

    /// Records success after a real practice dictation and shows the final step.
    @discardableResult public func complete() -> Bool {
        guard deliveredDuringPractice else { return false }
        saved.completed = true
        saved.dismissed = true
        saved.skippedMissing = false
        saved.step = .done
        persist()
        return true
    }

    /// Closes the final step. Setup was already recorded by `complete()`.
    public func finish() {
        guard saved.completed else { return dismiss() }
        saved.dismissed = true
        saved.firstSetup = false
        saved.chosenSpeech = nil
        isPresented = false
        persist()
    }

    /// Set Up Later. `missingEssentials` is whether anything was still missing.
    public func dismiss(missingEssentials: Bool = true) {
        saved.dismissed = true
        saved.skippedMissing = missingEssentials
        saved.firstSetup = false
        saved.chosenSpeech = nil
        isPresented = false
        persist()
    }

    private func persist() {
        hasUnansweredSetup = false
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: "onboarding.progress")
        }
    }
}
