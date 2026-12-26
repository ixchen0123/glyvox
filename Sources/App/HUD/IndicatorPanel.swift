import AppKit
import GlyvoxCore
import QuartzCore
import SwiftUI
import os

extension HUDStyle {
    /// None hides recordings and ordinary results, never why something went wrong (AD-297).
    /// `required` is a command that must show its recording.
    func shown(for state: PipelineState, required: Bool) -> HUDStyle {
        guard self == .none else { return self }
        return required || state.attentionMessage != nil ? .classic : .none
    }
}

extension PipelineState {
    /// The message of a failure, or of a notice the person has to do or know something about.
    var attentionMessage: String? {
        switch self {
        case .failed(let message), .notice(let message, requiresAttention: true): message
        default: nil
        }
    }
}

/// Content-sized recording HUD. Never takes focus, so the target app keeps its cursor.
@MainActor
final class IndicatorPanelController {
    private let panel: NSPanel
    private let pipeline: DictationPipeline
    private let styleProvider: () -> HUDStyle
    private let flatSurfacesProvider: () -> Bool
    private var currentFlatSurfaces = EnvironmentValues().usesFlatSurfaces
    private let discoProvider: () -> Bool
    private let discoIntensityProvider: () -> Double
    private let timerProvider: () -> HUDTimerOptions
    private let liveTextProvider: () -> LiveTextOptions
    private let messagePasteboard: NSPasteboard
    private let reduceMotion: () -> Bool
    private let screenFrame: () -> NSRect?
    private let microphoneIsOpen: () -> Bool
    private let isAway: () -> Bool
    private let announce: @MainActor (String, NSWindow) -> Void
    private let sleep: @MainActor (TimeInterval) async throws -> Void
    private var currentStyle: HUDStyle = .classic
    private var currentDisco = false
    private var currentDiscoIntensity = AppSettings.defaultDiscoIntensity
    private var currentTimer = HUDTimerOptions()
    private var currentLiveText = LiveTextOptions()
    private var currentPreview = false
    private var lastVisibleState: PipelineState = .idle
    // The current session's own values: the pipeline clears them before the window has faded.
    private var recordingStart: Date?
    private var recordingCountdown: RecordingLimitCountdown?
    private var stoppedAtLimit = false
    /// The lines VoiceOver has read about `spokenSubject`. A later message often repeats them.
    private var spokenLines: Set<String> = []
    private var spokenSubject: UUID?
    private var messageTimeoutTask: Task<Void, Never>?
    private var dismissalID: UUID?
    private var contentID = UUID()
    private var targetFrame: NSRect?
    private let spatialAnimation = SpatialHUDAnimation()
    private let previewNotice = HUDPreviewNotice()

    init(pipeline: DictationPipeline, style: @escaping () -> HUDStyle,
         flatSurfaces: @escaping () -> Bool = { EnvironmentValues().usesFlatSurfaces },
         disco: @escaping () -> Bool = { false },
         discoIntensity: @escaping () -> Double = { AppSettings.defaultDiscoIntensity },
         timer: @escaping () -> HUDTimerOptions = { HUDTimerOptions() },
         liveText: @escaping () -> LiveTextOptions = { LiveTextOptions() },
         messagePasteboard: NSPasteboard = .general,
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         screenFrame: (() -> NSRect?)? = nil,
         microphoneIsOpen: @escaping () -> Bool = { false },
         isAway: @escaping () -> Bool = { false },
         announce: @escaping @MainActor (String, NSWindow) -> Void = IndicatorPanelController.postAnnouncement,
         sleep: @escaping @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.pipeline = pipeline
        self.styleProvider = style
        self.flatSurfacesProvider = flatSurfaces
        self.discoProvider = disco
        self.discoIntensityProvider = discoIntensity
        self.timerProvider = timer
        self.liveTextProvider = liveText
        self.messagePasteboard = messagePasteboard
        self.reduceMotion = reduceMotion
        self.microphoneIsOpen = microphoneIsOpen
        self.isAway = isAway
        self.announce = announce
        self.sleep = sleep
        self.screenFrame = screenFrame ?? {
            let mouse = NSEvent.mouseLocation
            return (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        }
        panel = RecordingHUDPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    private func applyStyle(_ style: HUDStyle, preview: Bool) -> CGSize {
        currentStyle = style
        currentFlatSurfaces = flatSurfacesProvider()
        panel.hasShadow = !currentFlatSurfaces
        currentDisco = discoProvider()
        currentDiscoIntensity = discoIntensityProvider()
        currentTimer = timerProvider()
        currentLiveText = liveTextProvider()
        currentPreview = preview
        let id = UUID()
        contentID = id
        // Pipeline errors reset to idle before the HUD timeout. Keep the complete
        // message readable for its five seconds instead of restoring the waveform.
        let messageSnapshot = lastVisibleState.hudMessage == nil ? nil :
            HUDSnapshot(state: lastVisibleState, levels: [], elapsed: 0)
        let bounds = screenFrame()?.size ?? CGSize(width: 800, height: 600)
        let host = NSHostingView(rootView: RecordingHUDView(pipeline: messageSnapshot == nil ? pipeline : nil,
            snapshot: messageSnapshot, style: style, timer: currentTimer, discoEnabled: currentDisco,
            discoIntensity: currentDiscoIntensity, showPreview: preview,
            flatSurfaces: currentFlatSurfaces, liveText: currentLiveText,
            messageMaxWidth: min(560, bounds.width - 36), messageMaxHeight: min(420, bounds.height - 60),
            messagePasteboard: messagePasteboard,
            spatialAnimation: spatialAnimation,
            previewNotice: previewNotice,
            onSizeChange: { [weak self] size in
                guard let self, self.contentID == id, self.dismissalID == nil else { return }
                self.resize(to: size, animated: messageSnapshot != nil)
            }))
        host.wantsLayer = true
        host.layer?.masksToBounds = true
        // The panel owns resizing. Hosting-view minimum-size constraints would
        // snap the window to its expanded size before AppKit can animate it.
        let size = host.fittingSize
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        return size
    }

    /// Judged by what the window shows: the pipeline returns to idle before a message ends.
    private var shownStyle: HUDStyle {
        // Without the hint a short Esc would look like a cancelled recording (AD-384).
        styleProvider().shown(for: lastVisibleState, required: pipeline.requiresRecordingWindow || showsCancelHint)
    }
    private var showsCancelHint: Bool { pipeline.showsCancelHint && lastVisibleState == .recording }

    func update(for state: PipelineState, isStateChange: Bool = true) {
        if state == .recording {
            recordingStart = pipeline.recordingStartedAt
            recordingCountdown = RecordingLimitCountdown(limit: pipeline.hudLimit.seconds)
        } else if state == .transcribing {
            let notice = pipeline.hudLimit.stopNotice
            stoppedAtLimit = notice != nil
            // Spoken only now: during the countdown the microphone would record VoiceOver.
            if isStateChange {
                if let notice { speak(notice) }
                else if pipeline.takeCancelHintToSpeak() { announce(HUDCancelText.spokenHint, panel) }
            }
        }
        switch state {
        case .idle where isStateChange && pipeline.isDiscardingRecording:
            showDiscarded()
        case .idle:
            if messageTimeoutTask != nil, dismissalID == nil {
                if flatSurfacesProvider() != currentFlatSurfaces
                    || shownStyle != currentStyle || discoProvider() != currentDisco
                    || discoIntensityProvider() != currentDiscoIntensity || timerProvider() != currentTimer
                    || liveTextProvider() != currentLiveText { show() }
                return
            }
            dismiss()
        case .failed, .notice:
            // Successful delivery already started the exit. Recovery details
            // remain on Home; late notices must not reopen the capsule, except what
            // a review that closed it leaves unsaid.
            if case .notice = state, dismissalID != nil, !pipeline.reopensRecordingWindow { return }
            // Appearance changes must neither restart the deadline nor reopen
            // a message that has already timed out.
            if !isStateChange {
                if dismissalID == nil { show() }
                return
            }
            showMessage(state)
            if let message = state.attentionMessage { speak(message, except: pipeline.quietResult) }
        default:
            if state == .inserting, dismissalID != nil { return }
            cancelDismissal()
            lastVisibleState = state
            show()
        }
    }

    /// A message from work outside dictation, such as a recording in Transcribe that
    /// ended by itself (AD-295). Looks and leaves like a dictation's notice, spoken once
    /// unless a microphone is recording and would hear it.
    func present(_ message: String, isSpoken: Bool = true) {
        showMessage(.notice(message))
        if isSpoken, !microphoneIsOpen() { announce(message, panel) }
    }

    /// Reads what a dictation has to say (AD-422): each line once, never into an open microphone, and
    /// not while nobody is there, since `present` then shows and reads the message on their return.
    private func speak(_ message: String, except quiet: String? = nil) {
        guard !microphoneIsOpen(), !isAway() else { return }
        if spokenSubject != pipeline.messageSubject {
            spokenSubject = pipeline.messageSubject
            spokenLines = []
        }
        func lines(_ text: String) -> [String] { text.components(separatedBy: "\n") }
        if let quiet { spokenLines.formUnion(lines(quiet)) }
        let unread = lines(message).filter { !$0.isEmpty && spokenLines.insert($0).inserted }
        if !unread.isEmpty { announce(unread.joined(separator: "\n"), panel) }
    }

    /// A press while an earlier dictation is processed (AD-378). The label and the explanation follow
    /// the pipeline by themselves; only a review, during which the window is closed, needs a message.
    func ignoredPress(_ event: DictationPipeline.IgnoredPressEvent) {
        switch event {
        case .notRecording: announce(HUDNotRecordingLabel.text, panel)
        case .reviewWaits(let message): present(message)
        case .explained(let message): speak(message)
        }
    }

    /// The hint for Esc appears or goes by itself in a window that is open. With None the window
    /// opens for it, and closes as it looks.
    func cancelHintChanged() {
        guard lastVisibleState == .recording, pipeline.isRecording, !pipeline.isDiscardingRecording,
              styleProvider() == .none, !pipeline.requiresRecordingWindow else { return }
        if pipeline.showsCancelHint {
            cancelDismissal()
            show()
        } else { dismiss(badge: HUDCancelText.hint) }
    }

    private func showMessage(_ state: PipelineState) {
        cancelDismissal()
        lastVisibleState = state
        show()
        messageTimeoutTask = Task { [weak self, sleep] in
            do { try await sleep(5) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func deliveryCompleted() {
        dismiss()
    }

    private func cancelDismissal() {
        messageTimeoutTask?.cancel()
        messageTimeoutTask = nil
        dismissalID = nil
        // Replaces an interrupted fade before showing a new recording.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
    }

    private func dismiss(badge: String? = nil) {
        // Already leaving, maybe after a moment to read why.
        guard dismissalID == nil else { return }
        messageTimeoutTask?.cancel()
        messageTimeoutTask = nil
        let id = UUID()
        dismissalID = id
        guard panel.isVisible else {
            releaseContent()
            return
        }
        freeze(badge: badge)
        fade(id)
    }

    /// Holding Esc discarded the recording (AD-384). The picture stops and says so for a second,
    /// also with None: nothing else would. A new recording takes the window over at once.
    private func showDiscarded() {
        cancelDismissal()
        let id = UUID()
        dismissalID = id
        if !panel.isVisible || currentStyle == .none {
            let style = styleProvider()
            _ = applyStyle(style == .none ? .classic : style, preview: false)
        }
        panel.ignoresMouseEvents = true
        resize(to: freeze(isDiscarded: true), animated: panel.isVisible)
        panel.orderFrontRegardless()
        // Spoken only now that the microphone is closed.
        announce(HUDCancelText.discarded, panel)
        messageTimeoutTask = Task { [weak self, sleep] in
            do { try await sleep(HUDCancelText.discardedSeconds) } catch { return }
            guard !Task.isCancelled, let self, self.dismissalID == id else { return }
            self.messageTimeoutTask = nil
            self.fade(id)
        }
    }

    /// Returns the size the frozen picture needs.
    @discardableResult
    private func freeze(badge: String? = nil, isDiscarded: Bool = false) -> CGSize {
        // The live pipeline can move to idle while the panel is fading. Freeze
        // the final display so idle cannot bring back the recording timer.
        let reduced = reduceMotion()
        let staticEnergy = SpatialHUDMotion.energy(levels: pipeline.levelHistory, recording: lastVisibleState == .recording)
        // A cancelled recording never publishes its duration; use its own start.
        let elapsed = lastVisibleState == .recording
            ? recordingStart.map { Date().timeIntervalSince($0) } ?? pipeline.lastRecordingDuration
            : pipeline.lastRecordingDuration
        let snapshot = HUDSnapshot(state: lastVisibleState, levels: pipeline.levelHistory,
                                   elapsed: elapsed,
                                   countdown: recordingCountdown?.reading(after: elapsed),
                                   stoppedAtLimit: stoppedAtLimit,
                                   notRecording: !isDiscarded && pipeline.hasIgnoredPress && !pipeline.isStartingDictation
                                       && lastVisibleState.isBusy && lastVisibleState != .recording,
                                   visualizerTime: spatialAnimation.motion.phase,
                                   visualizerEnergy: reduced ? staticEnergy : spatialAnimation.motion.energy,
                                   visualizerDisco: reduced ? .still(energy: staticEnergy, intensity: currentDiscoIntensity)
                                       : spatialAnimation.disco.frame,
                                   badge: badge,
                                   isDiscarded: isDiscarded)
        let bounds = screenFrame()?.size ?? CGSize(width: 800, height: 600)
        let host = NSHostingView(rootView: RecordingHUDView(snapshot: snapshot, style: currentStyle,
            timer: currentTimer, discoEnabled: currentDisco, discoIntensity: currentDiscoIntensity, showPreview: currentPreview,
            flatSurfaces: currentFlatSurfaces, liveText: currentLiveText,
            sampleText: currentPreview ? pipeline.previewIssue ?? pipeline.previewText : nil,
            messageMaxWidth: min(560, bounds.width - 36), messageMaxHeight: min(420, bounds.height - 60),
            messagePasteboard: messagePasteboard))
        let size = isDiscarded ? host.fittingSize : panel.frame.size
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        panel.contentView = host
        return size
    }

    private func fade(_ id: UUID) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.5
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.dismissalID == id else { return }
                self.panel.orderOut(nil)
                self.releaseContent()
            }
        }
    }

    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "hud")

    private static func postAnnouncement(_ text: String, from window: NSWindow) {
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// An ordered-out panel still owns its SwiftUI graph and its animation clocks.
    private func releaseContent() {
        contentID = UUID()
        panel.contentView = nil
    }

    private func show() {
        let style = shownStyle
        guard style != .none else {
            panel.orderOut(nil)
            // Tear down animated content when the user hides the recording window.
            releaseContent()
            return
        }
        let preview = pipeline.isRecording && pipeline.previewEnabledForRecording
        previewNotice.present(HUDPreviewNotice.message(for: pipeline), for: HUDPreviewNotice.seconds(for: pipeline))
        let message = lastVisibleState.hudMessage != nil
        let wasVisible = panel.isVisible
        let size = applyStyle(style, preview: preview)
        panel.ignoresMouseEvents = !message
        if message && !wasVisible {
            let compact = NSHostingView(rootView: IndicatorView(snapshot:
                HUDSnapshot(state: .recording, levels: [], elapsed: 0), style: style, timer: currentTimer)
                .environment(\.usesFlatSurfaces, currentFlatSurfaces)).fittingSize
            resize(to: compact)
        }
        panel.orderFrontRegardless()
        resize(to: size, animated: message)
        Self.log.notice("HUD shown at \(NSStringFromRect(self.panel.frame), privacy: .public) visible=\(self.panel.isVisible, privacy: .public)")
    }

    private func resize(to size: CGSize, animated: Bool = false) {
        guard size.width > 0, size.height > 0, let screen = screenFrame() else { return }
        let frame = NSRect(
            x: screen.midX - size.width / 2,
            y: screen.minY + 18,
            width: size.width,
            height: size.height
        )
        guard targetFrame != frame else { return }
        targetFrame = frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated && !reduceMotion() ? 0.28 : 0
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            panel.animator().setFrame(frame, display: true)
        }
    }
}

/// Copying a diagnostic must not move focus away from the dictation target.
private final class RecordingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Preview remains nonactivating and separate from the final transcript.
struct RecordingHUDView: View {
    var pipeline: DictationPipeline?
    var snapshot: HUDSnapshot?
    var style: HUDStyle
    var timer = HUDTimerOptions()
    var discoEnabled = false
    var discoIntensity = AppSettings.defaultDiscoIntensity
    var showPreview: Bool
    // A detached panel cannot inherit its window's environment. Preserve the
    // selected material on the exit snapshot. Inline previews inherit normally.
    var flatSurfaces: Bool?
    var liveText = LiveTextOptions()
    var sampleText: String?
    var messageMaxWidth: CGFloat = 560
    var messageMaxHeight: CGFloat = 420
    var messagePasteboard: NSPasteboard = .general
    var spatialAnimation = SpatialHUDAnimation()
    var previewNotice: HUDPreviewNotice?
    var onSizeChange: ((CGSize) -> Void)?

    private var shownText: String? {
        let text = sampleText ?? pipeline?.previewIssue ?? pipeline?.previewText
        return text?.isEmpty == false ? text : nil
    }

    var body: some View {
        VStack(spacing: 8) {
            if let notice = previewNotice?.message {
                LivePreviewNotice(message: notice)
                    .opacity(previewNotice?.isFading == true ? 0 : 1)
            } else if showPreview {
                LivePreviewCard(text: shownText, options: liveText)
            }
            if snapshot == nil, let pipeline, pipeline.isRecording, let start = pipeline.recordingStartedAt,
               let countdown = RecordingLimitCountdown(limit: pipeline.hudLimit.seconds) {
                TimelineView(.explicit(countdown.changes(from: start))) { context in
                    indicator(countdown.reading(after: context.date.timeIntervalSince(start)))
                }
            } else {
                indicator(nil)
            }
        }
        .fixedSize()
        .transformEnvironment(\.usesFlatSurfaces) { value in
            if let flatSurfaces { value = flatSurfaces }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSizeChange?($0) }
        // Follows the pipeline between HUD rebuilds; presenting is idempotent.
        .onChange(of: pipeline.flatMap(HUDPreviewNotice.message(for:)), initial: true) { _, message in
            if let pipeline { previewNotice?.present(message, for: HUDPreviewNotice.seconds(for: pipeline)) }
        }
    }

    private func indicator(_ countdown: RecordingLimitCountdown.Reading?) -> some View {
        IndicatorView(pipeline: pipeline, snapshot: snapshot, style: style, timer: timer, countdown: countdown,
                      discoEnabled: discoEnabled, discoIntensity: discoIntensity,
                      messageMaxWidth: messageMaxWidth, messageMaxHeight: messageMaxHeight,
                      messagePasteboard: messagePasteboard, spatialAnimation: spatialAnimation)
    }
}

/// The current recording's limit as the recording window needs it (AD-265).
struct HUDRecordingLimit: Equatable {
    /// Seconds from `recordingStartedAt` to the automatic stop, whatever sets it.
    var seconds: TimeInterval?
    /// Why the recording being processed stopped by itself; nil when the user stopped
    /// it, and for a retry of an older recording.
    var stopNotice: String?
}

extension DictationPipeline {
    var hudLimit: HUDRecordingLimit { HUDRecordingLimit(seconds: recordingLimit, stopNotice: limitStopNotice) }
}

/// Live text floats above the capsule. The newest lines stay crisp at the
/// bottom; earlier lines scroll up and dissolve under the top edge. Style,
/// line count and text size come from `LiveTextOptions` (AD-108).
struct LivePreviewCard: View {
    var text: String?
    var options = LiveTextOptions()
    @State private var overflows = false
    @State private var tracker = LiveTextRevealTracker()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usesFlatSurfaces) private var flatSurfaces
    @Environment(\.liveTextStill) private var still

    static func width(for style: LiveTextOptions.Style) -> CGFloat {
        switch style {
        case .subtitle: return 420
        case .bare: return 320
        default: return 280
        }
    }

    static func lineHeight(for size: LiveTextOptions.TextSize) -> CGFloat { size.points * 1.2 + 1.5 }

    /// The newest `lines` full lines plus, above several, the fading tail of one more.
    static func textHeight(for options: LiveTextOptions) -> CGFloat {
        let line = lineHeight(for: options.textSize)
        return CGFloat(options.lines) * line + (options.lines > 1 ? line * 0.55 : 0)
    }

    private var fontSize: CGFloat { options.textSize.points }
    private var textHeight: CGFloat { Self.textHeight(for: options) }
    private var light: Bool { options.style == .frost }
    private var centered: Bool { options.style == .subtitle }

    /// Renders show settled text; moving effects fade instead under Reduce Motion.
    private var reveal: LiveTextOptions.Reveal {
        if still { return .none }
        return reduceMotion && options.reveal.isSpatial ? .fade : options.reveal
    }

    var body: some View {
        let shown = text ?? String(localized: "Listening…")
        let single = options.lines == 1
        let timeline = tracker.timeline(for: text ?? "", reveal: reveal,
                                        now: Date().timeIntervalSinceReferenceDate)
        TimelineView(LiveTextRevealSchedule(end: timeline.end)) { context in
            Self.revealText(text, placeholder: shown, timeline: timeline)
                .textRenderer(LiveTextRevealRenderer(now: context.date.timeIntervalSinceReferenceDate,
                                                     reveal: timeline.reveal, fontSize: fontSize))
        }
            .font(.system(size: fontSize, weight: options.style == .subtitle ? .semibold : .medium))
            .lineSpacing(1.5)
            .foregroundStyle(textColor.opacity(text == nil ? 0.5 : 0.94))
            .shadow(color: shadowColor, radius: options.style == .bare ? 2.5 : 1.5, y: 0.5)
            .shadow(color: options.style == .bare ? .black.opacity(0.6) : .clear, radius: 0.6)
            // One line keeps the newest words. Several lines lay out the whole text and
            // show its bottom, so every new line pushes the earlier ones up; a line limit
            // here would pin the oldest lines and truncate the newest one instead.
            .lineLimit(single ? 1 : nil)
            .truncationMode(.head)
            .multilineTextAlignment(centered ? .center : .leading)
            .modifier(TextAlignmentForStyle(centered: centered, text: shown))
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { overflows = $0 > textHeight + 0.5 }
            // Short text keeps the card one line tall; longer text fills it and
            // its oldest line fades out under the top edge.
            .frame(maxHeight: textHeight, alignment: .bottom)
            .clipped()
            .mask {
                if overflows && !single {
                    let line = Self.lineHeight(for: options.textSize)
                    LinearGradient(stops: [.init(color: .clear, location: line * 0.1 / textHeight),
                                           .init(color: .black.opacity(0.4), location: line * 0.4 / textHeight),
                                           .init(color: .black, location: line * 0.75 / textHeight)],
                                   startPoint: .top, endPoint: .bottom)
                } else {
                    Color.black
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: shown)
            .padding(.horizontal, options.style == .bare ? 4 : 14)
            .padding(.vertical, options.style == .bare ? 2 : 9)
            .frame(width: Self.width(for: options.style))
            .background { LiveTextBackground(style: options.style) }
            .environment(\.colorScheme, light ? .light : .dark)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hud.liveText")
    }

    /// The text as runs: settled text plain, each still-appearing update marked with
    /// its timing for `LiveTextRevealRenderer`.
    static func revealText(_ text: String?, placeholder: String, timeline: LiveTextRevealTimeline) -> Text {
        guard let text, timeline.text == text, !timeline.segments.isEmpty, timeline.reveal != .none else {
            return Text(verbatim: text ?? placeholder)
        }
        let characters = Array(text)
        var result = Text(verbatim: "")
        for (index, segment) in timeline.segments.enumerated() {
            let end = index + 1 < timeline.segments.count ? timeline.segments[index + 1].offset : characters.count
            guard segment.offset < end else { continue }
            let run = Text(verbatim: String(characters[segment.offset..<end]))
            result = result + (segment.start == LiveTextRevealTimeline.Segment.settledStart ? run
                : run.customAttribute(LiveTextRevealMark(offset: segment.offset, start: segment.start,
                                                         stagger: segment.stagger)))
        }
        return result
    }

    private var textColor: Color { light ? Color.black : Color.white }
    private var shadowColor: Color {
        // Bare text has no plate and must stay legible on white desktops.
        if flatSurfaces && options.style != .bare { return .clear }
        switch options.style {
        case .frost: return .white.opacity(0.5)
        case .bare: return .black.opacity(0.85)
        default: return .black.opacity(0.35)
        }
    }
}

extension EnvironmentValues {
    /// Shows live text settled, without its reveal animation: captured renders.
    @Entry var liveTextStill = false
}

/// Keeps the live text's reveal timeline across view updates. Updating it while the
/// body is built lets new words start hidden in their first frame instead of flashing.
@MainActor
final class LiveTextRevealTracker {
    private var timeline = LiveTextRevealTimeline()

    func timeline(for text: String, reveal: LiveTextOptions.Reveal, now: TimeInterval) -> LiveTextRevealTimeline {
        timeline.update(text: text, reveal: reveal, now: now)
        return timeline
    }
}

/// Marks a run of live text that is still appearing.
struct LiveTextRevealMark: TextAttribute {
    var offset: Int
    var start: TimeInterval
    var stagger: TimeInterval
}

/// Redraws only while letters are still appearing, then stops.
struct LiveTextRevealSchedule: TimelineSchedule {
    var end: TimeInterval

    func entries(from startDate: Date, mode: Mode) -> Entries {
        Entries(upcoming: startDate, end: Date(timeIntervalSinceReferenceDate: max(end, 0)),
                step: mode == .lowFrequency ? 1.0 / 10 : 1.0 / 60)
    }

    struct Entries: Sequence, IteratorProtocol {
        var upcoming: Date?
        let end: Date
        let step: TimeInterval

        mutating func next() -> Date? {
            guard let current = upcoming else { return nil }
            upcoming = current >= end ? nil : Swift.min(current.addingTimeInterval(step), end)
            return current
        }
    }
}

/// Draws each letter of a still-appearing run at its point in the chosen effect.
struct LiveTextRevealRenderer: TextRenderer {
    var now: TimeInterval
    var reveal: LiveTextOptions.Reveal
    var fontSize: CGFloat

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // A run that wraps continues its letter count on the next line.
        var letters: [Int: Int] = [:]
        for line in layout {
            for run in line {
                guard let mark = run[LiveTextRevealMark.self], reveal.duration > 0 else {
                    context.draw(run)
                    continue
                }
                var index = letters[mark.offset, default: 0]
                for slice in run {
                    let elapsed = now - (mark.start + Double(index) * mark.stagger)
                    index += 1
                    let progress = min(1, max(0, elapsed / reveal.duration))
                    if progress >= 1 {
                        context.draw(slice)
                    } else if progress > 0 {
                        draw(slice, at: progress, in: context)
                    }
                }
                letters[mark.offset] = index
            }
        }
    }

    private func draw(_ slice: Text.Layout.RunSlice, at progress: Double, in base: GraphicsContext) {
        var context = base
        let eased = 1 - pow(1 - progress, 3)
        let size = Double(fontSize)
        switch reveal {
        case .fade, .typewriter, .none:
            context.opacity = eased
        case .rise:
            context.opacity = eased
            context.translateBy(x: 0, y: (1 - eased) * size * 0.6)
        case .focus:
            context.opacity = min(1, progress * 1.6)
            context.addFilter(.blur(radius: (1 - eased) * size * 0.45))
        case .pop:
            // Grows past full size, then settles back.
            let overshoot = 1.70158 * 1.4
            let t = progress - 1
            let back = 1 + (overshoot + 1) * pow(t, 3) + overshoot * pow(t, 2)
            let scale = 0.25 + 0.75 * back
            let bounds = slice.typographicBounds.rect
            context.opacity = min(1, progress * 2.5)
            context.translateBy(x: bounds.midX, y: bounds.midY)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -bounds.midX, y: -bounds.midY)
        case .wave:
            context.opacity = min(1, progress * 3)
            let lift = sin(progress * .pi) * size * 0.5
            context.translateBy(x: 0, y: (1 - eased) * size * 0.35 - lift)
        case .glow:
            // An accent halo behind the letter, drawn as a shadow only so it shows
            // around dark and light text alike, cools as the letter settles.
            let fade = 1 - eased
            var halo = context
            halo.opacity = fade
            halo.addFilter(.shadow(color: .accentColor, radius: size * (0.2 + 0.45 * fade), options: .shadowOnly))
            halo.draw(slice)
            halo.draw(slice)
            context.opacity = min(1, progress * 4)
            context.addFilter(.brightness(0.3 * fade))
        }
        context.draw(slice)
    }
}

/// Centered captions read centered; the other styles follow the text's own direction.
private struct TextAlignmentForStyle: ViewModifier {
    var centered: Bool
    var text: String
    func body(content: Content) -> some View {
        if centered { content } else { content.naturalAlignment(for: text) }
    }
}

/// The surface behind live text for each style.
struct LiveTextBackground: View {
    @Environment(\.usesFlatSurfaces) private var flatSurfaces
    var style: LiveTextOptions.Style
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        switch style {
        case .glass:
            HUDGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .solid:
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            ZStack {
                shape.fill(Color(white: 0.11))
                shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
            }
        case .frost:
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            ZStack {
                if flatSurfaces {
                    FlatHUDPlate(shape: shape, light: true)
                } else if reduceTransparency {
                    shape.fill(Color(white: 0.94))
                } else {
                    shape.fill(.regularMaterial)
                    shape.fill(Color.white.opacity(0.45))
                }
                if !flatSurfaces {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .black.opacity(0.12)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75)
                        .physicalLight()
                }
            }
            .environment(\.colorScheme, .light)
        case .subtitle:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(reduceTransparency ? 1 : 0.74))
        case .bare:
            Color.clear
        }
    }
}

/// A model without live text says so briefly on one line; the live-text
/// window stays closed.
struct LivePreviewNotice: View {
    /// Wide enough for the longest catalogue model name on one line.
    static let maxWidth: CGFloat = 420
    var message: String

    var body: some View {
        Text(message)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.88))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: Self.maxWidth)
            .fixedSize()
            .background { HUDGlass(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)) }
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hud.liveTextNotice")
    }
}

/// A uniform edge keeps a floating panel visible over light and dark apps.
/// Glass and Frost retain their tint without a material blur or a lit rim.
private struct FlatHUDPlate<S: InsettableShape>: View {
    let shape: S
    var light = false
    var opaque = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let increased = contrast == .increased
        let solid = opaque || reduceTransparency || increased
        shape.fill(Color(white: light ? 0.97 : 0.145).opacity(solid ? 1 : 0.92))
            .overlay {
                EdgeBand(shape: shape, width: increased ? 1 : 0.75)
                    .fill((light ? Color.black : .white).opacity(increased ? 0.55 : 0.22))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Translucent smoked glass: the desktop shows through, blurred, under a dark
/// tint that keeps white text legible over light documents. Reduce
/// Transparency makes it opaque.
struct HUDGlass<S: InsettableShape>: View {
    @Environment(\.usesFlatSurfaces) private var flatSurfaces
    var shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if flatSurfaces {
            FlatHUDPlate(shape: shape)
        } else {
            glass
        }
    }

    private var glass: some View {
        ZStack {
            if reduceTransparency {
                shape.fill(Color(white: 0.12))
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color.black.opacity(0.49))
            }
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.05)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75)
                .physicalLight()
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Shows why a recording has no live text for 1.2 seconds, then fades it.
/// The controller owns it so rebuilding the HUD's content never restarts it.
@MainActor @Observable
final class HUDPreviewNotice {
    private(set) var message: String?
    private(set) var isFading = false
    @ObservationIgnored private var presented: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let visibleFor: TimeInterval
    @ObservationIgnored private let fadeFor: TimeInterval
    /// Waits out a phase; tests pass a manual clock so they never race real time.
    typealias Sleep = @MainActor (TimeInterval) async throws -> Void
    @ObservationIgnored private let sleep: Sleep

    init(visibleFor: TimeInterval = 1.2, fadeFor: TimeInterval = 0.3,
         sleep: @escaping Sleep = { try await Task.sleep(for: .seconds($0)) }) {
        self.visibleFor = visibleFor
        self.fadeFor = fadeFor
        self.sleep = sleep
    }

    /// The notice for a recording whose live-text window stays closed.
    static func message(for pipeline: DictationPipeline) -> String? {
        pipeline.isRecording && !pipeline.previewEnabledForRecording ? pipeline.accessReminder ?? pipeline.previewIssue : nil
    }

    /// The reminder about access is a whole sentence with something to do.
    static func seconds(for pipeline: DictationPipeline) -> TimeInterval? { pipeline.accessReminder == nil ? nil : 3 }

    /// Presenting the same message again keeps its original deadline; a new
    /// recording clears it first, so its notice shows again.
    func present(_ next: String?, for seconds: TimeInterval? = nil) {
        guard next != presented else { return }
        presented = next
        task?.cancel()
        isFading = false
        message = next
        guard next != nil else { return }
        task = Task { [weak self, visibleFor = seconds ?? visibleFor, fadeFor, sleep] in
            do { try await sleep(visibleFor) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: fadeFor)) { self?.isFading = true }
            do { try await sleep(fadeFor) } catch { return }
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }
}

extension PipelineState {
    var hudCaption: String? {
        switch self {
        case .preparingModel: return String(localized: "Loading", comment: "Recording window status")
        case .transcribing: return String(localized: "Transcribing", comment: "Recording window status")
        case .refining: return String(localized: "Refining", comment: "Recording window status")
        case .inserting: return String(localized: "Inserting", comment: "Recording window status")
        default: return nil
        }
    }

    /// Text the HUD shows instead of the waveform, if any.
    var hudMessage: String? {
        switch self {
        case .failed(let m), .notice(let m, _): return m
        default: return nil
        }
    }

    var hudAllowsCopy: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// Everything the HUD needs, decoupled from the pipeline so it can be rendered offscreen.
struct HUDSnapshot {
    var state: PipelineState
    var levels: [Float]
    var elapsed: TimeInterval
    /// Shown while recording, in place of the timer.
    var countdown: RecordingLimitCountdown.Reading?
    var stoppedAtLimit = false
    /// The shortcut was pressed during processing (AD-378).
    var notRecording = false
    /// Deterministic animation phase for previews; delivery snapshots stay still.
    var visualizerTime: TimeInterval = 1.4
    var visualizerEnergy: Double?
    var visualizerDisco: HUDDiscoFrame?
    /// The recording's send lock, Edit target (AD-104) or the hint for Esc (AD-384).
    var badge: String?
    /// Esc was held and the recording is gone (AD-384).
    var isDiscarded = false
}

/// What the recording window and VoiceOver say about Esc (AD-384).
enum HUDCancelText {
    static let discardedSeconds: TimeInterval = 1

    static var hint: String {
        String(localized: "Hold Esc to cancel recording",
               comment: "Recording window: Esc was pressed only briefly while recording, which cancels nothing. Name the recording, so nobody takes it for the menu they wanted to close. Keep it short.")
    }
    static var discarded: String {
        String(localized: "Recording discarded", comment: "Recording window and VoiceOver: Esc was held, so the recording was thrown away")
    }
    static var spokenHint: String {
        String(localized: "To cancel a recording, hold Esc.", comment: "VoiceOver, once after a recording during which Esc was pressed only briefly")
    }
}

/// Preset artwork, optional timer and processing status share one content-sized pill.
struct IndicatorView: View {
    @Environment(\.usesFlatSurfaces) private var flatSurfaces
    static let contentInset: CGFloat = 6
    static let textOuterInset: CGFloat = 12
    static let visualizerSize = CGSize(width: 82, height: 22)
    private static let spacing: CGFloat = 8
    /// The highlighted countdown is as tall as the well, so it sits closer to it.
    private static let countdownGap: CGFloat = 4

    var pipeline: DictationPipeline?
    var snapshot: HUDSnapshot?
    var style: HUDStyle = .classic
    var timer: HUDTimerOptions
    var countdown: RecordingLimitCountdown.Reading?
    var discoEnabled: Bool
    var discoIntensity: Double
    var messageMaxWidth: CGFloat = 560
    var messageMaxHeight: CGFloat = 420
    var messagePasteboard: NSPasteboard = .general
    var spatialAnimation: SpatialHUDAnimation

    init(pipeline: DictationPipeline? = nil, snapshot: HUDSnapshot? = nil, style: HUDStyle = .classic,
         timer: HUDTimerOptions = HUDTimerOptions(),
         countdown: RecordingLimitCountdown.Reading? = nil,
         discoEnabled: Bool = false,
         discoIntensity: Double = AppSettings.defaultDiscoIntensity,
         messageMaxWidth: CGFloat = 560, messageMaxHeight: CGFloat = 420,
         messagePasteboard: NSPasteboard = .general,
         spatialAnimation: SpatialHUDAnimation = SpatialHUDAnimation()) {
        self.pipeline = pipeline
        self.snapshot = snapshot
        self.style = style
        self.timer = timer
        self.countdown = countdown ?? snapshot?.countdown
        self.discoEnabled = discoEnabled
        self.discoIntensity = discoIntensity
        self.messageMaxWidth = messageMaxWidth
        self.messageMaxHeight = messageMaxHeight
        self.messagePasteboard = messagePasteboard
        self.spatialAnimation = spatialAnimation
    }

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: PipelineState { snapshot?.state ?? pipeline?.state ?? .idle }
    private var levels: [Float] { snapshot?.levels ?? pipeline?.levelHistory ?? [] }

    var body: some View {
        Group {
            if let message = state.hudMessage {
                HUDMessageView(message: message, allowsCopy: state.hudAllowsCopy, maxWidth: messageMaxWidth,
                               maxHeight: messageMaxHeight, pasteboard: messagePasteboard)
            } else {
                HStack(spacing: 0) {
                    if timer.position == .left { clock }
                    visualizer
                        .accessibilityIdentifier("hud.visualizer")
                    if timer.position == .right { clock }
                    // Beside the status it belongs to, whichever side the timer uses.
                    if showsNotRecording {
                        HUDNotRecordingLabel(height: Self.visualizerSize.height)
                            .environment(\.layoutDirection, layoutDirection)
                            .padding(.leading, Self.countdownGap)
                            .transition(.recordingCountdown)
                    }
                    if let caption {
                        captionLabel(caption)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(showsLimitStop ? 0.95 : 0.7))
                            .fixedSize()
                            .environment(\.layoutDirection, layoutDirection)
                            .padding(.leading, Self.spacing)
                            .padding(.trailing, Self.textOuterInset - Self.contentInset)
                            .accessibilityIdentifier("hud.status")
                    }
                }
                // The capsule is an instrument: the waveform runs left to right, Timer
                // position names a physical side, and the status follows the waveform,
                // in every language.
                .environment(\.layoutDirection, .leftToRight)
            }
        }
        .padding(Self.contentInset)
        .fixedSize()
        .background {
            let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
            if flatSurfaces {
                FlatHUDPlate(shape: shape, opaque: true)
            } else {
                shape.fill(Color(white: 0.135))
            }
        }
        .overlay {
            if !flatSurfaces {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75)
                    .physicalLight()
            }
        }
        .environment(\.colorScheme, .dark)
        // The capsule widens once, when the countdown starts. Replacing the timer barely
        // changes the width, so that swap is immediate, like a timer that gains a digit.
        .animation(reduceMotion || timer.isEnabled ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.28), value: showsCountdown)
        .animation(reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.28), value: showsNotRecording)
    }

    private var showsTimer: Bool { timer.isEnabled && state == .recording }
    private var showsCountdown: Bool { countdown != nil && state == .recording }
    private var isDiscarded: Bool { snapshot?.isDiscarded == true }
    private var showsNotRecording: Bool { snapshot?.notRecording ?? pipeline?.showsIgnoredPress ?? false }
    private var showsLimitStop: Bool {
        !showsNotRecording && !isDiscarded && state == .transcribing && (snapshot?.stoppedAtLimit ?? (pipeline?.hudLimit.stopNotice != nil))
    }

    /// The timer, or the countdown that replaces it near the limit. The countdown also
    /// shows with the timer off, on the side Timer position names.
    @ViewBuilder private var clock: some View {
        if showsCountdown, let countdown {
            RecordingCountdownLabel(reading: countdown, height: Self.visualizerSize.height)
                .environment(\.layoutDirection, layoutDirection)
                .padding(timer.position == .left ? .trailing : .leading, Self.countdownGap)
                .transition(.recordingCountdown)
        } else if showsTimer {
            ElapsedTime(pipeline: pipeline, snapshot: snapshot).fixedSize()
                .padding(timer.position == .left ? .leading : .trailing, Self.textOuterInset - Self.contentInset)
                .padding(timer.position == .left ? .trailing : .leading, Self.spacing)
                .accessibilityIdentifier("hud.timer")
        }
    }

    /// As wide as the hint it replaces, so the capsule keeps its size until it fades.
    @ViewBuilder private func captionLabel(_ caption: String) -> some View {
        if isDiscarded, state == .recording {
            ZStack(alignment: .leading) {
                Text(HUDCancelText.hint).hidden()
                Text(caption)
            }
        } else {
            Text(caption)
        }
    }

    /// Processing status, or while recording the hint for Esc (AD-384), the send lock or Edit target (AD-104).
    private var caption: String? {
        if isDiscarded { return HUDCancelText.discarded }
        if state == .recording {
            if let badge = snapshot?.badge { return badge }
            guard let pipeline else { return nil }
            if pipeline.showsCancelHint { return HUDCancelText.hint }
            if pipeline.sendLocked { return String(localized: "Send ↩", comment: "Recording window: Return will be pressed after pasting") }
            return pipeline.recordingBadge
        }
        if state == .inserting, pipeline?.isSendPending == true {
            return String(localized: "Sending", comment: "Recording window status")
        }
        // One word for every stage, so the window keeps the width it took for the label.
        if showsNotRecording { return String(localized: "Processing") }
        if showsLimitStop {
            return String(localized: "Limit reached · Transcribing", comment: "Recording window status: the recording stopped by itself at its limit")
        }
        return state.hudCaption
    }

    private var visualizer: some View {
        SpatialHUDVisualizer(style: style, levels: levels, recording: state == .recording,
                             discoEnabled: discoEnabled, discoIntensity: discoIntensity,
                             frozenTime: snapshot?.visualizerTime,
                             frozenEnergy: snapshot?.visualizerEnergy,
                             frozenDisco: snapshot?.visualizerDisco, animation: spatialAnimation)
        .frame(width: Self.visualizerSize.width, height: Self.visualizerSize.height)
        .background { HUDWaveformWell() }
        .clipShape(Capsule())
    }
}

/// Full, wrapping messages. Only errors offer a copy action, keeping delivered text safe.
struct HUDMessageView: View {
    let message: String
    let allowsCopy: Bool
    var maxWidth: CGFloat = 560
    var maxHeight: CGFloat = 420
    var pasteboard: NSPasteboard = .general
    @State private var copied = false

    private var textSize: CGSize {
        let font = NSFont.systemFont(ofSize: 13)
        let natural = (message as NSString).size(withAttributes: [.font: font]).width
        let width = min(max(allowsCopy ? 220 : 1, natural), max(1, maxWidth - 28 - (allowsCopy ? 40 : 0)))
        let bounds = (message as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return CGSize(width: ceil(width), height: ceil(bounds.height) + 2)
    }

    var body: some View {
        let size = textSize
        let height = min(size.height, max(1, maxHeight - 28))
        HStack(alignment: .center, spacing: 12) {
            Group {
                if size.height > height {
                    ScrollView(.vertical) { messageText }
                        .frame(height: height)
                } else {
                    messageText
                }
            }
            .frame(width: size.width, alignment: .leading)
            if allowsCopy {
                Button {
                    copied = Self.copy(message, to: pasteboard)
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(copied ? "Copied" : "Copy Message")
                .accessibilityLabel(copied ? "Message Copied" : "Copy Message")
                .accessibilityIdentifier("hud.copyMessage")
            }
        }
        .foregroundStyle(Color.white.opacity(0.95))
        .padding(8)
        .onChange(of: message) { copied = false }
    }

    private var messageText: some View {
        Text(verbatim: message)
            .font(.system(size: 13))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Provider diagnostics often stay English in a right-to-left interface.
            .naturalAlignment(for: message)
            .accessibilityIdentifier("hud.message")
    }

    @discardableResult
    static func copy(_ message: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(message, forType: .string)
    }
}

/// A small, dark recess; live waveform bars keep their existing contrast.
private struct HUDWaveformWell: View {
    @Environment(\.usesFlatSurfaces) private var flatSurfaces

    var body: some View {
        if flatSurfaces {
            Capsule().fill(Color(white: 0.075)).allowsHitTesting(false).accessibilityHidden(true)
        } else {
            recess
        }
    }

    private var recess: some View {
        Capsule()
            .fill(Color(white: 0.08)
                .shadow(.inner(color: .black.opacity(0.65), radius: 2, x: 1, y: 1.5))
                .shadow(.inner(color: .white.opacity(0.10), radius: 2, x: -1, y: -1)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Vertical capsules, newest on the right. White on the dark pill; dims while processing.
struct WaveformBars: View {
    let levels: [Float]
    let dimmed: Bool
    var disco: HUDDiscoFrame?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    private let count = DictationPipeline.levelHistoryLength
    /// Quiet input still fills the pill: bars are drawn relative to the loudest
    /// of the visible samples. The floor keeps silence flat instead of amplifying
    /// room noise into a full-height waveform.
    private static let quietFloor: Float = 0.2

    var body: some View {
        GeometryReader { geo in
            let padded = Array(repeating: Float(0), count: max(0, count - levels.count)) + levels.suffix(count)
            let peak = max(Self.quietFloor, padded.max() ?? 0)
            // Snap the repeated dimensions once. Center the entire row so only the
            // outer margins absorb rounding. Keep at least 3 pt clear at both ends.
            let preferredInset: CGFloat = 5
            let minimumInset: CGFloat = 3
            let preferredGap: CGFloat = 1.5
            let gaps = CGFloat(count - 1)
            let idealWidth = (geo.size.width - 2 * preferredInset - preferredGap * gaps) / CGFloat(count)
            let barWidth = max(1, (idealWidth * displayScale).rounded()) / displayScale
            let maxGap = (geo.size.width - 2 * minimumInset - barWidth * CGFloat(count)) / gaps
            let gapPixels = min((preferredGap * displayScale).rounded(), (maxGap * displayScale).rounded(.down))
            let spacing = max(1, gapPixels) / displayScale
            let shares = padded.map { CGFloat(shaped($0 / peak)) }
            WaveformBarRow(bars: WaveformBarValues(heights: shares.map { max(2.5, $0 * geo.size.height) },
                                                   shades: shares.map { 0.72 + $0 * 0.28 }),
                           count: count, barWidth: barWidth, spacing: spacing,
                           displayScale: displayScale, opacity: dimmed ? 0.28 : 0.92, disco: disco)
                .animation(reduceMotion ? nil : .linear(duration: 0.08), value: padded)
        }
    }

    private func shaped(_ level: Float) -> Float {
        min(1, pow(max(0, level), 0.7))
    }
}

/// One drawing for all bars. A view per bar laid the whole row out again on every frame of
/// a recording (AD-309).
private struct WaveformBarRow: View, Animatable {
    var bars: WaveformBarValues
    let count: Int
    let barWidth: CGFloat
    let spacing: CGFloat
    let displayScale: CGFloat
    let opacity: Double
    let disco: HUDDiscoFrame?

    nonisolated var animatableData: WaveformBarValues {
        get { bars }
        set { bars = newValue }
    }

    var body: some View {
        Canvas { context, size in
            func snapped(_ value: CGFloat) -> CGFloat { (value * displayScale).rounded() / displayScale }
            let first = (size.width - barWidth * CGFloat(count) - spacing * CGFloat(count - 1)) / 2
            for index in 0..<count {
                let height = bars.heights[index]
                let x = snapped(first + CGFloat(index) * (barWidth + spacing))
                let top = snapped((size.height - height) / 2)
                let bar = CGRect(x: x, y: top, width: barWidth, height: snapped((size.height + height) / 2) - top)
                let color = disco?.color(at: Double(index) / Double(count - 1), shade: bars.shades[index]) ?? .white
                context.fill(Capsule(style: .continuous).path(in: bar), with: .color(color.opacity(opacity)))
            }
        }
    }
}

/// Animates between two waveforms without an allocation per frame.
struct WaveformBarValues: VectorArithmetic {
    static let capacity = SIMD32<Double>.scalarCount
    var heights = SIMD32<Double>()
    var shades = SIMD32<Double>()

    init(heights: [CGFloat], shades: [CGFloat]) {
        for (index, height) in heights.prefix(Self.capacity).enumerated() { self.heights[index] = height }
        for (index, shade) in shades.prefix(Self.capacity).enumerated() { self.shades[index] = shade }
    }

    private init(heights: SIMD32<Double>, shades: SIMD32<Double>) {
        self.heights = heights
        self.shades = shades
    }

    static var zero: Self { Self(heights: .zero, shades: .zero) }
    static func + (a: Self, b: Self) -> Self { Self(heights: a.heights + b.heights, shades: a.shades + b.shades) }
    static func - (a: Self, b: Self) -> Self { Self(heights: a.heights - b.heights, shades: a.shades - b.shades) }
    mutating func scale(by factor: Double) {
        heights *= factor
        shades *= factor
    }
    var magnitudeSquared: Double { (heights * heights).sum() + (shades * shades).sum() }
}

struct ElapsedTime: View {
    var pipeline: DictationPipeline?
    var snapshot: HUDSnapshot?

    private var state: PipelineState { snapshot?.state ?? pipeline?.state ?? .idle }

    var body: some View {
        if snapshot == nil, state == .recording, pipeline?.recordingStartedAt != nil {
            TimelineView(.periodic(from: .now, by: 0.1)) { context in
                label(elapsed(at: context.date))
            }
        } else {
            label(snapshot?.elapsed ?? pipeline?.lastRecordingDuration ?? 0)
        }
    }

    private func label(_ seconds: TimeInterval) -> some View {
        Text(format(seconds))
            .font(.system(size: 12.5, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.95))
    }

    private func elapsed(at date: Date) -> TimeInterval {
        if let snapshot { return snapshot.elapsed }
        guard let pipeline else { return 0 }
        if pipeline.state == .recording, let start = pipeline.recordingStartedAt {
            return date.timeIntervalSince(start)
        }
        return pipeline.lastRecordingDuration
    }

    private func format(_ t: TimeInterval) -> String {
        NumberText.timer(t)
    }

}
