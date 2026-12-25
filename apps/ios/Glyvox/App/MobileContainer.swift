import GlyvoxCore
import Foundation
import Observation
import os

/// Owns the app's stores and engines. Data lives in the app's own container,
/// in the same layout as the Mac app's Application Support folder.
@MainActor
@Observable
final class MobileContainer {
    let settings: AppSettings
    let mobile: MobileSettings
    let consents: ServiceConsents
    let profiles: ProfileStore
    let dictionary: DictionaryStore
    let history: HistoryStore?
    private let historyClosed: PhoneFailure.UntilReopened?
    var historyError: String? { historyClosed?.text(keepsRecording: dictation.kept != nil) }
    /// Which speech engines are loading or in memory.
    let engineStatus = EngineStatus()
    let factory: EngineFactory
    let downloads: ModelDownloadStore
    let dictation: MobileDictation
    let controller: DictationController
    let transcribe: TranscribeController
    let player: RecordingPlayer
    let keyProtection = KeyProtection()
    /// Why dictation audio older than Keep recordings allows is still here.
    private(set) var audioCleanupIssue: String?
    /// A Keep recordings choice that would delete audio, until the person answers.
    var pendingRetention: AudioRetention?
    @ObservationIgnored private var retentionCheck: Task<Void, Never>?

    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "container")

    init(defaults: UserDefaults = .standard, directory: URL = AppSettings.supportDirectory) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let firstLaunch = defaults.data(forKey: "settings.asr") == nil
        settings = AppSettings(defaults: defaults)
        if firstLaunch {
            // A new iPhone setup starts with the speech recognition built into
            // iOS, which needs no download, and refinement off until chosen.
            settings.asr.select(.apple)
            settings.llm.select(.none)
        }
        mobile = MobileSettings(defaults: defaults)
        consents = ServiceConsents(defaults: defaults)
        #if DEBUG
        let stores = DebugFailure.stores(directory)
        #else
        let stores = directory
        #endif
        profiles = ProfileStore(directory: stores)
        dictionary = DictionaryStore(directory: stores)
        do {
            #if DEBUG
            history = try HistoryStore(directory: DebugFailure.directory(directory))
            #else
            history = try HistoryStore(directory: directory)
            #endif
            historyClosed = nil
        } catch {
            history = nil
            historyClosed = PhoneFailure.historyClosed(error)
            Self.log.error("history unavailable: \(LogText.code(error), privacy: .public)")
        }
        // Goes on deleting dictation copies that a cloud speech provider still has (AD-324).
        let cloudCopies = CloudCopies(file: directory.appendingPathComponent("cloud-copies.json"))
        let ledger = consents.ledger
        factory = EngineFactory(status: engineStatus, cloudCopies: cloudCopies, agreed: { ledger.allows($0) }, checksServerAddress: true)
        Task { await cloudCopies.start() }
        downloads = ModelDownloadStore()
        let recorder = AudioRecorder()
        dictation = MobileDictation(settings: settings, profiles: profiles, dictionary: dictionary,
                                    factory: factory, history: history, recorder: recorder)
        controller = DictationController(dictation: dictation, recorder: recorder, settings: settings,
                                         mobile: mobile, factory: factory)
        transcribe = TranscribeController(history: history, factory: factory, directory: directory, speech: settings.asr,
                                          dictionary: { [dictionary] in dictionary.entries }, defaults: defaults)
        #if DEBUG
        player = DebugLaunch.sampleData ? RecordingPlayer { _ in DebugLaunch.SilentTransport() } : RecordingPlayer()
        #else
        player = RecordingPlayer()
        #endif
        // One input at a time: dictation and its keyboard session, or a long recording.
        let controller = self.controller, transcribe = self.transcribe, dictation = self.dictation
        transcribe.dictationHoldsMicrophone = { [weak controller, weak dictation] in
            controller?.isSessionActive == true || (dictation.map { $0.phase != .idle } ?? false)
        }
        transcribe.keepsRecording = { [weak dictation] in dictation?.kept != nil }
        controller.otherCaptureActive = { [weak transcribe] in transcribe?.isRecording == true }
        consents.onWithdraw = { [weak controller, weak transcribe] service in
            controller?.stopSending(to: service)
            Task { await transcribe?.runner?.stopSending(to: service) }
        }
        // Playing gives way to all of them.
        let player = self.player
        player.microphoneInUse = { [weak transcribe] in transcribe.map { $0.isRecording || $0.dictationHoldsMicrophone() } ?? false }
        controller.stopPlayback = { [weak player] in player?.stop() }
        transcribe.stopPlayback = { [weak player] in player?.stop($0) }
        Task { await transcribe.runner?.settleFinished() }
        Self.excludeModelsFromBackup()
        Task.detached(priority: .utility) { ModelDownloader.removeStalePartials() }
    }

    /// Asks first when the choice would delete audio kept until now. A later choice replaces one
    /// still being checked.
    @discardableResult
    func chooseRetention(_ choice: AudioRetention) -> Task<Void, Never> {
        retentionCheck?.cancel()
        let check = Task {
            let asks = await settings.asksBeforeChoosing(choice, history: history)
            guard !Task.isCancelled else { return }
            if asks { pendingRetention = choice } else { settings.audioRetention = choice }
        }
        retentionCheck = check
        return check
    }

    /// After the person agreed. Off chosen again after the preferences were lost is no new value,
    /// so the cleanup does not wait for one.
    func confirmRetention(_ choice: AudioRetention) async {
        settings.audioRetention = choice
        await applyAudioRetention()
    }

    /// Deletes dictation audio older than the saved Keep recordings choice; without one, nothing
    /// expires. The text stays, and so do the recordings of transcripts. Runs at launch, on return
    /// to the app and when the setting changes.
    func applyAudioRetention() async {
        guard let history else { return }
        let cutoff = settings.savedAudioCutoff()
        do {
            _ = try await Task.detached(priority: .utility) { try history.pruneAudio(olderThan: cutoff) }.value
            audioCleanupIssue = nil
        } catch {
            audioCleanupIssue = PhoneFailure.audioCleanup(error)
            Self.log.error("saved audio could not be removed: \(LogText.code(error), privacy: .public)")
        }
    }

    /// Downloaded models can be downloaded again; keep them out of iCloud backups.
    private static func excludeModelsFromBackup() {
        var root = LocalModels.root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }
}
