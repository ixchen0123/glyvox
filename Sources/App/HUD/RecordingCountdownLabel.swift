import SwiftUI

/// Seconds left before the recording stops by itself, in the timer's place. The width of
/// the first number is reserved, so the capsule stays still while the digits change.
struct RecordingCountdownLabel: View {
    static let horizontalInset: CGFloat = 6

    let reading: RecordingLimitCountdown.Reading
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Text(verbatim: Self.text(reading.lead)).hidden()
            Text(verbatim: Self.text(reading.remaining))
                .contentTransition(.identity)
                .accessibilityLabel(Text("\(reading.remaining) seconds left", comment: "Recording window, VoiceOver: seconds until the recording stops by itself"))
                .accessibilityAddTraits(.updatesFrequently)
                .accessibilityIdentifier("hud.countdown")
        }
        .font(.system(size: 12.5, weight: .medium, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(reading.isUrgent ? Color(white: 0.1) : Color.white.opacity(0.95))
        .fixedSize()
        .padding(.horizontal, Self.horizontalInset)
        .frame(height: height)
        .background { Capsule().fill(Color(white: 0.95)).opacity(reading.isUrgent ? 1 : 0) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: reading.isUrgent)
    }

    private static func text(_ seconds: Int) -> String {
        String(localized: "\(seconds) s left", comment: "Recording window: seconds until the recording stops by itself. Keep it as short as possible.")
    }
}

/// Shown while an earlier dictation is processed and the shortcut was pressed (AD-378). It looks
/// like the countdown's last ten seconds, which also says that speech is not being heard.
struct HUDNotRecordingLabel: View {
    static var text: String {
        String(localized: "HUDNotRecording", defaultValue: "Not recording",
               comment: "Recording window and VoiceOver: the shortcut was pressed while the previous dictation is processed. Keep it as short as possible.")
    }

    let height: CGFloat

    var body: some View {
        Text(verbatim: Self.text)
            .font(.system(size: 12.5, weight: .medium, design: .rounded))
            .foregroundStyle(Color(white: 0.1))
            .fixedSize()
            .padding(.horizontal, RecordingCountdownLabel.horizontalInset)
            .frame(height: height)
            .background { Capsule().fill(Color(white: 0.95)) }
            .accessibilityIdentifier("hud.notRecording")
    }
}

extension AnyTransition {
    /// Opens the countdown's place from nothing. Its laid-out width really grows, so the
    /// recording window, which follows the capsule's size, widens with it and never
    /// clips an end of the capsule.
    static var recordingCountdown: AnyTransition {
        .modifier(active: WidthShareModifier(share: 0), identity: WidthShareModifier(share: 1)).combined(with: .opacity)
    }
}

private struct WidthShareModifier: ViewModifier {
    let share: CGFloat

    func body(content: Content) -> some View {
        WidthShare(share: share) { content }.clipped()
    }
}

/// Takes a share of its content's width; the content keeps its full size.
private struct WidthShare: Layout {
    var share: CGFloat
    var animatableData: CGFloat {
        get { share }
        set { share = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        return CGSize(width: size.width * max(0, share), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .unspecified)
    }
}
