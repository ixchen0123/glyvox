import GlyvoxCore
import Foundation

/// Why the files of a downloaded speech model have to stay for now (AD-352).
enum ModelDeletionBlock: Error, LocalizedError {
    case dictation, transcribe
    /// A dictation, a transcription or a model load is running.
    case busy

    var reason: String {
        switch self {
        case .dictation: String(localized: "Dictation uses this model. Choose another one first.")
        case .transcribe: String(localized: "Transcribe uses this model. Choose another one there first.")
        case .busy: String(localized: "Glyvox is using speech models. Try again when it’s done.")
        }
    }

    var errorDescription: String? { reason }
}

extension MobileContainer {
    /// Nil when nothing uses the model. In memory only, so a view may ask.
    func deletionBlock(of config: ASRConfig) -> ModelDeletionBlock? {
        let dictated = [settings.asr, profiles.activeProfile.speechConfig(default: settings.asr)]
        if dictated.contains(where: { $0.engineID == config.engineID }) { return .dictation }
        if transcribe.configuration.asr.engineID == config.engineID { return .transcribe }
        let isBusy = dictation.phase != .idle || transcribe.runner?.isBusy == true || engineStatus.hasPendingLoad(for: config.engineID)
        return isBusy ? .busy : nil
    }

    /// Deletes a downloaded model. A loaded one leaves memory first; nothing suspends between the
    /// last check and the deletion. Tests pass a deletion that touches no model.
    func deleteModel(_ config: ASRConfig, remove: (ASRConfig) throws -> Void = { try LocalModels.remove($0) }) async throws {
        if let block = deletionBlock(of: config) { throw block }
        await factory.unload(config.engineID)
        if let block = deletionBlock(of: config) { throw block }
        guard engineStatus.state(for: config.engineID) != .ready else { throw ModelDeletionBlock.busy }
        try remove(config)
    }
}
