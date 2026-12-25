import XCTest
import AVFoundation
@testable import GlyvoxCore

@MainActor
final class MeetingWorkflowTests: XCTestCase {
    private func directory() throws -> URL {
        let root = TestScratch.directory.appendingPathComponent("glyvox-meeting-flow-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func factory(_ speech: SegmentSpeech) -> EngineFactory {
        EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }, transcriberBuilder: { _ in speech })
    }
    private func wait(_ runner: MediaJobRunner, seconds: Double = 10) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while runner.isBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(runner.isBusy, "Job did not finish: \(runner.activity)")
        if runner.isBusy { runner.cancel(); throw MediaError.busy }
    }

    func testSpeakerCountIsOptionalAndOnlyAppliesToLocalDiarization() throws {
        var config = MediaConfiguration()
        XCTAssertNil(config.localSpeakerCount)
        for value in [-1, 0, 13, Int.max] {
            config.expectedSpeakerCount = value
            XCTAssertNil(config.localSpeakerCount)
        }
        for value in [1, 3, 12] {
            config.expectedSpeakerCount = value
            let restored = try JSONDecoder().decode(MediaConfiguration.self, from: JSONEncoder().encode(config))
            XCTAssertEqual(restored.localSpeakerCount, value)
        }
        config.identifySpeakers = false
        XCTAssertNil(config.localSpeakerCount)
        config.identifySpeakers = true
        config.engine = .soniox
        XCTAssertNil(config.localSpeakerCount)
    }

    func testFinalChunkJoinNeedsTimingAndAConsistentLocalVoice() throws {
        let handoff: [SpeakerInterval] = [.init(start: 0, end: 9, speaker: "A"),
            .init(start: 10, end: 25.99, speaker: "B"), .init(start: 24.99, end: 34, speaker: "C")]
        let join = try XCTUnwrap(LocalSpeakerDiarizer.SpeakerBoundary.candidate(in: handoff, duration: 35))
        XCTAssertEqual(join.second, 25)
        let consistent: [SpeakerInterval] = [.init(start: 10, end: 34, speaker: "X")]
        XCTAssertTrue(join.corroborated(handoff, by: consistent))
        XCTAssertFalse(join.corroborated(handoff, by: []))
        XCTAssertFalse(join.corroborated(handoff, by: [
            .init(start: 10, end: 25.5, speaker: "X"), .init(start: 25.5, end: 34, speaker: "Y")]))
        XCTAssertFalse(join.corroborated(handoff + [.init(start: 1, end: 4, speaker: "B")],
                                         by: consistent + [.init(start: 1, end: 4, speaker: "Z")]))
        XCTAssertFalse(join.corroborated(handoff, by: consistent + [.init(start: 28, end: 30, speaker: "Z")]))
        XCTAssertEqual(join.merging(handoff), [handoff[0], .init(start: 10, end: 34, speaker: "B")])
        XCTAssertNil(LocalSpeakerDiarizer.SpeakerBoundary.candidate(in: handoff, duration: 90))
        var separate = handoff
        separate[2].start = 26
        XCTAssertNil(LocalSpeakerDiarizer.SpeakerBoundary.candidate(in: separate, duration: 35))
        separate = handoff + [.init(start: 5, end: 6, speaker: "C")]
        XCTAssertNil(LocalSpeakerDiarizer.SpeakerBoundary.candidate(in: separate, duration: 35))
        var evidence = LocalSpeakerDiarizer.WindowEvidence()
        for _ in 0..<3 {
            evidence.observeBoundary(before: [40, 0, 0], after: [35, 0, 0], active: [100, 0, 0])
        }
        XCTAssertTrue(evidence.isContinuous)
        evidence.observeBoundary(before: [40, 0, 0], after: [0, 35, 0], active: [50, 43, 0])
        XCTAssertFalse(evidence.isContinuous)
    }

    func testOnlyAMovingDuplicateCanRequestAnIndependentThirdPass() throws {
        typealias Boundary = LocalSpeakerDiarizer.SpeakerBoundary
        let audio: [SpeakerInterval] = [.init(start: 0, end: 26, speaker: "A"), .init(start: 25, end: 39, speaker: "B")]
        let original = try XCTUnwrap(Boundary.candidate(in: audio, duration: 39))
        let moved: [SpeakerInterval] = [.init(start: 10, end: 26, speaker: "X"), .init(start: 25, end: 49, speaker: "Y")]
        let duplicate = try XCTUnwrap(original.movingDuplicate(in: moved, duration: 39))
        XCTAssertEqual(duplicate.second, 15)
        let check = Boundary.removingPadding(10, from: moved)
        XCTAssertFalse(original.corroborated(audio, by: check))
        let stable: [SpeakerInterval] = [.init(start: 0, end: 39, speaker: "Z")]
        XCTAssertTrue(original.corroborated(audio, by: stable) && duplicate.corroborated(check, by: stable))
        let actualChange: [SpeakerInterval] = [.init(start: 0, end: 25, speaker: "Z"), .init(start: 25, end: 39, speaker: "Q")]
        XCTAssertFalse(duplicate.corroborated(check, by: actualChange))
        let fixed: [SpeakerInterval] = [.init(start: 10, end: 36, speaker: "X"), .init(start: 35, end: 49, speaker: "Y")]
        XCTAssertNil(original.movingDuplicate(in: fixed, duration: 39))
        XCTAssertNil(original.movingDuplicate(in: [], duration: 39))
        let third: [SpeakerInterval] = [.init(start: 0, end: 3, speaker: "C"),
            .init(start: 3, end: 26, speaker: "A"), audio[1]]
        XCTAssertFalse(original.corroborated(third, by: stable, preservingOthers: true))
        let reference: [SpeakerInterval] = [.init(start: 0, end: 3, speaker: "Q"),
            .init(start: 3, end: 39, speaker: "Z")]
        XCTAssertTrue(original.corroborated(third, by: reference, preservingOthers: true))
        XCTAssertFalse(original.corroborated(third, by: [reference[1]], preservingOthers: true))
        var returning = original
        returning.intervening = "C"
        XCTAssertNil(returning.movingDuplicate(in: moved, duration: 39))
    }

    func testReturningSpeakerNeedsAnEchoAndAnIndependentMiddleSpeaker() throws {
        typealias Boundary = LocalSpeakerDiarizer.SpeakerBoundary
        let first: [SpeakerInterval] = [.init(start: 0, end: 11, speaker: "A"),
            .init(start: 12, end: 24.9, speaker: "B"),
            .init(start: 25.75, end: 25.99, speaker: "A"),
            .init(start: 25.73, end: 35, speaker: "C")]
        let shifted: [SpeakerInterval] = [.init(start: 0.1, end: 11, speaker: "X"),
            .init(start: 12, end: 25, speaker: "Y"), .init(start: 25.7, end: 35, speaker: "X")]
        let join = try XCTUnwrap(Boundary.returning(in: first, duration: 36))
        XCTAssertEqual(join.intervening, "B")
        XCTAssertTrue(join.corroborated(first, by: shifted))
        XCTAssertEqual(join.merging(first), [first[0], first[1], .init(start: 25.73, end: 35, speaker: "A")])
        XCTAssertFalse(join.corroborated(first, by: [.init(start: 0, end: 35, speaker: "X")]))
        XCTAssertFalse(join.corroborated(first, by: first))
        XCTAssertFalse(join.corroborated(first, by: [shifted[0], shifted[2]]))
        XCTAssertNil(Boundary.returning(in: [first[0], first[1], first[3]], duration: 36))
        XCTAssertNil(Boundary.returning(in: first, duration: 59))
        var overlapping = first
        overlapping[2].end = 28
        XCTAssertNil(Boundary.returning(in: overlapping, duration: 36))
        overlapping = first
        overlapping.append(.init(start: 28, end: 29, speaker: "B"))
        XCTAssertNil(Boundary.returning(in: overlapping, duration: 36))
    }

    func testCollapsedClusterRequiresIndependentEvidenceAndSustainedVoices() {
        func warrants(_ seconds: Set<Int>, solo: Int = 30) -> Bool {
            var evidence = LocalSpeakerDiarizer.WindowEvidence()
            for second in 0..<40 {
                let count = seconds.contains(second) ? 60 : 0
                evidence.add(second: second, framesPerWindow: 589, active: [200, count, 0],
                             solo: [140, min(solo, count), 0])
            }
            return evidence.warrantsRecheck
        }
        XCTAssertFalse(warrants([]))
        XCTAssertFalse(warrants(Set(0..<10))) // One burst inside the same overlapping windows.
        XCTAssertFalse(warrants([0, 10, 20, 30])) // Isolated detections.
        XCTAssertFalse(warrants(Set(0..<25), solo: 0))
        XCTAssertTrue(warrants(Set(0..<6).union(20..<26)))
        let first = SpeakerInterval(start: 0, end: 30, speaker: "1")
        XCTAssertFalse(LocalSpeakerDiarizer.hasTwoSustainedSpeakers([first, .init(start: 12, end: 13, speaker: "2")]))
        XCTAssertTrue(LocalSpeakerDiarizer.hasTwoSustainedSpeakers([first, .init(start: 12, end: 16, speaker: "2")]))
    }

    func testShortSpeakerVoteRequiresRepeatedMatchingSwitchesWithinWindows() throws {
        typealias Change = LocalSpeakerDiarizer.BriefChange
        var observations = LocalSpeakerDiarizer.WindowEvidence()
        func vote(_ second: Int, labels: (Int, Int)) {
            let frames = (0..<589).map { frame -> Int in
                let time = Double(second) + Double(frame) * 10 / 589
                return (13..<15).contains(time) ? labels.1 : labels.0
            }
            observations.observeChange(second: second, frames: frames)
            observations.add(second: second, framesPerWindow: 589, active: [460, 118, 0], solo: [460, 118, 0])
        }
        vote(7, labels: (0, 1))
        vote(8, labels: (2, 0))
        XCTAssertNil(observations.briefChange(duration: 45))
        vote(9, labels: (1, 2))
        let change = try XCTUnwrap(observations.briefChange(duration: 45))
        XCTAssertTrue(change.agrees(with: Change(start: 13, end: 15)))
        XCTAssertFalse(change.agrees(with: Change(start: 13, end: nil)))
        XCTAssertFalse(change.agrees(with: Change(start: 13, end: 16)))
        let gap = Array(repeating: -1, count: 100)
        let head = Array(repeating: 0, count: 200)
        let tail = Array(repeating: 1, count: 289)
        XCTAssertNil(Change.detect(second: 0, frames: head + gap + tail))
        XCTAssertNil(Change.detect(second: 0, frames: head + Array(repeating: -2, count: 100) + tail))
        XCTAssertNil(Change.detect(second: 0, frames: head + Array(repeating: 2, count: 100) + tail))
        let mid = Array(repeating: 1, count: 389)
        XCTAssertNotNil(Change.detect(second: 0, frames: head + mid))
        XCTAssertNil(Change.detect(second: 0, frames: mid))
    }

    func testShortChangePreservesAllOriginalGapsAndUncertainAssignments() {
        let change = LocalSpeakerDiarizer.BriefChange(start: 3, end: 6)
        let a = SpeakerInterval(start: 1, end: 4, speaker: "1")
        let b = SpeakerInterval(start: 5, end: 8, speaker: "1")
        let other = SpeakerInterval(start: 6, end: 7, speaker: "2")
        XCTAssertEqual(change.assign(in: [a, b]), [
            .init(start: 1, end: 3, speaker: "1"), .init(start: 3, end: 4, speaker: "2"),
            .init(start: 5, end: 6, speaker: "2"), .init(start: 6, end: 8, speaker: "1")
        ])
        XCTAssertEqual(change.assign(in: [a, b, other]), [a, b, other])
        let unknown = SpeakerInterval(start: 0, end: 1, speaker: SpeakerInterval.unassigned)
        XCTAssertEqual(change.assign(in: [unknown]), [unknown])
    }

    func testVolumeChangeAloneCannotSupportForcedPair() throws {
        var evidence = LocalSpeakerDiarizer.WindowEvidence()
        for t in [10, 11, 12, 24, 25, 26] {
            evidence.add(second: t, framesPerWindow: 589, active: [300, 150, 0], solo: [300, 150, 0])
        }
        XCTAssertTrue(evidence.warrantsRecheck)
        XCTAssertFalse(evidence.supportsPair([.init(start: 0, end: 25, speaker: "1"),
                                              .init(start: 25, end: 45, speaker: "2")]))
        XCTAssertTrue(evidence.supportsPair([.init(start: 0, end: 19, speaker: "1"),
                                             .init(start: 19, end: 29, speaker: "2"),
                                             .init(start: 29, end: 45, speaker: "1")]))
        let samples: [Float] = Array(repeating: 0.01, count: 16_001) + [-1, 0, 1]
        let leveled = try LocalSpeakerDiarizer.balanced(samples)
        XCTAssertEqual(samples.count, leveled.count)
        XCTAssertEqual(leveled[16_002], 0)
        XCTAssertGreaterThan(leveled[0], samples[0])
        XCTAssertTrue(leveled.allSatisfy { abs($0) <= 1 })
        XCTAssertEqual(try LocalSpeakerDiarizer.balanced([]), [])
    }

    func testLevelCheckPreservesExistingLabelsAndRequiresNewSoloEvidence() {
        var votes = LocalSpeakerDiarizer.WindowEvidence()
        let original = [SpeakerInterval(start: 0, end: 50, speaker: "A"),
                        SpeakerInterval(start: 50, end: 55, speaker: "B")]
        let revised = [SpeakerInterval(start: 0, end: 40, speaker: "3"),
                       SpeakerInterval(start: 40, end: 50, speaker: "1"),
                       SpeakerInterval(start: 50, end: 55, speaker: "2")]
        for second in [5, 6, 37, 38] {
            votes.add(second: second, framesPerWindow: 589, active: [300, 100, 0], solo: [300, 100, 0])
        }
        XCTAssertEqual(LocalSpeakerDiarizer.eligibleClusters(original), 2)
        XCTAssertEqual(LocalSpeakerDiarizer.eligibleClusters(revised), 3)
        XCTAssertFalse(votes.corresponds(original, to: revised))
        votes.add(second: 39, framesPerWindow: 589, active: [300, 100, 54], solo: [300, 100, 54])
        XCTAssertTrue(votes.corresponds(original, to: revised))
        var bad = revised
        bad[1].end = 41
        XCTAssertFalse(votes.corresponds(original, to: bad))
        bad[1].end = 50
        bad[0].end = 50
        XCTAssertFalse(votes.corresponds(original, to: bad))
        bad[0].end = 40
        bad[2].start = 60
        bad[2].end = 65
        XCTAssertFalse(votes.corresponds(original, to: bad))
    }

    func testSpeakerCheckRequiresAgreementAcrossShortDurations() throws {
        typealias Window = ShortSpeakerVerification.Window
        func windows(width: Int, changed: Set<Int>) -> [Window] {
            (0...45 - width).map { second in
                let unit: [Float] = changed.contains(second) ? [0, 1] : [1, 0]
                return Window(second: second, width: width, vector: unit)
            }
        }
        let short = windows(width: 2, changed: [19, 20, 21])
        let long = windows(width: 3, changed: [19, 20])
        let change = try XCTUnwrap(ShortSpeakerVerification.detect(in: short + long, duration: 45))
        XCTAssertEqual(change.start, 19)
        XCTAssertEqual(change.end, 23)
        for unreliable in [short, long, short + long.prefix(3),
                           short + windows(width: 3, changed: []),
                           short + windows(width: 3, changed: [8, 9, 19, 20]),
                           long + windows(width: 2, changed: [19, 21]),
                           long + windows(width: 2, changed: Set(15...29))] {
            XCTAssertNil(ShortSpeakerVerification.detect(in: Array(unreliable), duration: 45))
        }
        let end = windows(width: 2, changed: [42, 43]) + windows(width: 3, changed: [41, 42])
        let final = try XCTUnwrap(ShortSpeakerVerification.detect(in: end, duration: 45))
        XCTAssertEqual(final.start, 41)
        XCTAssertNil(final.end)
        let start = windows(width: 2, changed: [0, 1]) + windows(width: 3, changed: [0])
        let first = try XCTUnwrap(ShortSpeakerVerification.detect(in: start, duration: 45))
        XCTAssertEqual(first.start, 0)
        XCTAssertEqual(first.end, 3)
    }

    func testLevelStepsWithoutOverlapDoNotForceTwoVoices() {
        var observations = LocalSpeakerDiarizer.WindowEvidence()
        for t in Array(7...12) + Array(20...25) {
            observations.add(second: t, framesPerWindow: 589, active: [300, 200, 0], solo: [300, 200, 0])
        }
        XCTAssertTrue(observations.warrantsRecheck)
        XCTAssertFalse(observations.supportsForcedPair)
        for t in [13, 14] {
            observations.add(second: t, framesPerWindow: 589, active: [330, 230, 0], solo: [300, 200, 0])
        }
        XCTAssertTrue(observations.supportsForcedPair)
    }

    func testLongHandoffRequiresLocalAgreementAndRetainsOtherSpeakers() throws {
        let original = [SpeakerInterval(start: 0, end: 12, speaker: "A"),
                        SpeakerInterval(start: 12, end: 24, speaker: "B"),
                        SpeakerInterval(start: 24, end: 54, speaker: "C")]
        XCTAssertEqual(LocalSpeakerDiarizer.eligibleClusters(original), 3)
        var evidence = LocalSpeakerDiarizer.WindowEvidence()
        func vote(at second: Int) {
            let labels = (0..<589).map { frame in Double(second) + Double(frame) * 10 / 589 < 36 ? 2 : 0 }
            evidence.observeChange(second: second, frames: labels)
        }
        vote(at: 31)
        XCTAssertTrue(evidence.handoffs(in: original).isEmpty)
        vote(at: 32)
        let join = try XCTUnwrap(evidence.handoffs(in: original).first)
        XCTAssertEqual(join.time, 36, accuracy: 0.02)
        XCTAssertEqual(join.label, "C")
        var retry = [SpeakerInterval(start: 0, end: 12, speaker: "2"),
                     SpeakerInterval(start: 12, end: 24, speaker: "4"),
                     SpeakerInterval(start: 24, end: 36, speaker: "1"),
                     SpeakerInterval(start: 36, end: 54, speaker: "3")]
        XCTAssertTrue(join.corroborated(original, by: retry) { $0 == "1" && $1 == "3" })
        XCTAssertFalse(join.corroborated(original, by: retry) { _, _ in false })
        XCTAssertTrue(evidence.handoffs(in: retry).isEmpty)
        retry[0].end = 10
        XCTAssertFalse(join.corroborated(original, by: retry) { _, _ in true })
        retry[0].end = 12
        retry[2].end = 38
        retry[3].start = 38
        XCTAssertFalse(join.corroborated(original, by: retry) { _, _ in true })
        retry[3].speaker = "1"
        XCTAssertFalse(join.corroborated(original, by: retry) { _, _ in true })
    }

    func testSpeakerIntervalsExcludePaddingAndPreserveOverlap() {
        let clipped = LocalSpeakerDiarizer.validIntervals([
            .init(start: -.infinity, end: 1, speaker: "X"),
            .init(start: -0.2, end: 0.8, speaker: "A"),
            .init(start: 0.3, end: 1.3, speaker: "B"),
            .init(start: 1, end: 2, speaker: "C"),
            .init(start: 0.9, end: 0.1, speaker: "D"),
            .init(start: 0, end: .nan, speaker: "E")
        ], duration: 1)
        XCTAssertEqual(clipped, [.init(start: 0, end: 0.8, speaker: "A"),
                                 .init(start: 0.3, end: 1, speaker: "B")])
    }

    func testMediaConfigurationRetainsLegacyLocalAndWhisperVariantSelections() throws {
        do { // LegacyPayloadAndEveryLocalModelRetainTheirConfiguration
            let old = Data(#"{"engine":"local","whisperModel":"large-v3-v20240930_turbo","language":"zh","identifySpeakers":true}"#.utf8)
            let legacy = try JSONDecoder().decode(MediaConfiguration.self, from: old)
            XCTAssertNil(legacy.localSpeakerCount)
            XCTAssertEqual(legacy.selectedLocalModel, .whisperTurbo)
            XCTAssertEqual(legacy.asr.kind, .whisperKit)
            XCTAssertNoThrow(try legacy.validate())
            for model in MediaConfiguration.LocalModel.allCases.filter({ $0 != .gguf && $0 != .coreML }) {
                let config = MediaConfiguration(language: model == .apple ? "" : model == .haasJa ? "ja" : "en", localModel: model, appleLocale: "en-US")
                XCTAssertNoThrow(try config.validate(), model.title)
                let saved = try JSONDecoder().decode(MediaConfiguration.self, from: JSONEncoder().encode(config))
                XCTAssertEqual(saved, config)
                XCTAssertEqual(saved.asr.kind, model.kind)
                XCTAssertNotNil(SpeechLanguagePolicy.capabilities(for: saved.asr).supportsAutomatic)
            }
            XCTAssertThrowsError(try MediaConfiguration(language: "zh", localModel: .parakeet).validate())
            XCTAssertThrowsError(try MediaConfiguration(language: "", localModel: .cohere).validate())
            XCTAssertEqual(MediaConfiguration(localModel: .qwenSmall).asr.qwen3Model, "aufklarer/Qwen3-ASR-0.6B-MLX-4bit")
            var switched = MediaConfiguration(language: "en", localModel: .qwenSmall)
            switched.selectLocalModel(.apple)
            XCTAssertEqual(switched.language, "")
            XCTAssertEqual(switched.appleLocale, "en-US")
            XCTAssertEqual(switched.asr.effectiveAppleLocale, switched.appleLocale)
            var document = TranscriptDocument(recordingID: "legacy", title: "Legacy", configuration: legacy)
            document.words = [.init(start: 0, end: 1, text: "old")]
            var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as? [String: Any])
            payload.removeValue(forKey: "speakerIntervals")
            let decoded = try JSONDecoder().decode(TranscriptDocument.self, from: JSONSerialization.data(withJSONObject: payload))
            XCTAssertEqual(decoded.words.first?.text, "old")
            XCTAssertNil(decoded.speakerIntervals)
        }

        do { // WhisperSelectionKeepsVariantWordTimingAndSavedJobsDistinct
            var config = MediaConfiguration(language: "zh")
            for model in [MediaConfiguration.LocalModel.whisperLargeV3, .whisperTurboCompressed, .whisperTurbo] {
                config.selectLocalModel(model)
                XCTAssertNoThrow(try config.validate())
                XCTAssertFalse(config.usesSegmentTiming)
                let saved = try JSONDecoder().decode(MediaConfiguration.self, from: JSONEncoder().encode(config))
                XCTAssertEqual(saved.asr.engineID, "whisperkit:\(config.whisperModel)")
                XCTAssertEqual(saved.selectedLocalModel, model)
                XCTAssertEqual(saved.whisperModel, MediaConfiguration.whisperVariant(for: model)?.rawValue)
            }
            XCTAssertThrowsError(try MediaConfiguration(whisperModel: WhisperModelVariant.turbo.rawValue,
                                                      localModel: .whisperLargeV3).validate())
        }
    }

    /// Speech at one level with 0.4 s of silence around each of `pauses`.
    private func speech(frames: Int, pauses: [Double] = []) -> [Float] {
        var samples = [Float](repeating: 0.1, count: frames)
        for pause in pauses {
            let middle = Int(pause * 16_000)
            for index in middle - 3_200..<middle + 3_200 { samples[index] = 0 }
        }
        return samples
    }

    /// AD-392: engines without word times were cut every 25 seconds, also in the middle of a word.
    func testTimedWindowsAreCutAtPausesWithinTheirTurn() async throws {
        struct Case {
            let name: String, frames: Int, pauses: [Double], speakers: [SpeakerInterval], saved: Double
            /// Where windows begin and end, within 0.2 s.
            let cuts: [Double]
            var labels: [String?] = [], overlapping: [Bool] = []
        }
        let second = 16_000
        for test in [
            Case(name: "pauses", frames: 60 * second, pauses: [10, 22, 43], speakers: [], saved: 0, cuts: [0, 22, 43, 60]),
            Case(name: "turns", frames: 55 * second, pauses: [23], speakers: [
                .init(start: 0, end: 40, speaker: "A"), .init(start: 30, end: 31, speaker: "B"), .init(start: 40, end: 55, speaker: "B"),
            ], saved: 0, cuts: [0, 23, 40, 55], labels: ["A", "A", "B"], overlapping: [false, true, false]),
            // Saved by a version that cut every 25 seconds.
            Case(name: "resumed at 25", frames: 60 * second, pauses: [25, 46], speakers: [], saved: 25, cuts: [25, 46, 60]),
            Case(name: "resumed at 50", frames: 70 * second, pauses: [50], speakers: [], saved: 50, cuts: [50, 70]),
        ] {
            let (windows, saved) = try await timedWindows(speech(frames: test.frames, pauses: test.pauses), speakers: test.speakers, saved: test.saved)
            XCTAssertEqual(windows.count, test.cuts.count - 1, test.name)
            for (window, (start, end)) in zip(windows, zip(test.cuts, test.cuts.dropFirst())) {
                XCTAssertEqual(Double(window.lowerBound) / 16_000, start, accuracy: 0.2, test.name)
                XCTAssertEqual(Double(window.upperBound) / 16_000, end, accuracy: 0.2, test.name)
            }
            let words = saved.words.filter { $0.start >= test.saved }
            XCTAssertEqual(words.map(\.start), windows.map { Double($0.lowerBound) / 16_000 }, test.name)
            if !test.labels.isEmpty {
                XCTAssertEqual(words.map(\.speaker), test.labels, test.name)
                XCTAssertEqual(words.map(\.overlapping), test.overlapping, test.name)
                XCTAssertEqual(windows[1].upperBound, 40 * second, "A turn ends where the next speaker begins")
            }
        }
    }

    /// Without a pause to cut at, every frame is still heard once and no window is too long or too short.
    func testTimedWindowsWithoutPausesHearEveryFrameOnce() async throws {
        for frames in [8_000, 400_000, 400_001, 416_000, 496_000, 496_001, 1_200_001] {
            for speakers in [[], [SpeakerInterval(start: 0, end: Double(frames) / 16_000, speaker: "A")]] {
                let (windows, saved) = try await timedWindows(speech(frames: frames), speakers: speakers)
                XCTAssertEqual(windows.first?.lowerBound, 0)
                XCTAssertEqual(windows.last?.upperBound, frames)
                for (one, next) in zip(windows, windows.dropFirst()) { XCTAssertEqual(one.upperBound, next.lowerBound) }
                XCTAssertTrue(windows.allSatisfy { $0.count <= 400_000 && $0.count >= min(frames, 16_000) }, "\(frames): \(windows)")
                XCTAssertEqual(saved.completedSeconds, Double(frames) / 16_000, accuracy: 1e-9)
            }
        }
    }

    /// Runs a timed transcription with a fake engine and returns the frames of every window it heard.
    private func timedWindows(_ samples: [Float], speakers: [SpeakerInterval], saved: Double = 0) async throws -> ([Range<Int>], TranscriptDocument) {
        let root = try directory(), history = try HistoryStore(directory: root)
        let asset = try history.saveRecording(samples: samples, source: .meeting)
        var document = try history.createDocument(asset: asset, title: "Windows",
            configuration: .init(language: "en", identifySpeakers: !speakers.isEmpty, localModel: .parakeet))
        if saved > 0 {
            document.stage = .paused; document.completedSeconds = saved
            document.words = stride(from: 0, to: saved, by: 25).map { .init(start: $0, end: $0 + 25, text: "Saved ", timing: .segment) }
            document.rebuildTurns()
            document = try history.updateDocument(document)
        }
        let heard = Locked<[Range<Int>]>([])
        let runner = MediaJobRunner(history: history, directory: root, factory: factory(SegmentSpeech()), credentialReader: { _ in nil },
            windowDecoder: { samples, offset, _ in
                let start = Int((offset * 16_000).rounded())
                heard.withLock { $0.append(start..<start + samples.count) }
                return [.init(start: offset, end: offset + Double(samples.count) / 16_000, text: "words ", timing: .segment)]
            }, speakerDecoder: { _, _ in speakers })
        runner.resume(id: document.id)
        try await wait(runner)
        let result = try XCTUnwrap(history.document(id: document.id))
        XCTAssertEqual(result.stage, .completed, runner.issue ?? "")
        XCTAssertEqual(result.words.filter { $0.text.contains("Saved") }.count, Int(saved / 25))
        try history.close()
        return (heard.value, result)
    }

    func testOverlapWarningFollowsOnlyTheAffectedDecodeWindows() {
        let main = SpeakerInterval(start: 0, end: 60, speaker: "A")
        for (start, end, expected) in [
            (23.0, 25.0, [true, false, false]),
            (25.0, 29.0, [false, true, false]),
            (49.9, 50.1, [false, true, true]),
            (57.0, 58.0, [false, false, true])
        ] {
            let turns = MediaSegmentPlan.speechTurns(duration: 60, speakers: [
                main, .init(start: start, end: end, speaker: "B")
            ])
            XCTAssertEqual(turns.map(\.speaker), ["A"])
            XCTAssertEqual(turns.map(\.start), [0])
            XCTAssertEqual(turns.map(\.end), [60])
            XCTAssertEqual([0..<25, 25..<50, 50..<60].map { turns[0].overlaps(in: $0.lowerBound * 16_000..<$0.upperBound * 16_000) }, expected)
        }
        let joined = MediaSegmentPlan.speechTurns(duration: 25.2, speakers: [
            .init(start: 0, end: 14, speaker: "A"), .init(start: 14.4, end: 25.2, speaker: "A"),
            .init(start: 14.4, end: 14.6, speaker: "B")
        ])
        XCTAssertEqual(joined.map(\.end), [25.2])
        XCTAssertEqual([0..<201_600, 201_600..<403_200].map(joined[0].overlaps(in:)), [false, true])
    }

    /// Segment plans cover quick turns, overlap, gaps and the final frame exactly once;
    /// speech turns keep context, short turns and unknown activity.
    func testSegmentPlansAndSpeechTurnsCoverEveryFrameOnceWithContext() {
        do { // SegmentPlanCoversQuickTurnsOverlapGapsAndFinalFrameExactlyOnce
            let duration = 61 + 1.0 / 16_000
            let plan = MediaSegmentPlan.make(duration: duration, speakers: [
                .init(start: -.infinity, end: 2, speaker: "bad"),
                .init(start: 2, end: .nan, speaker: "bad"),
                .init(start: -1, end: 0.4, speaker: "A"),
                .init(start: 0.4, end: 0.9, speaker: "B"),
                .init(start: 0.9, end: 2, speaker: "A"),
                .init(start: 1.5, end: 3, speaker: "B"),
                .init(start: 5, end: 90, speaker: "A")])
            XCTAssertEqual(plan.first?.startFrame, 0)
            XCTAssertEqual(plan.last?.endFrame, 976_001)
            XCTAssertEqual(plan.map { $0.endFrame - $0.startFrame }.reduce(0, +), 976_001)
            for (left, right) in zip(plan, plan.dropFirst()) { XCTAssertEqual(left.endFrame, right.startFrame) }
            XCTAssertTrue(plan.allSatisfy { $0.endFrame > $0.startFrame })
            XCTAssertEqual(plan.prefix(3).map(\.speaker), ["A", "B", "A"])
            XCTAssertTrue(plan.contains { $0.start == 1.5 && $0.end == 2 && $0.overlapping && $0.speaker == nil })
            XCTAssertTrue(plan.contains { $0.start == 3 && $0.end == 5 && !$0.overlapping && $0.speaker == nil })
            XCTAssertEqual(MediaSegmentPlan.make(duration: 1, speakers: []).first?.speaker, nil)
        }

        do { // SpeechTurnsPreserveContextShortTurnsAndUnknownActivity
            let turns = MediaSegmentPlan.speechTurns(duration: 12, speakers: [
                .init(start: 2, end: 5, speaker: "A"),
                .init(start: 2.1, end: 2.117, speaker: "B"),
                .init(start: 2.4, end: 2.55, speaker: "B"),
                .init(start: 5.2, end: 6, speaker: "A"),
                .init(start: 6.1, end: 6.2, speaker: "B"),
                .init(start: 6.3, end: 7, speaker: "A"),
                .init(start: 9, end: 10, speaker: SpeakerInterval.unassigned)])
            XCTAssertEqual(turns.map(\.speaker), ["A", "B", "A", SpeakerInterval.unassigned])
            XCTAssertEqual(turns.map(\.start), [2, 6.1, 6.3, 9])
            XCTAssertEqual(turns.map(\.end), [6, 6.2, 7, 10])
            XCTAssertTrue(turns[0].overlapping)
            XCTAssertFalse(turns[1].overlapping)
        }
    }

    func testFactoryMediaWindowsUseSegmentBoundsNeverPrepareImplicitlyOrInventText() async throws {
        do { // ActualFactoryRoutesAllAddedLocalEnginesWithHonestSegmentBounds
            for model in MediaConfiguration.LocalModel.allCases where model.kind != .whisperKit {
                let config = MediaConfiguration(language: model == .apple ? "" : model == .haasJa ? "ja" : "en", localModel: model, appleLocale: "en-US")
                let speech = SegmentSpeech(ready: true)
                let engine = factory(speech)
                let words = try await engine.transcribeMediaWindow(Array(repeating: 0.1, count: 8_000), offset: 12.25, config: config.asr).words
                XCTAssertEqual(words.count, 1, model.title)
                XCTAssertEqual(words.first?.start, 12.25)
                XCTAssertEqual(words.first?.end, 12.75)
                XCTAssertEqual(words.first?.timing, .segment)
                XCTAssertEqual(words.first?.text, "segment1")
                await engine.unloadAll()
            }
        }

        do { // AppleMissingAssetsFailBeforeImplicitPreparation
            let speech = SegmentSpeech(ready: false)
            do {
                _ = try await factory(speech).transcribeMediaWindow([0.1], offset: 0, config: .init(kind: .apple, appleLocale: "en-US"))
                XCTFail("Missing Apple assets must require explicit installation")
            } catch TranscriberError.modelNotDownloaded { }
            let prepared = await speech.prepares
            XCTAssertEqual(prepared, 0)
        }

        do { // AppleSpeechInstallsItsLanguageOnlyWhenAsked
            let speech = SegmentSpeech(ready: false)
            let engine = factory(speech), apple = ASRConfig(kind: .apple, appleLocale: "en-US")
            for attempt in [{ _ = try await engine.transcribe([0.1], hints: .init(), config: apple) },
                            { try await engine.prepare(apple) }] as [() async throws -> Void] {
                do {
                    try await attempt()
                    XCTFail("A language must not be downloaded unasked")
                } catch TranscriberError.modelNotDownloaded { }
            }
            let before = await speech.prepares
            XCTAssertEqual(before, 0)
            try await engine.prepare(apple, installsLanguage: true)
            let after = await speech.prepares
            XCTAssertEqual(after, 1)
            let text = try await engine.transcribe([0.1], hints: .init(), config: apple).text
            XCTAssertEqual(text, "segment1")

            let retried = SegmentSpeech(ready: false)
            _ = try await factory(retried).transcribe([0.1], hints: .init(), config: apple, installsLanguage: true)
            let forRetry = await retried.prepares
            XCTAssertEqual(forRetry, 1)
        }

        do { // SilentMediaDoesNotInventTextButQuietSpeechStillRuns
            let speech = SegmentSpeech(ready: false)
            let engine = factory(speech)
            let empty = try await engine.transcribeMediaWindow([0, -0.0], offset: 0, config: .init(kind: .qwen3)).words
            XCTAssertTrue(empty.isEmpty)
            let prepared = await speech.prepares
            XCTAssertEqual(prepared, 0)
            let quiet = try await engine.transcribeMediaWindow([0.00000001], offset: 0, config: .init(kind: .qwen3)).words
            XCTAssertEqual(quiet.count, 1)
        }
    }

    func testResumeFromCheckpointSkipsGapsKeepsShortSpeechAndFinalFrameWithoutRediarizing() async throws {
        do { // SpeechTurnResumeSkipsGapsButKeepsShortAndUnassignedSpeech
            let root = try directory(), history = try HistoryStore(directory: root)
            let asset = try history.saveRecording(samples: speech(frames: 40 * 16_000, pauses: [24]), source: .meeting)
            let document = try history.createDocument(asset: asset, title: "Gaps", configuration: .init(language: "en", localModel: .parakeet))
            let speech = SegmentSpeech(pauseAfterFirst: true)
            let first = MediaJobRunner(history: history, directory: root, factory: factory(speech), credentialReader: { _ in nil },
                speakerDecoder: { _, _ in [.init(start: 2, end: 32, speaker: "A"),
                    .init(start: 35, end: 35.1, speaker: "B"),
                    .init(start: 35.2, end: 36, speaker: SpeakerInterval.unassigned)] })
            first.resume(id: document.id)
            try await waitUntil("the second segment starts") { await speech.calls >= 2 }
            first.cancel(); try await wait(first)
            let cut = try XCTUnwrap(first.document?.completedSeconds)
            XCTAssertEqual(cut, 24, accuracy: 0.2)
            let second = MediaJobRunner(history: history, directory: root, factory: factory(SegmentSpeech()), credentialReader: { _ in nil },
                speakerDecoder: { _, _ in XCTFail("Reuse persisted activity"); return [] })
            second.resume(id: document.id); try await wait(second)
            let final = try XCTUnwrap(second.document)
            XCTAssertEqual(final.stage, .completed)
            XCTAssertEqual(final.completedSeconds, 40)
            XCTAssertEqual(final.words.map(\.start), [2, cut, 35, 35.2])
            XCTAssertEqual(final.words.map(\.end), [cut, 32, 35.1, 36])
            XCTAssertEqual(final.words.map(\.speaker), ["A", "A", "B", nil])
        }

        do { // SegmentCheckpointResumesWithoutRediarizingOrLosingFinalFrame
            let root = try directory(), history = try HistoryStore(directory: root)
            let frames = 61 * 16_000 + 1
            let asset = try history.saveRecording(samples: Array(repeating: 0.1, count: frames), source: .meeting)
            let document = try history.createDocument(asset: asset, title: "Resume", configuration: .init(language: "en", localModel: .parakeet))
            let speech = SegmentSpeech(pauseAfterFirst: true)
            let first = MediaJobRunner(history: history, directory: root, factory: factory(speech), credentialReader: { _ in nil },
                speakerDecoder: { _, duration in [.init(start: 0, end: duration, speaker: "A")] })
            first.resume(id: document.id)
            try await waitUntil("the second segment starts") { await speech.calls >= 2 }
            first.cancel(); try await wait(first)
            let checkpoint = try XCTUnwrap(history.document(id: document.id))
            XCTAssertTrue((19...25).contains(checkpoint.completedSeconds))
            XCTAssertEqual(checkpoint.words.count, 1)
            XCTAssertEqual(checkpoint.stage, .paused)
            XCTAssertTrue(checkpoint.diarizationComplete)
            XCTAssertNotNil(checkpoint.speakerIntervals)
            try history.close()
            let reopened = try HistoryStore(directory: root)
            let second = MediaJobRunner(history: reopened, directory: root, factory: factory(SegmentSpeech()), credentialReader: { _ in nil },
                speakerDecoder: { _, _ in XCTFail("Saved speaker identities must be reused"); return [] })
            second.resume(id: document.id); try await wait(second)
            let final = try XCTUnwrap(reopened.document(id: document.id))
            XCTAssertEqual(final.stage, .completed)
            XCTAssertEqual(final.words.count, 3)
            XCTAssertEqual(final.completedSeconds, Double(frames) / 16_000, accuracy: 1e-9)
            XCTAssertEqual(final.words.map(\.speaker), ["A", "A", "A"])
            XCTAssertTrue(final.words.allSatisfy { $0.timing == .segment })
            for pair in zip(final.words, final.words.dropFirst()) { XCTAssertEqual(pair.0.end, pair.1.start, accuracy: 1e-9) }
            let json = String(decoding: try TranscriptExport.data(final, format: .json), as: UTF8.self)
            XCTAssertTrue(json.contains("\"timing\" : \"segment\""))
            XCTAssertTrue(String(decoding: try TranscriptExport.data(final, format: .vtt), as: UTF8.self).hasPrefix("WEBVTT"))
        }
    }

    func testReconciliationSeparatesOverlapFromAChangeOfSpeaker() {
        let intervals: [SpeakerInterval] = [
            .init(start: 0, end: 4, speaker: SpeakerInterval.unassigned),
            .init(start: 0, end: 0.4, speaker: "A"),
            .init(start: 0, end: 0.4, speaker: "A"),
            .init(start: 0.4, end: 1, speaker: "B"),
            .init(start: 2, end: 3, speaker: "A"),
            .init(start: 2.2, end: 3, speaker: "B")
        ]
        let words = SpeakerReconciliation.align([
            .init(start: 2, end: 3, text: "second"),
            .init(start: 0, end: 1, text: "first"),
            .init(start: 3, end: 4, text: "unknown")
        ], speakers: intervals)
        XCTAssertEqual(words.map(\.speaker), ["A", "B", nil])
        XCTAssertEqual(words.map(\.overlapping), [true, false, false])
        let turns = MediaSegmentPlan.speechTurns(duration: 4, speakers: intervals)
        XCTAssertEqual(turns.prefix(2).map(\.speaker), ["A", "B"])
        XCTAssertFalse(turns[0].overlapping)
        XCTAssertEqual(turns.last?.speaker, SpeakerInterval.unassigned)
    }

    func testWordTimingRetriesMissingSpeakerLabelsWithoutRepeatingSpeechRecognition() async throws {
        let root = try directory(), history = try HistoryStore(directory: root)
        let asset = try history.saveRecording(samples: Array(repeating: 0.1, count: 32_000), source: .meeting)
        var configuration = MediaConfiguration()
        configuration.expectedSpeakerCount = 2
        let first = MediaJobRunner(history: history, directory: root, factory: factory(SegmentSpeech()),
            credentialReader: { _ in nil }, windowDecoder: { _, _, _ in
                [.init(start: 0, end: 1, text: "one"), .init(start: 1, end: 2, text: " two")]
            }, speakerDecoder: { _, _ in [.init(start: 0, end: 2, speaker: SpeakerInterval.unassigned)] })
        first.transcribeRecording(asset, configuration: configuration)
        try await wait(first)
        var failed = try XCTUnwrap(first.document)
        XCTAssertEqual(failed.stage, .failed)
        XCTAssertTrue(failed.transcriptionComplete)
        XCTAssertEqual(failed.originalText, "one two")
        failed.diarizationComplete = true
        failed.speakerIntervals = [.init(start: 2, end: 8, speaker: "stale")]
        try history.updateDocument(failed)
        let retry = MediaJobRunner(history: history, directory: root, factory: factory(SegmentSpeech()),
            credentialReader: { _ in nil }, windowDecoder: { _, _, _ in XCTFail("Reused text"); return [] },
            speakerDecoder: { _, _ in [.init(start: 0, end: 1, speaker: "A"), .init(start: 1, end: 2, speaker: "B")] })
        retry.resume(id: failed.id)
        try await wait(retry)
        let result = try XCTUnwrap(history.document(id: failed.id))
        XCTAssertEqual(result.stage, .completed)
        XCTAssertEqual(result.configuration.localSpeakerCount, 2)
        XCTAssertEqual(result.turns.map(\.speaker), ["A", "B"])
        XCTAssertEqual(result.originalText, "one two")
    }

    func testResumeRetriesEmptySpeakerDetectionAndPreservesOverlappingVoices() async throws {
        let root = try directory(), history = try HistoryStore(directory: root)
        let asset = try history.saveRecording(samples: Array(repeating: 0.1, count: 32_000), source: .meeting)
        let first = MediaJobRunner(history: history, directory: root, factory: factory(SegmentSpeech()),
                                   credentialReader: { _ in nil }, speakerDecoder: { _, _ in [] })
        first.transcribeRecording(asset, configuration: .init(language: "en", localModel: .qwenSmall))
        try await wait(first)
        var failed = try XCTUnwrap(first.document)
        XCTAssertEqual(failed.stage, .failed)
        XCTAssertFalse(failed.diarizationComplete)
        // Recreate the invalid checkpoint saved by versions before 0.30.
        failed.speakerIntervals = []
        failed.diarizationComplete = true
        try history.updateDocument(failed)
        let retry = MediaJobRunner(history: history, directory: root, factory: factory(SegmentSpeech()),
                                   credentialReader: { _ in nil }, speakerDecoder: { _, _ in
            [.init(start: 0, end: 2, speaker: "A"), .init(start: 0.2, end: 1.2, speaker: "B")]
        })
        retry.resume(id: failed.id)
        try await wait(retry)
        let saved = try XCTUnwrap(history.document(id: failed.id))
        XCTAssertEqual(saved.stage, .completed)
        XCTAssertEqual(saved.editableSpeakerIDs, ["A", "B"])
        XCTAssertFalse(saved.words.isEmpty)
        XCTAssertTrue(saved.words.allSatisfy { $0.overlapping && $0.speaker == "A" })
    }

    func testEmptyOrFailedDiarizationOffersRecoveryWithoutSpeakers() async throws {
        do { // EmptySpeakerActivityOffersRecoveryInsteadOfFalseEmptySuccess
            let root = try directory(), history = try HistoryStore(directory: root)
            let asset = try history.saveRecording(samples: Array(repeating: 0.1, count: 16_000), source: .meeting)
            let runner = MediaJobRunner(history: history, directory: root, factory: factory(SegmentSpeech()), credentialReader: { _ in nil },
                speakerDecoder: { _, _ in [] })
            runner.transcribeRecording(asset, configuration: .init(language: "en", localModel: .qwenSmall)); try await wait(runner)
            XCTAssertEqual(runner.document?.stage, .failed)
            XCTAssertTrue(runner.document?.issue?.contains("Without Speakers") == true)
            let id = try XCTUnwrap(runner.document?.id)
            runner.resume(id: id, withoutSpeakers: true); try await wait(runner)
            XCTAssertEqual(runner.document?.stage, .completed)
            XCTAssertFalse(runner.document?.words.isEmpty ?? true)
        }

        do { // DiarizationFirstFailureHasReachableRecoveryWithoutSpeakers
            let root = try directory(), history = try HistoryStore(directory: root)
            let asset = try history.saveRecording(samples: Array(repeating: 0.1, count: 32_000), source: .meeting)
            let document = try history.createDocument(asset: asset, title: "Recovery", configuration: .init(language: "en", localModel: .cohere))
            let speech = SegmentSpeech()
            let runner = MediaJobRunner(history: history, directory: root, factory: factory(speech), credentialReader: { _ in nil },
                speakerDecoder: { _, _ in throw MediaError.insufficientMemory })
            runner.resume(id: document.id); try await wait(runner)
            XCTAssertEqual(runner.document?.stage, .failed)
            XCTAssertEqual(runner.document?.words.count, 0)
            runner.resume(id: document.id, withoutSpeakers: true); try await wait(runner)
            XCTAssertEqual(runner.document?.stage, .completed)
            XCTAssertEqual(runner.document?.configuration.selectedLocalModel, .cohere)
            XCTAssertFalse(runner.document?.configuration.identifySpeakers ?? true)
            XCTAssertNil(runner.document?.words.first?.speaker)
            XCTAssertFalse(runner.document?.words.isEmpty ?? true)
        }
    }

    func testLibraryKeepsRecordingsVersionsAndChosenTitlesAcrossReopenAndAudioRemoval() async throws {
        do { // EveryOlderRecordingAndAllVersionsSurviveReopenAndAudioRemoval
            let root = try directory()
            let initial = try HistoryStore(directory: root)
            var assets: [RecordingAsset] = []
            for index in 0..<3 {
                assets.append(try initial.saveRecording(samples: Array(repeating: 0.1, count: 16_000), source: .meeting,
                    createdAt: Date(timeIntervalSince1970: Double(100 + index))))
            }
            _ = try initial.saveRecording(samples: [0], source: .dictation)
            XCTAssertEqual(try initial.meetings().count, 3)
            XCTAssertEqual(try initial.recordings(source: .dictation).entries.count, 1)
            try initial.close()
            let reopened = try HistoryStore(directory: root)
            for asset in assets {
                let runner = MediaJobRunner(history: reopened, directory: root, factory: factory(SegmentSpeech()), credentialReader: { _ in nil },
                    speakerDecoder: { _, _ in [.init(start: 0, end: 1, speaker: "1")] })
                runner.transcribeRecording(asset, configuration: .init(language: "en", localModel: .qwenSmall))
                try await wait(runner)
                XCTAssertEqual(runner.document?.recordingID, asset.id)
                XCTAssertEqual(runner.document?.stage, .completed)
                XCTAssertEqual(runner.document?.turns.first?.speaker, "1")
                XCTAssertEqual(runner.document?.title, "Recording")
            }
            let extra = try reopened.createDocument(asset: assets[0], title: "Second version", configuration: .init())
            let entry = try XCTUnwrap(reopened.meetings().first { $0.asset?.id == assets[0].id })
            XCTAssertEqual(entry.documents.count, 2)
            XCTAssertTrue(entry.documents.contains { $0.id == extra.id })
            XCTAssertEqual(try reopened.meetings(query: "Second version").first?.documents.count, 2)
            let ids = try reopened.meetings(limit: 1).map(\.id) + reopened.meetings(limit: 2, offset: 1).map(\.id)
            XCTAssertEqual(Set(ids).count, 3)
            try reopened.deleteRecording(id: assets[0].id)
            let orphaned = try reopened.meetings().filter { $0.asset == nil }
            XCTAssertEqual(orphaned.count, 2)
            XCTAssertTrue(orphaned.allSatisfy { !$0.audioAvailable && $0.documents.count == 1 })
            try reopened.deleteHistoryKeepingAudio()
            XCTAssertEqual(try reopened.meetings().count, 2)
            XCTAssertTrue(try reopened.meetings().allSatisfy { $0.documents.isEmpty && $0.audioAvailable })
        }

        do { // LibraryTitleDropsGeneratedDateButKeepsChosenTitles
            let history = try HistoryStore(directory: try directory())
            let meeting = try history.saveRecording(samples: [0.1], source: .meeting, createdAt: Date(timeIntervalSince1970: 100))
            let imported = try history.saveRecording(samples: [0.1], source: .imported, createdAt: Date(timeIntervalSince1970: 200))
            func title(_ asset: RecordingAsset) throws -> String? { try history.meetings().first { $0.asset?.id == asset.id }?.title }
            XCTAssertEqual(try title(meeting), "Recording")
            XCTAssertEqual(try title(imported), "Imported Recording")
            _ = try history.createDocument(asset: meeting, title: "Recording · Oct 8, 2026 at 01:36", configuration: .init())
            XCTAssertEqual(try title(meeting), "Recording")
            _ = try history.createDocument(asset: imported, title: "Weekly sync", configuration: .init())
            XCTAssertEqual(try title(imported), "Weekly sync")
        }

        do { // NamedRecordingKeepsItsTitleUntilTextIsRemoved
            let root = try directory()
            let history = try HistoryStore(directory: root)
            let asset = try history.saveRecording(samples: Array(repeating: 0.1, count: 16_000), source: .meeting)
            XCTAssertNil(try history.renameRecording(id: asset.id, title: "  ").title)
            let named = try history.renameRecording(id: asset.id, title: " Design v1.5 / notes ")
            XCTAssertEqual(named.title, "Design v1.5 / notes")
            XCTAssertEqual(try history.meetings(query: "v1.5").first?.title, "Design v1.5 / notes")
            XCTAssertThrowsError(try history.renameRecording(id: UUID().uuidString, title: "Lost"))
            let runner = MediaJobRunner(history: history, directory: root, factory: factory(SegmentSpeech()), credentialReader: { _ in nil },
                speakerDecoder: { _, _ in [.init(start: 0, end: 1, speaker: "1")] })
            runner.transcribeRecording(named, configuration: .init(language: "en", localModel: .qwenSmall))
            try await wait(runner)
            XCTAssertEqual(runner.document?.title, "Design v1.5 / notes")
            try history.deleteHistoryKeepingAudio()
            XCTAssertEqual(try history.meetings().first?.title, "Recording")
        }
    }

    /// Read-only existing model files + recorded fixture; no playback, capture, downloads or provider calls.
    func testInstalledExpandedModelsAndSpeakerDetection() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let fixture = env["GLYVOX_MEETING_FIXTURE"], let modelNames = env["GLYVOX_MEETING_MODELS"] else {
            throw XCTSkip("Opt-in existing local models and recorded fixture")
        }
        let root = try directory(), history = try HistoryStore(directory: root)
        let asset = try history.importRecording(from: URL(fileURLWithPath: fixture))
        XCTAssertGreaterThan(asset.duration, 25)
        for name in modelNames.split(separator: ",") {
            let model = try XCTUnwrap(MediaConfiguration.LocalModel(rawValue: String(name)))
            let config = MediaConfiguration(language: model == .parakeet || model == .cohere ? "en" : "", localModel: model)
            XCTAssertTrue(LocalModels.isInstalled(config.asr), model.title)
            XCTAssertTrue(LocalSpeakerDiarizer.isInstalled)
            let engine = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
            let runner = MediaJobRunner(history: history, directory: root, factory: engine, credentialReader: { _ in nil })
            runner.transcribeRecording(asset, configuration: config)
            try await wait(runner, seconds: 240)
            let result = try XCTUnwrap(runner.document)
            if let output = env["GLYVOX_MEETING_EVIDENCE"] {
                let directory = URL(fileURLWithPath: output, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(result).write(to: directory.appendingPathComponent(model.rawValue + ".json"))
            }
            XCTAssertEqual(result.stage, .completed, result.issue ?? model.title)
            XCTAssertFalse(result.words.isEmpty)
            XCTAssertTrue(result.words.contains { $0.speaker != nil })
            XCTAssertTrue(result.words.contains { $0.end > 25 && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "Speech after 25 seconds was lost")
            if let minimum = env["GLYVOX_MEETING_MIN_SPEAKERS"].flatMap(Int.init) {
                XCTAssertGreaterThanOrEqual(Set(result.words.compactMap(\.speaker)).count, minimum)
                for phrase in ["diane", "chicago", "new jersey"] {
                    XCTAssertTrue(result.text.lowercased().contains(phrase), "Missing fixture phrase: \(phrase) (\(model.title))")
                }
                XCTAssertFalse(result.text.lowercased().contains("the most common form"))
                XCTAssertNil(result.text.range(of: #"(.)\1{10,}"#, options: .regularExpression))
                XCTAssertTrue(result.words.allSatisfy { $0.end - $0.start >= 0.25 }, "Overlaps fragmented speech context")
            }
            XCTAssertEqual(result.recordingID, asset.id)
            XCTAssertTrue(result.words.allSatisfy { $0.end <= asset.duration + 0.001 && $0.start >= 0 })
            print("MEETING_NATIVE model=\(model.rawValue) duration=\(asset.duration) speakers=\(Set(result.words.compactMap(\.speaker)).count) segments=\(result.words.count) text=\(result.text)")
            await engine.unloadAll()
        }
    }
}

private actor SegmentSpeech: Transcriber {
    nonisolated let id = "fixture:local-segment"
    private var ready: Bool
    let pauseAfterFirst: Bool
    private(set) var calls = 0
    private(set) var prepares = 0
    init(ready: Bool = true, pauseAfterFirst: Bool = false) { self.ready = ready; self.pauseAfterFirst = pauseAfterFirst }
    func isReady() -> Bool { ready }
    func prepare() { prepares += 1; ready = true }
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        calls += 1
        if pauseAfterFirst && calls > 1 { try await Task.sleep(for: .seconds(30)) }
        return Transcript(text: "segment\(calls)", engine: id, latencyMs: 0)
    }
    func unload() { ready = false }
}
