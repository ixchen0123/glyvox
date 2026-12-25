#if DEBUG
import GlyvoxCore
import Foundation

/// Debug-only launch arguments for simulator screenshots, which cannot tap:
/// `-GlyvoxScreen <home|session|history|history-detail|transcribe|transcript|transcript-playing|transcript-deleting|settings|profiles|vocabulary|vocabulary-exists|speech|refinement|online-services|keyboard-setup|about|onboarding|onboarding-last|keyboard>`
/// opens that screen (`session` is Home with a keyboard session shown as on), `-GlyvoxConfirm`
/// opens the question before its deletion, `<kept|kept-replaced|kept-retrying|kept-activity>`
/// shows Home with a recording that waits for a retry (`kept-activity` also starts its Live Activity),
/// `<limit-countdown|limit-urgent|limit-stopped|limit-notice>` shows Home before and after a
/// recording reaches its limit (AD-265), `<discarded|kept-discarded>` after Cancel (AD-371) and
/// `-GlyvoxSampleData` fills History, the last result and Transcribe with samples. Release builds contain none of this.
enum DebugLaunch {
    static var screen: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-GlyvoxScreen"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// Screenshots and the tests this app hosts leave the simulator's keys alone.
    static var leavesKeysAlone: Bool {
        screen != nil || DebugFailure.current != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static var sampleData: Bool { ProcessInfo.processInfo.arguments.contains("-GlyvoxSampleData") }

    static var confirms: Bool { ProcessInfo.processInfo.arguments.contains("-GlyvoxConfirm") }

    /// Sample recordings play without a sound, always 0:23 in.
    final class SilentTransport: RecordingPlaybackTransport {
        let duration: TimeInterval = 65
        var currentTime: TimeInterval = 23
        private(set) var isPlaying = false
        func play() -> Bool { isPlaying = true; return true }
        func pause() { isPlaying = false }
        func stop() { isPlaying = false }
    }

    @MainActor
    static func loadSampleData(into container: MobileContainer) {
        showKeptRecording(in: container)
        showRecordingLimit(in: container)
        guard sampleData else { return }
        defer {
            container.controller.debugShow(MobileDictationResult(
                transcript: Transcript(text: sampleText, language: "en", engine: "apple-speech:en-US", latencyMs: 420),
                refined: sampleText, final: sampleText, audioSeconds: 5.2, profileName: "Clean"))
        }
        if screen == "session" { container.controller.debugShowSession(endingAt: Date().addingTimeInterval(300)) }
        guard let history = container.history else { return }
        if (try? history.count()) == 0 {
            for record in sampleRecords { _ = try? history.save(record) }
        }
        if (try? history.documents(limit: 1))?.isEmpty == true,
           // Silence stands in for the recording; nothing is captured or played.
           let asset = try? history.saveRecording(samples: [Float](repeating: 0, count: 65 * 16_000), source: .meeting),
           var document = try? history.createDocument(asset: asset, title: "Design review",
                                                      configuration: container.transcribe.configuration) {
            document.stage = .completed
            document.words = [
                .init(start: 0, end: 4, text: "Let's move the design review to Thursday afternoon.", speaker: "1"),
                .init(start: 6, end: 9, text: "Good. I'll invite the iOS team.", speaker: "2"),
            ]
            document.rebuildTurns()
            _ = try? history.updateDocument(document)
            // Left by transcripts deleted before AD-320.
            for _ in 0..<3 { _ = try? history.saveRecording(samples: [Float](repeating: 0, count: 60 * 16_000), source: .meeting) }
        }
        // The transcript screens open without the list, which loads it otherwise.
        Task {
            await container.transcribe.reload()
            if DebugFailure.current == .transcriptsRead { await container.transcribe.reload() }
        }
    }

    @MainActor
    private static func showKeptRecording(in container: MobileContainer) {
        guard let screen, screen.hasPrefix("kept") else { return }
        container.dictation.showPreviewKept(seconds: 83, reason: FailureText.reason(URLError(.notConnectedToInternet)),
                                            replacedSeconds: screen == "kept-replaced" ? 42 : nil,
                                            retrying: screen == "kept-retrying",
                                            stopped: screen == "kept-replaced" ? .phoneSetting(seconds: 600) : nil)
        if screen == "kept-activity" { container.controller.debugShowKeptActivity(endingAt: Date().addingTimeInterval(300)) }
    }

    @MainActor
    private static func showRecordingLimit(in container: MobileContainer) {
        switch screen {
        case "limit-countdown": container.dictation.showPreviewLimit(remaining: 25)
        case "limit-urgent": container.dictation.showPreviewLimit(remaining: 9)
        case "limit-stopped": container.dictation.showPreviewLimit(remaining: nil)
        case "limit-notice": container.controller.debugShow(notice: RecordingLimitStop.phoneSetting(seconds: 600).notice)
        case "discarded", "kept-discarded":
            container.controller.debugShow(notice: DictationController.discardedNotice(earlierWaits: screen == "kept-discarded"), copied: false)
        case "interrupted": container.controller.debugShow(notice: PhoneFailure.Interruption.recording(.inputChanged).notice)
        default: break
        }
    }

    /// Nine hours apart, so the times always include a morning and an afternoon.
    static var sampleRecords: [DictationRecord] {
        let samples = [
            (sampleText, 5.2),
            ("Remember to buy oat milk, coffee beans and a birthday card for Mia.", 4.1),
            ("The keyboard session keeps the microphone ready, so dictation starts at once.", 6.8),
        ]
        return samples.enumerated().map { index, sample in
            DictationRecord(createdAt: Date().addingTimeInterval(TimeInterval(-3_600 * index * 9)),
                            mode: "Clean", family: "other", rawTranscript: sample.0,
                            refinedText: sample.0, finalText: sample.0, language: "en",
                            asrEngine: "apple-speech:en-US", audioSeconds: sample.1, asrMs: 420, llmMs: 0,
                            inserted: index == 0, outputDestination: index == 0 ? "cursor" : "copy",
                            outputSucceeded: true)
        }
    }

    private static let sampleText = "Let's move the design review to Thursday afternoon and invite the iOS team."
}
import SwiftUI

/// The keyboard as it appears in another app, for `-GlyvoxScreen keyboard`.
/// `-GlyvoxKeyboardPhase ready|recording|off` sets the shared session state first;
/// `-GlyvoxKeyboardKept` adds a recording that waits for a retry and `-GlyvoxKeyboardLimit`
/// a recording nine seconds before its limit or, in the other phases, one that stopped there;
/// `-GlyvoxKeyboardOutcome copied|unrefined|mismatch` adds what became of its text, or with
/// `not-agreed` why nothing starts, `-GlyvoxKeyboardInterrupted` a call that ended the recording, or the
/// session when there is no outcome,
/// `discarded` the notice after Cancel, `-GlyvoxKeyboardCancel` presses Cancel once during a recording,
/// and `-GlyvoxKeyboardNoAccess` turns Full Access off.
/// `-GlyvoxKeyboardNumbers <1|2|3>` opens the digits on that row of marks, `-GlyvoxKeyboardField url|number`
/// stands in for such a field, `-GlyvoxKeyboardNoGlobe` hides the globe key and
/// `-GlyvoxKeyboardWidth <points>` shows the keyboard of a narrower iPhone.
struct KeyboardPreviewScreen: View {
    @State private var model = KeyboardModel(
        proxy: { PreviewField.current }, hasFullAccess: { !ProcessInfo.processInfo.arguments.contains("-GlyvoxKeyboardNoAccess") }, nextKeyboard: {},
        cancelWaits: { true })

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "Notes").font(.largeTitle.bold())
                Text(verbatim: "Pick up the dry cleaning before six.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(24)
            KeyboardView(model: model, showsGlobe: !ProcessInfo.processInfo.arguments.contains("-GlyvoxKeyboardNoGlobe"))
                .frame(width: Self.value("-GlyvoxKeyboardWidth").flatMap(Double.init).map { CGFloat($0) })
                .background(Color(uiColor: .secondarySystemBackground))
        }
        .task {
            // After the app's own launch publish, which resets the shared state.
            try? await Task.sleep(for: .seconds(1))
            let arguments = ProcessInfo.processInfo.arguments
            let phase = arguments.firstIndex(of: "-GlyvoxKeyboardPhase").flatMap {
                $0 + 1 < arguments.count ? KeyboardBridge.State.Phase(rawValue: arguments[$0 + 1]) : nil
            } ?? .ready
            let now = Date()
            let atLimit = arguments.contains("-GlyvoxKeyboardLimit")
            let stop: RecordingLimitStop? = atLimit ? .phoneSetting(seconds: 600) : nil
            let outcome: String? = switch arguments.firstIndex(of: "-GlyvoxKeyboardOutcome").flatMap({
                $0 + 1 < arguments.count ? arguments[$0 + 1] : nil
            }) {
            case "copied": String(localized: "Dictation copied")
            case "unrefined": DictationController.refinementNotice(rejected: false)
            case "mismatch": DictationController.refinementNotice(rejected: true)
            case "discarded": DictationController.discardedNotice(earlierWaits: arguments.contains("-GlyvoxKeyboardKept"))
            case "not-agreed": OnlineService(ASRConfig(kind: .openAI)).map { EngineSetupIssue.consentMissing($0).message }
            default: nil
            }
            let message: String? = switch phase {
            case .recording: nil
            case .processing: stop?.notice
            case .ready, .off: DictationController.keyboardMessage(outcome, stopped: stop, interruption: !arguments.contains("-GlyvoxKeyboardInterrupted") ? nil
                : outcome == nil ? .session(.inputChanged) : .recording(.inputChanged))
            }
            KeyboardBridge.Store()?.state = KeyboardBridge.State(
                phase: phase, endsAt: phase == .off ? nil : now.addingTimeInterval(300),
                recordingStartedAt: phase == .recording ? now.addingTimeInterval(atLimit ? -591 : -7) : nil,
                message: message, updatedAt: now,
                keepsRecording: arguments.contains("-GlyvoxKeyboardKept") ? true : nil, recordingLimit: 600)
            model.appear()
            if arguments.contains("-GlyvoxKeyboardCancel") { model.cancelTapped() }
            if let row = Self.value("-GlyvoxKeyboardNumbers").flatMap(Int.init) {
                if model.page == .microphone { model.numbersTapped() }
                for _ in 1..<max(row, 1) { model.moreMarksTapped() }
            }
        }
    }

    private static func value(_ argument: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// A field of the kind `-GlyvoxKeyboardField` names, which takes nothing that is typed.
    private final class PreviewField: NSObject, UITextDocumentProxy {
        static let current: PreviewField? = switch KeyboardPreviewScreen.value("-GlyvoxKeyboardField") {
        case "url": PreviewField(.URL)
        case "number": PreviewField(.decimalPad)
        default: nil
        }

        var keyboardType: UIKeyboardType
        init(_ type: UIKeyboardType) { keyboardType = type }

        let documentContextBeforeInput: String? = nil
        let documentContextAfterInput: String? = nil
        let selectedText: String? = nil
        let documentInputMode: UITextInputMode? = nil
        let documentIdentifier = UUID()
        let hasText = false
        func adjustTextPosition(byCharacterOffset offset: Int) {}
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}
        func insertText(_ text: String) {}
        func deleteBackward() {}
    }
}
#endif
