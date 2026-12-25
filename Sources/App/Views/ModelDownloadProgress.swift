import GlyvoxCore
import SwiftUI

/// Shared by Models and first-run setup, including stages without a measurable total.
struct ModelDownloadProgress: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let progress: ModelDownloader.Progress
    var isStalled = false
    var secondsRemaining: Double?

    var body: some View {
        if let fraction = progress.fraction, fraction > 0 {
            MeasuredDownloadProgress(progress: progress, note: DownloadText.note(isStalled: isStalled, secondsRemaining: secondsRemaining))
                .animation(reduceMotion ? nil : .linear(duration: 0.2), value: fraction)
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).accessibilityHidden(true)
                Text(DownloadText.stage(progress))
            }
            .appFont(.supporting)
            .foregroundStyle(.secondary)
        }
    }
}

/// How far a download got before it stopped.
struct PausedDownloadProgress: View {
    let fraction: Double

    var body: some View {
        DownloadProgressBar(fraction: fraction, text: DownloadText.paused(fraction), isPaused: true)
    }
}

/// Interpolate only between received values, with no timer that guesses ahead.
/// The label and fill share the same value so coarse provider callbacks stay legible.
private struct MeasuredDownloadProgress: View, Animatable {
    var progress: ModelDownloader.Progress
    let note: String?

    nonisolated var animatableData: Double {
        get { progress.fraction ?? 0 }
        set { progress.fraction = newValue }
    }

    var body: some View {
        DownloadProgressBar(fraction: progress.fraction ?? 0, text: DownloadText.joined(progress.percentage, note),
                            detail: DownloadText.joined(progress.detail, note))
    }
}

/// `detail` adds the sizes for VoiceOver and the tooltip.
private struct DownloadProgressBar: View {
    let fraction: Double
    let text: String
    var detail: String?
    var isPaused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: fraction)
                .progressViewStyle(DownloadProgressStyle(isPaused: isPaused))
                .accessibilityLabel("Model download")
                .accessibilityValue(detail ?? text)
            Text(text).monospacedDigit()
                .appFont(.supporting)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .help(detail ?? text)
    }
}

private struct DownloadProgressStyle: ProgressViewStyle {
    let isPaused: Bool

    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.2))
                Capsule().fill(isPaused ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .frame(width: geometry.size.width * (configuration.fractionCompleted ?? 0))
            }
        }
        .frame(height: 4)
    }
}

/// The words for a download, the same on every page.
enum DownloadText {
    static func line(_ progress: ModelDownloader.Progress, isStalled: Bool, secondsRemaining: Double?) -> String {
        guard let percentage = progress.percentage else { return stage(progress) }
        return joined(percentage, note(isStalled: isStalled, secondsRemaining: secondsRemaining))
    }

    /// Without a percentage: what is happening, or the bytes of a transfer of unknown size.
    static func stage(_ progress: ModelDownloader.Progress) -> String {
        progress.phase == .downloading && !progress.detail.isEmpty ? progress.detail : progress.currentFile
    }

    static func paused(_ fraction: Double) -> String {
        String(localized: "Paused at \(ModelDownloader.Progress.percentage(fraction))",
               comment: "An unfinished model download that can continue, such as Paused at 42.0%")
    }

    /// A measured wait, rounded up, so it is rarely longer than announced. Both numbers are
    /// at least two, so no language needs a singular.
    enum TimeLeft: Equatable {
        case underAMinute, minutes(Int), hours(Int)

        init?(_ seconds: Double?) {
            guard let seconds, seconds.isFinite else { return nil }
            let minutes = max(2, min(seconds / 60, 60_000).rounded(.up))
            self = seconds < 60 ? .underAMinute : minutes > 90 ? .hours(Int((minutes / 60).rounded(.up))) : .minutes(Int(minutes))
        }
    }

    static func note(isStalled: Bool, secondsRemaining: Double?) -> String? {
        if isStalled { return String(localized: "Reconnecting…") }
        return switch TimeLeft(secondsRemaining) {
        case .underAMinute: String(localized: "Less than a minute left")
        case .minutes(let minutes): String(localized: "About \(minutes) min left")
        case .hours(let hours): String(localized: "About \(hours) hr left")
        case nil: nil
        }
    }

    static func joined(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }
}
