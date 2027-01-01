import GlyvoxCore
import XCTest

/// The panel beside System Settings, driven through injected surroundings: these tests
/// never open System Settings, read real windows or ask macOS for a permission.
@MainActor
final class PermissionGuideTests: XCTestCase {
    @MainActor
    private final class Fixture: PermissionGuidePresenting {
        var probes = 0
        var runningChecks = 0
        var updates = 0
        var buttonDown = false
        func begin(_ guide: PermissionGuide) {}
        func update(_ guide: PermissionGuide) { updates += 1 }
        func end() {}

        var opened: [URL] = []
        var running = true
        var frontmost = true
        var settings: NSRect? = NSRect(x: 300, y: 200, width: 720, height: 600)
        var visible = NSRect(x: 0, y: 0, width: 1512, height: 944)
        var granted = false
        var partial = false
        var finished: [PermissionGuide.Permission] = []

        func guide() -> PermissionGuide {
            PermissionGuide(surroundings: .init(open: { self.opened.append($0) },
                                                settingsIsRunning: { self.runningChecks += 1; return self.running },
                                                settingsIsFrontmost: { self.frontmost },
                                                settingsFrame: { self.probes += 1; return self.settings },
                                                visibleFrame: { _ in self.visible },
                                                primaryButtonDown: { self.buttonDown }),
                            presenter: self,
                            check: { _ in self.granted }, isPartial: { self.partial }, onGranted: { self.finished.append($0) })
        }
    }

    func testPlacementStaysBesideSystemSettingsAndOnScreen() {
        let size = NSSize(width: 232, height: 170)
        let visible = NSRect(x: 0, y: 0, width: 1512, height: 944)
        func place(_ settings: NSRect, in screen: NSRect? = nil) -> (frame: NSRect, side: PermissionGuide.Side) {
            PermissionGuide.placement(size: size, beside: settings, in: screen ?? visible)
        }
        let right = place(NSRect(x: 300, y: 200, width: 720, height: 600))
        XCTAssertEqual(right.side, .right)
        XCTAssertEqual(right.frame, NSRect(x: 1032, y: 415, width: 232, height: 170))

        let left = place(NSRect(x: 700, y: 200, width: 720, height: 600))
        XCTAssertEqual(left.side, .left)
        XCTAssertEqual(left.frame.maxX, 688)

        let inside = place(visible)
        XCTAssertEqual(inside.side, .inside)
        // A second display to the left has negative coordinates.
        let second = NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        let other = place(NSRect(x: -1800, y: 100, width: 720, height: 600), in: second)
        XCTAssertEqual(other.side, .right)
        XCTAssertEqual(other.frame.minX, -1068)

        for settings in [NSRect(x: 300, y: -400, width: 720, height: 600), NSRect(x: 300, y: 800, width: 720, height: 600),
                         NSRect(x: 1300, y: 200, width: 720, height: 600), NSRect(x: -500, y: 200, width: 720, height: 600), visible] {
            XCTAssertTrue(visible.contains(place(settings).frame), "\(settings)")
        }
    }

    func testCoreGraphicsBoundsFlipIntoAppKitCoordinates() {
        XCTAssertEqual(PermissionGuide.appKitFrame(CGRect(x: 10, y: 25, width: 700, height: 500), primaryHeight: 982),
                       NSRect(x: 10, y: 457, width: 700, height: 500))
    }

    func testGuideFollowsSystemSettingsAndLeavesAfterTheGrant() {
        let fixture = Fixture()
        fixture.settings = nil
        let guide = fixture.guide()
        guide.start(.accessibility, now: 0)
        XCTAssertEqual(fixture.opened.map(\.absoluteString),
                       ["x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"])
        guide.tick(now: 1)
        XCTAssertNil(guide.frame, "Nothing shows before System Settings has a window")
        fixture.settings = NSRect(x: 300, y: 200, width: 720, height: 600)
        guide.tick(now: 1.1)
        let first = guide.frame
        XCTAssertNotNil(first)
        fixture.settings = NSRect(x: 340, y: 200, width: 720, height: 600)
        guide.tick(now: 1.2)
        XCTAssertEqual(guide.frame?.minX, first.map { $0.minX + 40 }, "It moves with the window")
        fixture.frontmost = false
        guide.tick(now: 1.3)
        XCTAssertNil(guide.frame, "It hides behind other apps")
        XCTAssertTrue(guide.isActive)
        fixture.frontmost = true
        guide.tick(now: 1.4)
        XCTAssertNotNil(guide.frame)

        // Hiding the source window would end a drag, so it stays put until the drop.
        guide.isDragging = true
        fixture.frontmost = false
        fixture.granted = true
        guide.tick(now: 2)
        XCTAssertNotNil(guide.frame)
        XCTAssertFalse(guide.isGranted)
        guide.isDragging = false
        fixture.frontmost = true
        guide.tick(now: 2.6)
        XCTAssertTrue(guide.isGranted)
        XCTAssertNotNil(guide.frame, "The confirmation is visible first")
        XCTAssertEqual(fixture.finished, [])
        guide.tick(now: 2.6 + PermissionGuide.confirmationSeconds)
        XCTAssertFalse(guide.isActive)
        XCTAssertNil(guide.frame)
        XCTAssertEqual(fixture.finished, [.accessibility])
    }

    /// Choosing only some apps is explained while System Settings is still open, and is not success.
    func testAccessToSomeAppsKeepsGuiding() {
        let fixture = Fixture()
        let guide = fixture.guide()
        guide.start(.accessibility, now: 0)
        XCTAssertFalse(guide.isPartial)
        fixture.partial = true
        guide.tick(now: 1)
        XCTAssertTrue(guide.isPartial)
        XCTAssertFalse(guide.isGranted)
        XCTAssertNotNil(guide.frame)
        fixture.partial = false
        fixture.granted = true
        guide.tick(now: 2)
        XCTAssertTrue(guide.isGranted)

        // The microphone page never shows Accessibility's explanation.
        let other = Fixture()
        other.partial = true
        let microphone = other.guide()
        microphone.start(.microphone, now: 0)
        microphone.tick(now: 1)
        XCTAssertFalse(microphone.isPartial)
    }

    func testInstructionsAskForAllAppsAndNameTheSystemsOwnPage() {
        func page(_ major: Int, _ minor: Int) -> AccessibilityPage {
            AccessibilityPage(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
        }
        XCTAssertEqual([page(15, 7), page(26, 4)], [.accessibility, .accessibility])
        XCTAssertEqual([page(27, 0), page(27, 2)], [.deviceControl, .deviceControl])
        XCTAssertEqual([page(27, 3), page(28, 0)], [.protectionOverride, .protectionOverride])
        XCTAssertEqual(AccessibilityPage.allCases.map(\.path).map { $0.components(separatedBy: " > ").last },
                       ["Accessibility", "Device Control and Data Access", "System & App Protection Override"])

        func keys(_ access: AccessibilityAccess, _ page: AccessibilityPage) -> [String] {
            AccessibilityInstructions.steps(access, page: page).map(\.key)
        }
        typealias Copy = AccessibilityInstructions
        for older in [AccessibilityPage.accessibility, .deviceControl] {
            XCTAssertEqual(keys(.none, older), [Copy.add.key])
            XCTAssertTrue(Copy.introduction(.none, page: older).isEmpty)
        }
        XCTAssertEqual(keys(.none, .protectionOverride), [Copy.addFromMenu.key, Copy.allApps.key, Copy.confirm.key])
        XCTAssertEqual(keys(.someApps, .protectionOverride), [Copy.switchToAll.key, Copy.addAgain.key, Copy.confirm.key])
        XCTAssertEqual(Copy.introduction(.none, page: .protectionOverride).map(\.key), [Copy.warning.key])
        XCTAssertEqual(Copy.introduction(.someApps, page: .protectionOverride).map(\.key), [Copy.partial.key])
        XCTAssertEqual(keys(.full, .protectionOverride), [])
        XCTAssertNotEqual(HotkeyService.missingAccess(.someApps, for: .controlOption), HotkeyService.missingAccess(.none, for: .controlOption))
    }

    /// AD-442: setup repeated every step that the panel shows beside System Settings. VoiceOver
    /// cannot rely on that panel, and Get Help has no panel yet, so both keep the whole list.
    func testSetupLeavesTheStepsToThePanelBesideSystemSettings() {
        typealias Copy = AccessibilityInstructions
        func lines(_ access: AccessibilityAccess, _ page: AccessibilityPage, showsSteps: Bool) -> [String] {
            AccessibilitySteps.lines(access, showsSteps: showsSteps, page: page).map(\.key)
        }
        let beside = AccessibilitySteps.besideSettings.key
        XCTAssertEqual(lines(.none, .protectionOverride, showsSteps: false), [Copy.warning.key, beside])
        XCTAssertEqual(lines(.someApps, .protectionOverride, showsSteps: false), [Copy.partial.key, beside])
        XCTAssertEqual(lines(.none, .accessibility, showsSteps: false), [beside])
        XCTAssertEqual(lines(.none, .protectionOverride, showsSteps: true),
                       [Copy.warning.key, Copy.addFromMenu.key, Copy.allApps.key, Copy.confirm.key])
        XCTAssertEqual(lines(.someApps, .protectionOverride, showsSteps: true),
                       [Copy.partial.key, Copy.switchToAll.key, Copy.addAgain.key, Copy.confirm.key])
        for showsSteps in [true, false] { XCTAssertEqual(lines(.full, .protectionOverride, showsSteps: showsSteps), []) }
    }

    /// Reopening is offered only for a press that never arrived, not for a slow or repeated one.
    func testReopeningIsOfferedOnlyWhenAPressNeverArrived() {
        var check = ShortcutDeliveryCheck()
        check.start(delivered: 4)
        XCTAssertFalse(check.needsReopen)
        check.pressed(delivered: 5)
        XCTAssertFalse(check.needsReopen)
        check.pressed(delivered: 5)
        XCTAssertTrue(check.needsReopen)
        check.pressed(delivered: 6)
        XCTAssertFalse(check.needsReopen)
    }

    func testStationaryGuideBacksOffButTracksMovementAndVisibilityImmediately() throws {
        let fixture = Fixture()
        let guide = fixture.guide()
        guide.start(.microphone, now: 0)
        for tick in 1...200 { guide.tick(now: Double(tick) / 20) }
        let initial = try XCTUnwrap(guide.frame)
        XCTAssertLessThanOrEqual(fixture.probes, 52)
        XCTAssertLessThanOrEqual(fixture.runningChecks, 52)
        XCTAssertEqual(fixture.updates, 1)

        fixture.buttonDown = true
        fixture.settings?.origin.x += 20
        guide.tick(now: 10.05)
        XCTAssertEqual(guide.frame?.minX, initial.minX + 20)
        fixture.buttonDown = false
        guide.tick(now: 10.10)
        guide.contentHeight += 24
        guide.tick(now: 10.15)
        XCTAssertEqual(guide.frame?.height, initial.height + 24)
        guide.tick(now: 10.20)

        let probes = fixture.probes
        fixture.frontmost = false
        guide.tick(now: 10.25)
        guide.tick(now: 10.30)
        XCTAssertNil(guide.frame)
        XCTAssertEqual(fixture.probes, probes)
        XCTAssertEqual(fixture.updates, 4, "Hide only once")
        fixture.frontmost = true
        guide.tick(now: 10.35)
        XCTAssertNotNil(guide.frame)
        XCTAssertEqual(fixture.updates, 5)
    }

    func testBackoffDoesNotDelayGrantOrMissMovementWithoutAMouse() throws {
        let fixture = Fixture()
        let guide = fixture.guide()
        guide.start(.accessibility, now: 0)
        guide.tick(now: 0.05)
        guide.tick(now: 0.10)
        let initial = try XCTUnwrap(guide.frame)
        fixture.settings?.origin.x += 20
        guide.tick(now: 0.31)
        XCTAssertEqual(guide.frame?.minX, initial.minX + 20)
        guide.tick(now: 0.40)
        fixture.granted = true
        fixture.settings?.origin.x += 30
        guide.tick(now: 0.50)
        XCTAssertTrue(guide.isGranted)
        XCTAssertEqual(guide.frame?.minX, initial.minX + 50)
        guide.tick(now: 0.50 + PermissionGuide.confirmationSeconds)
        XCTAssertEqual(fixture.finished, [.accessibility])
    }

    func testGuideLeavesWithoutAGrant() {
        let closed = Fixture()
        let first = closed.guide()
        first.start(.microphone, now: 0)
        first.tick(now: 1)
        closed.running = false
        closed.settings = nil
        first.tick(now: 2)
        XCTAssertFalse(first.isActive, "Quitting System Settings ends it")

        let unopened = Fixture()
        unopened.settings = nil
        let second = unopened.guide()
        second.start(.accessibility, now: 0)
        second.tick(now: PermissionGuide.openingTimeout + 1)
        XCTAssertFalse(second.isActive, "System Settings never opened")

        let allowed = Fixture()
        allowed.granted = true
        let third = allowed.guide()
        third.start(.accessibility, now: 0)
        XCTAssertFalse(third.isActive, "A granted permission only opens its page")
        XCTAssertEqual(closed.finished + unopened.finished + allowed.finished, [])
    }

    func testTemporaryCopiesAreRecognized() {
        XCTAssertTrue(AppInstallLocation.isTemporary(path: "/private/var/folders/x/AppTranslocation/1/d/Glyvox.app", volumeIsReadOnly: true))
        XCTAssertTrue(AppInstallLocation.isTemporary(path: "/Volumes/Glyvox/Glyvox.app", volumeIsReadOnly: true))
        XCTAssertFalse(AppInstallLocation.isTemporary(path: "/Volumes/External/Glyvox.app", volumeIsReadOnly: false))
        XCTAssertFalse(AppInstallLocation.isTemporary(path: "/Applications/Glyvox.app", volumeIsReadOnly: false))
    }

    func testLaunchUsesOnlyTheMissingPermissionStepAndHonorsSetUpLater() throws {
        guard AppleSpeechTranscriber.isAvailable else { throw XCTSkip("Apple Speech requires macOS 26") }
        for (mic, access) in [(true, AccessibilityAccess.full), (false, .full), (true, .none), (true, .someApps)] {
            let ax = access == .full
            let isolated = IsolatedContainer(microphoneAllowed: mic, accessibility: access)
            defer { isolated.tearDown() }
            let app = isolated.container
            app.settings.asr = ASRConfig(kind: .apple, appleLocale: "en-US", language: "en")
            app.settings.outputDestination = .cursor
            app.prepareLaunchSetup()
            XCTAssertTrue(app.showsSetupWindow)
            XCTAssertEqual(app.settings.onboarding.step, .welcome)
            app.settings.onboarding.dismiss(missingEssentials: false)
            app.prepareLaunchSetup()
            XCTAssertEqual(app.showsSetupWindow, !mic || !ax)
            if !mic || !ax {
                XCTAssertEqual(app.settings.onboarding.step, .permissions)
                // Set Up Later answers it: no later launch asks again while nothing changes.
                app.settings.onboarding.dismiss(missingEssentials: app.missingSetupStep != nil)
                for _ in 0..<3 {
                    app.prepareLaunchSetup()
                    XCTAssertFalse(app.showsSetupWindow)
                }
                let relaunched = OnboardingProgress(defaults: isolated.defaults, existingSetup: true)
                XCTAssertFalse(relaunched.shouldPresentOnLaunch(missingEssentials: true))
            }
        }
    }

    /// AD-253: access to only some apps opened setup after an update for people whose dictation
    /// worked. They get the main window; everyone else, and every other gap, keeps setup.
    func testPartialAccessOpensTheMainWindowOnlyForPeopleWhoAlreadyDictate() throws {
        enum Past { case nothing, copiedOnly, practiced, dictated, finishedSetup }
        func launch(_ past: Past, _ access: AccessibilityAccess, microphone: Bool = true, usableSpeech: Bool = true,
                    answered: Bool = true, _ check: (AppContainer) -> Void) throws {
            let isolated = IsolatedContainer(microphoneAllowed: microphone, accessibility: access)
            defer { isolated.tearDown() }
            let app = isolated.container
            // A custom server needs no key or file. Models are shared by the whole Mac, so the
            // missing one is a model nobody can have installed.
            app.settings.asr = usableSpeech ? ASRConfig(kind: .openAICompatible, model: "fixture")
                : ASRConfig(kind: .whisperKit, whisperModel: "fixture-never-installed")
            app.settings.outputDestination = .cursor
            let progress = app.settings.onboarding
            switch past {
            case .nothing: break
            case .copiedOnly, .practiced, .dictated:
                _ = try XCTUnwrap(app.history).save(DictationRecord(
                    appBundleId: past == .practiced ? nil : "com.apple.Notes", mode: "fixture", family: "document", rawTranscript: "Earlier", refinedText: "Earlier", finalText: "Earlier",
                    asrEngine: "fixture", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: past != .copiedOnly), samples: nil)
            case .finishedSetup:
                progress.present()
                progress.move(to: .practice)
                progress.noteDelivery()
                XCTAssertTrue(progress.complete())
                progress.finish()
            }
            if answered, past != .finishedSetup { progress.dismiss(missingEssentials: false) }
            app.prepareLaunchSetup()
            check(app)
        }

        for past in [Past.dictated, .finishedSetup] {
            try launch(past, .someApps) { app in
                XCTAssertFalse(app.showsSetupWindow, "\(past)")
                // Home and the command still report the access; only the window differs.
                XCTAssertFalse(app.readiness.outputReady)
                XCTAssertEqual(app.missingSetupStep, .permissions)
                XCTAssertEqual(ReadinessChecks(container: app).all.first { $0.id == "output" }?.state, .warning)
                // Losing the access altogether is news: this launch was not an answer to it.
                XCTAssertTrue(app.settings.onboarding.shouldPresentOnLaunch(missingEssentials: true))
            }
            try launch(past, .none) { app in
                XCTAssertTrue(app.showsSetupWindow, "\(past)")
                XCTAssertEqual(app.settings.onboarding.step, .permissions)
            }
            try launch(past, .someApps, microphone: false) { XCTAssertTrue($0.showsSetupWindow, "\(past)") }
            try launch(past, .someApps, usableSpeech: false) { app in
                XCTAssertTrue(app.showsSetupWindow, "\(past)")
                XCTAssertEqual(app.settings.onboarding.step, .speech)
            }
        }
        // Setup that opened after the update and was closed without an answer.
        try launch(.dictated, .someApps, answered: false) { XCTAssertFalse($0.showsSetupWindow) }

        // Practice that ended before Continue is still an unfinished first run.
        for past in [Past.nothing, .practiced] {
            try launch(past, .someApps, answered: false) { app in
                XCTAssertTrue(app.showsSetupWindow, "\(past)")
                XCTAssertEqual(app.settings.onboarding.step, .welcome)
            }
        }
        for past in [Past.nothing, .copiedOnly, .practiced] {
            try launch(past, .someApps) { app in
                XCTAssertTrue(app.showsSetupWindow, "\(past)")
                XCTAssertEqual(app.settings.onboarding.step, .permissions)
                // Set Up Later stays the answer at every later launch.
                app.settings.onboarding.dismiss(missingEssentials: app.missingSetupStep != nil)
                app.prepareLaunchSetup()
                XCTAssertFalse(app.showsSetupWindow)
            }
        }
    }

    /// Set Up Later under partial access survives a launch that opened the main window.
    func testPartialAccessLaunchKeepsTheSetUpLaterAnswer() throws {
        let isolated = IsolatedContainer(accessibility: .someApps)
        defer { isolated.tearDown() }
        let app = isolated.container
        app.settings.asr = ASRConfig(kind: .openAICompatible, model: "fixture")
        app.settings.outputDestination = .cursor
        app.settings.onboarding.dismiss(missingEssentials: true)
        let history = try XCTUnwrap(app.history)
        let saved = try history.save(DictationRecord(
            appBundleId: "com.apple.Notes", mode: "fixture", family: "document", rawTranscript: "Earlier", refinedText: "Earlier", finalText: "Earlier",
            asrEngine: "fixture", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true), samples: nil)
        app.prepareLaunchSetup()
        XCTAssertFalse(app.showsSetupWindow)
        try history.delete(id: XCTUnwrap(saved.id))
        app.prepareLaunchSetup()
        XCTAssertFalse(app.showsSetupWindow, "Deleting History does not ask again")
    }

    func testExplicitPageOpensWithoutLosingTheUnfinishedStep() {
        let isolated = IsolatedContainer(microphoneAllowed: false, accessibility: .none)
        defer { isolated.tearDown() }
        let app = isolated.container
        let progress = app.settings.onboarding
        app.prepareLaunchSetup()
        progress.move(to: .permissions)
        XCTAssertTrue(app.showsSetupWindow)
        for page in [Page.history, .home, .configuration, .models, .profiles, .meetings, .vocabulary] {
            app.selectPage(page)
            XCTAssertEqual(app.navigation.page, page)
            XCTAssertFalse(app.showsSetupWindow)
            XCTAssertFalse(progress.isComplete)
            XCTAssertFalse(progress.shouldPresentOnLaunch(missingEssentials: true))
            progress.present()
            XCTAssertTrue(app.showsSetupWindow)
            XCTAssertEqual(progress.step, .permissions)
        }
    }

    func testSetupKeepsAnExplicitChoiceAndOffersTheInitialModelOnce() {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        let choice = OnboardingSpeechChoice()
        let initial = ModelCatalogue.firstRunEntry
        let selected = ASRConfig(kind: .whisperKit)
        container.settings.onboarding.chooseSpeech(selected)
        choice.configure(container)
        XCTAssertEqual(choice.localConfig.engineID, selected.engineID)
        XCTAssertEqual(choice.options.filter { $0.id == initial.id }.count, 1)
    }

    /// Setup owns the launch only while it is presented, and points at what is missing.
    func testSetupWindowReplacesTheMainWindowUntilItEnds() {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        XCTAssertFalse(container.showsSetupWindow)
        container.settings.onboarding.present()
        XCTAssertTrue(container.showsSetupWindow)
        container.settings.onboarding.dismiss()
        XCTAssertFalse(container.showsSetupWindow)
        // The fixture grants both permissions, so only a missing model can remain.
        XCTAssertNotEqual(container.missingSetupStep, .permissions)
    }
}
