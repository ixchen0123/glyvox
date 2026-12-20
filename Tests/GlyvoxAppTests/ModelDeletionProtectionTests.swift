import GlyvoxCore
import XCTest

/// Models never deletes the files of a speech model dictation may use: the app
/// default, the chosen profile's binding and, with Choose profile by app on,
/// the binding of a profile an app rule chooses (AD-080). In memory only.
@MainActor
final class ModelDeletionProtectionTests: XCTestCase {
    func testAppRuleSpeechModelIsInUseOnlyWhileRulesApply() {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        container.settings.asr = ASRConfig(kind: .senseVoice, language: "en")
        var parakeet = container.settings.asr
        parakeet.select(.parakeet)
        var whisper = container.settings.asr
        whisper.select(.whisperKit)
        func use(_ config: ASRConfig) -> SpeechModelUse? {
            container.speechModelUse { $0.engineID == config.engineID }
        }

        XCTAssertEqual(use(container.settings.asr), .appDefault)
        XCTAssertNil(use(parakeet))

        var summary = container.profiles.profiles.first { $0.id == RefinementProfile.summaryID }!
        summary.speechModel = ProfileSpeechModel(config: parakeet)
        container.profiles.update(summary)
        container.profiles.addAppRule(.family(.terminal), profileID: RefinementProfile.summaryID)
        XCTAssertNil(use(parakeet), "Rules kept while Choose profile by app is off choose nothing")

        container.profiles.setChoosesProfileByApp(true)
        XCTAssertEqual(use(parakeet), .appRule(profile: summary.displayName))
        XCTAssertNil(use(whisper))

        // The chosen profile's own binding is reported as such.
        var clean = container.profiles.profiles.first { $0.id == RefinementProfile.cleanID }!
        clean.speechModel = ProfileSpeechModel(config: whisper)
        container.profiles.update(clean)
        XCTAssertEqual(use(whisper), .chosenProfile)

        container.profiles.setChoosesProfileByApp(false)
        XCTAssertNil(use(parakeet))
    }

    func testAQueuedFileKeepsTheModelItWillUse() throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        let history = try XCTUnwrap(container.history), queue = try XCTUnwrap(container.mediaQueue)
        container.settings.asr = ASRConfig(kind: .senseVoice, language: "en")
        func config(_ kind: ASRProviderKind) -> ASRConfig {
            var config = container.settings.asr
            config.select(kind)
            return config
        }
        func queued(_ kind: ASRProviderKind) -> Bool {
            container.queueUses { $0.engineID == config(kind).engineID }
        }
        var summary = try XCTUnwrap(container.profiles.profiles.first { $0.id == RefinementProfile.summaryID })
        summary.speechModel = ProfileSpeechModel(config: config(.parakeet))
        container.profiles.update(summary)
        try MediaPreview.seedMeetings(history)
        let recording = try XCTUnwrap(try history.meetings(limit: 20, offset: 0, query: "").compactMap(\.asset).first)
        XCTAssertFalse(queued(.parakeet))

        // Nothing suspends between submitting and cancelling, so nothing is decoded.
        queue.start()
        var job = try queue.submit([.recording(id: recording.id, name: "One")],
                                   options: TranscriptionJobOptions(profileID: summary.id))
        XCTAssertTrue(queued(.parakeet), "The job follows its profile's model, not the app default")
        XCTAssertFalse(queued(.senseVoice))
        XCTAssertNil(container.speechModelUse { $0.engineID == config(.parakeet).engineID }, "No dictation uses it")
        try queue.cancel(jobID: job.id)
        XCTAssertFalse(queued(.parakeet), "A finished job needs no model")

        job = try queue.submit([.recording(id: recording.id, name: "One")],
                               options: TranscriptionJobOptions(profileID: summary.id, speechModel: ProfileSpeechModel(config: config(.whisperKit))))
        XCTAssertTrue(queued(.whisperKit), "The job's own model comes first")
        XCTAssertFalse(queued(.parakeet))
        try queue.cancel(jobID: job.id)
    }
}
