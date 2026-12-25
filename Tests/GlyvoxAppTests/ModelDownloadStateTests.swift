import GlyvoxCore
import Synchronization
import XCTest

/// What the interface says about a model download, and what setup allows after it failed.
@MainActor
final class ModelDownloadStateTests: XCTestCase {
    private typealias Failure = ModelDownloader.DownloadError
    private typealias Progress = ModelDownloader.Progress

    func testTimeLeftIsRoundedUpAndGivesWayToReconnecting() {
        func note(_ seconds: Double?) -> String? { DownloadText.note(isStalled: false, secondsRemaining: seconds) }
        XCTAssertNil(note(nil))
        XCTAssertNil(note(.infinity))
        XCTAssertEqual(note(0), "Less than a minute left")
        XCTAssertEqual(note(59.9), "Less than a minute left")
        XCTAssertEqual(note(60), "About 2 min left")
        XCTAssertEqual(note(170), "About 3 min left")
        XCTAssertEqual(note(90 * 60), "About 90 min left")
        XCTAssertEqual(note(90 * 60 + 1), "About 2 hr left")
        XCTAssertEqual(DownloadText.note(isStalled: true, secondsRemaining: 170), "Reconnecting…")
    }

    func testAStageWithoutAPercentageNamesItselfAndNoFileNameIsShown() {
        func line(_ progress: Progress) -> String { DownloadText.line(progress, isStalled: false, secondsRemaining: nil) }
        XCTAssertEqual(line(Progress(fraction: 0.42, currentFile: "weights.bin")), "42.0%")
        XCTAssertEqual(line(Progress(fraction: nil, currentFile: "Unpacking…")), "Unpacking…")
        XCTAssertEqual(line(Progress(fraction: 0, currentFile: "Connecting…")), "Connecting…")
        XCTAssertFalse(line(Progress(fraction: nil, currentFile: "weights.bin", receivedBytes: 12_345_678)).contains("weights.bin"))
    }

    func testAStoppedDownloadIsPausedAndAFailureKeepsItsReason() {
        let store = ModelDownloadStore(), config = ASRConfig(kind: .parakeet)
        func state(saved: Double?) -> ModelDownloadState? { ModelDownloadState(store.jobs[config.engineID], saved: saved) }
        XCTAssertNil(state(saved: nil))
        // After a relaunch there is no job, only the bytes on disk.
        XCTAssertEqual(state(saved: 0.42)?.text, "Paused at 42.0%")
        store.setPreviewProgress(Progress(fraction: 0.5, currentFile: "weights.bin"), for: config)
        XCTAssertEqual(state(saved: 0.42)?.isActive, true)
        store.setPreviewFailure(CancellationError(), for: config)
        XCTAssertEqual(state(saved: 0.5), .paused(0.5))
        XCTAssertNil(state(saved: nil), "Nothing arrived, so there is nothing to continue")
        store.setPreviewFailure(Failure.checksumMismatch, for: config)
        XCTAssertEqual(state(saved: 0.5), .failed(Failure.checksumMismatch.localizedDescription, canRetry: false))
    }

    /// AD-402: a model whose newer files stopped is neither failed nor missing.
    func testStoppedNewerFilesNeverMakeAnInstalledModelLookBroken() {
        let store = ModelDownloadStore(), config = ASRConfig(kind: .parakeet)
        for failure in [Failure.offline, .checksumMismatch, .unreachable("huggingface.co")] {
            store.setPreviewFailure(failure, isUpdate: true, for: config)
            XCTAssertNil(ModelDownloadState(store.jobs[config.engineID], saved: nil))
            XCTAssertEqual(store.jobs[config.engineID]?.isSourceUnreachable, false, "No other model is suggested in its place")
            XCTAssertEqual(store.jobs[config.engineID]?.failure?.isEmpty, false, "Models still says why")
            XCTAssertTrue(store.unseenFailures.isEmpty)
        }
    }

    /// The main button must not repeat a download that cannot succeed.
    func testARefusedModelWaitsForAnotherChoice() throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        // Neither model needs a chosen language.
        container.settings.asr = ASRConfig(kind: .senseVoice, language: "")
        let speech = OnboardingSpeechChoice(isInstalled: { _ in false })
        speech.configure(container)
        let usable = ModelCatalogue.entries.filter { entry in
            guard entry.isDownloadable, !entry.retired else { return false }
            speech.localChoice = entry.id
            return speech.languageIssue == nil
        }
        let refused = try XCTUnwrap(usable.first), other = try XCTUnwrap(usable.dropFirst().first)
        speech.localChoice = refused.id
        XCTAssertTrue(speech.canContinue)
        container.downloads.setPreviewFailure(Failure.busy, for: speech.localConfig)
        XCTAssertFalse(speech.downloadRefused)
        XCTAssertTrue(speech.canContinue, "The main button is the retry")
        container.downloads.setPreviewFailure(Failure.checksumMismatch, for: speech.localConfig)
        XCTAssertTrue(speech.downloadRefused)
        XCTAssertFalse(speech.canContinue)
        speech.localChoice = other.id
        XCTAssertFalse(speech.downloadRefused)
        XCTAssertTrue(speech.canContinue)
    }

    /// AD-280: changing the language during a download silently cancelled the promised switch. It
    /// now goes ahead where the model supports the new language, and otherwise Models says why not.
    func testALanguageChangedDuringADownloadIsHonoredOrExplained() throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        let entry = try XCTUnwrap(ModelCatalogue.entries.first { $0.id == "sherpa:senseVoiceMultilingual" })
        let original = ASRConfig(kind: .whisperKit, language: "en")
        func finish(_ change: (inout ASRConfig) -> Void) {
            container.languageBlockedModels = []
            container.settings.asr = original
            let choice = container.settings.noteSpeechChoice()
            change(&container.settings.asr)
            container.useDownloaded(choice, select: entry.select)
        }

        finish { _ in }
        XCTAssertTrue(entry.isSelected(container.settings.asr))
        finish { $0.language = "ja"; $0.chineseScript = .simplified }
        XCTAssertTrue(entry.isSelected(container.settings.asr), "The model supports it, so nothing needs explaining")
        XCTAssertEqual(container.settings.asr.language, "ja")
        XCTAssertNil(container.languageBlockNotice(for: entry, installed: true))

        finish { $0.language = "es" }
        XCTAssertEqual(container.settings.asr.kind, .whisperKit, "Dictation keeps working in the new language")
        XCTAssertEqual(container.languageBlockNotice(for: entry, installed: true), "Downloaded, but it doesn’t support Spanish. To use it, change the speech language, then choose this model.")
        XCTAssertNil(container.languageBlockNotice(for: entry, installed: false), "Its files were deleted")
        container.downloads.setPreviewProgress(.init(fraction: 0.5, currentFile: "weights.bin"), for: entry.config(from: original))
        XCTAssertNil(container.languageBlockNotice(for: entry, installed: true), "It is downloading again")
        container.downloads.setPreviewFailure(Failure.busy, for: entry.config(from: original))
        container.settings.asr.language = "en"
        XCTAssertNil(container.languageBlockNotice(for: entry, installed: true), "No longer the reason")

        finish { $0.kind = .parakeet }
        XCTAssertEqual(container.settings.asr.kind, .parakeet, "Another model chosen meanwhile stays")
        XCTAssertNil(container.languageBlockNotice(for: entry, installed: true), "The user knows why")
    }

    /// AD-347: a custom server's address and model are saved with every letter, and each letter is a
    /// newer choice than the model on its way. No message says so.
    func testTypingACustomServerLeavesARunningDownloadAlone() async throws {
        let folder = TestScratch.directory.appendingPathComponent("glyvox-typing-\(UUID().uuidString)", isDirectory: true)
        let restore = TestScratch.useModels(in: folder)
        defer { restore(); try? FileManager.default.removeItem(at: folder) }
        let arrived = Mutex(false)
        let isolated = IsolatedContainer(downloads: ModelDownloadStore(download: { config, _ in
            while !arrived.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
            try SetupMac.install(config)
        }))
        defer { isolated.container.downloads.cancelAll(); isolated.tearDown() }
        let container = isolated.container
        let entry = try XCTUnwrap(ModelCatalogue.entries.first { $0.id == "sherpa:senseVoiceMultilingual" })
        container.settings.asr = ASRConfig(kind: .openAICompatible, baseURL: "", language: "en")
        container.downloadAndUse(entry)
        let id = entry.config(from: container.settings.asr).engineID
        XCTAssertNotNil(container.downloads.jobs[id]?.progress)

        let address = "https://speech.example.com/a/long/path/to/the/server/v1", model = "example-large-v3-turbo"
        let duration = ContinuousClock().measure {
            for count in 1...address.count { container.settings.asr.baseURL = String(address.prefix(count)) }
            for count in 1...model.count { container.settings.asr.model = String(model.prefix(count)) }
        }
        // Only noted in the result: how long it takes depends on the Mac.
        XCTContext.runActivity(named: "Typing: \(duration / (address.count + model.count)) a letter") { _ in }
        XCTAssertNotNil(container.downloads.jobs[id]?.progress, "The download goes on")
        XCTAssertNil(container.downloads.jobs[id]?.error)

        arrived.withLock { $0 = true }
        let deadline = ContinuousClock.now + .seconds(15)
        while container.downloads.jobs[id]?.progress != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertNil(container.downloads.jobs[id]?.error)
        XCTAssertEqual(container.settings.asr.baseURL, address)
        XCTAssertEqual(container.settings.asr.model, model)
        XCTAssertTrue(container.languageBlockedModels.isEmpty)
    }

    /// AD-252: another model is offered only for a source that cannot be reached, only where it
    /// has a second source, and only for the languages it recognizes.
    func testAnUnreachableSourceOffersSenseVoiceOnlyWhereItCanHelp() throws {
        let nano = try XCTUnwrap(ASRConfig.firstRunModel(for: "zh")).config
        let own = ASRConfig(kind: .senseVoiceMultilingual)
        func offer(_ failed: ASRConfig, after error: any Error = Failure.unreachable, language: String? = "zh-Hant-TW",
                   _ prepare: (ModelDownloadStore) -> Void = { _ in }) -> ModelDownloadAlternative? {
            let store = ModelDownloadStore()
            store.setPreviewFailure(error, for: failed)
            prepare(store)
            return .offer(insteadOf: failed, in: store, systemLanguage: language)
        }
        let found = try XCTUnwrap(offer(nano))
        XCTAssertEqual(found.entry.config(from: nano).kind, .senseVoiceMultilingual)
        // The size of the copy on GitHub, not of the files on the source that is out of reach.
        XCTAssertEqual(found.bytes, ModelDownloader.backupBytes(for: own))

        for language in ["zh-CN", "yue-HK", "en-US", "ja-JP", "ko-KR"] { XCTAssertNotNil(offer(nano, language: language), language) }
        for language in ["es-ES", "de-DE", nil] { XCTAssertNil(offer(nano, language: language), language ?? "none") }
        // A chosen speech language decides, whatever the Mac uses.
        var spoken = nano
        spoken.language = "fr"
        XCTAssertNil(offer(spoken))
        spoken.language = "ja"
        XCTAssertNotNil(offer(spoken, language: "es-ES"))

        let others: [any Error] = [Failure.offline, Failure.busy, Failure.incomplete, Failure.checksumMismatch, Failure.unexpectedContent,
                                   Failure.insufficientSpace(required: 2, missing: 1), CancellationError()]
        for error in others { XCTAssertNil(offer(nano, after: error), String(describing: error)) }
        // Both of its sources were tried, or it is the same model.
        for kind in [ASRProviderKind.fireRed, .haasJa, .senseVoiceMultilingual] { XCTAssertNil(offer(ASRConfig(kind: kind)), kind.rawValue) }
        XCTAssertNil(offer(nano) { $0.setPreviewProgress(Progress(fraction: 0.1, currentFile: "weights.bin"), for: nano) }, "Trying again")
        XCTAssertNil(offer(nano) { $0.setPreviewProgress(Progress(fraction: 0.1, currentFile: "weights.bin"), for: own) }, "Already on its way")
        XCTAssertNil(offer(nano) { $0.setPreviewFailure(Failure.unreachable, for: own) }, "GitHub is out of reach too")
        XCTAssertNotNil(offer(nano) { $0.setPreviewFailure(CancellationError(), for: own) }, "Stopping it is not a failure")
    }

    /// The button is the only thing that changes the model, and it leaves the first download alone.
    func testSetupSwitchesModelOnlyWhenTheButtonIsPressed() throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        let nano = try XCTUnwrap(ASRConfig.firstRunModel(for: "zh")).config
        // Installed, so pressing the button starts no transfer.
        let speech = OnboardingSpeechChoice(isInstalled: { $0.kind == .senseVoiceMultilingual })
        container.settings.onboarding.chooseSpeech(nano)
        speech.configure(container)
        container.downloads.setPreviewFailure(Failure.unreachable, for: speech.localConfig)
        XCTAssertEqual(speech.localConfig.engineID, nano.engineID)
        let alternative = try XCTUnwrap(ModelDownloadAlternative.offer(insteadOf: speech.localConfig, in: container.downloads,
                                                                       systemLanguage: "zh-Hant-TW"))
        XCTAssertEqual(speech.localConfig.engineID, nano.engineID, "Offering changes nothing")
        XCTAssertEqual(container.settings.onboarding.chosenSpeech?.engineID, nano.engineID)

        let failed = container.downloads.jobs[nano.engineID]
        speech.use(alternative, in: container)
        XCTAssertEqual(speech.localConfig.kind, .senseVoiceMultilingual)
        XCTAssertEqual(container.settings.onboarding.chosenSpeech?.kind, .senseVoiceMultilingual)
        XCTAssertEqual(container.downloads.jobs[nano.engineID], failed)
        XCTAssertNil(container.downloads.jobs[speech.localConfig.engineID])
    }

    /// Models shows the button once: under the model dictation uses, otherwise under the first
    /// failed one, and never once SenseVoice is that model.
    func testModelsShowsTheAlternativeInOneRowOnly() throws {
        let entries = ModelCatalogue.entries.filter { $0.isDownloadable && ModelDownloader.backupBytes(for: $0.config(from: ASRConfig())) == nil }
        let base = ASRConfig(kind: .senseVoiceMultilingual, language: "")
        let listed = Array(entries.prefix(3))
        XCTAssertEqual(listed.count, 3)
        let store = ModelDownloadStore()
        func host(_ selected: ASRConfig) -> String? {
            ModelDownloadAlternative.host(among: listed, selected: selected, in: store, systemLanguage: "zh-Hant-TW")?.rowID
        }
        func using(_ index: Int) -> ASRConfig { listed[index].config(from: base) }
        XCTAssertNil(host(using(0)), "Nothing failed")
        for index in [1, 2] { store.setPreviewFailure(Failure.unreachable, for: using(index)) }
        XCTAssertEqual(host(using(2)), listed[2].id)
        XCTAssertEqual(host(using(0)), listed[1].id)
        XCTAssertNil(host(base), "Dictation already uses it")
    }
}
