import GlyvoxCore
import AppKit
import SwiftUI

/// Keep the message and its action together, including when a long diagnostic wraps.
struct NoticeRow<Actions: View>: View {
    let message: String
    @ViewBuilder var actions: Actions

    init(_ message: LocalizedStringResource, @ViewBuilder actions: () -> Actions) {
        self.message = String(localized: message)
        self.actions = actions()
    }

    /// Runtime text, such as an error message, that is already localized.
    @_disfavoredOverload
    init(_ message: String, @ViewBuilder actions: () -> Actions) {
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: Theme.controlSpacing) {
            Text(message).supportingText().textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions.fixedSize()
        }
        .buttonStyle(SoftButtonStyle())
    }
}

/// Standalone notices own a card; rows embedded in an existing card do not.
struct InlineNotice<Actions: View>: View {
    let message: String
    @ViewBuilder var actions: Actions

    init(_ message: LocalizedStringResource, @ViewBuilder actions: () -> Actions) {
        self.message = String(localized: message)
        self.actions = actions()
    }

    /// Runtime text, such as an error message, that is already localized.
    @_disfavoredOverload
    init(_ message: String, @ViewBuilder actions: () -> Actions) {
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        SettingsCard { NoticeRow(message) { actions } }
    }
}

struct StorageNotice: View {
    let message: String
    var actionTitle: LocalizedStringResource = "Retry Saving"
    let retry: () -> Void

    var body: some View {
        InlineNotice(message) {
            Button(String(localized: actionTitle), action: retry)
        }
    }
}

/// Profiles or Vocabulary is not on disk. A file that could not be read is read again, which asks
/// first when it would replace changes made meanwhile; anything else is saved again (AD-358).
struct SavedFileNotice: View {
    let message: String
    let needsReload: Bool
    let retrySaving: () -> Void
    /// Called with true once replacing the changes was confirmed.
    let reload: (Bool) -> FileReload
    @State private var confirming = false

    var body: some View {
        if needsReload {
            StorageNotice(message: message, actionTitle: "Reload") { confirming = reload(false) == .wouldReplaceChanges }
                .confirmationDialog("Replace your changes with the saved file?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Replace Changes", role: .destructive) { _ = reload(true) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The file can be read again. Loading it replaces the changes made here since Glyvox opened.")
                }
        } else {
            StorageNotice(message: message, retry: retrySaving)
        }
    }
}

/// Shown until the person has read it: the saved file was replaced by a new one.
struct SetAsideNotice: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        InlineNotice(message) {
            Button("Dismiss", action: dismiss)
        }
    }
}

struct DictationRecovery: View {
    @Environment(AppContainer.self) private var container
    /// Try It hides Retry: practice never delivers to a kept recording's destination.
    var allowsRetry = true

    private struct RecoveryCard {
        let id: UUID?
        let issue: String
        let others: Int
    }

    /// The newest kept dictation; older ones surface after it is retried or discarded.
    private var recoveryCard: RecoveryCard? {
        if let pending = container.pipeline.latestPendingDictation {
            let others = container.pipeline.pendingRecordings.filter { !$0.isReview }.count - 1
            return RecoveryCard(id: pending.id, issue: pending.issue, others: others)
        }
        // Debug renders: GLYVOX_RENDER_PENDING_RECORDINGS=<count> uses NOTICE as the failure.
        if let count = RenderMode.value("PENDING_RECORDINGS").flatMap(Int.init), count > 0,
           let issue = RenderMode.value("NOTICE") {
            return RecoveryCard(id: nil, issue: issue, others: count - 1)
        }
        return nil
    }

    private func message(for card: RecoveryCard) -> String {
        switch card.others {
        case ..<1: return card.issue
        case 1: return FailureText.sentences(card.issue, String(localized: "Another recording is also waiting for retry."))
        default: return FailureText.sentences(card.issue, String(localized: "\(card.others) other recordings are also waiting for retry."))
        }
    }

    var body: some View {
        let card = recoveryCard
        if let card {
            // The kept recording keeps its own failure text after later dictations.
            InlineNotice(message(for: card)) {
                HStack(spacing: Theme.controlSpacing) {
                    if allowsRetry {
                        Button("Retry") { container.pipeline.retryRecording(card.id) }
                            .help("Retry transcription")
                    }
                    SoftMenuButton(title: "Recording recovery options") {
                        Button("Open Models") { container.navigation.page = .models }
                        Button("Discard Recording", role: .destructive) { container.pipeline.discardRecording(card.id) }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
                .buttonStyle(SoftButtonStyle())
                .disabled(container.pipeline.isBusy)
            }
        }
        if let message = RenderMode.value("NOTICE") ?? container.pipeline.lastIssue, message != card?.issue {
            InlineNotice(message) {
                Button("Dismiss") { container.pipeline.dismissIssue() }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(container.pipeline.isBusy)
            }
        }
        if let message = container.pipeline.historyStorageError {
            StorageNotice(message: message) { Task { await container.pipeline.retryHistorySave() } }
                .disabled(container.pipeline.isSavingHistory)
            if let outcome = container.pipeline.lastOutcome {
                Button("Copy Last Dictation") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(outcome.final, forType: .string)
                }
                .buttonStyle(SoftButtonStyle())
            }
        }
    }
}
