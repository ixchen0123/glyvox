import GlyvoxCore
import SwiftUI

/// What a page has to say about a model that is not installed: it is on its way, it
/// stopped for a reason, or part of it is waiting on disk.
enum ModelDownloadState: Equatable {
    case active(ModelDownloadStore.Job)
    case failed(String, canRetry: Bool)
    case paused(Double)

    /// `saved` is `ModelDownloader.savedFraction(of:)`, measured off the main actor.
    init?(_ job: ModelDownloadStore.Job?, saved: Double?) {
        if let job, job.progress != nil {
            self = .active(job)
        } else if let job, !job.isUpdate, let failure = job.failure {
            // A model whose newer files stopped still works; Models says so in a line of its own.
            self = .failed(failure, canRetry: job.canRetry)
        } else if let saved {
            self = .paused(saved)
        } else {
            return nil
        }
    }

    var isActive: Bool { if case .active = self { true } else { false } }
    var isFailed: Bool { if case .failed = self { true } else { false } }

    /// One line, for places without a progress bar.
    var text: String {
        switch self {
        case .active(let job):
            guard let progress = job.progress else { return "" }
            let line = DownloadText.line(progress, isStalled: job.isStalled, secondsRemaining: job.secondsRemaining)
            return progress.percentage == nil ? line
                : String(localized: "Downloading, \(line)", comment: "Progress and time left, such as Downloading, 42.0% · About 3 min left")
        case .failed(let message, _): return message
        case .paused(let fraction): return DownloadText.paused(fraction)
        }
    }
}

struct ModelDownloadStatus: View {
    static let spacing: CGFloat = 8
    /// Where a failure's text starts, so a line below it lines up.
    static let failureTextInset = StatusDot.size + spacing
    let state: ModelDownloadState
    /// Shown beside a failure another attempt can fix.
    var retry: (() -> Void)?
    /// Deletes what is on disk. Only where a part of the model is.
    var discard: Discard?
    @Environment(\.textScale) private var textScale

    var body: some View {
        switch state {
        case .active(let job):
            if let progress = job.progress {
                ModelDownloadProgress(progress: progress, isStalled: job.isStalled, secondsRemaining: job.secondsRemaining)
            }
        case .paused(let fraction):
            HStack(spacing: 8) {
                PausedDownloadProgress(fraction: fraction)
                discard
            }
        case .failed(let message, let canRetry):
            HStack(spacing: Self.spacing) {
                StatusDot(.attention).accessibilityHidden(true)
                Text(message).supportingText()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canRetry, let retry { retryButton(retry) }
                discard
            }
        }
    }

    /// Deletes an unfinished download after asking.
    struct Discard: View {
        let model: String
        let action: () -> Void
        @State private var confirming = false

        var body: some View {
            Button { confirming = true } label: { Image(systemName: "trash").font(.system(size: 12)) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Delete unfinished download of \(model)")
                .accessibilityLabel("Delete unfinished download of \(model)")
                .confirmationDialog("Delete the unfinished download of \(model)?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Delete", role: .destructive, action: action)
                } message: {
                    Text("The next download starts over.")
                }
        }
    }

    /// The reason needs the room more than the button's word does, beside a second button or
    /// in a long translation, so the row never grows.
    private func retryButton(_ action: @escaping () -> Void) -> some View {
        let title = String(localized: "Retry")
        let font = NSFont.systemFont(ofSize: TextStyle.scaled(TextStyle.control.size, by: textScale), weight: .medium)
        let fits = discard == nil && (title as NSString).size(withAttributes: [.font: font]).width <= 50
        return Button(action: action) {
            if fits { Text(title) } else { Image(systemName: "arrow.clockwise") }
        }
        .buttonStyle(SoftButtonStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}

extension AppContainer {
    /// Downloads the model dictation already uses, or continues it, then loads it.
    func downloadSpeechModel() {
        let config = speechConfig
        // Asking for the default model again keeps it, whatever else still downloads.
        if profiles.activeProfile.speechModel == nil { settings.noteSpeechChoice() }
        downloads.start(config) { [weak self] in
            guard let self, speechConfig.engineID == config.engineID else { return }
            models.loadSpeechModel()
        }
    }
}
