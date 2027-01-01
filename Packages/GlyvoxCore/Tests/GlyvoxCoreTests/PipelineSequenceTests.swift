#if os(macOS)
import XCTest
@testable import GlyvoxCore

/// AD-316: runs random orders of what people, apps and services do through the production
/// pipeline and checks after every step what must always hold (`SequenceViolation.Rule`).
///
/// A failure prints its seed and the shortest sequence that still breaks the same rule. Paste
/// that sequence into a test below to keep it. `GLYVOX_LONG_TESTS=1` runs many more seeds;
/// `GLYVOX_SEQUENCE_SEEDS=<first>-<last>` runs exactly those.
@MainActor
final class PipelineSequenceTests: XCTestCase {
    func testRandomSequencesKeepTheirPromises() async throws {
        let seeds: ClosedRange<UInt64>
        if let range = ProcessInfo.processInfo.environment["GLYVOX_SEQUENCE_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }),
           let first = range.first, let last = range.last, first <= last {
            seeds = first...last
        } else {
            seeds = 1...(LongTests.enabled ? 2_000 : 160)
        }
        (Self.reached, Self.acted) = ([:], [:])
        let failures = await Self.failures(seeds: seeds)
        let (reached, acted) = (Self.reached, Self.acted)
        let report = PipelineSequenceWorld.Situation.allCases.map { "\($0.rawValue) \(reached[$0, default: 0])" }.joined(separator: ", ")
        XCTContext.runActivity(named: "\(seeds.count) sequences reached: \(report)") { _ in }
        let steps = SequenceStep.Kind.allCases.map { "\($0.rawValue) \(acted[$0, default: 0])" }.joined(separator: ", ")
        XCTContext.runActivity(named: "Steps that had an effect: \(steps)") { _ in }
        if seeds.count >= 160 {
            // The short run cannot do everything, but it always reaches these brief moments.
            let isLong = seeds.count >= 1_000
            let situations: [PipelineSequenceWorld.Situation] = isLong ? .init(PipelineSequenceWorld.Situation.allCases)
                : [.escTapped, .escHeldRecording, .escHeldRecognizing, .ignoredPress, .ignoredInGrace, .unsavedAndNowhereElse, .cancelledSend, .cancelledWaiting, .cancelledRefining, .cancelledComparing, .leftRecording, .quitRecognizing, .quitRefining, .quitDelivering,
                   .switchedWhileReading, .copiedWhileReading, .pastedAfterCheck, .refusedAfterCheck,
                   .lostCopy, .copyAnswered, .cancelledReading]
            let missing = situations.filter { reached[$0] == nil }.map(\.rawValue)
                + (isLong ? SequenceStep.Kind.allCases.filter { acted[$0] == nil }.map(\.rawValue) : [])
            XCTAssertTrue(missing.isEmpty, "Never happened: \(missing.joined(separator: ", "))")
        }
        // One report per rule: the same fault breaks many seeds.
        for (rule, found) in Dictionary(grouping: failures, by: \.violation.rule).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            var report = ["\(rule.rawValue): \(found.count) of \(seeds.count) seeds, such as \(found.prefix(8).map { String($0.seed) }.joined(separator: ", "))"]
            for failure in found.sorted(by: { $0.steps.count < $1.steps.count }).prefix(4) {
                let shortest = await Self.shorten(failure)
                report.append("Seed \(shortest.seed): [\(shortest.steps.map(\.description).joined(separator: ", "))]\n  \(shortest.violation.detail)")
            }
            XCTFail(report.joined(separator: "\n"))
        }
    }

    /// Neighbouring seeds once shared all but one of their numbers, so many seeds tried little.
    func testSeedsShareNoNumbers() {
        let numbers = (1...2_000 as ClosedRange<UInt64>).flatMap { seed in
            var random = SequenceGenerator(seed: seed)
            return (0..<64).map { _ in random.next() }
        }
        XCTAssertEqual(Set(numbers).count, numbers.count)
    }

    // MARK: - Sequences that broke a rule

    /// Letting go again while the destination is still being found threw the words away.
    func testASecondReleaseWhileStartingKeepsTheWords() async {
        let steps: [SequenceStep] = [.leave, .press, .wait(0.5), .release, .press, .release, .arrive(1), .wait(0.4), .speech(.words)]
        await assertHolds(steps)
        await assertPastes(1, after: steps, into: 1)
        // A tap, the toggle's second press and Esc still cancel.
        await assertPastes(0, after: [.leave, .press, .wait(0.1), .release, .arrive(1), .wait(1), .speech(.words)])
        await assertPastes(0, after: [.leave, .toggle, .wait(0.5), .toggle, .arrive(1), .wait(1), .speech(.words)])
        await assertPastes(0, after: [.leave, .press, .wait(0.5), .release, .cancel, .arrive(1), .wait(1), .speech(.words)])
    }

    /// The microphone stopped after the shortcut was let go or the person left, while the destination
    /// was still being found, and the complete words were thrown away (AD-334).
    func testAMicrophoneThatStopsAfterTheReleaseKeepsTheWords() async {
        let released: [SequenceStep] = [.leave, .press, .wait(1), .release, .interrupt, .arrive(1), .wait(0.4), .speech(.words)]
        await assertHolds(released)
        await assertPastes(1, after: released, into: 1)
        let left: [SequenceStep] = [.leave, .toggle, .wait(1), .sleeps, .interrupt, .wakes, .arrive(1), .wait(0.4), .speech(.words)]
        await assertHolds(left)
        await assertPastes(1, after: left, into: 1)
        // Let go, and then the lock and the microphone in either order.
        for both: [SequenceStep] in [[.sleeps, .interrupt], [.interrupt, .sleeps]] {
            let steps: [SequenceStep] = [.leave, .press, .wait(1), .release] + both + [.wakes, .arrive(1), .wait(0.4), .speech(.words)]
            await assertHolds(steps)
            await assertPastes(1, after: steps, into: 1)
        }
    }

    /// Released while the destination is still being found: only what was heard after the
    /// release and its short grace is dropped.
    func testOnlyAudioAfterTheReleaseIsDropped() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step: SequenceStep in [.leave, .press, .wait(2), .release, .wait(3), .arrive(0), .wait(0.4), .speech(.words)] { try await world.run(step) }
        XCTAssertEqual(world.recorder.captured[1] ?? 0, 5, accuracy: 0.01)
        XCTAssertEqual(world.speech.heard.value.first ?? 0, 2 + DictationPipeline.releaseGraceSeconds, accuracy: 0.01)
        XCTAssertEqual(world.desktop.pasted.count, 1)
        // The length that counts for an explanation is the same: a silent hold of 2 s ends
        // quietly however long the destination took, one of 5 s is explained.
        await assertMessages(0, after: [.room(silent: true), .leave, .press, .wait(2), .release, .wait(3), .arrive(0), .wait(1)])
        await assertMessages(1, after: [.room(silent: true), .leave, .press, .wait(5), .release, .arrive(0), .wait(1)])
    }

    /// AD-407: Apple Speech may never answer. The recording is kept and explained at the time limit,
    /// words that come too late go nowhere, and a retry works.
    func testASystemThatNeverAnswersKeepsTheRecording() async throws {
        for isStubborn in [false, true] {
            let steps: [SequenceStep] = [.appleSpeech(true), .stubborn(isStubborn), .press, .wait(2), .release, .wait(0.4), .speech(.neverAnswers)]
            let world = try PipelineSequenceWorld()
            defer { world.close() }
            for step in steps { try await world.run(step) }
            XCTAssertEqual(world.pipeline.recoveries.count, 1)
            XCTAssertEqual(world.messages, ["Transcription failed. Captured audio is kept for retry. Apple Speech took too long. Try again or choose another model in Models."])
            XCTAssertTrue(world.desktop.posted.isEmpty)
            XCTAssertTrue(try world.history.recent(limit: 10).isEmpty)
            for step: SequenceStep in [.retry(.newest), .speech(.words), .wait(3)] { try await world.run(step) }
            XCTAssertTrue(world.pipeline.recoveries.isEmpty)
            XCTAssertEqual(try world.history.recent(limit: 10).map(\.rawTranscript), [SequenceWords.raw(1)])
            await assertHolds(steps + [.press, .wait(2), .release, .wait(0.4), .speech(.words)])
            await assertHolds(steps.dropLast() + [.cancel, .press, .wait(2), .release, .wait(0.4), .speech(.words)])
        }
    }

    /// The words a retry had already made are saved, whatever becomes of the retry.
    func testQuittingDuringARetryAfterRemovalKeepsTheWords() async throws {
        let steps: [SequenceStep] = [.press, .wait(2), .release, .wait(0.4), .speech(.fails), .remove(.history), .history(works: false),
                                     .retry(.newest), .speech(.words), .retry(.newest), .quit]
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step in steps { try await world.run(step) }
        XCTAssertEqual(try world.history.recent(limit: 10).map(\.rawTranscript), [SequenceWords.raw(1)])
        XCTAssertTrue(world.desktop.posted.isEmpty && world.scripts.value.isEmpty)
    }

    /// A press while the earlier dictation was processed started nothing, and nothing said so (AD-378).
    func testAPressDuringProcessingIsExplainedOnce() async {
        let recorded: [SequenceStep] = [.press, .wait(2), .release, .wait(0.4)]
        // Held long enough, still held when the text arrives, and twice.
        await assertExplains([""], after: recorded + [.press, .wait(0.4), .release, .speech(.words)])
        await assertExplains([""], after: recorded + [.press, .wait(0.4), .speech(.words), .wait(6), .release])
        await assertExplains([""], after: recorded + [.press, .wait(0.4), .release, .press, .wait(0.4), .release, .speech(.words), .wait(6)])
        // Every press in Toggle counts, and one that lasts past the end of the earlier dictation.
        await assertExplains([""], after: recorded + [.toggle, .speech(.words)])
        await assertExplains([""], after: recorded + [.press, .wait(0.1), .speech(.words), .wait(0.3), .release])
        await assertExplains([""], after: recorded + [.press, .speech(.words), .wait(0.4), .release])
        // A tap never means to record.
        await assertExplains([], after: recorded + [.press, .wait(0.1), .release, .speech(.words), .wait(1)])
        await assertExplains([], after: recorded + [.press, .wait(0.1), .speech(.words), .release, .wait(1)])
    }

    /// The recording still runs for 0.35 seconds after the release. Holding again then means a new
    /// dictation; a second press in Toggle is the end of the first one.
    func testAPressDuringTheReleaseGraceIsExplained() async {
        await assertExplains([""], after: [.press, .wait(2), .release, .wait(0.1), .press, .wait(0.5), .release, .speech(.words)])
        await assertExplains([], after: [.press, .wait(2), .release, .wait(0.1), .press, .wait(0.1), .release, .wait(0.4), .speech(.words)])
        await assertExplains([], after: [.toggle, .wait(2), .toggle, .wait(0.1), .toggle, .wait(0.4), .speech(.words)])
        // Released while its destination was still being found.
        await assertExplains([""], after: [.leave, .press, .wait(1), .release, .press, .wait(0.5), .release, .arrive(1), .wait(0.4), .speech(.words)])
    }

    /// The earlier dictation keeps every word of its own message, before the explanation.
    func testAnIgnoredPressNeverReplacesAnotherMessage() async throws {
        let press: [SequenceStep] = [.press, .wait(2), .release, .wait(0.4), .press, .wait(0.4), .release]
        for (before, answer) in [([], .speech(.fails)), ([.pastes(arrive: false)], .speech(.words)),
                                 ([.output(.file), .outputs(work: false)], .speech(.words))] as [([SequenceStep], SequenceStep)] {
            await assertWorld(after: before + press + [answer, .wait(1)], line: #line) { world in
                XCTAssertEqual(world.messages.count, 1, "\(world.messages)")
                XCTAssertEqual(world.explanations, world.messages)
                XCTAssertEqual(world.pipeline.lastIssue, world.messages.first)
                guard let message = world.messages.first else { return }
                switch world.pipeline.state {
                case .failed(let shown), .notice(let shown, requiresAttention: true):
                    XCTAssertEqual(shown, message + "\n" + DictationPipeline.ignoredPressNotice)
                default: XCTFail("\(world.pipeline.state)")
                }
            }
        }
        // A text that waits for History says where it is first, and the explanation comes with it.
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step in [.output(.file), .outputs(work: false), .historySlow(true)] + press + [.speech(.words), .wait(1)] { try await world.run(step) }
        XCTAssertEqual(world.explanations, [])
        try await world.run(.historySlow(false))
        XCTAssertEqual(world.explanations.count, 1)
        XCTAssertEqual(world.explanations, world.messages)
    }

    /// A failed save says everything again a moment later, and that message must not cover the explanation.
    func testAMessageAboutAFailedSaveKeepsTheExplanation() async throws {
        let press: [SequenceStep] = [.press, .wait(2), .release, .wait(0.4), .press, .wait(0.4), .release]
        for arrives in [true, false] {
            let world = try PipelineSequenceWorld()
            defer { world.close() }
            let before: [SequenceStep] = arrives ? [] : [.pastes(arrive: false)]
            for step in before + [.history(works: false), .historySlow(true)] + press + [.speech(.words), .wait(1)] { try await world.run(step) }
            XCTAssertEqual(world.explanations.count, 1, "\(world.explanations)")
            let own = world.explanations.first ?? ""
            XCTAssertEqual(own.isEmpty, arrives, own)
            try await world.run(.historySlow(false))
            XCTAssertEqual(world.explanations.count, 2, "\(world.explanations)")
            XCTAssertTrue(world.explanations.last?.contains(DictationPipeline.unsavedHistoryNotice) == true, "\(world.explanations)")
            guard case .notice(let shown, requiresAttention: true) = world.pipeline.state else { return XCTFail("\(world.pipeline.state)") }
            XCTAssertTrue(shown.hasPrefix(own), shown)
            XCTAssertTrue(shown.hasSuffix("\n" + DictationPipeline.ignoredPressNotice), shown)
        }
    }

    /// Only a press that would stop or cancel a recording skips the trigger delay (AD-378).
    func testOnlyARunningRecordingIsEndedByAPress() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        let steps: [(SequenceStep, Bool)] = [(.press, true), (.wait(2), true), (.release, false), (.wait(0.4), false),
                                             (.speech(.fails), false), (.wait(6), false)]
        for (step, ends) in steps {
            try await world.run(step)
            XCTAssertEqual(world.pipeline.pressEndsRecording, ends, "\(step)")
        }
        XCTAssertEqual(world.pipeline.state, .idle)
    }

    func testCancellingOrANewDictationEndsTheExplanation() async {
        let ignored: [SequenceStep] = [.press, .wait(2), .release, .wait(0.4), .press, .wait(0.4), .release]
        await assertExplains([], after: ignored + [.cancel, .wait(1)])
        // Seed 994: closing the sheet of a new transcription from History cancels it too.
        await assertExplains([], after: [.review, .toggle, .closeReview, .wait(1)])
        await assertExplains([""], after: [.review, .toggle, .speech(.words), .closeReview])
        // The explanation does not hold up the dictation it asks for.
        let again: [SequenceStep] = ignored + [.speech(.words), .press, .wait(2), .release, .wait(0.4), .speech(.words)]
        await assertExplains([""], after: again)
        await assertPastes(2, after: again)
    }

    /// The notice about the limit in Settings already says that nothing after it was recorded.
    func testAPressAfterTheLimitAddsNothingToItsNotice() async {
        let limit = Double(PipelineSequenceWorld.limit)
        let steps: [SequenceStep] = [.press, .wait(limit + 1), .press, .wait(0.5), .release, .speech(.words), .wait(1)]
        await assertExplains([], after: steps)
        await assertMessages(1, after: steps)
        // One about the Mac being locked does not.
        await assertWorld(after: [.press, .wait(2), .sleeps, .wakes, .press, .wait(0.5), .release, .speech(.words), .wait(1)], line: #line) {
            XCTAssertEqual($0.explanations.count, 1)
            XCTAssertEqual($0.explanations, $0.messages)
        }
    }

    /// The window shows it from the first moment until the dictation ends; VoiceOver waits until a
    /// recording was meant and the microphone is closed.
    func testAnIgnoredPressShowsAtOnceAndIsSpokenWhenItCounts() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        let pipeline = world.pipeline
        var events: [DictationPipeline.IgnoredPressEvent] = []
        pipeline.onIgnoredPress = { events.append($0) }
        for step: SequenceStep in [.press, .wait(2), .release, .wait(0.1), .press, .wait(0.1)] { try await world.run(step) }
        XCTAssertFalse(pipeline.showsIgnoredPress, "It still records")
        try await world.run(.wait(0.21))
        XCTAssertTrue(pipeline.showsIgnoredPress)
        for step: SequenceStep in [.release, .press, .wait(0.1)] { try await world.run(step) }
        XCTAssertEqual(events, [.notRecording])
        try await world.run(.release)
        XCTAssertTrue(pipeline.showsIgnoredPress, "The label stays, so the window keeps its width")
        for step: SequenceStep in [.press, .wait(0.3)] { try await world.run(step) }
        XCTAssertEqual(events, [.notRecording, .notRecording])
        XCTAssertTrue(pipeline.keepsRecordingWindow)
        try await world.run(.speech(.words))
        XCTAssertEqual(events.last, .explained(DictationPipeline.ignoredPressNotice))
        XCTAssertEqual(events.count, 3)
        XCTAssertFalse(pipeline.showsIgnoredPress || pipeline.keepsRecordingWindow)
        XCTAssertNil(pipeline.lastIssue)
    }

    private func assertExplains(_ beside: [String], after steps: [SequenceStep], line: UInt = #line) async {
        await assertHolds(steps, line: line)
        await assertWorld(after: steps, line: line) { XCTAssertEqual($0.explanations, beside, line: line) }
    }

    /// An explanation never covers a message the person is still reading, and is given once.
    func testALateExplanationWaitsForTheMessageBeforeIt() async throws {
        let first: [SequenceStep] = [.output(.file), .outputs(work: false), .historySlow(true), .press, .wait(2), .release, .wait(0.4), .speech(.words),
                                     .press, .wait(2), .historySlow(false), .release, .wait(0.4), .speech(.fails)]
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step in first + [.wait(5)] { try await world.run(step) }
        XCTAssertEqual(world.messages.count, 1, "\(world.messages)")
        try await world.run(.wait(20))
        XCTAssertEqual(world.messages.count, 2, "\(world.messages)")
        guard world.messages.count == 2 else { return }
        XCTAssertTrue(world.messages[1].contains("refused by the test"))
        XCTAssertGreaterThanOrEqual(world.messageTimes[1] - world.messageTimes[0], 5)
        // The failed recording stays the issue Home lists.
        XCTAssertEqual(world.pipeline.lastIssue, world.messages[0])

        // Whoever deleted the text or copied it has dealt with it.
        for deletes in [true, false] {
            let world = try PipelineSequenceWorld()
            defer { world.close() }
            for step in first + [.wait(1)] { try await world.run(step) }
            let row = try XCTUnwrap(world.history.recent(limit: 1).first)
            if deletes { world.pipeline.didDeleteDictation(try XCTUnwrap(row.id)) } else {
                world.desktop.clipboard.clearContents()
                world.desktop.clipboard.setString(row.finalText, forType: .string)
            }
            try await world.advance(20)
            XCTAssertEqual(world.messages.count, 1, "\(world.messages)")
        }
    }

    /// Cleanup ends the notice, not what is kept or waiting to be saved.
    func testCleanupKeepsAudioAndUnsavedWordsOutsideItsScope() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step: SequenceStep in [.history(works: false), .press, .wait(2), .release, .wait(0.4), .speech(.words),
                                   .press, .wait(2), .release, .wait(0.4), .speech(.fails)] { try await world.run(step) }
        try world.pipeline.beginDataMaintenance()
        XCTAssertEqual(world.pipeline.state, .idle)
        world.pipeline.endDataMaintenance()
        XCTAssertEqual(world.pipeline.recoveries.count, 1)
        XCTAssertEqual(world.pipeline.unsavedHistory.count, 1)
    }

    func testAMicrophoneThatStopsAlmostAtOnceIsExplained() async {
        await assertHolds([.press, .wait(0.1), .cutsOut(5), .interrupt])
    }

    func testAMicrophoneThatStopsAlmostAtOnceIsExplainedAfterRelease() async {
        let steps: [SequenceStep] = [.press, .wait(0.1), .cutsOut(5), .release, .cutsOut(0.4)]
        await assertHolds(steps)
        // Nothing was sent, so it asks for another recording.
        await assertWorld(after: steps, line: #line) {
            XCTAssertTrue($0.messages.count == 1 && $0.messages[0].hasPrefix("No audio arrived from"), "\($0.messages)")
        }
        // An ordinary tap stays quiet, also in a silent room.
        await assertMessages(0, after: [.press, .wait(0.1), .release, .wait(1)])
        await assertMessages(0, after: [.room(silent: true), .press, .wait(0.25), .release, .wait(1), .speech(.nothing)])
    }

    func testAFailedFileIsExplainedAfterTheNextRecordingStarts() async throws {
        let first: [SequenceStep] = [.output(.file), .outputs(work: false), .historySlow(true), .press, .wait(2), .release, .wait(0.4), .speech(.words)]
        // Another recording has begun, or the person pressed Esc, before History had the text.
        for next: [SequenceStep] in [[.outputs(work: true), .press, .wait(2), .historySlow(false), .release, .wait(0.4), .speech(.words)],
                                     [.cancel, .historySlow(false)]] {
            await assertHolds(first + next)
            let world = try PipelineSequenceWorld()
            defer { world.close() }
            for step in first + next { try await world.run(step) }
            XCTAssertEqual(world.messages.count, 1)
            XCTAssertTrue(world.messages.last?.contains("refused by the test") == true, "\(world.messages)")
            // It names the dictation it is about, on Home too.
            XCTAssertTrue(world.messages.last?.hasPrefix("Earlier dictation (") == true, "\(world.messages)")
            XCTAssertEqual(world.pipeline.lastIssue, world.messages.last)
        }
    }

    /// History keeps milliseconds: it lists the last half of one before a full minute under the next minute.
    func testAnExplanationFromTheEndOfAMinuteNamesItsDictation() async throws {
        let steps: [SequenceStep] = [.output(.file), .outputs(work: false), .historySlow(true), .press, .wait(2), .release, .wait(0.4),
                                     .speech(.words), .cancel, .historySlow(false)]
        func listed(began: Date) async throws -> Date {
            let world = try PipelineSequenceWorld(began: began)
            defer { world.close() }
            for step in steps { try await world.run(step) }
            XCTAssertEqual(world.messages.count, 1)
            return try XCTUnwrap(world.history.recent(limit: 1).first).createdAt
        }
        let minute = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded() * 60)
        let offset = try await listed(began: minute).timeIntervalSince(minute)
        let atTheEdge = try await listed(began: minute.addingTimeInterval(-offset - 0.0002))
        XCTAssertEqual(atTheEdge, minute, "The dictation is no longer from the end of a minute")
    }

    /// A recording whose file failed while History was still saving, then the next one, up to its release.
    private static let failedFileThenRecording: [SequenceStep] = [
        .output(.file), .outputs(work: false), .historySlow(true), .press, .wait(2), .release, .wait(0.4), .speech(.words),
        .wait(70), .output(.script), .press, .wait(2)]

    /// Both explanations stay for five seconds when the newer dictation fails as well.
    func testTwoFailedDictationsAreExplainedOneAfterTheOther() async {
        let steps = Self.failedFileThenRecording + [.historySlow(false), .release, .wait(0.4), .speech(.words)]
        await assertHolds(steps)
        await assertWorld(after: steps + [.wait(20)], line: #line) { world in
            XCTAssertEqual(world.messages.count, 2, "\(world.messages)")
            guard world.messages.count == 2 else { return }
            XCTAssertFalse(world.messages[0].hasPrefix("Earlier dictation ("), "\(world.messages)")
            XCTAssertTrue(world.messages[1].hasPrefix("Earlier dictation ("), "\(world.messages)")
            XCTAssertGreaterThanOrEqual(world.messageTimes[1] - world.messageTimes[0], 5)
        }
    }

    /// The test itself took the retry for over as soon as the dictation before it was saved.
    func testARetryGoesOnWhileAnEarlierDictationIsSaved() async {
        await assertHolds([.historySlow(true)] + Self.words + [.toggle, .wait(1), .interrupt, .retry(.newest), .historySlow(false), .speech(.words)])
    }

    /// The same when the newer recording ends because its microphone changed.
    func testAnInterruptedRecordingAndAnEarlierFailureAreBothExplained() async {
        let steps = Self.failedFileThenRecording + [.historySlow(false), .interrupt]
        await assertHolds(steps)
        await assertWorld(after: steps + [.wait(20)], line: #line) { world in
            XCTAssertEqual(world.messages.count, 2, "\(world.messages)")
            XCTAssertTrue(world.messages.last?.hasPrefix("Earlier dictation (") == true, "\(world.messages)")
        }
    }

    /// Copy Last Dictation on Home holds the newer text, so it cannot save the earlier one.
    func testAnEarlierTextThatIsNotSavedPointsToRetrySaving() async {
        let steps = Self.failedFileThenRecording + [.outputs(work: true), .history(works: false), .historySlow(false),
                                                    .release, .wait(0.4), .speech(.words), .wait(20)]
        await assertWorld(after: steps, line: #line) { world in
            let earlier = world.messages.filter { $0.hasPrefix("Earlier dictation (") }
            XCTAssertEqual(earlier.count, 1, "\(world.messages)")
            XCTAssertTrue(earlier.first?.contains("Choose Retry Saving on Home") == true, "\(world.messages)")
            XCTAssertFalse(earlier.first?.contains("Copy it from Home") == true, "\(world.messages)")
        }
    }

    /// The paste did not arrive and another app took the clipboard. The message sent people to History
    /// and said in the same breath that the text could not be saved there (AD-358).
    func testATextThatHistoryRefusedIsNeverSaidToBeThere() async {
        let lost: [SequenceStep] = [.pastes(arrive: false), .replacesClipboard(true)]
        let unsaved = "This text could not be saved in History. Copy it from Home in Glyvox before you quit."
        let spoken: [SequenceStep] = [.press, .wait(2), .release, .wait(0.4), .speech(.words)]
        await assertHolds(lost + [.history(works: false)] + spoken + [.wait(1)])
        await assertWorld(after: lost + [.history(works: false)] + spoken + [.wait(1)], line: #line) { world in
            XCTAssertEqual(world.messages.last, unsaved)
            XCTAssertNil(world.pipeline.lastIssue, "Home shows the storage error in its own card")
        }
        // Saved, the way to History is the right one.
        await assertWorld(after: lost + spoken + [.wait(1)], line: #line) { world in
            XCTAssertEqual(world.messages, ["Paste couldn’t be confirmed, and the clipboard changed. If the text is missing, copy it from History."])
            XCTAssertEqual(world.pipeline.lastIssue, world.messages.last)
        }
        // What the recording itself lost is still said.
        let long: [SequenceStep] = [.toggle, .wait(31), .speech(.words), .wait(1)]
        await assertHolds(lost + [.history(works: false)] + long)
        await assertWorld(after: lost + [.history(works: false)] + long, line: #line) { world in
            let lines = world.messages.last?.components(separatedBy: "\n") ?? []
            XCTAssertEqual(lines.count, 2, "\(world.messages)")
            XCTAssertEqual(lines.last, unsaved)
            XCTAssertEqual(world.pipeline.lastIssue, lines.first)
        }
        // Known only after the next dictation has begun.
        let late = lost + [.historySlow(true)] + spoken + [.wait(6), .replacesClipboard(false), .pastes(arrive: true), .press, .wait(2),
                                                        .history(works: false), .historySlow(false), .release, .wait(0.4), .speech(.words), .wait(20)]
        await assertHolds(late)
        await assertWorld(after: late, line: #line) { world in
            let earlier = world.messages.filter { $0.hasPrefix("Earlier dictation (") }
            XCTAssertEqual(earlier.count, 1, "\(world.messages)")
            XCTAssertTrue(earlier.first?.hasSuffix("This text could not be saved in History. Choose Retry Saving on Home in Glyvox before you quit.") == true, "\(world.messages)")
        }
    }

    /// A command reports its own dictation, never an earlier one explained meanwhile.
    func testACommandNeverReportsAnEarlierFailure() async throws {
        do {
            let world = try PipelineSequenceWorld()
            defer { world.close() }
            for step in Self.failedFileThenRecording.dropLast() + [.wait(0.1), .historySlow(false)] { try await world.run(step) }
            let command = Task { try await world.pipeline.finishFromAutomation() }
            try await world.settle()
            try await world.run(.cutsOut(0.4))
            try await world.advance(1)
            do { _ = try await command.value; XCTFail("Nothing was recorded") }
            catch { XCTAssertEqual(error as? DictationCommandError, .noSpeech(kept: false), "\(error)") }
            XCTAssertTrue(world.messages.contains { $0.contains("refused by the test") }, "\(world.messages)")
        }
        // The text of this kept recording is being saved right now.
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step: SequenceStep in [.press, .wait(2), .release, .wait(0.4), .speech(.fails), .remove(.history)] { try await world.run(step) }
        let id = try XCTUnwrap(world.pipeline.pendingRecordings.last?.id)
        for step: SequenceStep in [.historySlow(true), .retry(.newest), .speech(.words)] { try await world.run(step) }
        XCTAssertTrue(world.pipeline.isSavingHistory)
        do { _ = try await world.pipeline.retryFromAutomation(id); XCTFail("Already being saved") }
        catch { XCTAssertEqual(error as? DictationCommandError, .busy, "\(error)") }
    }

    func testAFailedRetryAfterRemovalStaysPrivate() async {
        await assertHolds([.press, .wait(2), .release, .wait(0.4), .speech(.fails), .remove(.history), .history(works: false),
                           .retry(.newest), .speech(.words), .retry(.newest), .history(works: true), .saveAgain, .speech(.fails),
                           .retry(.newest), .speech(.words)])
    }

    /// The retry itself leaves the clipboard alone; choosing Copy Last Dictation afterwards works.
    func testOnlyThePersonCopiesARetryAfterRemoval() async {
        let retry: [SequenceStep] = [.press, .wait(12), .release, .wait(0.4), .speech(.fails), .remove(.history), .retry(.newest), .speech(.words)]
        for (steps, isCopied) in [(retry, false), (retry + [.copyLast], true)] {
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertEqual(world.desktop.clipboard.string(forType: .string)?.contains(SequenceWords.marker(1)), isCopied)
                XCTAssertTrue(world.desktop.posted.isEmpty)
            }
        }
    }

    func testQuittingRightAfterCancellingASendSavesTheText() async {
        await assertHolds([.sendsWithShift(true), .press, .shift, .release, .wait(0.4), .speech(.words), .cancel, .quit])
    }

    /// A paste into an app that cannot confirm it, then a dictation that waits until that app has
    /// read the clipboard.
    private static let waitingForTheClipboard: [SequenceStep] = [
        .arrive(2), .press, .wait(1), .release, .wait(0.4), .speech(.words), .press, .wait(0.5), .release, .wait(0.4), .speech(.words)]
    /// Pasted, and Return follows unless Esc comes first.
    private static let waitingToSend: [SequenceStep] = [.sendsWithShift(true), .press, .wait(1), .shift, .release, .wait(0.4), .speech(.words)]

    func testCancellingWhileWaitingForTheClipboardSavesTheText() async {
        let steps = Self.waitingForTheClipboard + [.cancel]
        await assertHolds(steps)
        await assertWorld(after: steps + [.wait(5)], line: #line) { world in
            XCTAssertTrue(world.reached.contains(.cancelledWaiting))
            XCTAssertEqual(world.desktop.posted.count, 1)
            XCTAssertEqual(world.desktop.clipboard.string(forType: .string), world.desktop.userCopy)
            XCTAssertEqual(try? world.history.recent(limit: 10).map(\.outputSucceeded), [false, true])
        }
    }

    /// Words that are being compared before the paste, once as they were spoken and twice with
    /// refinement: while its answer is judged, and once that was accepted.
    private static let comparing: [(steps: [SequenceStep], final: String)] = {
        let spoken: [SequenceStep] = [.press, .wait(1), .release, .wait(0.4), .speech(.words)]
        let refined: [SequenceStep] = [.slowComparison(true), .refines(true)] + spoken + [.refinement(.words)]
        return [([.slowComparison(true)] + spoken, SequenceWords.raw(1)), (refined, SequenceWords.raw(1)),
                (refined + [.compared], SequenceWords.refined(1))]
    }()

    /// The comparison no longer stops the main thread, so Esc can arrive in the middle of it (AD-403).
    func testCancellingDuringTheComparisonSavesTheText() async {
        for (steps, final) in Self.comparing {
            for stubborn in [false, true] {
                let steps = [.stubborn(stubborn)] + steps + [.cancel]
                await assertHolds(steps)
                await assertWorld(after: steps + [.slowComparison(false), .wait(5)], line: #line) { world in
                    XCTAssertTrue(world.reached.contains(.cancelledComparing))
                    XCTAssertTrue(world.desktop.posted.isEmpty)
                    XCTAssertEqual(world.desktop.clipboard.string(forType: .string), world.desktop.userCopy)
                    let rows = try? world.history.recent(limit: 10)
                    XCTAssertEqual(rows?.map(\.finalText), [final])
                    XCTAssertEqual(rows?.map(\.outputSucceeded), [false])
                }
            }
        }
    }

    /// A retry cancelled during the comparison saves nothing, keeps its recording and can be tried again.
    func testCancellingARetryDuringTheComparisonKeepsItsRecording() async throws {
        let failed: [SequenceStep] = [.press, .wait(1), .release, .wait(0.4), .speech(.fails), .wait(6)]
        let cancelled = failed + [.slowComparison(true), .retry(.newest), .speech(.words), .cancel, .slowComparison(false), .wait(5)]
        await assertHolds(cancelled + [.retry(.newest), .speech(.words)])
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step in cancelled { try await world.run(step) }
        XCTAssertTrue(world.reached.contains(.cancelledComparing))
        XCTAssertEqual(world.pipeline.recoveries.count, 1)
        XCTAssertTrue(world.desktop.posted.isEmpty)
        XCTAssertTrue(try world.history.recent(limit: 10).isEmpty)
        for step: SequenceStep in [.retry(.newest), .speech(.words), .wait(5)] { try await world.run(step) }
        XCTAssertTrue(world.pipeline.recoveries.isEmpty)
        XCTAssertEqual(world.desktop.posted.map(\.text), [SequenceWords.raw(1)])
        XCTAssertEqual(try world.history.recent(limit: 10).map(\.finalText), [SequenceWords.raw(1)])
    }

    /// Esc is held from the recording into the comparison: the window must not say that the words are gone.
    func testHoldingEscIntoTheComparisonSavesTheText() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step: SequenceStep in [.slowComparison(true), .press, .wait(1), .escDown, .wait(0.1), .release, .wait(0.4), .speech(.words)] {
            try await world.run(step)
        }
        XCTAssertTrue(world.isComparing)
        let announce = world.pipeline.onStateChange
        var discarded: [Bool] = []
        world.pipeline.onStateChange = { [weak pipeline = world.pipeline] state in
            discarded.append(pipeline?.isDiscardingRecording == true)
            announce?(state)
        }
        for step: SequenceStep in [.wait(1), .escUp, .slowComparison(false), .wait(5)] { try await world.run(step) }
        XCTAssertTrue(world.reached.contains(.escHeldComparing))
        XCTAssertFalse(discarded.isEmpty)
        XCTAssertFalse(discarded.contains(true))
        XCTAssertTrue(world.desktop.posted.isEmpty)
        XCTAssertEqual(try world.history.recent(limit: 10).map(\.outputSucceeded), [false])
    }

    /// A comparison that ends after its dictation was cancelled leaves the next one alone.
    func testALateComparisonNeverTouchesTheNextDictation() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step: SequenceStep in [.stubborn(true), .slowComparison(true), .press, .wait(1), .release, .wait(0.4), .speech(.words), .cancel, .press, .wait(1)] {
            try await world.run(step)
        }
        XCTAssertEqual(world.comparisons.count, 1)
        let next = world.pipeline.generation
        try await world.run(.compared)
        XCTAssertTrue(world.pipeline.isRecording)
        XCTAssertEqual(world.pipeline.generation, next)
        XCTAssertNotNil(world.pipeline.speechSessionPin)
        for step: SequenceStep in [.release, .wait(0.4), .speech(.words)] { try await world.run(step) }
        XCTAssertNotNil(world.pipeline.keepCancelledText)
        XCTAssertTrue(world.desktop.posted.isEmpty)
        for step: SequenceStep in [.compared, .wait(5)] { try await world.run(step) }
        XCTAssertEqual(world.desktop.posted.map(\.text), [SequenceWords.raw(2)])
        let rows = try world.history.recent(limit: 10)
        XCTAssertEqual(rows.count, 2)
        for row in rows { XCTAssertEqual(row.outputSucceeded, row.finalText == SequenceWords.raw(2), row.finalText) }
    }

    func testLeavingDuringTheComparisonOnlyCopies() async {
        for (steps, _) in Self.comparing {
            let steps = steps + [.sleeps, .slowComparison(false)]
            await assertHolds(steps)
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertTrue(world.reached.isSuperset(of: [.leftComparing, .copiedAway]))
                XCTAssertTrue(world.desktop.posted.isEmpty)
            }
        }
    }

    /// The time to cancel a send counts from the release, so a comparison uses it up instead of adding to it.
    func testTheTimeToCancelASendIncludesTheComparison() async {
        for (comparison, returns) in [(0.0, 0), (2, 1)] {
            let steps = [.slowComparison(true)] + Self.waitingToSend + [.wait(comparison), .slowComparison(false), .wait(0.1)]
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertEqual(world.desktop.posted.count, 1)
                XCTAssertEqual(world.desktop.returns.count, returns, "\(comparison) s of comparing")
            }
        }
    }

    /// A short dictation goes through the same states and arrives as before.
    func testAShortDictationKeepsItsOrder() async throws {
        for (refines, order, text) in [(false, [PipelineState.transcribing, .inserting, .idle], SequenceWords.raw(1)),
                                       (true, [.transcribing, .refining, .inserting, .idle], SequenceWords.refined(1))] {
            let world = try PipelineSequenceWorld()
            defer { world.close() }
            var states: [PipelineState] = []
            let announce = world.pipeline.onStateChange
            world.pipeline.onStateChange = { state in
                if states.last != state { states.append(state) }
                announce?(state)
            }
            for step: SequenceStep in [.refines(refines), .press, .wait(1), .release, .wait(0.4), .speech(.words), .refinement(.words), .wait(5)] {
                try await world.run(step)
            }
            let start = try XCTUnwrap(states.firstIndex(of: .transcribing), "\(states)")
            XCTAssertEqual(Array(states[start...]), order)
            XCTAssertEqual(world.desktop.posted.map(\.text), [text])
            XCTAssertEqual(try world.history.recent(limit: 10).map(\.finalText), [text])
        }
    }

    /// A paste must not wait until other work gives back a thread it shares (AD-332).
    func testTextsAreComparedOnAThreadOfTheirOwn() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        // The gate that holds comparisons in these tests waits on a shared thread itself.
        world.pipeline.comparisonStarts = nil
        let isMain = await FewThreads.leave(0, atMost: 20) { await world.pipeline.compared { Thread.isMainThread } }
        XCTAssertFalse(isMain)
    }

    func testCancellingASendKeepsThePaste() async {
        let steps = Self.waitingToSend + [.cancel]
        await assertHolds(steps)
        await assertWorld(after: steps + [.wait(5)], line: #line) { world in
            XCTAssertTrue(world.reached.contains(.cancelledSend))
            XCTAssertEqual(world.desktop.pasted.count, 1)
            XCTAssertTrue(world.desktop.returns.isEmpty)
            XCTAssertEqual(try? world.history.recent(limit: 10).map(\.submitted), [false])
        }
    }

    // MARK: - Holding Esc (AD-384)

    /// Every app uses Esc. A press that was not held loses no sound, however often it comes, and the
    /// recording window explains it for three seconds from the last release.
    func testAShortEscLosesNothing() async throws {
        for taps in [1, 5] {
            let presses = (0..<taps).flatMap { _ in [SequenceStep.escDown, .wait(0.7), .escUp, .wait(0.1)] }
            let steps = [.press, .wait(1)] + presses + [.wait(1), .release, .wait(0.4), .speech(.words)]
            await assertHolds(steps)
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertEqual(world.desktop.pasted.count, 1)
                XCTAssertEqual(world.recorder.captured[1] ?? 0, 2.35 + 0.8 * Double(taps), accuracy: 0.05)
                XCTAssertEqual(world.messages, [])
            }
        }
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        var changes = 0
        world.pipeline.onCancelHintChange = { changes += 1 }
        for step: SequenceStep in [.press, .wait(1), .escDown, .wait(0.5), .escUp, .wait(2.9), .escDown, .wait(0.1), .escUp, .wait(2.9)] { try await world.run(step) }
        XCTAssertTrue(world.pipeline.showsCancelHint, "The last release counts")
        XCTAssertEqual(changes, 1)
        try await world.run(.wait(0.2))
        XCTAssertFalse(world.pipeline.showsCancelHint)
        XCTAssertEqual(changes, 2)
    }

    /// Cancelled once and without waiting for the release. Nothing is pasted or saved, and an earlier kept recording stays.
    func testHoldingEscDiscardsTheRecording() async throws {
        let kept: [SequenceStep] = [.press, .wait(4), .release, .wait(0.4), .speech(.fails), .wait(6)]
        let held: [SequenceStep] = [.press, .wait(2), .escDown, .wait(0.84)]
        await assertHolds(kept + held + [.wait(0.1), .wait(3), .escUp])
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step in kept + held { try await world.run(step) }
        XCTAssertTrue(world.pipeline.isRecording)
        let announce = world.pipeline.onStateChange
        var discarded: [Bool] = []
        world.pipeline.onStateChange = { [weak pipeline = world.pipeline] state in
            discarded.append(pipeline?.isDiscardingRecording == true)
            announce?(state)
        }
        for step: SequenceStep in [.wait(0.02), .wait(3), .escUp] { try await world.run(step) }
        XCTAssertEqual(discarded, [true], "Said while the window still shows the recording")
        XCTAssertFalse(world.pipeline.isDiscardingRecording)
        XCTAssertFalse(world.pipeline.takeCancelHintToSpeak())
        XCTAssertTrue(world.desktop.posted.isEmpty)
        XCTAssertEqual(try world.history.recent(limit: 10).count, 0)
        XCTAssertEqual(world.pipeline.pendingRecordings.count, 1)
    }

    /// The time is over just before a busy app hears of the release: a short press all the same.
    func testAnEscWhoseReleaseArrivesLateDiscardsNothing() async {
        let steps: [SequenceStep] = [.press, .wait(1), .escDown, .wait(0.82), .escUp, .wait(1), .release, .wait(0.4), .speech(.words)]
        await assertHolds(steps)
        await assertWorld(after: steps, line: #line) { world in
            XCTAssertTrue(world.reached.contains(.escUpLate))
            XCTAssertEqual(world.desktop.pasted.count, 1)
        }
    }

    /// The recording ends while Esc is held: by the shortcut or at its limit. The same dictation is
    /// cancelled once the time is over; letting go before keeps it.
    func testHoldingEscAcrossTheEndOfTheRecording() async {
        let endings: [[SequenceStep]] = [[.press, .wait(2), .escDown, .wait(0.2), .release, .wait(0.4)], [.toggle, .wait(2), .escDown, .wait(0.2), .toggle, .wait(0.4)],
                                         [.press, .wait(29.5), .escDown, .wait(0.6)]]
        for ending in endings {
            for (rest, pasted) in [([SequenceStep.wait(0.3), .escUp], 0), ([.escUp, .wait(0.3)], 1)] {
                let steps = ending + rest + [.speech(.words), .wait(1)]
                await assertHolds(steps)
                await assertWorld(after: steps, line: #line) { XCTAssertEqual($0.desktop.pasted.count, pasted, "\(steps)") }
            }
        }
        // Once the words are known they stay in History, and nothing says that they are gone.
        let known: [SequenceStep] = [.refines(true), .press, .wait(2), .escDown, .wait(0.1), .release, .wait(0.4), .speech(.words), .wait(0.4)]
        await assertHolds(known)
        await assertWorld(after: known, line: #line) { world in
            XCTAssertTrue(world.reached.contains(.escHeldRefining))
            XCTAssertTrue(world.desktop.posted.isEmpty)
            XCTAssertEqual(try? world.history.recent(limit: 10).map(\.outputSucceeded), [false])
        }
        // Delivered before the time was over.
        let delivered: [SequenceStep] = [.press, .wait(2), .escDown, .release, .wait(0.4), .speech(.words), .wait(1), .escUp]
        await assertHolds(delivered)
        await assertWorld(after: delivered, line: #line) { XCTAssertEqual($0.desktop.pasted.count, 1) }
    }

    /// The lock, sleep and another user end the hold as well as the recording, whose words are kept.
    func testLeavingWhileEscIsHeldKeepsTheWords() async {
        let steps: [SequenceStep] = [.toggle, .wait(2), .escDown, .wait(0.5), .sleeps, .wait(2), .wakes, .speech(.words)]
        await assertHolds(steps)
        await assertWorld(after: steps, line: #line) { XCTAssertEqual($0.desktop.pasted.count, 1) }
    }

    /// The text is already pasted, so one press is enough, and a hold from before does the same.
    func testEscStopsASendThatWaits() async {
        let held: [SequenceStep] = [.sendsWithShift(true), .press, .wait(2), .shift, .escDown, .release, .wait(0.4), .speech(.words), .wait(0.5)]
        for steps in [Self.waitingToSend + [.escDown], held] {
            await assertHolds(steps)
            await assertWorld(after: steps + [.wait(5)], line: #line) { world in
                XCTAssertTrue(world.reached.contains(.cancelledSend))
                XCTAssertEqual(world.desktop.pasted.count, 1)
                XCTAssertTrue(world.desktop.returns.isEmpty)
            }
        }
    }

    /// Esc went down shortly before the recording ended, so its time is over later than the send's.
    /// Return waits for the answer: a full hold keeps the paste unsent, a shorter one changes nothing.
    func testReturnWaitsWhileEscIsHeld() async {
        let steps: [SequenceStep] = [.sendsWithShift(true), .press, .wait(2), .shift, .release, .wait(0.25), .escDown, .wait(0.15), .speech(.words), .wait(0.65)]
        await assertWorld(after: steps, line: #line) { world in
            XCTAssertTrue(world.pipeline.isSendPending, "The second after the release is over")
            XCTAssertTrue(world.desktop.returns.isEmpty)
        }
        for (rest, returns) in [([SequenceStep.wait(0.3), .escUp], 0), ([.escUp, .wait(0.3)], 1)] {
            await assertHolds(steps + rest)
            await assertWorld(after: steps + rest + [.wait(5)], line: #line) { world in
                XCTAssertEqual(world.reached.contains(.escHeldSend), returns == 0)
                XCTAssertEqual(world.desktop.pasted.count, 1)
                XCTAssertEqual(world.desktop.returns.count, returns, "\(rest)")
            }
        }
    }

    /// The words are known and wait for an earlier paste's receiver: they go to History, so the
    /// recording window must not say that they are gone.
    func testHoldingEscWhileWaitingForTheClipboardSavesTheText() async throws {
        let steps: [SequenceStep] = [.arrive(2), .press, .wait(1), .release, .wait(0.4), .speech(.words), .press, .wait(0.5), .escDown, .wait(0.1),
                                     .release, .wait(0.4), .speech(.words)]
        await assertHolds(steps + [.wait(0.5), .escUp])
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step in steps { try await world.run(step) }
        XCTAssertTrue(world.pipeline.deliveryAwaitingClipboard)
        let announce = world.pipeline.onStateChange
        var discarded: [Bool] = []
        world.pipeline.onStateChange = { [weak pipeline = world.pipeline] state in
            discarded.append(pipeline?.isDiscardingRecording == true)
            announce?(state)
        }
        for step: SequenceStep in [.wait(0.5), .escUp, .wait(5)] { try await world.run(step) }
        XCTAssertTrue(world.reached.contains(.cancelledWaiting))
        XCTAssertFalse(discarded.isEmpty)
        XCTAssertFalse(discarded.contains(true))
        XCTAssertEqual(world.desktop.pasted.count, 1)
        XCTAssertEqual(try world.history.recent(limit: 10).filter { $0.outputSucceeded == false }.count, 1)
    }

    /// VoiceOver says it after the recording, once per launch, and not for a recording that was cancelled.
    func testTheHintIsSpokenOncePerLaunch() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        let tapped: [SequenceStep] = [.press, .wait(1), .escDown, .wait(0.1), .escUp]
        for step in tapped + [.cancel] { try await world.run(step) }
        XCTAssertFalse(world.pipeline.takeCancelHintToSpeak())
        for step in tapped + [.release, .wait(0.4)] { try await world.run(step) }
        XCTAssertTrue(world.pipeline.takeCancelHintToSpeak())
        XCTAssertFalse(world.pipeline.takeCancelHintToSpeak())
        for step in [.speech(.words), .wait(1)] + tapped + [.release, .wait(0.4)] { try await world.run(step) }
        XCTAssertFalse(world.pipeline.takeCancelHintToSpeak())
    }

    // MARK: - Leaving the Mac (AD-330, AD-335)

    /// The lock, sleep and another user end a recording however it began. The shortcut lets go for the
    /// same reason, just before or after.
    func testLeavingEndsARecordingOnce() async throws {
        for start in [SequenceStep.press, .toggle] {
            for leaving: [SequenceStep] in [[.sleeps], [.release, .sleeps], [.sleeps, .release], [.release, .wait(0.2), .sleeps], [.sleeps, .sleeps]] {
                let steps = [start, .wait(2)] + leaving + [.wakes, .wait(1), .speech(.words)]
                await assertHolds(steps)
                await assertWorld(after: steps, line: #line) { world in
                    XCTAssertEqual(world.desktop.pasted.map(\.place), [0], "\(steps)")
                    XCTAssertEqual(world.recorder.captured[1] ?? 0, leaving.contains(.wait(0.2)) ? 2.2 : 2, accuracy: 0.01, "The microphone closes at once: \(steps)")
                    XCTAssertEqual(world.messages, [DictationPipeline.leftNotice], "\(steps)")
                }
            }
        }
    }

    /// Nothing reaches the lock screen, and the words wait on the clipboard and in History.
    func testWordsReadyWhileAwayAreOnlyCopied() async {
        let steps: [SequenceStep] = [.toggle, .wait(2), .sleeps, .speech(.words)]
        await assertHolds(steps)
        await assertWorld(after: steps, line: #line) { world in
            XCTAssertTrue(world.desktop.posted.isEmpty)
            XCTAssertTrue(world.desktop.clipboard.string(forType: .string)?.contains(SequenceWords.marker(1)) == true)
            XCTAssertEqual(try? world.history.recent(limit: 10).map(\.outputSucceeded), [false])
            XCTAssertTrue(world.messages.last?.contains(DictationPipeline.leftNotice) == true, "\(world.messages)")
        }
    }

    /// What sleep cut off is kept, and can be tried again.
    func testARecordingSleepCutOffIsKeptForRetry() async {
        let steps: [SequenceStep] = [.toggle, .wait(4), .sleeps, .speech(.fails), .wakes]
        await assertHolds(steps + [.retry(.newest), .speech(.words)])
        await assertWorld(after: steps, line: #line) { XCTAssertEqual($0.pipeline.pendingRecordings.count, 1) }
    }

    /// A short recording without words stays quiet, as when a key was only held (AD-266). A longer one says why.
    func testLeavingSaysNothingAboutAShortRecordingWithoutWords() async {
        for (seconds, count) in [(2.0, 0), (4, 1)] {
            let steps: [SequenceStep] = [.press, .wait(seconds), .sleeps, .speech(.nothing), .wakes]
            await assertHolds(steps)
            await assertMessages(count, after: steps)
        }
    }

    /// Before the destination is known: speech is kept, a tap or a loading model is cancelled.
    func testLeavingWhileARecordingStarts() async {
        let starting: [SequenceStep] = [.leave, .toggle, .wait(1), .sleeps, .wakes, .arrive(1), .wait(0.4), .speech(.words)]
        await assertPastes(1, after: starting, into: 1)
        await assertMessages(1, after: starting)
        await assertPastes(0, after: [.leave, .toggle, .wait(0.1), .sleeps, .wakes, .arrive(1), .wait(1), .speech(.words)])
        let loading: [SequenceStep] = [.unload, .toggle, .sleeps, .wakes, .load(.ready), .wait(1)]
        await assertHolds(loading)
        await assertWorld(after: loading, line: #line) { XCTAssertEqual($0.recorder.number, 0) }
        // The reason of a recording that was cancelled must not be said about the next one.
        await assertMessages(0, after: [.leave, .toggle, .wait(1), .sleeps, .cancel, .wakes, .arrive(0), .press, .wait(2), .release, .wait(0.4), .speech(.words)])
    }

    /// AD-335: a command cannot open the microphone behind the lock screen, also while earlier words
    /// are still processed. Once someone is back it works again.
    func testNoCommandStartsADictationWhileAway() async throws {
        await assertHolds([.sleeps, .command, .wakes])
        let steps: [SequenceStep] = [.toggle, .wait(2), .sleeps, .command, .speech(.words), .command, .wakes]
        await assertHolds(steps)
        await assertWorld(after: steps, line: #line) { XCTAssertEqual($0.recorder.number, 1) }

        let world = try PipelineSequenceWorld()
        defer { world.close() }
        for step: SequenceStep in [.sleeps, .command, .wakes] { try await world.run(step) }
        XCTAssertEqual(world.messages, [], "The command itself gets the reason")
        try await world.pipeline.startFromAutomation()
        XCTAssertTrue(world.pipeline.isRecording)
    }

    /// AD-339: no shortcut and no menu item opens the microphone either, and nothing is said: nobody is
    /// there to read it. The next press after coming back works.
    func testNoShortcutStartsADictationWhileAway() async throws {
        for start in [SequenceStep.press, .toggle] {
            let steps: [SequenceStep] = [.sleeps, start, .wait(2), .release, .wait(0.4), .wakes]
            await assertHolds(steps)
            await assertMessages(0, after: steps)
            await assertWorld(after: steps, line: #line) { XCTAssertEqual($0.recorder.number, 0, "\(start)") }
            await assertPastes(1, after: steps + [start, .wait(2), .release, .wait(0.4), .speech(.words)])
        }
        // The profile and Edit shortcuts make a request of their own.
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        try await world.run(.sleeps)
        world.pipeline.startRecording(RecordingRequest(profileID: world.pipeline.profiles.activeProfile.id))
        world.pipeline.toggle(RecordingRequest(intent: .editSelection))
        XCTAssertFalse(world.pipeline.isBusy)
        XCTAssertNil(world.pipeline.recordingRequest)
        XCTAssertEqual(world.recorder.number, 0)
    }

    /// The command learns that the person left while its dictation was starting. The words stay.
    func testACommandLearnsThatThePersonLeftWhileItStarted() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        try await world.run(.leave)
        let start = Task { try await world.pipeline.startFromAutomation() }
        let deadline = Date().addingTimeInterval(10)
        while !world.recorder.isRecording, Date() < deadline { try await Task.sleep(for: .milliseconds(1)) }
        for step: SequenceStep in [.wait(1), .sleeps, .wakes, .arrive(1), .wait(0.4), .speech(.words)] { try await world.run(step) }
        do {
            try await start.value
            XCTFail("The dictation is not recording")
        } catch let error as RecordingPrerequisiteError {
            XCTAssertEqual(error.kind, .away)
            XCTAssertEqual(error.message, DictationPipeline.leftNotice)
        }
        XCTAssertEqual(world.desktop.pasted.map(\.place), [1])
    }

    /// Return is never pressed for someone who has left, before or after the paste.
    func testNothingIsSentAfterLeaving() async {
        let shifted: [SequenceStep] = [.sendsWithShift(true), .press, .wait(1), .shift]
        for steps in [shifted + [.sleeps, .wakes, .speech(.words)], shifted + [.release, .wait(0.4), .sleeps, .wakes, .speech(.words)], Self.waitingToSend + [.sleeps, .wakes]] {
            await assertHolds(steps)
            await assertWorld(after: steps + [.wait(5)], line: #line) { world in
                XCTAssertEqual(world.desktop.pasted.count, 1, "\(steps)")
                XCTAssertTrue(world.desktop.returns.isEmpty, "\(steps)")
            }
        }
        // The next dictation sends again.
        await assertWorld(after: Self.waitingToSend + [.sleeps, .wakes, .wait(6)] + Self.waitingToSend + [.wait(5)], line: #line) {
            XCTAssertEqual($0.desktop.returns.count, 1)
        }
    }

    // MARK: - Late copies and texts to check

    /// An app may produce what it copied only when somebody reads it, which takes seconds for a large
    /// picture. Whoever moved on meanwhile got the words pasted into the new place (AD-444).
    func testNothingIsPastedElsewhereAfterALateCopyWasRead() async {
        for place in [0, 1, 2] {
            let steps: [SequenceStep] = [.copiesLate(.switches), .arrive(place)] + Self.words
            await assertHolds(steps)
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertTrue(world.reached.contains(.switchedWhileReading))
                XCTAssertTrue(world.desktop.posted.isEmpty)
                XCTAssertTrue(world.desktop.clipboardText.contains(SequenceWords.marker(1)))
            }
        }
    }

    /// What is copied while the old contents are read is what returns after the paste (AD-444).
    func testSomethingCopiedDuringTheReadReturns() async {
        for place in [0, 2] {
            let steps: [SequenceStep] = [.copiesLate(.copies), .arrive(place)] + Self.words + [.wait(3)]
            await assertHolds(steps)
            await assertPastes(1, after: steps, into: place)
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertTrue(world.reached.contains(.copiedWhileReading))
                XCTAssertEqual(world.desktop.clipboardText, world.desktop.userCopy)
            }
        }
        // Nobody did anything meanwhile: the late contents themselves return.
        let steps: [SequenceStep] = [.copiesLate(.nothing)] + Self.words + [.wait(3)]
        await assertHolds(steps)
        await assertPastes(1, after: steps, into: 0)
    }

    /// An app that hangs stopped Glyvox as soon as it read the old clipboard: nothing was pasted, Esc did
    /// nothing, and whoever forced Glyvox to quit lost the words (AD-447).
    func testAnAppThatNeverAnswersHoldsAPasteForFiveSeconds() async {
        for place in [0, 2] {
            let steps: [SequenceStep] = [.copiesUnanswered(textToo: false), .arrive(place)] + Self.words
            await assertHolds(steps)
            await assertPastes(0, after: steps + [.wait(4.8)])
            await assertPastes(1, after: steps + [.wait(5.1)], into: place)
            await assertWorld(after: steps + [.wait(10)], line: #line) { world in
                XCTAssertEqual(world.messages, [TextInserter.lostClipboardNotice])
                XCTAssertEqual(world.desktop.clipboardText, "")
                XCTAssertEqual(try? world.history.recent(limit: 10).map(\.error), [nil], "The dictation itself went well")
            }
            // The next one is not held up again.
            await assertPastes(2, after: steps + [.wait(10)] + Self.words)
        }
    }

    /// Only the picture beside the text did not arrive, or the app answered after two seconds.
    func testWhatArrivesOfAnOldCopyReturnsWithoutAWord() async {
        for steps in [[.copiesUnanswered(textToo: true)] + Self.words + [.wait(10)],
                      [.copiesUnanswered(textToo: false)] + Self.words + [.wait(2), .copyAnswers, .wait(3)]] {
            await assertHolds(steps)
            await assertPastes(1, after: steps, into: 0)
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertTrue(world.messages.isEmpty, "\(world.messages)")
                XCTAssertEqual(world.desktop.clipboardText, world.desktop.userCopy)
            }
        }
    }

    func testTheWordsSurviveWhileAnAppDoesNotAnswer() async {
        let waiting: [SequenceStep] = [.copiesUnanswered(textToo: false)] + Self.words + [.wait(1)]
        // Esc held since the recording, Cancel in the menu, and quitting: saved, not pasted, and nothing is copied.
        let held: [SequenceStep] = [.copiesUnanswered(textToo: false), .press, .wait(1), .escDown, .wait(0.1), .release, .wait(0.4), .speech(.words), .wait(1), .escUp]
        let checked: [SequenceStep] = [.copiesUnanswered(textToo: false)] + Self.checking + [.answer(.paste), .wait(1)]
        for steps in [waiting + [.cancel], held, waiting + [.quit], checked + [.cancel], checked + [.quit]] {
            await assertHolds(steps)
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertTrue(world.desktop.posted.isEmpty, "\(steps)")
                XCTAssertEqual(world.desktop.clipboardText, world.desktop.userCopy, "\(steps)")
                XCTAssertEqual(try? world.history.recent(limit: 10).map(\.outputSucceeded), [false], "\(steps)")
            }
        }
        // A retry keeps its recording instead.
        let retry: [SequenceStep] = [.press, .wait(1), .release, .wait(0.4), .speech(.fails), .copiesUnanswered(textToo: false), .retry(.newest), .speech(.words), .wait(1)]
        await assertHolds(retry + [.cancel])
        await assertWorld(after: retry + [.cancel], line: #line) { world in
            XCTAssertEqual(world.pipeline.recoveries.count, 1)
            XCTAssertEqual(try? world.history.recent(limit: 10).count, 0)
        }
        await assertHolds(retry + [.quit])
        // Whoever went elsewhere gets them on the clipboard, and a newer copy returns at once.
        await assertHolds(waiting + [.arrive(1), .wait(6)])
        await assertWorld(after: waiting + [.arrive(1), .wait(6)], line: #line) { world in
            XCTAssertTrue(world.desktop.posted.isEmpty)
            XCTAssertTrue(world.desktop.clipboardText.contains(SequenceWords.marker(1)))
            XCTAssertEqual(world.messages, [TextInserter.copiedNotice])
        }
        await assertHolds(waiting + [.userCopies, .wait(3)])
        await assertWorld(after: waiting + [.userCopies, .wait(0.2)], line: #line) { XCTAssertEqual($0.desktop.posted.count, 1) }
    }

    /// The recording window closes with the paste, so it has to know before that something follows.
    func testTheWindowStaysToExplainALostCopy() async throws {
        for textToo in [false, true] {
            let world = try PipelineSequenceWorld()
            defer { world.close() }
            var stays: [Bool] = []
            world.pipeline.onOutputDelivered = { [pipeline = world.pipeline] in stays.append(pipeline.keepsRecordingWindow) }
            for step in [.copiesUnanswered(textToo: textToo)] + Self.words + [.wait(6)] { try await world.run(step) }
            XCTAssertEqual(stays, [!textToo])
        }
    }

    /// Glyvox looks whether the person has copied the text of an earlier dictation before it mentions it.
    func testALateExplanationWaitsOneSecondForTheClipboard() async {
        let steps: [SequenceStep] = [.output(.file), .outputs(work: false), .historySlow(true)] + Self.words
            + [.cancel, .copiesUnanswered(textToo: false), .historySlow(false)]
        await assertHolds(steps + [.wait(3)])
        await assertMessages(0, after: steps + [.wait(0.8)])
        await assertMessages(1, after: steps + [.wait(1.1)])
    }

    /// The panel had the keyboard, and the app gets it back a moment after the panel has closed.
    /// Paste was refused in between, as if the field had changed (AD-445).
    func testACheckedTextIsPastedIntoTheFieldAsItWas() async {
        for meanwhile: [SequenceStep] in [[], [.arrive(1), .arrive(0)], [.sleeps, .wakes], [.copiesLate(.nothing)], [.press, .wait(0.5), .release]] {
            await assertPastes(0, after: Self.checking + meanwhile)
            let steps = Self.checking + meanwhile + [.answer(.paste)]
            await assertHolds(steps)
            await assertPastes(1, after: steps, into: 0)
        }
    }

    /// The place changed while the person checked, or while the old clipboard was read: the text is in
    /// History only, and the message says so.
    func testACheckedTextIsNeverPastedElsewhere() async {
        for meanwhile: [SequenceStep] in [[.type], [.arrive(1)], [.leave], [.copiesLate(.switches)], [.copiesLate(.copies)]] {
            let steps = Self.checking + meanwhile + [.answer(.paste)]
            await assertHolds(steps)
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertTrue(world.desktop.posted.isEmpty, "\(meanwhile)")
                XCTAssertEqual(world.messages.count, 1, "\(world.messages)")
                XCTAssertEqual(world.desktop.clipboardText, world.desktop.userCopy, "\(meanwhile)")
                XCTAssertEqual(try? world.history.recent(limit: 10).map(\.outputSucceeded), [false])
            }
        }
    }

    /// Keeping the draft, Cancel, Esc held since the recording, and quitting all save the text and paste nothing.
    func testACheckedTextThatIsNotPastedIsSaved() async {
        let held: [SequenceStep] = [.checksFirst(true), .press, .wait(1), .escDown, .wait(0.1), .release, .wait(0.4), .speech(.unsure), .wait(1), .escUp]
        for steps in [Self.checking + [.answer(.draft)], Self.checking + [.cancel], held, Self.checking + [.quit]] {
            await assertHolds(steps)
            await assertWorld(after: steps, line: #line) { world in
                XCTAssertTrue(world.desktop.posted.isEmpty, "\(steps)")
                XCTAssertEqual(world.desktop.clipboardText, world.desktop.userCopy, "\(steps)")
                XCTAssertEqual(try? world.history.recent(limit: 10).map(\.rawTranscript), [SequenceWords.raw(1)])
            }
        }
    }

    /// A paste before it that nobody can confirm holds the clipboard for 2 seconds.
    func testACheckedTextWaitsForTheClipboard() async {
        let start: [SequenceStep] = [.arrive(2)] + Self.words + [.arrive(0), .checksFirst(true), .press, .wait(0.5), .release, .wait(0.4), .speech(.unsure), .answer(.paste)]
        for (ending, pastes) in [([SequenceStep.wait(2)], 2), ([.cancel], 1), ([.arrive(1), .wait(2)], 1)] {
            await assertHolds(start + ending)
            await assertPastes(pastes, after: start + ending)
        }
    }

    private static let words: [SequenceStep] = [.press, .wait(1), .release, .wait(0.4), .speech(.words)]
    private static let checking: [SequenceStep] = [.checksFirst(true), .press, .wait(1), .release, .wait(0.4), .speech(.unsure)]

    // MARK: - Quitting

    /// Whatever had been understood when quitting was approved is in History when the process ends.
    func testQuittingSavesWordsThatWereAlreadyKnown() async throws {
        let refining: [SequenceStep] = [.refines(true), .press, .wait(2), .release, .wait(0.4), .speech(.words)]
        for (steps, stage, rows) in [(refining, PipelineSequenceWorld.Situation.quitRefining, 1), (Self.waitingToSend, .quitDelivering, 1),
                                     (Self.waitingForTheClipboard, .quitDelivering, 2), (Self.checking, .quitChecking, 1)] + Self.comparing.map({ ($0.steps, .quitComparing, 1) }) {
            for savesFirst in [true, false] {
                let world = try PipelineSequenceWorld()
                defer { world.close() }
                for step in steps { try await world.run(step) }
                try await world.quit(savesFirst: savesFirst)
                // Read at once: the process would be gone.
                XCTAssertEqual(try world.history.recent(limit: 10).count, rows, "\(stage), saves first: \(savesFirst)")
                XCTAssertTrue(world.reached.contains(stage) || savesFirst)
                XCTAssertEqual(world.desktop.clipboard.string(forType: .string), world.desktop.userCopy)
            }
        }
        // Nobody has understood these yet. The app says that they go before it quits.
        for steps: [SequenceStep] in [[.press, .wait(2)], [.press, .wait(2), .release, .wait(0.4)]] { await assertHolds(steps + [.quit]) }
        // A retry waits for the paste before it. Quitting ends the retry, so the app must not say that its text is saved.
        await assertHolds([.press, .release, .wait(0.4), .speech(.fails), .arrive(2), .press, .release, .wait(0.4), .speech(.words),
                           .retry(.newest), .speech(.words), .quit])
    }

    /// Words spoken into a recording that starts now would go with the process.
    func testNoRecordingBeginsOnceQuittingIsApproved() async throws {
        let world = try PipelineSequenceWorld()
        defer { world.close() }
        try await world.run(.quit)
        world.pipeline.startRecording()
        try await world.settle()
        XCTAssertEqual(world.recorder.number, 0)
        XCTAssertTrue(world.messages.last?.hasPrefix("Glyvox is quitting.") == true, "\(world.messages)")
        do { try await world.pipeline.startFromAutomation(); XCTFail("Quitting") } catch {}
        XCTAssertEqual(world.recorder.number, 0)
    }

    /// Seed 1242: a review can end and be closed while an earlier dictation is still being saved.
    func testAReviewClosedDuringASaveWasExplained() async {
        await assertHolds([.toggle, .historySlow(true), .toggle, .wait(0.4), .speech(.words), .review, .speech(.words), .closeReview])
    }

    func testANoticeGoesAwayAfterCleanup() async {
        await assertHolds([.press, .wait(2), .release, .wait(0.4), .speech(.fails), .remove(.audio)])
    }

    private func assertPastes(_ count: Int, after steps: [SequenceStep], into place: Int? = nil, line: UInt = #line) async {
        await assertWorld(after: steps, line: line) { world in
            XCTAssertEqual(world.desktop.posted.count, count, line: line)
            if let place { XCTAssertEqual(world.desktop.posted.first?.place, place, line: line) }
            XCTAssertFalse(world.recorder.isRecording, line: line)
        }
    }

    private func assertMessages(_ count: Int, after steps: [SequenceStep], line: UInt = #line) async {
        await assertWorld(after: steps, line: line) { XCTAssertEqual($0.messages.count, count, "\($0.messages)", line: line) }
    }

    private func assertWorld(after steps: [SequenceStep], line: UInt, _ check: (PipelineSequenceWorld) -> Void) async {
        do {
            let world = try PipelineSequenceWorld()
            defer { world.close() }
            for step in steps { try await world.run(step) }
            check(world)
        } catch { XCTFail("\(error)", line: line) }
    }

    private func assertHolds(_ steps: [SequenceStep], file: StaticString = #filePath, line: UInt = #line) async {
        guard let broken = await Self.violation(in: steps) else { return }
        XCTFail("\(broken.violation.rule.rawValue) at step \(broken.count): \(broken.violation.detail)", file: file, line: line)
    }

    // MARK: - Running

    struct Failure: Sendable {
        let seed: UInt64
        let steps: [SequenceStep]
        let violation: SequenceViolation
    }

    private static var reached: [PipelineSequenceWorld.Situation: Int] = [:]
    private static var acted: [SequenceStep.Kind: Int] = [:]

    /// Runs `steps`, then lets everything finish. Nil when every rule held.
    static func violation(in steps: [SequenceStep]) async -> (violation: SequenceViolation, count: Int)? {
        var done = 0
        do {
            let world = try PipelineSequenceWorld()
            defer {
                for situation in world.reached { reached[situation, default: 0] += 1 }
                acted.merge(world.acted, uniquingKeysWith: +)
                world.close()
            }
            for step in steps {
                done += 1
                try await world.run(step)
            }
            try await world.finish()
            return nil
        } catch let violation as SequenceViolation {
            return (violation, done)
        } catch {
            return (SequenceViolation(rule: .workEnds, detail: "The test itself failed: \(error)"), done)
        }
    }

    /// Sequences mostly wait, so a few run side by side.
    private static func failures(seeds: ClosedRange<UInt64>) async -> [Failure] {
        await withTaskGroup(of: [Failure].self) { group in
            let workers = 12
            for worker in 0..<workers {
                let own = Array(seeds.dropFirst(worker).enumerated().filter { $0.offset % workers == 0 }.map(\.element))
                group.addTask { await failures(in: own) }
            }
            var found: [Failure] = []
            for await some in group { found += some }
            return found.sorted { $0.seed < $1.seed }
        }
    }

    private static func failures(in seeds: [UInt64]) async -> [Failure] {
        var found: [Failure] = []
        for seed in seeds {
            let steps = SequenceGenerator.steps(seed: seed)
            guard let result = await violation(in: steps) else { continue }
            found.append(Failure(seed: seed, steps: Array(steps.prefix(result.count)), violation: result.violation))
        }
        return found
    }

    /// Removes steps, large runs first, while the same rule still breaks.
    private static func shorten(_ failure: Failure) async -> Failure {
        var steps = failure.steps
        var violation = failure.violation
        var size = max(1, steps.count / 2)
        while true {
            var start = 0
            var removedAny = false
            while start < steps.count {
                var fewer = steps
                fewer.removeSubrange(start..<min(start + size, steps.count))
                if let result = await Self.violation(in: fewer), result.violation.rule == violation.rule {
                    steps = Array(fewer.prefix(result.count))
                    violation = result.violation
                    removedAny = true
                } else { start += size }
            }
            if size > 1 { size /= 2 } else if !removedAny { break }
        }
        return Failure(seed: failure.seed, steps: steps, violation: violation)
    }
}

/// The same seed always gives the same steps, on every Mac.
struct SequenceGenerator: RandomNumberGenerator {
    private var state: UInt64
    /// Never a multiple of the step below: seed 6 would then be seed 5 without its first number.
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    private mutating func pick<T>(_ choices: [(Int, T)]) -> T {
        var left = Int(next() % UInt64(choices.reduce(0) { $0 + $1.0 }))
        for (weight, value) in choices {
            if left < weight { return value }
            left -= weight
        }
        return choices[choices.count - 1].1
    }

    /// Steps come in short scenes, since a purely random order rarely records anything.
    /// Every scene can be interrupted by a step that belongs to no scene; some seeds do that
    /// often, some never.
    static func steps(seed: UInt64) -> [SequenceStep] {
        var random = SequenceGenerator(seed: seed)
        var steps: [SequenceStep] = []
        for _ in 0..<(random.next() % 4) { steps.append(random.setting()) }
        let interruptions = random.pick([(1, UInt64(0)), (3, 15), (2, 35)])
        for _ in 0..<(2 + random.next() % 5) {
            for step in random.scene() {
                if random.next() % 100 < interruptions { steps.append(random.interruption()) }
                steps.append(step)
            }
        }
        if random.next() % 5 == 0 { steps.append(.quit) }
        if seed % 4 == 0 { steps = withAppleSpeech(steps, seed: seed) }
        // Only in the long run: the seeds of the short one keep what they always reach.
        if seed > 160, seed % 6 == 1 { steps = withTextToCheck(steps, seed: seed) }
        return switch seed % 5 {
        case 0: comparing(seed: seed) + steps
        case 1: checking(seed: seed) + steps
        case 2: copyingLate(seed: seed) + steps
        case 3: copyingUnanswered(seed: seed) + steps
        default: steps
        }
    }

    /// The old clipboard is produced only when Glyvox reads it, and the person does something else
    /// meanwhile (AD-444). It draws from numbers of its own.
    private static func copyingLate(seed: UInt64) -> [SequenceStep] {
        var random = SequenceGenerator(seed: ~seed &+ 2 << 32)
        let refines = random.next() % 2 == 0, sends = random.next() % 3 == 0
        var steps: [SequenceStep] = [.refines(refines), .sendsWithShift(sends)]
        // A second dictation takes over the clipboard that the first one still has to give back.
        for _ in 0...(random.next() % 2) {
            let copy = random.lateCopy(), isBefore = random.next() % 2 == 0
            steps += [.arrive(random.place())] + (isBefore ? [copy] : []) + [.press, .wait(1)] + (sends ? [.shift] : []) + [.release, .wait(0.4)]
                + (isBefore ? [] : [copy]) + [.speech(.words), .refinement(.words), .wait(random.pick([(2, 0), (1, 0.5), (1, 3)]))]
        }
        return steps + [.refines(false), .sendsWithShift(false)]
    }

    /// The app that was copied from does not answer while Glyvox reads the old clipboard (AD-447). It
    /// draws from numbers of its own.
    private static func copyingUnanswered(seed: UInt64) -> [SequenceStep] {
        var random = SequenceGenerator(seed: ~seed &+ 5 << 32)
        let refines = random.next() % 2 == 0, sends = random.next() % 3 == 0, checks = random.next() % 4 == 0
        let copy = SequenceStep.copiesUnanswered(textToo: random.next() % 4 == 0)
        let start: [SequenceStep] = [.checksFirst(checks), .refines(refines), .sendsWithShift(sends), .arrive(random.place()), copy, .press, .wait(1)]
            + (sends ? [.shift] : [])
        let words: [SequenceStep] = [.release, .wait(0.4), .speech(checks ? .unsure : .words)] + (refines ? [.refinement(.words)] : [])
            + (checks ? [.answer(.paste)] : []) + [.wait(random.pick([(3, 0), (2, 1), (1, 4.9)]))]
        let other = random.place()
        let scene: [SequenceStep] = switch random.pick([(4, 0), (3, 1), (2, 2), (2, 3), (1, 4), (3, 5), (1, 6), (1, 7), (1, 8), (1, 9), (1, 10)]) {
        case 0: start + words + [.wait(6)]
        case 1: start + words + [.cancel]
        case 2: start + words + [.arrive(other), .wait(6)]
        case 3: start + words + [.userCopies, .wait(1)]
        case 4: start + words + [.copiesUnanswered(textToo: false), .wait(6)]
        case 5: start + words + [.copyAnswers, .wait(1)]
        case 6: start + [.escDown, .wait(0.1)] + words + [.wait(1), .escUp]
        case 7: start + words + [.sleeps, .wait(6), .wakes]
        case 8: start + words + [.press, .wait(0.5), .release, .wait(6)]
        case 9: // The recording was kept, and its retry meets the same clipboard.
            [.refines(false), .arrive(other), .press, .wait(1), .release, .wait(0.4), .speech(.fails), copy, .retry(.newest), .speech(.words),
             random.pick([(1, .wait(6)), (1, .cancel)])]
        default: start + words + [.quit]
        }
        // The next dictation meets a clipboard that may still not answer.
        let next: [SequenceStep] = random.next() % 2 == 0 ? [] : [.press, .wait(1), .release, .wait(0.4), .speech(.words), .refinement(.words)]
        return scene + next + [.wait(random.pick([(1, 0), (1, 3)])), .checksFirst(false), .refines(false), .sendsWithShift(false)]
    }

    /// Something happens while a text waits to be checked before the paste (AD-445). It draws from
    /// numbers of its own.
    private static func checking(seed: UInt64) -> [SequenceStep] {
        var random = SequenceGenerator(seed: ~seed &+ 3 << 32)
        let refines = random.next() % 2 == 0, sends = random.next() % 2 == 0
        let place = Int(random.next() % 2)
        let start: [SequenceStep] = [.checksFirst(true), .refines(refines), .sendsWithShift(sends), .arrive(place), .press, .wait(1)] + (sends ? [.shift] : [])
        let words: [SequenceStep] = [.release, .wait(0.4), .speech(.unsure)] + (refines ? [.refinement(.words)] : [])
        let scene: [SequenceStep] = switch random.pick([(3, 0), (2, 1), (3, 2), (2, 3), (1, 4), (1, 5), (1, 6), (3, 7), (2, 8), (1, 9), (1, 10)]) {
        case 0: start + words + [.answer(.paste)]
        case 1: start + words + [.answer(.draft)]
        case 2: start + words + [random.pick([(1, .type), (1, .arrive(1 - place)), (1, .leave)]), .answer(.paste)]
        case 3: start + words + [.arrive(1 - place), .arrive(place), .answer(.paste)]
        case 4: start + words + [.cancel]
        case 5: start + words + [.sleeps, .answer(.paste), .wakes, .answer(.paste)]
        case 6: start + [.escDown, .wait(0.1)] + words + [.wait(1), .escUp]
        case 7: start + words + [random.lateCopy(), .answer(.paste)]
        case 8: // The paste before it still holds the clipboard.
            [.refines(false), .arrive(2), .press, .wait(1), .release, .wait(0.4), .speech(.words)] + start + words
                + [.answer(.paste), random.pick([(2, .wait(2)), (1, .cancel), (1, .arrive(1 - place))])]
        case 9: start + words + [.press, .wait(0.5), .release, .answer(.paste)]
        default: start + words + [.quit]
        }
        return scene + [.wait(random.pick([(1, 0), (1, 3)])), .checksFirst(false), .refines(false), .sendsWithShift(false)]
    }

    /// The same sequence with texts to check and with late copies, so that anything can happen around them.
    private static func withTextToCheck(_ steps: [SequenceStep], seed: UInt64) -> [SequenceStep] {
        var random = SequenceGenerator(seed: ~seed &+ 4 << 32)
        return [.checksFirst(true)] + steps.flatMap { step -> [SequenceStep] in
            switch step {
            case .speech(.words): [.speech(random.next() % 3 == 0 ? .words : .unsure)]
            case .userCopies: [random.lateCopy()]
            case .release, .toggle: random.next() % 4 == 0 ? [random.lateCopy(), step] : [step]
            case .wait: random.next() % 2 == 0 ? [.answer(random.pick([(3, .paste), (1, .draft)])), step] : [step]
            default: [step]
            }
        }
    }

    private mutating func lateCopy() -> SequenceStep { .copiesLate(pick([(1, .nothing), (3, .switches), (3, .copies)])) }

    /// Something happens while the words are compared before the paste (AD-403). Like `withAppleSpeech`
    /// it draws from numbers of its own.
    private static func comparing(seed: UInt64) -> [SequenceStep] {
        var random = SequenceGenerator(seed: ~seed &+ 1 << 32)
        let refines = random.next() % 2 == 0, sends = random.next() % 2 == 0
        let start: [SequenceStep] = [.slowComparison(true), .refines(refines), .sendsWithShift(sends), .press, .wait(1)] + (sends ? [.shift] : [])
        // With refinement the first comparison judges its answer, the second one looks for risky words.
        let words: [SequenceStep] = [.release, .wait(0.4), .speech(.words)]
            + (refines ? [.refinement(.words)] + (random.next() % 2 == 0 ? [.compared] : []) : [])
        let scene: [SequenceStep] = switch random.pick([(3, 0), (2, 1), (2, 2), (2, 3), (1, 4), (1, 5)]) {
        case 0: start + words + [.cancel]
        case 1: start + [.escDown, .wait(0.1)] + words + [.wait(1), .escUp]
        case 2: start + words + [.sleeps, .slowComparison(false), .wakes]
        case 3: // The comparison of a cancelled dictation ends during the next one.
            [.stubborn(true)] + start + words + [.cancel, .press, .wait(1), .compared] + words + [.stubborn(false)]
        case 4: start + words + [.press, .wait(0.5), .release, .arrive(random.place())]
        default: start + words + [.quit]
        }
        return scene + [.slowComparison(false), .refines(false), .sendsWithShift(false)]
    }

    /// The same sequence with the time limit of Apple Speech, whose system sometimes never answers
    /// (AD-407). It draws from numbers of its own, so every other sequence stays what it was.
    private static func withAppleSpeech(_ steps: [SequenceStep], seed: UInt64) -> [SequenceStep] {
        var random = SequenceGenerator(seed: ~seed)
        return [.appleSpeech(true)] + steps.map { step in
            guard case .speech = step, random.next() % 3 == 0 else { return step }
            return .speech(.neverAnswers)
        }
    }

    private mutating func scene() -> [SequenceStep] {
        switch pick([(12, 0), (4, 1), (3, 2), (2, 3), (2, 4), (3, 5), (2, 6), (2, 7), (2, 8), (2, 9), (2, 10), (2, 11), (4, 12), (4, 13)]) {
        case 0: return dictation()
        case 1: return [.retry(pick([(3, .newest), (1, .oldest)]))] + results()
        case 2: return [setting(), setting()]
        case 3:
            let retry = [.history(works: false)] + dictation() + [.remove(scope()), .retry(.newest)] + results()
            // Retried again while the text of the first retry still waits to be saved.
            return next() % 2 == 0 ? retry : retry + [.retry(.newest), .history(works: true), .saveAgain] + results()
        case 4: return [.review] + results() + [.closeReview]
        case 6: return [.remove(scope()), .wait(pick([(1, 0), (1, 5)]))]
        case 7: // Cancel while Return waits to be pressed.
            return [.output(.cursor), .sendsWithShift(true), .arrive(pick([(1, 0), (1, 1)])), .press, .wait(1), .shift, .release, .wait(0.4),
                    .speech(.words), .refinement(.words), pick([(3, .cancel), (1, .quit)])]
        case 9: // Quits before the words are known, while they are refined, or after they were pasted.
            let moment = next() % 3
            return [.output(.cursor), .refines(moment == 1), .sendsWithShift(true), .arrive(pick([(1, 0), (1, 1)])), .press, .wait(1), .shift,
                    .release, .wait(0.4)] + (moment == 0 ? [] : [.speech(.words)]) + [.quit]
        case 10: // Leaves in the middle and comes back to the same app or another one, before or after the words are known.
            let words: [SequenceStep] = [.speech(.words), .refinement(.words)]
            let start: [SequenceStep] = [.sendsWithShift(next() % 2 == 0)] + (next() % 3 == 0 ? [.leave] : []) + [pick([(1, .press), (1, .toggle)]), .wait(1)]
            // The shortcut lets go for the same reason, before or after. Or the person left during processing.
            var leaving: [SequenceStep] = [.shift]
            switch next() % 7 {
            case 0: leaving += [.release, .sleeps]
            case 1: leaving += [.sleeps, .release]
            case 2: leaving += [.release, .wait(0.4), .sleeps]
            case 3: leaving += [.release, .wait(0.4)] + words + [.sleeps]
            default: leaving += [.sleeps]
            }
            switch next() % 6 {
            case 0, 1: leaving.append(.command)
            case 2, 3: leaving += words + [pick([(1, .press), (1, .toggle)])]
            default: break
            }
            let back: [SequenceStep] = [.wakes] + (next() % 2 == 0 ? [.arrive(place())] : [])
            return start + leaving + (next() % 2 == 0 ? words + back : back + words)
        case 11: // A text that reached neither the app nor the clipboard, while History refuses it as well.
            let ending: [SequenceStep] = next() % 2 == 0 ? [] : [.history(works: true), .saveAgain]
            return [.output(.cursor), .wakes, .arrive(pick([(2, 0), (2, 1), (1, 3)])), .pastes(arrive: false), .replacesClipboard(true), .history(works: false),
                    .historySlow(next() % 3 == 0)] + dictation() + [.historySlow(false), .replacesClipboard(false), .pastes(arrive: true)] + ending
        case 12: return ignoredPress()
        case 13: return escape()
        case 8: // Cancel while an app that cannot confirm a paste still reads the clipboard.
            return [.output(.cursor), .arrive(2), .press, .wait(1), .release, .wait(0.4), .speech(.words), .refinement(.words),
                    .press, .wait(0.5), .release, .wait(0.4), .speech(.words), .refinement(.words), .cancel]
        default:
            // The first text is saved at any moment of the next dictation. Often its output fails.
            var next = dictation()
            next.insert(.historySlow(false), at: Int(self.next() % UInt64(next.count + 1)))
            let failing: [SequenceStep] = self.next() % 2 == 0 ? [] : [.output(pick([(1, .script), (1, .file)])), .outputs(work: false)]
            let changed: [SequenceStep] = self.next() % 2 == 0 ? [] : [setting()]
            return failing + [.historySlow(true)] + dictation() + changed + next
        }
    }

    /// The shortcut again while the earlier dictation still stops, is processed or has just ended (AD-378).
    private mutating func ignoredPress() -> [SequenceStep] {
        let press = pick([(3, SequenceStep.press), (1, .toggle)])
        let held: Double = pick([(1, 0.1), (1, 0.2), (3, 0.5), (1, 1)])
        let (before, after): ([SequenceStep], [SequenceStep]) = switch next() % 5 {
        case 0: ([.pastes(arrive: false)], [.pastes(arrive: true)])
        case 1: ([.historySlow(true)], [.historySlow(false)])
        case 2: ([.output(.file), .outputs(work: false), .historySlow(true)], [.historySlow(false), .outputs(work: true), .output(.cursor)])
        default: ([], [])
        }
        let start: [SequenceStep] = [.wakes, .arrive(place()), .press, .wait(1), .release]
        let words: [SequenceStep] = [.speech(.words), .refinement(.words)]
        let middle: [SequenceStep] = switch next() % 5 {
        case 0: start + [.wait(0.1), .press, .wait(held), .release, .wait(0.4)] + results()
        case 1: start + [.wait(0.4), .press, .wait(0.1)] + words + [.wait(held), .release]
        case 2: [.wakes, .arrive(place()), .press, .wait(31), press, .wait(held), .release] + results()
        case 3: start + [.wait(0.4), press, .wait(held)] + results() + [.release]
        default: start + [.wait(0.4), press, .wait(held), .release, press, .wait(held), .release] + results()
        }
        return before + middle + after
    }

    /// Esc tapped or held while a dictation records, also across its end (AD-384).
    private mutating func escape() -> [SequenceStep] {
        let start: [SequenceStep] = [.wakes, .output(.cursor), .arrive(place()), .press, .wait(pick([(1, 0.2), (3, 1), (1, 4)]))]
        let stop: [SequenceStep] = [.release, .wait(0.4)], words: [SequenceStep] = [.speech(.words), .refinement(.words)]
        let held: Double = pick([(1, 0.1), (2, 0.5), (1, 0.7), (3, 1)])
        switch next() % 9 {
        case 0, 1: // Pressed for another app, once or several times.
            let taps = (0...(next() % 4)).flatMap { _ in [SequenceStep.escDown, .wait(pick([(3, 0.1), (1, 0.7)])), .escUp, .wait(pick([(2, 0.2), (1, 2.5), (1, 4)]))] }
            return start + taps + stop + results()
        case 2: return start + [.escDown, .wait(held), .escUp] + stop + results()
        case 3: return start + [.escDown, .wait(0.3)] + stop + [.wait(held), .escUp] + results()
        case 4: return start + [.refines(true), .escDown, .wait(0.1)] + stop + [.speech(.words), .wait(held), .escUp, .refinement(.words)]
        case 5: // Held into the moment in which Return waits, or pressed only then.
            let first: [SequenceStep] = [.sendsWithShift(true), .refines(false)] + start + [.shift]
            switch next() % 3 {
            case 0: return first + [.escDown] + stop + words + [.wait(0.5), .escUp]
            case 1: return first + stop + words + [.escDown, .wait(0.1), .escUp, .wait(1)]
            default: // Its time is over only after the send's.
                return first + [.release, .wait(0.25), .escDown, .wait(0.15)] + words + [.wait(pick([(1, 0.3), (2, 0.65), (2, 1)])), .escUp, .wait(1)]
            }
        case 6: // A busy app hears of the release just after the time was over.
            return start + [.escDown, .wait(0.82), .escUp] + (next() % 2 == 0 ? [] : [.escDown, .wait(held), .escUp]) + stop + results()
        case 7: return start + [.escDown, .wait(0.3), .sleeps, .wait(1), .wakes] + results()
        default: // The hint gives way to what Shift changed.
            return [.sendsWithShift(true)] + start + [.escDown, .wait(0.1), .escUp, .shift, .wait(0.2)] + stop + results()
        }
    }

    private mutating func dictation() -> [SequenceStep] {
        let holds = next() % 3 != 0
        let seconds: Double = pick([(1, 0.1), (3, 1), (5, 2), (3, 5), (2, 12), (1, 40)])
        var steps: [SequenceStep] = []
        if next() % 8 == 0 { steps += [.unload] }
        if next() % 6 == 0 { steps += [.leave] }
        steps.append(holds ? .press : .toggle)
        if steps.contains(.unload) { steps.append(.load(pick([(4, .ready), (1, .fails)]))) }
        if steps.contains(.leave), next() % 2 == 0 { steps += [.wait(0.5), .arrive(place())] }
        steps.append(.wait(seconds))
        if next() % 4 == 0 { steps.append(.shift) }
        if next() % 10 == 0 { steps.append(.cutsOut(pick([(2, 0.5), (3, 2), (1, 10)]))) }
        steps.append(pick([(14, holds ? .release : .toggle), (1, .cancel), (1, .interrupt)]))
        if steps.contains(.leave), !steps.contains(where: { if case .arrive = $0 { true } else { false } }) { steps.append(.arrive(place())) }
        return steps + [.wait(0.4)] + results()
    }

    private mutating func results() -> [SequenceStep] {
        // While the words are refined, a moment that random interruptions rarely hit.
        if next() % 12 == 0 { return [.speech(.words), pick([(2, .cancel), (1, .quit)])] }
        return [.speech(pick([(7, .words), (2, .nothing), (3, .fails)])),
         .refinement(pick([(4, .words), (1, .fails), (1, .timesOut)])),
         .wait(pick([(2, 0), (2, 1), (2, 3), (1, 10)]))]
    }

    private mutating func place() -> Int { pick([(4, 0), (3, 1), (2, 2), (1, 3)]) }
    private mutating func scope() -> DataCleanupScope { pick([(3, .history), (1, .audio), (1, .historyAndAudio)]) }

    private mutating func setting() -> SequenceStep {
        switch next() % 6 {
        case 0, 1: .refines(next() % 3 != 0)
        case 2, 3: .output(pick([(3, .cursor), (1, .copy), (1, .script), (1, .file)]))
        case 4: .outputs(work: next() % 2 == 0)
        default: .sendsWithShift(next() % 2 == 0)
        }
    }

    private mutating func interruption() -> SequenceStep {
        switch pick([(4, 0), (4, 1), (4, 2), (4, 3), (2, 4), (3, 5), (2, 6), (2, 7), (2, 8), (2, 9), (2, 10), (2, 11), (3, 12), (1, 13), (2, 14), (1, 15), (1, 16), (2, 17), (1, 18), (1, 19), (1, 20), (2, 21), (2, 22), (1, 23), (2, 24), (2, 25), (1, 26)]) {
        case 0: .cancel
        case 1: .press
        case 2: .release
        case 3: .arrive(place())
        case 4: .toggle
        case 5: setting()
        case 6: .leave
        case 7: .type
        case 8: .pastes(arrive: next() % 2 == 0)
        case 9: .userCopies
        case 10: .cutsOut(pick([(2, 0.5), (3, 2), (1, 10)]))
        case 11: .interrupt
        case 12: .history(works: next() % 2 == 0)
        case 13: .historySlow(next() % 2 == 0)
        case 14: .saveAgain
        case 15: .discard(pick([(1, .oldest), (1, .newest)]))
        case 16: .remove(scope())
        case 17: pick([(2, .room(silent: next() % 2 == 0)), (1, .stubborn(next() % 2 == 0)), (1, .microphone(works: next() % 3 != 0)), (2, .shift)])
        case 18: .copyLast
        case 20: .quit
        case 21: .sleeps
        case 22: .wakes
        case 23: .command
        case 24: .escDown
        case 25, 26: .escUp
        default: .wait(pick([(1, 0.1), (2, 2), (1, 6)]))
        }
    }
}
#endif
