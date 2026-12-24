import XCTest
@testable import GlyvoxCore

@MainActor final class OnboardingProgressTests: XCTestCase {
    /// Practice overrides end on exit and do not survive restart, replay in the same launch
    /// preserves newly configured settings, and a returning user's settings are restored
    /// after a restart during practice.
    func testPracticeOverridesEndOnExitOrRestartAndPreserveConfiguredSettings() {
        do { // PracticeProfileOverrideEndsOnExitAndDoesNotSurviveRestart
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let original = AppSettings(defaults: defaults)
            original.asr = ASRConfig(kind: .senseVoice)
            original.llm = LLMConfig(kind: .appleIntelligence)
            original.outputDestination = .script
            let settings = AppSettings(defaults: defaults)
            let profile = RefinementProfile(name: "Bound", instructions: "",
                speechModel: ProfileSpeechModel(config: ASRConfig(kind: .openAI, model: "gpt-transcribe")))
            for _ in 0..<3 {
                settings.beginOnboardingPractice()
                XCTAssertTrue(settings.isOnboardingPractice)
                XCTAssertEqual(settings.speechConfig(for: profile).kind, .senseVoice)
                XCTAssertNil(settings.effectiveProfile(profile).speechModel)
                XCTAssertFalse(settings.effectiveProfile(profile).usesLLM)
                settings.endOnboardingPractice()
                XCTAssertFalse(settings.isOnboardingPractice)
                XCTAssertEqual(settings.effectiveProfile(profile), profile)
                XCTAssertEqual(settings.speechConfig(for: profile).kind, .openAI)
                XCTAssertEqual(settings.llm.kind, .appleIntelligence)
                XCTAssertEqual(settings.outputDestination, .script)
            }
            settings.beginOnboardingPractice()
            let restarted = AppSettings(defaults: defaults)
            XCTAssertFalse(restarted.isOnboardingPractice)
            XCTAssertEqual(restarted.effectiveProfile(profile), profile)
            XCTAssertEqual(restarted.speechConfig(for: profile).kind, .openAI)
            XCTAssertEqual(restarted.llm.kind, .appleIntelligence)
            XCTAssertEqual(restarted.outputDestination, .script)
        }

        do { // ReplayInSameLaunchPreservesNewlyConfiguredSettings
            for completed in [false, true] {
                let name = "OnboardingTests.\(UUID())"
                let defaults = TestScratch.defaults(name)
                defer { TestScratch.removeDefaults(name) }
                let settings = AppSettings(defaults: defaults)
                settings.onboarding.present()
                if completed {
                    settings.onboarding.move(to: .practice)
                    settings.onboarding.noteDelivery()
                    XCTAssertTrue(settings.onboarding.complete())
                    XCTAssertEqual(settings.onboarding.step, .done)
                    XCTAssertTrue(settings.onboarding.isPresented, "The final step stays visible after success")
                    settings.onboarding.finish()
                    XCTAssertFalse(settings.onboarding.isPresented)
                } else { settings.onboarding.dismiss() }
                settings.llm.select(.anthropic)
                settings.outputDestination = .script
                settings.onboarding.present()
                settings.beginOnboardingPractice()
                settings.endOnboardingPractice()
                XCTAssertEqual(settings.llm.kind, .anthropic)
                XCTAssertEqual(settings.outputDestination, .script)
                settings.beginOnboardingPractice()
                let restarted = AppSettings(defaults: defaults)
                XCTAssertEqual(restarted.llm.kind, .anthropic)
                XCTAssertEqual(restarted.outputDestination, .script)
            }
        }

        do { // ReturningUsersPracticeKeepsSettingsAcrossRestart
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let original = AppSettings(defaults: defaults)
            original.llm.select(.anthropic)
            original.outputDestination = .script
            let settings = AppSettings(defaults: defaults)
            settings.beginOnboardingPractice()
            settings.beginOnboardingPractice()
            XCTAssertEqual(settings.recordingRefinement.kind, .none)
            XCTAssertEqual(settings.effectiveProfile(RefinementProfile.defaults[0]).output, .cursor)
            let restored = AppSettings(defaults: defaults)
            XCTAssertEqual(restored.llm.kind, .anthropic)
            XCTAssertEqual(restored.outputDestination, .script)
            restored.beginOnboardingPractice()
            restored.endOnboardingPractice()
            XCTAssertEqual(restored.outputDestination, .script)
        }
    }

    func testRefinementChoiceSurvivesRestartAndReplayAndPractice() {
        do { // ReadyRefinementChoiceSurvivesRestartAndReplayPractice
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let settings = AppSettings(defaults: defaults)
            settings.onboarding.present()
            settings.onboarding.move(to: .practice)
            settings.beginOnboardingPractice()
            settings.onboarding.noteDelivery()
            settings.endOnboardingPractice()
            XCTAssertTrue(settings.onboarding.complete())
            XCTAssertEqual(settings.llm.kind, .none, "A new user's practice leaves refinement off")
            // Ready: one click, applied immediately because practice has ended.
            settings.llm.select(.appleIntelligence)
            XCTAssertEqual(settings.llm.kind, .appleIntelligence)
            XCTAssertTrue(settings.llm.keyRef.isEmpty, "On-device cleanup needs no key")
            settings.onboarding.finish()
            let restarted = AppSettings(defaults: defaults)
            XCTAssertEqual(restarted.llm.kind, .appleIntelligence)
            // Replay after success: practice refines nothing and leaves the choice alone.
            restarted.onboarding.present()
            XCTAssertEqual(restarted.onboarding.step, .welcome)
            restarted.beginOnboardingPractice()
            XCTAssertEqual(restarted.recordingRefinement.kind, .none)
            XCTAssertFalse(restarted.effectiveProfile(RefinementProfile.defaults[0]).usesLLM)
            restarted.endOnboardingPractice()
            XCTAssertEqual(restarted.llm.kind, .appleIntelligence)
            restarted.beginOnboardingPractice()
            XCTAssertEqual(AppSettings(defaults: defaults).llm.kind, .appleIntelligence,
                           "Quitting during replayed practice keeps the choice")
            // Turning it off again is the same one-click setting.
            let later = AppSettings(defaults: defaults)
            later.llm.select(.none)
            XCTAssertEqual(AppSettings(defaults: defaults).llm.kind, .none)
        }

        do { // RefinementChoiceDuringPracticeAppliesToTheNextRecording
            for returning in [false, true] {
                let name = "OnboardingTests.\(UUID())"
                let defaults = TestScratch.defaults(name)
                defer { TestScratch.removeDefaults(name) }
                if returning {
                    let original = AppSettings(defaults: defaults)
                    original.llm.select(.anthropic)
                    original.outputDestination = .script
                }
                let settings = AppSettings(defaults: defaults)
                settings.beginOnboardingPractice()
                settings.llm.select(.appleIntelligence)
                XCTAssertTrue(settings.isOnboardingPractice)
                XCTAssertEqual(settings.recordingRefinement.kind, .none, "Practice keeps delivering the raw transcript")
                XCTAssertEqual(settings.effectiveProfile(RefinementProfile.defaults[0]).output, .cursor)
                XCTAssertEqual(AppSettings(defaults: defaults).llm.kind, .appleIntelligence,
                               "A restart during practice keeps the choice")
                XCTAssertEqual(AppSettings(defaults: defaults).outputDestination, returning ? .script : .cursor)

                let resumed = AppSettings(defaults: defaults)
                resumed.beginOnboardingPractice()
                resumed.llm.select(.appleIntelligence)
                resumed.endOnboardingPractice()
                XCTAssertEqual(resumed.llm.kind, .appleIntelligence)
                XCTAssertEqual(resumed.outputDestination, returning ? .script : .cursor,
                               "Choosing refinement never changes the output setting")
            }
        }
    }

    /// Only a new installation's first setup may suggest choices (AD-241): it survives a
    /// restart, and ends with Finish, Set Up Later or a replay. Older saved progress is not new.
    func testFirstSetupEndsWithFinishSkipOrReplay() {
        func defaults() -> (UserDefaults, String) {
            let name = "OnboardingTests.\(UUID())"
            return (TestScratch.defaults(name), name)
        }
        func atReady(_ defaults: UserDefaults) -> OnboardingProgress {
            let first = OnboardingProgress(defaults: defaults, existingSetup: false)
            XCTAssertTrue(first.isFirstSetup)
            first.present()
            // Permissions often need a restart, when settings already exist.
            let resumed = OnboardingProgress(defaults: defaults, existingSetup: true)
            XCTAssertTrue(resumed.isFirstSetup)
            resumed.present()
            resumed.move(to: .practice)
            resumed.noteDelivery()
            XCTAssertTrue(resumed.complete())
            XCTAssertTrue(resumed.isFirstSetup, "The last step still belongs to the first setup")
            return resumed
        }
        let (finished, finishedName) = defaults(), (skipped, skippedName) = defaults(), (closed, closedName) = defaults()
        let (existing, existingName) = defaults(), (older, olderName) = defaults()
        defer { for name in [finishedName, skippedName, closedName, existingName, olderName] {
            TestScratch.removeDefaults(name)
        } }
        atReady(finished).finish()
        XCTAssertFalse(OnboardingProgress(defaults: finished, existingSetup: false).isFirstSetup)

        let skipping = OnboardingProgress(defaults: skipped, existingSetup: false)
        skipping.present()
        skipping.dismiss()
        XCTAssertFalse(OnboardingProgress(defaults: skipped, existingSetup: false).isFirstSetup)

        _ = atReady(closed)
        let replayed = OnboardingProgress(defaults: closed, existingSetup: true)
        replayed.present()
        XCTAssertFalse(replayed.isFirstSetup, "Closed on the last step, then replayed later")

        XCTAssertFalse(OnboardingProgress(defaults: existing, existingSetup: true).isFirstSetup)
        older.set(Data(#"{"step":"practice","dismissed":false,"completed":false}"#.utf8), forKey: "onboarding.progress")
        XCTAssertFalse(OnboardingProgress(defaults: older, existingSetup: false).isFirstSetup)
    }

    /// A new install resumes progress without claiming success, existing users and skip stay
    /// dismissed but can replay, legacy three-step progress keeps its step, and the chosen
    /// speech survives restart until skipped.
    func testProgressResumesMigratesAndStaysDismissedWithoutClaimingSuccess() throws {
        do { // NewInstallResumesProgressButDoesNotClaimSuccess
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let first = OnboardingProgress(defaults: defaults, existingSetup: false)
            XCTAssertTrue(first.shouldPresentOnLaunch(missingEssentials: true))
            first.present()
            first.move(to: .practice)
            XCTAssertFalse(first.complete())
            let resumed = OnboardingProgress(defaults: defaults, existingSetup: true)
            XCTAssertEqual(resumed.step, .practice)
            XCTAssertTrue(resumed.shouldPresentOnLaunch(missingEssentials: true))
            XCTAssertFalse(resumed.isComplete)
            resumed.present()
            resumed.noteDelivery()
            XCTAssertTrue(resumed.complete())
            XCTAssertFalse(OnboardingProgress(defaults: defaults, existingSetup: false).shouldPresentOnLaunch(missingEssentials: false))
        }

        do { // ExistingUsersAndSkipStayDismissedWithoutLosingReplay
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let old = OnboardingProgress(defaults: defaults, existingSetup: true)
            XCTAssertFalse(old.shouldPresentOnLaunch(missingEssentials: false), "A working setup is never interrupted")
            old.present()
            old.noteDelivery()
            XCTAssertFalse(old.complete(), "Only a dictation during the practice step can complete setup")
            old.dismiss()
            let restored = OnboardingProgress(defaults: defaults, existingSetup: false)
            XCTAssertFalse(restored.shouldPresentOnLaunch(missingEssentials: true))
            XCTAssertFalse(restored.isComplete)
            restored.present()
            XCTAssertTrue(restored.isPresented)
        }

        do { // LegacyThreeStepProgressKeepsItsStepAndChoices
            for (legacy, step) in [(0, OnboardingProgress.Step.permissions), (1, .speech), (2, .practice)] {
                let name = "OnboardingTests.\(UUID())"
                let defaults = TestScratch.defaults(name)
                defer { TestScratch.removeDefaults(name) }
                let json = #"{"step":\#(legacy),"dismissed":true,"completed":false}"#
                defaults.set(Data(json.utf8), forKey: "onboarding.progress")
                let progress = OnboardingProgress(defaults: defaults, existingSetup: false)
                XCTAssertEqual(progress.step, step)
                XCTAssertTrue(progress.hasBeenDismissed, "Migration must not reopen a skipped setup")
                XCTAssertFalse(progress.shouldPresentOnLaunch(missingEssentials: true))
                XCTAssertNil(progress.chosenSpeech)
            }
        }

        do { // ChosenSpeechSurvivesRestartUntilSkipped
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let progress = OnboardingProgress(defaults: defaults, existingSetup: false)
            var config = ASRConfig(kind: .senseVoice)
            config.language = "zh"
            progress.chooseSpeech(config)
            progress.move(to: .permissions)
            let resumed = OnboardingProgress(defaults: defaults, existingSetup: true)
            XCTAssertEqual(resumed.chosenSpeech, config)
            XCTAssertEqual(resumed.step, .permissions)
            resumed.dismiss()
            XCTAssertNil(OnboardingProgress(defaults: defaults, existingSetup: false).chosenSpeech)
        }
    }

    func testStepsStartAtWelcomeCountPracticeDeliveriesAndPauseOnlyWhereNeeded() {
        do { // NewInstallStartsAtWelcomeAndReplayRestartsAfterSuccess
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let progress = OnboardingProgress(defaults: defaults, existingSetup: false)
            XCTAssertEqual(progress.step, .welcome)
            XCTAssertEqual(OnboardingProgress.Step.allCases.map(\.rawValue),
                           ["welcome", "speech", "permissions", "shortcut", "practice", "done"])
            XCTAssertEqual(OnboardingProgress.Step.welcome.next, .speech)
            XCTAssertNil(OnboardingProgress.Step.welcome.previous)
            XCTAssertEqual(OnboardingProgress.Step.practice.previous, .shortcut)
            progress.present()
            progress.chooseSpeech(ASRConfig(kind: .whisperKit))
            progress.move(to: .practice)
            progress.noteDelivery()
            progress.noteDelivery()
            XCTAssertEqual(progress.practiceDeliveries, 2)
            XCTAssertTrue(progress.complete())
            progress.finish()
            XCTAssertNil(progress.chosenSpeech, "A finished setup leaves the speech default to Models")
            let restarted = OnboardingProgress(defaults: defaults, existingSetup: true)
            XCTAssertTrue(restarted.isComplete)
            XCTAssertEqual(restarted.step, .done)
            restarted.present()
            XCTAssertEqual(restarted.step, .welcome)
            XCTAssertFalse(restarted.deliveredDuringPractice)
            XCTAssertTrue(restarted.isComplete, "Replaying does not forget earlier success")
        }

        do { // DeliveriesCountOnlyInPracticeAndResetWhenLeaving
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let progress = OnboardingProgress(defaults: defaults, existingSetup: false)
            progress.present()
            progress.move(to: .shortcut)
            progress.noteDelivery()
            XCTAssertFalse(progress.deliveredDuringPractice)
            progress.move(to: .practice)
            progress.noteDelivery()
            XCTAssertTrue(progress.deliveredDuringPractice)
            progress.move(to: .shortcut)
            XCTAssertFalse(progress.deliveredDuringPractice, "Returning to practice needs a new dictation")
            progress.move(to: .practice)
            XCTAssertFalse(progress.complete())
            progress.finish()
            XCTAssertTrue(progress.hasBeenDismissed, "Finishing without success is a skip")
            XCTAssertFalse(progress.isComplete)
        }

        do { // OnlyShortcutPracticeAndUnreadyTryItPauseDictation
            for step in OnboardingProgress.Step.allCases {
                XCTAssertEqual(step.pausesDictation(speechReady: true), step == .shortcut, "\(step)")
                XCTAssertEqual(step.pausesDictation(speechReady: false), step == .shortcut || step == .practice, "\(step)")
            }
        }
    }

    /// Earlier success or a skip does not prove dictation still works: a reinstall that lost
    /// its permissions opens setup there, and Set Up Later answers only what is missing now.
    func testLaunchReopensSetupWhenEssentialsGoMissingLater() {
        let name = "OnboardingTests.\(UUID())"
        let defaults = TestScratch.defaults(name)
        defer { TestScratch.removeDefaults(name) }
        func launch() -> OnboardingProgress { OnboardingProgress(defaults: defaults, existingSetup: true) }
        let first = OnboardingProgress(defaults: defaults, existingSetup: false)
        first.presentOnLaunch()
        first.move(to: .practice)
        first.noteDelivery()
        XCTAssertTrue(first.complete())
        first.finish()
        XCTAssertTrue(launch().launchDependsOnEssentials)
        XCTAssertFalse(launch().shouldPresentOnLaunch(missingEssentials: false))
        // Permissions lost: setup opens at them and, if quit, again next time.
        let lost = launch()
        XCTAssertTrue(lost.shouldPresentOnLaunch(missingEssentials: true))
        lost.presentOnLaunch(at: .permissions)
        XCTAssertEqual(lost.step, .permissions)
        XCTAssertTrue(lost.isComplete)
        XCTAssertTrue(launch().shouldPresentOnLaunch(missingEssentials: true))
        XCTAssertFalse(launch().shouldPresentOnLaunch(missingEssentials: false), "Granted elsewhere")
        // Set Up Later stops asking until everything has worked again.
        lost.dismiss()
        XCTAssertFalse(launch().shouldPresentOnLaunch(missingEssentials: true))
        launch().noteNothingMissing()
        XCTAssertTrue(launch().shouldPresentOnLaunch(missingEssentials: true))
        // Closing setup with nothing missing is not an answer to a later loss.
        let closed = launch()
        closed.present()
        closed.dismiss(missingEssentials: false)
        XCTAssertFalse(launch().shouldPresentOnLaunch(missingEssentials: false))
        XCTAssertTrue(launch().shouldPresentOnLaunch(missingEssentials: true))
    }

    /// Saved settings do not prove a working setup: without an answer about setup they open it
    /// only while something is missing, and Set Up Later or success is remembered.
    func testLaunchOpensSetupForExistingSettingsOnlyWhileEssentialsAreMissing() {
        do { // MissingEssentialsOpenTheMissingStepUntilSkipped
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let progress = OnboardingProgress(defaults: defaults, existingSetup: true)
            XCTAssertTrue(progress.launchDependsOnEssentials)
            XCTAssertFalse(progress.shouldPresentOnLaunch(missingEssentials: false))
            XCTAssertTrue(progress.shouldPresentOnLaunch(missingEssentials: true))
            XCTAssertNil(defaults.data(forKey: "onboarding.progress"), "Asking must not record an answer")
            progress.presentOnLaunch(at: .permissions)
            XCTAssertTrue(progress.isPresented)
            XCTAssertEqual(progress.step, .permissions)
            // Quitting without an answer resumes there, even once nothing is missing.
            let resumed = OnboardingProgress(defaults: defaults, existingSetup: true)
            XCTAssertFalse(resumed.launchDependsOnEssentials)
            XCTAssertTrue(resumed.shouldPresentOnLaunch(missingEssentials: false))
            resumed.presentOnLaunch(at: .speech)
            XCTAssertEqual(resumed.step, .permissions, "A started setup keeps its own step")
            resumed.dismiss()
            XCTAssertFalse(OnboardingProgress(defaults: defaults, existingSetup: true).shouldPresentOnLaunch(missingEssentials: true))
        }

        do { // NewInstallQuitBeforeTheFirstStepIsNotMistakenForAnExistingSetup
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let first = AppSettings(defaults: defaults)
            XCTAssertTrue(first.onboarding.shouldPresentOnLaunch(missingEssentials: false))
            first.onboarding.presentOnLaunch(at: .speech)
            XCTAssertEqual(first.onboarding.step, .welcome, "A new installation starts at Welcome")
            first.asr = ASRConfig(kind: .senseVoice)
            let second = AppSettings(defaults: defaults)
            XCTAssertTrue(second.onboarding.shouldPresentOnLaunch(missingEssentials: false))
            XCTAssertEqual(second.onboarding.step, .welcome)
        }
    }

    /// AD-347: a model chosen anywhere is newer than the one setup still downloads. The language
    /// is a setting of its own, so the model that arrives takes the one used by then.
    func testOnlyAnotherModelReplacesTheChoiceSetupWaitsFor() {
        let name = "OnboardingTests.\(UUID())"
        let defaults = TestScratch.defaults(name)
        defer { TestScratch.removeDefaults(name) }
        let settings = AppSettings(defaults: defaults)
        settings.asr = ASRConfig(kind: .parakeet, language: "en")
        settings.onboarding.chooseSpeech(ASRConfig(kind: .senseVoiceMultilingual, language: "en"))
        settings.asr.language = "ja"
        XCTAssertEqual(settings.pendingOnboardingSpeech?.kind, .senseVoiceMultilingual)
        XCTAssertEqual(settings.pendingOnboardingSpeech?.language, "ja")
        settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "ja")
        XCTAssertNil(settings.pendingOnboardingSpeech)
        XCTAssertNil(AppSettings(defaults: defaults).onboarding.chosenSpeech)
    }

    /// AD-347: one place knows the newest choice. A model on its way is used only while it is that one.
    func testEveryChoiceOfASpeechModelEndsTheWaitsBeforeIt() {
        let name = "OnboardingTests.\(UUID())"
        let defaults = TestScratch.defaults(name)
        defer { TestScratch.removeDefaults(name) }
        let settings = AppSettings(defaults: defaults)
        let used = ASRConfig(kind: .parakeet, language: "en"), other = ASRConfig(kind: .senseVoiceMultilingual, language: "en")
        settings.asr = used
        let first = settings.noteSpeechChoice()
        XCTAssertTrue(settings.isNewest(first))
        settings.asr.language = "ja"
        settings.asr.chineseScript = .simplified
        XCTAssertTrue(settings.isNewest(first), "The language is a setting of its own")
        XCTAssertEqual(first.language, "en")
        settings.asr.modelByProvider["soniox"] = "stt-async-v5"
        XCTAssertTrue(settings.isNewest(first), "Remembered for another provider, not used")
        settings.asr = ASRConfig(kind: .soniox, model: "stt-async-v5", language: "en")
        let soniox = settings.noteSpeechChoice()
        settings.asr.selectModel("stt-async-v6")
        XCTAssertFalse(settings.isNewest(soniox), "Another model of the provider in use")
        settings.asr = used

        let second = settings.noteSpeechChoice()
        XCTAssertFalse(settings.isNewest(first))
        XCTAssertTrue(settings.isNewest(second))
        settings.noteSpeechChoice(waitingInSetup: other)
        XCTAssertFalse(settings.isNewest(second))
        XCTAssertEqual(settings.pendingOnboardingSpeech?.kind, .senseVoiceMultilingual)

        let third = settings.noteSpeechChoice()
        XCTAssertNil(settings.onboarding.chosenSpeech, "Setup waits no longer")
        settings.chooseSpeech(settings.asr)
        XCTAssertFalse(settings.isNewest(third), "Choosing the model in use keeps it")
        let fourth = settings.noteSpeechChoice()
        settings.asr = other
        XCTAssertFalse(settings.isNewest(fourth), "Another model written anywhere is a choice")
    }

    /// AD-347: versions up to 0.37.7 changed both settings for practice and kept the user's own beside them.
    func testAnEarlierPracticeIsPutBackOnceAndNeverThrownAway() throws {
        struct Kept: Encodable { let llm: LLMConfig, output: TextOutputDestination }
        var own = LLMConfig()
        own.select(.appleIntelligence)
        for isReadable in [true, false] {
            let name = "OnboardingTests.\(UUID())"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            let kept = isReadable ? try JSONEncoder().encode(Kept(llm: own, output: .script)) : Data("newer".utf8)
            defaults.set(try JSONEncoder().encode(LLMConfig()), forKey: "settings.llm")
            defaults.set(kept, forKey: "onboarding.restore")
            let settings = AppSettings(defaults: defaults)
            XCTAssertEqual(settings.llm.kind, isReadable ? .appleIntelligence : .none)
            XCTAssertEqual(settings.outputDestination, isReadable ? .script : .cursor)
            XCTAssertNil(defaults.data(forKey: "onboarding.restore"), "A later launch must not undo a newer choice")
            XCTAssertEqual(defaults.data(forKey: "unreadable.onboarding.restore"), isReadable ? nil : kept)
            settings.llm.select(.claudeCode)
            XCTAssertEqual(AppSettings(defaults: defaults).llm.kind, .claudeCode)
        }
    }
}
