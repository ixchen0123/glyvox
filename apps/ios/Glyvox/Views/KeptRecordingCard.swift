import GlyvoxCore
import SwiftUI

/// A recording that gave no text waits here for a retry (AD-262). The reminders
/// say what ends it, before the user records again.
struct KeptRecordingCard: View {
    let recording: KeptRecording

    @Environment(DictationController.self) private var controller
    @Environment(MobileDictation.self) private var dictation
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileStore.self) private var profiles
    @State private var confirmsDiscard = false

    /// Another recording is being made or processed; this one stays where it is.
    private var waitsForAnother: Bool { dictation.isBusy && !dictation.isRetrying }

    var body: some View {
        SoftCard {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("Recording not transcribed")
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(Self.length(recording.seconds))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(Duration.seconds(recording.seconds.rounded()),
                                             format: .units(allowed: [.minutes, .seconds], width: .wide)))
            }
            .font(.headline)
            Text(recording.reason)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if let stopped = recording.limitStopNotice {
                Text(stopped)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let replaced = recording.replacedSeconds {
                Text("The earlier recording (\(Self.length(replaced))) was replaced.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Side by side while both labels fit, one above the other in larger text.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }
                VStack(spacing: 12) { actions }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("If the next one fails too, it replaces this one.")
                Text("This recording is also lost if iOS closes Glyvox.")
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            RowDivider()
            NavigationLink {
                SpeechModelsView()
            } label: {
                SettingLink(title: "Speech model",
                            value: profiles.activeProfile.speechConfig(default: settings.asr).displayName)
            }
            .buttonStyle(.plain)
            .disabled(dictation.isBusy)
        }
        .confirmationDialog("Discard this recording?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard Recording", role: .destructive) { controller.discardKept(recording.id) }
        } message: {
            Text("You can't undo this.")
        }
    }

    @ViewBuilder private var actions: some View {
        Button {
            Task { await controller.retry() }
        } label: {
            if dictation.isRetrying {
                Text("Retrying…")
            } else {
                Label("Retry", systemImage: "arrow.clockwise")
            }
        }
        .buttonStyle(.softProminent)
        .disabled(dictation.isBusy)
        Button {
            if dictation.isRetrying { controller.cancel() } else { confirmsDiscard = true }
        } label: {
            if dictation.isRetrying { Text("Cancel") } else { Text("Discard") }
        }
        .buttonStyle(.soft)
        .disabled(waitsForAnother)
    }

    static func length(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
    }
}
