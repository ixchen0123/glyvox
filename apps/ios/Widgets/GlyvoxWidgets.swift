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
            LockScreenView(state: context.state)
                .padding(16)
                .activityBackgroundTint(Color(white: 0.12))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: activitySymbol(for: context.state))
                        .font(.title2)
                        .foregroundStyle(activityTint(for: context.state))
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(activityTitle(for: context.state))
                        .font(.headline)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TimeLabel(state: context.state)
                        .font(.headline.monospacedDigit())
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(activityDetail(for: context.state))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } compactLeading: {
                Image(systemName: activitySymbol(for: context.state))
                    .foregroundStyle(activityTint(for: context.state))
            } compactTrailing: {
                TimeLabel(state: context.state)
                    .monospacedDigit()
                    .frame(maxWidth: 44)
            } minimal: {
                Image(systemName: activitySymbol(for: context.state))
                    .foregroundStyle(activityTint(for: context.state))
            }
        }
    }
}

private struct LockScreenView: View {
    let state: DictationActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: activitySymbol(for: state))
                .font(.title)
                .foregroundStyle(activityTint(for: state))
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(activityTitle(for: state))
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(activityDetail(for: state))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer(minLength: 8)
            TimeLabel(state: state)
                .font(.title3.monospacedDigit())
                .foregroundStyle(.white)
        }
    }
}

/// Recording time while recording, then the time left before it stops by itself;
/// otherwise when the session ends.
private struct TimeLabel: View {
    let state: DictationActivityAttributes.ContentState

    var body: some View {
        if state.phase == .recording, let stops = state.stopsAt {
            Text(timerInterval: Date.now...max(stops, .now), countsDown: true)
        } else if state.phase == .recording, let started = state.recordingStartedAt {
            Text(started, style: .timer)
        } else if let ends = state.endsAt {
            Text(timerInterval: Date.now...max(ends, .now), countsDown: true)
        }
    }
}

private func activitySymbol(for state: DictationActivityAttributes.ContentState) -> String {
    switch state.phase {
    case .ready: state.showsKeptRecording ? "exclamationmark.triangle" : "mic"
    case .recording: "mic.fill"
    case .processing: "waveform"
    }
}

private func activityTint(for state: DictationActivityAttributes.ContentState) -> Color {
    if state.showsKeptRecording { return .orange }
    return state.phase == .recording ? .accentColor : .white
}

private func activityTitle(for state: DictationActivityAttributes.ContentState) -> String {
    switch state.phase {
    case .ready: state.showsKeptRecording ? String(localized: "Recording not transcribed") : String(localized: "Glyvox is ready")
    case .recording: String(localized: "Listening")
    case .processing: String(localized: "Writing your text")
    }
}

private func activityDetail(for state: DictationActivityAttributes.ContentState) -> String {
    switch state.phase {
    case .ready: state.showsKeptRecording ? String(localized: "Open Glyvox to retry.") : String(localized: "Tap the microphone on the Glyvox keyboard.")
    case .recording: state.stopsAt == nil ? String(localized: "Tap the microphone again to finish.") : String(localized: "Recording stops when time runs out.")
    case .processing: String(localized: "Your text appears where you were typing.")
    }
}
