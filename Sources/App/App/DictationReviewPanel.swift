import AppKit
import AVFoundation
import GlyvoxCore
import SwiftUI

/// Only the requested part of the recording is encoded, in memory, on explicit playback.
@MainActor
final class ReviewPlayback {
    private var player: AVAudioPlayer?
    private var playing: Int?
    private var paused: Int?
    private var completion: Task<Void, Never>?
    var onChange: ((Int?) -> Void)?

    func toggle(_ index: Int, samples: [Float], range: Range<Int>) {
        completion?.cancel()
        if playing == index {
            player?.pause()
            paused = index
            set(nil)
            return
        }
        if paused != index {
            stop()
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= samples.count else { return }
            player = try? AVAudioPlayer(data: WAVEncoder.encode(samples: Array(samples[range])))
        }
        guard let player, player.play() else { stop(); return }
        paused = nil
        set(index)
        let remaining = max(0, player.duration - player.currentTime)
        completion = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining + 0.1))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        completion?.cancel()
        completion = nil
        player?.stop()
        player = nil
        paused = nil
        set(nil)
    }

    private func set(_ index: Int?) {
        playing = index
        onChange?(index)
    }
}

/// A nonactivating panel can receive keyboard focus without replacing the original
/// destination app. No modal run loop and no synchronous wait on the UI thread.
/// Untitled and sized by its rows; it stays where it opened.
@MainActor
final class DictationReviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private var reply: CheckedContinuation<DictationReview.Decision, Never>?
    private let playback = ReviewPlayback()
    private var session: ReviewSession?

    static func present(_ review: DictationReview, samples: [Float], settings: AppSettings,
                        pipeline: DictationPipeline) async -> DictationReview.Decision {
        let session = ReviewSession(review: review)
        let view = DictationReviewView(session: session, canPlay: !samples.isEmpty).windowAppearance(from: settings)
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.preferredContentSize]
        let size = controller.view.fittingSize
        let panel = DictationReviewPanel(contentRect: NSRect(origin: .zero, size: size),
                                        styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        panel.title = String(localized: "Review before pasting")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = settings.effectiveInterfaceStyle != .flat
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.level = .floating
        panel.session = session
        session.onFinish = { [weak panel] in panel?.finish($0) }
        session.onPlay = { [weak panel] index, range in
            panel?.playback.toggle(index, samples: samples, range: range)
        }
        panel.playback.onChange = { [weak session] in session?.playing = $0 }
        panel.contentViewController = controller
        panel.setContentSize(size)
        panel.center()
        pipeline.onKeepReviewDraft = { [weak panel] in panel?.keepDraft() }
        defer { pipeline.onKeepReviewDraft = nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                panel.reply = continuation
                if Task.isCancelled {
                    panel.keepDraft()
                } else {
                    panel.makeKeyAndOrderFront(nil)
                    session.start()
                }
            }
        } onCancel: {
            Task { @MainActor in panel.keepDraft() }
        }
    }

    /// Rows that grow or shrink keep the panel's top edge in place.
    override func setContentSize(_ size: NSSize) {
        let top = frame.maxY
        super.setContentSize(size)
        if isVisible { setFrameOrigin(NSPoint(x: frame.minX, y: top - frame.height)) }
        invalidateShadow()
    }

    override func cancelOperation(_ sender: Any?) {
        keepDraft()
    }

    private func keepDraft() {
        guard let session else { return }
        session.keepDraft()
        // A session that has finished already resumed; this covers one that has not.
        finish(.draft(session.draft.text))
    }

    private func finish(_ decision: DictationReview.Decision) {
        guard let reply else { return }
        self.reply = nil
        playback.stop()
        orderOut(nil)
        contentViewController = nil
        close()
        reply.resume(returning: decision)
    }
}
