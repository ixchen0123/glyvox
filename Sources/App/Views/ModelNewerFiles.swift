import GlyvoxCore
import SwiftUI

/// One line under an installed model whose files have a better version (AD-402). The person
/// decides, since the download is large and the older files keep working.
struct ModelNewerFilesRow: View {
    let title: String
    let update: ModelFileUpdate
    /// The last attempt, if it stopped.
    let job: ModelDownloadStore.Job?
    let download: () -> Void

    private var isRefused: Bool { job?.failure != nil && job?.canRetry == false }

    private var text: String {
        if isRefused {
            return String(localized: "The newer version can’t be downloaded now. The version you have keeps working.")
        }
        if let failure = job?.failure {
            return FailureText.sentences(failure, String(localized: "The version you have keeps working."))
        }
        return String(localized: "A newer version made fewer mistakes in Glyvox’s tests (\(update.sizeLabel)).",
                      comment: "Under an installed speech model: a better version can be downloaded; the size in parentheses")
    }

    var body: some View {
        HStack(spacing: Theme.controlSpacing) {
            Text(text).supportingText()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !isRefused {
                Button(job?.failure == nil ? String(localized: "Download") : String(localized: "Retry"), action: download)
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityLabel("Download newer version of \(title)")
                    .accessibilityIdentifier("models.newer-files")
            }
        }
    }
}

extension AppContainer {
    /// Downloads newer files for an installed model. They replace the older ones once every file
    /// has passed its check and nothing uses the model; until then dictation goes on as before.
    func downloadNewerFiles(of config: ASRConfig, checkingEvery pause: Duration = .seconds(1)) {
        downloads.update(config) { [weak self] replace in
            while true {
                // Without the app nothing says whether the files are in use.
                guard let self else { throw CancellationError() }
                if try await replaceFiles(of: config, replace) { return }
                try await Task.sleep(for: pause)
            }
        }
    }

    /// False, with nothing done, while a dictation, transcription or cleanup may need the files.
    private func replaceFiles(of config: ASRConfig, _ replace: @escaping @Sendable () throws -> Void) async throws -> Bool {
        guard !pipeline.isBusy else { return false }
        let id = config.engineID, before = engineStatus.state(for: id)
        let wasLoaded = before == .ready || before == .loading
        defer {
            // Replacing them took the model out of memory, also when it failed.
            if wasLoaded, engineStatus.state(for: id) == .notLoaded, speechConfig.engineID == id { models.loadSpeechModel() }
        }
        return try await factory.exchangeFiles(of: id, replace)
    }
}
