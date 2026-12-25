import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct GlyvoxWidgets: WidgetBundle {
    var body: some Widget {
        DictationLiveActivity()
        DictateControl()
        KeyboardSessionControl()
    }
}

/// Control Center, Lock Screen and Action Button control: record now.
struct DictateControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.ixchen.glyvox.control.dictate") {
            ControlWidgetButton(action: StartDictationIntent()) {
                Label(String(localized: "Dictate", table: "Shared"), systemImage: "mic.fill")
            }
        }
        .displayName(LocalizedStringResource("Dictate", table: "Shared"))
        .description(LocalizedStringResource("Opens Glyvox and starts recording.", table: "Shared"))
    }
}

/// Opens a keyboard session so the Glyvox keyboard can record from any app.
struct KeyboardSessionControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.ixchen.glyvox.control.session") {
            ControlWidgetButton(action: StartKeyboardSessionIntent()) {
                Label(String(localized: "Keyboard Session", table: "Shared"), systemImage: "keyboard")
            }
        }
        .displayName(LocalizedStringResource("Keyboard Session", table: "Shared"))
        .description(LocalizedStringResource("Keeps Glyvox listening for the Glyvox keyboard for a while.", table: "Shared"))
    }
}

struct DictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivityAttributes.self) { context in
            LockScreenView(state: context.state, situation: context.state.situation(isStale: context.isStale))
                .padding(16)
                .activityBackgroundTint(Color(white: 0.12))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state, situation = state.situation(isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: situation.symbol)
                        .font(.title2)
                        .foregroundStyle(situation.tint)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(situation.title)
                        .font(.headline)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TimeLabel(state: state, situation: situation)
                        .font(.headline.monospacedDigit())
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(situation.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } compactLeading: {
                Image(systemName: situation.symbol)
                    .foregroundStyle(situation.tint)
            } compactTrailing: {
                TimeLabel(state: state, situation: situation)
                    .monospacedDigit()
                    // Hours make the time of a long recording wider than the space beside the camera.
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: 44)
            } minimal: {
                Image(systemName: situation.symbol)
                    .foregroundStyle(situation.tint)
            }
        }
    }
}

private struct LockScreenView: View {
    let state: DictationActivityAttributes.ContentState
    let situation: DictationActivityAttributes.ContentState.Situation

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: situation.symbol)
                .font(.title)
                .foregroundStyle(situation.tint)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(situation.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(situation.detail)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer(minLength: 8)
            TimeLabel(state: state, situation: situation)
                .font(.title3.monospacedDigit())
                .foregroundStyle(.white)
        }
    }
}

/// Recording time while recording, then the time left before it stops by itself;
/// otherwise when the session ends. Nothing once Glyvox was closed.
private struct TimeLabel: View {
    let state: DictationActivityAttributes.ContentState
    let situation: DictationActivityAttributes.ContentState.Situation

    var body: some View {
        if !situation.showsTime {
            EmptyView()
        } else if state.phase == .recording, let stops = state.stopsAt {
            Text(timerInterval: Date.now...max(stops, .now), countsDown: true)
        } else if state.phase == .recording, let started = state.recordingStartedAt {
            Text(started, style: .timer)
        } else if let ends = state.endsAt {
            Text(timerInterval: Date.now...max(ends, .now), countsDown: true)
        }
    }
}

private extension DictationActivityAttributes.ContentState.Situation {
    var symbol: String {
        switch self {
        case .ready: "mic"
        case .keptRecording, .interrupted: "exclamationmark.triangle"
        case .listening, .listeningInApp, .listeningUntilLimit, .recording: "mic.fill"
        case .writing, .writingInApp: "waveform"
        case .closed: "mic.slash"
        }
    }

    var tint: Color {
        if needsAttention { return .orange }
        return isListening ? .accentColor : .white
    }

    var title: String {
        switch self {
        case .ready: String(localized: "Glyvox is ready")
        case .keptRecording: String(localized: "Recording not transcribed")
        case .listening, .listeningInApp, .listeningUntilLimit: String(localized: "Listening")
        case .writing, .writingInApp: String(localized: "Writing your text")
        case .recording: String(localized: "Recording")
        case .closed: String(localized: "Glyvox is not listening")
        case .interrupted: String(localized: "Recording interrupted")
        }
    }

    var detail: String {
        switch self {
        case .ready: String(localized: "Tap the microphone on the Glyvox keyboard.")
        case .keptRecording: String(localized: "Open Glyvox to retry.")
        case .listening: String(localized: "Tap the microphone again to finish.")
        case .listeningInApp, .recording: String(localized: "Open Glyvox to finish.")
        case .listeningUntilLimit: String(localized: "Recording stops when time runs out.")
        case .writing: String(localized: "Your text appears where you were typing.")
        case .writingInApp: String(localized: "Your text appears in Glyvox.")
        case .closed: String(localized: "Open Glyvox to start again.")
        case .interrupted: String(localized: "Open Glyvox to save what was recorded.")
        }
    }
}
