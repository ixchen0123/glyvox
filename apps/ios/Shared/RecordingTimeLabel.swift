import SwiftUI

/// How long the recording has run and, before it stops by itself, the seconds left
/// (AD-265). The rules are the Mac recording window's own (`RecordingLimitCountdown`).
struct RecordingTimeLabel: View {
    let started: Date
    let limit: TimeInterval?
    /// VoiceOver's name for the running time, where the screen does not say it already.
    var elapsedLabel: Text?

    var body: some View {
        if let countdown = RecordingLimitCountdown(limit: limit) {
            TimelineView(.explicit(countdown.changes(from: started))) { context in
                if let reading = countdown.reading(after: context.date.timeIntervalSince(started)) {
                    RecordingSecondsLeft(reading: reading)
                } else {
                    elapsed
                }
            }
        } else {
            elapsed
        }
    }

    @ViewBuilder private var elapsed: some View {
        let time = Text(started, style: .timer).monospacedDigit()
        if let elapsedLabel { time.accessibilityLabel(elapsedLabel) } else { time }
    }
}

/// The seconds left, inverted for the last ten. The first number's width is reserved, so
/// nothing moves while the digits change. It takes the font of the text around it.
private struct RecordingSecondsLeft: View {
    let reading: RecordingLimitCountdown.Reading
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Text(verbatim: Self.text(reading.lead)).hidden()
            Text(verbatim: Self.text(reading.remaining))
                .contentTransition(.identity)
                .accessibilityLabel(Text(verbatim: String(localized: "\(reading.remaining) seconds left", table: "Shared",
                                                          comment: "VoiceOver: seconds until the recording stops by itself")))
                .accessibilityAddTraits(.updatesFrequently)
        }
        .monospacedDigit()
        .foregroundStyle(reading.isUrgent ? Color(white: scheme == .dark ? 0.1 : 0.95) : Color.primary)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background { Capsule().fill(Color(white: scheme == .dark ? 0.95 : 0.1)).opacity(reading.isUrgent ? 1 : 0) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: reading.isUrgent)
    }

    private static func text(_ seconds: Int) -> String {
        String(localized: "\(seconds) s left", table: "Shared",
               comment: "Seconds until the recording stops by itself. Keep it as short as possible.")
    }
}
