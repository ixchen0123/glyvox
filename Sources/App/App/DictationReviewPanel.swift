import AppKit
import AVFoundation
import GlyvoxCore
import Observation
import SwiftUI

/// Only the selected few seconds are encoded, in memory, on explicit playback.
@MainActor @Observable
private final class ReviewPlayback {
    private(set) var playing: Int?
    private var player: AVAudioPlayer?
    private var paused: Int?
    private var completion: Task<Void, Never>?

    func toggle(_ index: Int, samples: [Float], range: Range<Int>) {
        completion?.cancel()
        if playing == index {
            player?.pause()
            paused = index
            playing = nil
            return
        }
        if paused != index {
            stop()
            guard !range.isEmpty, samples.indices.contains(range.lowerBound),
                  range.upperBound <= samples.count else { return }
            let data = WAVEncoder.encode(samples: Array(samples[range]))
            player = try? AVAudioPlayer(data: data)
        }
        guard let player, player.play() else { stop(); return }
        playing = index
        paused = nil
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
        playing = nil
        paused = nil
    }
}

private struct ReviewContent: View {
    let review: DictationReview
    let samples: [Float]
    let playback: ReviewPlayback
    let changeDraft: (String) -> Void
    let finish: (DictationReview.Decision) -> Void

    var body: some View {
        DictationReviewView(original: review.original, proposed: review.proposed,
            items: review.items.map { .init(original: $0.original, proposed: $0.proposed,
                context: $0.context, range: $0.range, isApproximate: $0.isApproximate, kind: $0.kind) },
            playing: playback.playing, exceedsItemLimit: review.exceedsItemLimit, onPlay: { index in
                guard review.items.indices.contains(index) else { return }
                playback.toggle(index, samples: samples, range: review.items[index].samples)
            }, onPaste: { finish(.paste($0)) }, onDraft: { finish(.draft($0)) }, onChangeDraft: changeDraft)
    }
}

/// A nonactivating panel can receive editor focus without replacing the original
/// destination app. No modal run loop and no synchronous wait on the UI thread.
@MainActor
final class DictationReviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private var reply: CheckedContinuation<DictationReview.Decision, Never>?
    private let playback = ReviewPlayback()
    private var latestDraft = ""

    static func initialSize(full: Bool, scale: CGFloat) -> NSSize {
        NSSize(width: (full ? 500 : 452) + (scale - 1) * 200, height: (full ? 316 : 198) * scale)
    }

    static func present(_ review: DictationReview, samples: [Float], settings: AppSettings,
                        pipeline: DictationPipeline) async -> DictationReview.Decision {
        let full = review.exceedsItemLimit || review.items.isEmpty || review.items.contains { $0.range == nil }
        let size = initialSize(full: full, scale: settings.textSize.scale)
        let panel = DictationReviewPanel(contentRect: NSRect(origin: .zero, size: size),
                                        styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView, .resizable],
                                        backing: .buffered, defer: false)
        panel.title = String(localized: "Review before pasting")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.level = .floating
        panel.contentMinSize = size
        panel.latestDraft = review.proposed
        let view = ReviewContent(review: review, samples: samples, playback: panel.playback,
                                 changeDraft: { [weak panel] in panel?.latestDraft = $0 }) { [weak panel] in
            panel?.finish($0)
        }.windowAppearance(from: settings)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        panel.center()
        pipeline.onKeepReviewDraft = { [weak panel] in panel?.keepDraft() }
        defer { pipeline.onKeepReviewDraft = nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                panel.reply = continuation
                if Task.isCancelled { panel.keepDraft() }
                else { panel.makeKeyAndOrderFront(nil) }
            }
        } onCancel: {
            Task { @MainActor in panel.keepDraft() }
        }
    }

    private func keepDraft() {
        finish(.draft(latestDraft))
    }

    private func finish(_ decision: DictationReview.Decision) {
        guard let reply else { return }
        self.reply = nil
        playback.stop()
        orderOut(nil)
        contentView = nil
        close()
        reply.resume(returning: decision)
    }
}
