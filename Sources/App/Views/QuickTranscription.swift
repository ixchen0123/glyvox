import GlyvoxCore
import SwiftUI

/// Transcribe on a recording starts at once with what the setup sheet would
/// preselect: Text only, dictation's model and profile, no refinement (AD-288).
extension AppContainer {
    /// Whether that button opens the sheet instead, as far as that is known without
    /// reading the disk: audio would leave this Mac, timestamps were chosen last, or
    /// the model cannot run as set up. The sheet then says why.
    var transcriptionAsksFirst: Bool {
        let speech = speechConfig
        return settings.transcribesWithTimestamps || !speech.runsOnThisMac || (isolatedData && !speech.kind.isLocal)
            || speech.needsModel || effectiveProfile.speechModel?.unavailableReason != nil
            || (try? SpeechLanguagePolicy.resolve(speech)) == nil
    }

    /// False when the sheet has to ask first, also because the model is not downloaded.
    func startTranscription(of asset: RecordingAsset,
                            isReady: (ASRConfig) async -> Bool = { await AppContainer.speechFilesAreReady($0) }) async -> Bool {
        let speech = speechConfig
        guard !transcriptionAsksFirst, await isReady(speech) else { return false }
        // The setup may have changed, or other work begun, while the files were checked.
        guard speech == speechConfig, !transcriptionAsksFirst else { return false }
        guard let media, !pipeline.isBusy else { return true }
        media.transcribeRecording(asset, configuration: MediaConfiguration(identifySpeakers: false),
                                  dictation: pipeline.mediaDictation(refine: false))
        return true
    }

    nonisolated static func speechFilesAreReady(_ config: ASRConfig) async -> Bool {
        guard config.kind.isLocal else { return true }
        if config.kind == .apple { return await AppleSpeechTranscriber(locale: config.effectiveAppleLocale).isReady() }
        return await Task.detached { LocalModels.isInstalled(config) }.value
    }
}

/// What a running transcription is doing and, once its speed is measured, how long it still takes.
enum TranscriptionProgressText {
    static func line(_ activity: String, secondsRemaining: Double?) -> String {
        DownloadText.joined(activity, time(secondsRemaining))
    }
    static func time(_ seconds: Double?) -> String? { DownloadText.note(isStalled: false, secondsRemaining: seconds) }
}

/// Copies a finished transcript. A check mark takes the label's place for a moment, so
/// the button is as wide as Copy in every language; VoiceOver hears Copied.
struct CopyTranscriptButton: View {
    let text: () -> String
    @State private var copied = false
    @State private var reset: Task<Void, Never>?

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            copied = true
            AccessibilityNotification.Announcement(String(localized: "Copied")).post()
            reset?.cancel()
            reset = Task {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { copied = false }
            }
        } label: {
            ZStack {
                Text("Copy").opacity(copied ? 0 : 1)
                Image(systemName: "checkmark").opacity(copied ? 1 : 0)
            }
        }
        .buttonStyle(SoftButtonStyle())
        .accessibilityLabel(copied ? Text("Copied") : Text("Copy"))
        .onDisappear { reset?.cancel(); copied = false }
    }
}
