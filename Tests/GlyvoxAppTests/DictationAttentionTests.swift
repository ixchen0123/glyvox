import AppKit
import GlyvoxCore
import XCTest

/// The menu-bar warning (AD-276) shows only while dictation really cannot start.
@MainActor
final class DictationAttentionTests: XCTestCase {
    /// A container that can dictate, except for speech, which each test chooses. The
    /// paused shortcut stands in for a working one: tests never register a real one.
    private func withContainer(microphoneAllowed: Bool = true, accessibility: AccessibilityAccess = .full,
                               _ body: (AppContainer) throws -> Void) rethrows {
        let isolated = IsolatedContainer(microphoneAllowed: microphoneAllowed, accessibility: accessibility)
        defer { isolated.tearDown() }
        let container = isolated.container
        container.hotkeys.suspended = true
        container.settings.asr = ASRConfig(kind: .openAI, language: "en")
        container.settings.llm.select(.none)
        container.settings.outputDestination = .cursor
        container.settings.microphone = MicrophonePreference(uid: "fixture-main", name: "Fixture Main", channelIndex: 0)
        container.credentialPresence.setPreview(speech: true, refinement: true, for: container)
        try body(container)
    }

    func testPermissionsMicrophoneShortcutAndOutput() {
        withContainer { XCTAssertNil($0.readiness.attention) }
        withContainer(accessibility: .none) { container in
            XCTAssertEqual(container.readiness.attention, .accessibility)
            // Copy Only pastes nothing, so it needs no access.
            var profile = container.profiles.activeProfile
            profile.output = ProfileOutput(kind: .copy)
            container.profiles.update(profile)
            XCTAssertNil(container.readiness.attention)
        }
        // Recording is not refused while macOS allows some apps.
        withContainer(accessibility: .someApps) { XCTAssertNil($0.readiness.attention) }
        withContainer(microphoneAllowed: false) { XCTAssertEqual($0.readiness.attention, .microphonePermission) }
        withContainer { container in
            container.settings.microphone = MicrophonePreference(uid: "unplugged", name: "Unplugged")
            XCTAssertEqual(container.readiness.attention, .microphone)
        }
        let unstarted = IsolatedContainer()
        defer { unstarted.tearDown() }
        XCTAssertEqual(unstarted.container.readiness.attention, .shortcut)
    }

    func testFactsStillBeingCheckedNeverWarn() {
        withContainer { container in
            // Another provider's key has not been looked for yet.
            container.settings.asr = ASRConfig(kind: .groq, language: "en")
            XCTAssertEqual(container.readiness.speechTone, .attention)
            XCTAssertNil(container.readiness.attention)
            container.credentialPresence.setPreview(speech: false, refinement: true, for: container)
            XCTAssertEqual(container.readiness.attention, .speechKey)

            container.settings.asr = ASRConfig(kind: .senseVoice, language: "en")
            XCTAssertEqual(container.readiness.speechTone, .busy)
            XCTAssertNil(container.readiness.attention)

            container.settings.outputDestination = .script
            container.settings.outputScriptPath = "/tmp/glyvox-app-tests/deliver.sh"
            XCTAssertNil(container.readiness.attention)
        }
    }

    func testSpeechModelStates() {
        withContainer { container in
            let asr = ASRConfig(kind: .senseVoice, language: "en")
            container.settings.asr = asr
            container.downloads.setPreviewProgress(.init(fraction: 0.4, currentFile: "weights"), secondsRemaining: 60, for: asr)
            XCTAssertEqual(container.readiness.attention, .speechDownloading)
            container.downloads.setPreviewFailure(ModelDownloader.DownloadError.busy, for: asr)
            XCTAssertEqual(container.readiness.attention, .speechModelMissing)
        }
    }

    /// Dictation goes on with the raw transcript when a server does not answer, but
    /// refuses to record without a key.
    func testRefinementWarnsOnlyWhenItRefusesRecording() {
        withContainer { container in
            container.settings.llm.select(.openAICompatible)
            container.models.llmStatus.set(.unreachable)
            XCTAssertEqual(container.readiness.refinementTone, .attention)
            XCTAssertNil(container.readiness.attention)

            container.settings.llm.select(.groq)
            XCTAssertNil(container.readiness.attention, "the key has not been looked for yet")
            container.credentialPresence.setPreview(speech: true, refinement: false, for: container)
            XCTAssertEqual(container.readiness.attention, .refinement)
        }
    }

    func testAProblemMustLastBeforeItShowsAndLeavesAtOnce() async {
        let (stream, settled) = AsyncStream.makeStream(of: Void.self)
        let monitor = DictationAttentionMonitor(settle: {
            for await _ in stream { return }
            throw CancellationError()
        })
        monitor.update(.microphone)
        await Task.yield()
        XCTAssertNil(monitor.shown)
        // The latest reason shows, without starting the wait again.
        monitor.update(.speechKey)
        settled.yield()
        for _ in 0..<1_000 where monitor.shown == nil { await Task.yield() }
        XCTAssertEqual(monitor.shown, .speechKey)
        monitor.update(.shortcut)
        XCTAssertEqual(monitor.shown, .shortcut)
        monitor.update(nil)
        XCTAssertNil(monitor.shown)

        // A blip that ends during the wait never shows.
        monitor.update(.microphone)
        monitor.update(nil)
        settled.yield()
        for _ in 0..<100 { await Task.yield() }
        XCTAssertNil(monitor.shown)
    }

    func testTheIconNamesTheReasonAndStaysATemplate() async {
        for attention in DictationAttention.allCases {
            XCTAssertTrue(MenuTitle.fits(attention.title), attention.title)
        }
        let icon = MenuBarIcon.attention(label: "Glyvox can’t dictate.")
        XCTAssertTrue(icon.isTemplate)
        XCTAssertEqual(icon.accessibilityDescription, "Glyvox can’t dictate.")
        XCTAssertEqual(icon.size.height, MenuBarIcon.symbol("mic", label: "Glyvox").size.height)
        withContainer { XCTAssertEqual($0.menuBarImage.accessibilityDescription, "Glyvox") }
    }
}
