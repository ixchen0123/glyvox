import Foundation
@testable import GlyvoxCore
import XCTest

/// Changes to a transcript that are not saved yet stay until they are saved or given up (AD-363):
/// a blocked dictation, a menu command or another page takes the editor away, never the words.
///
/// The random orders print a failing seed and the steps that led there, ready to paste into a test
/// below. `GLYVOX_LONG_TESTS=1` runs many more seeds; `GLYVOX_SEQUENCE_SEEDS=12-40` chooses them.
@MainActor
final class TranscriptDraftTests: XCTestCase {
    private static var done: [DraftStep.Kind: Int] = [:]
    private static let isLong = ProcessInfo.processInfo.environment["GLYVOX_LONG_TESTS"] == "1"

    private static var seeds: ClosedRange<UInt64> {
        if let range = ProcessInfo.processInfo.environment["GLYVOX_SEQUENCE_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }),
           let first = range.first, let last = range.last, first <= last { return first...last }
        return 1...(isLong ? 1_000 : 60)
    }

    func testRandomOrdersKeepWhatWasTyped() async {
        Self.done = [:]
        let seeds = Self.seeds
        let watchdog = SequenceWatchdog()
        defer { watchdog.stop() }
        let deadline = ContinuousClock.now + .seconds(Self.isLong ? 1_200 : 120)
        var failures: [DraftViolation.Rule: (seed: UInt64, steps: [DraftStep], detail: String, count: Int)] = [:]
        for seed in seeds {
            guard ContinuousClock.now < deadline else { XCTFail("Time ran out before seed \(seed) of \(seeds)"); break }
            let steps = Self.steps(seed: seed)
            guard let (violation, count) = await Self.violation(in: steps) else { continue }
            let known = failures[violation.rule]
            // One fault breaks many seeds; the shortest says most.
            let isShorter = known.map { count < $0.steps.count } ?? true
            failures[violation.rule] = isShorter ? (seed, Array(steps.prefix(count)), violation.detail, (known?.count ?? 0) + 1)
                : known.map { ($0.seed, $0.steps, $0.detail, $0.count + 1) }
        }
        let counts = DraftStep.Kind.allCases.map { "\($0.rawValue) \(Self.done[$0] ?? 0)" }.joined(separator: ", ")
        print("TranscriptDraftTests steps: \(counts)")
        if seeds.count >= 60 {
            let missing = DraftStep.Kind.allCases.filter { Self.done[$0] == nil }
            XCTAssertTrue(missing.isEmpty, "No sequence ever ran \(missing.map(\.rawValue)), so these rules prove nothing there")
        }
        for (rule, failure) in failures.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let shortest = await Self.shorten(failure.steps, rule: rule)
            XCTFail("\(rule.rawValue). \(failure.count) of \(seeds.count) seeds.\n Seed \(failure.seed): \(shortest)\n \(failure.detail)")
        }
    }

    // MARK: - The editor goes away

    func testWhatTakesTheEditorAwayLeavesTheChanges() async {
        for kind in [DraftStep.Kind.leavePage, .closeWindow, .commandCleanup, .cleanUpAudio] {
            await assertHolds([.step(.open), .step(.typeTitle), .step(.typeName), .step(.typeText, .first, .second), .step(.assign), .step(kind),
                               .step(.quit), .step(.open), .step(.save), .step(.quit)])
        }
    }

    func testABatchCanStillBeUndoneAfterwards() async {
        await assertHolds([.step(.open), .step(.assignAll), .step(.leavePage), .step(.open), .step(.undo), .step(.quit)])
        await assertHolds([.step(.open), .step(.typeTitle), .step(.assignAll), .step(.assign), .step(.undo), .step(.save)])
    }

    func testTwoTranscriptsWaitApart() async {
        await assertHolds([.step(.open), .step(.typeText), .step(.leavePage), .step(.open, .second), .step(.typeTitle), .step(.discard),
                           .step(.commandEdit, .second), .step(.commandEdit), .step(.open), .step(.save), .step(.commandEdit)])
    }

    func testTextTypedBackIsNoChange() async {
        await assertHolds([.step(.open), .step(.typeText), .step(.typeSaved), .step(.quit), .step(.commandEdit)])
    }

    // MARK: - The saved version changes meanwhile

    func testAFinishedSummaryKeepsTheChanges() async {
        await assertHolds([.step(.open), .step(.typeText), .step(.summaryArrives), .step(.save)])
        await assertHolds([.step(.open), .step(.typeText), .step(.leavePage), .step(.summaryArrives), .step(.open), .step(.save)])
    }

    func testAChangeMadeElsewhereIsToldBeforeItIsReplaced() async {
        await assertHolds([.step(.open), .step(.typeText), .step(.changeElsewhere), .step(.save)])
        await assertHolds([.step(.open), .step(.typeText), .step(.changeElsewhere), .step(.loadSaved), .step(.quit)])
        // Nobody could have been told yet, so the first press only says so.
        await assertHolds([.step(.open), .step(.typeText), .step(.changeUnnoticed), .step(.save), .step(.save)])
        await assertHolds([.step(.open), .step(.typeText), .step(.typeName), .step(.changeUnnoticed), .step(.save), .step(.loadSaved), .step(.save)])
        // Another passage changed: both changes stay.
        await assertHolds([.step(.open), .step(.typeText), .step(.changeUnnoticed, .first, .second), .step(.save)])
    }

    func testTheSameChangeMadeElsewhereNeedsNoSaving() async {
        await assertHolds([.step(.open), .step(.typeText), .step(.sameElsewhere), .step(.quit)])
    }

    // MARK: - Commands and deletions

    func testCommandsLeaveAChangedTranscriptAlone() async {
        await assertHolds([.step(.open), .step(.typeText), .step(.leavePage), .step(.commandEdit), .step(.commandRename), .step(.commandSpeakers),
                           .step(.commandDelete), .step(.commandRename, .second), .step(.commandDelete, .second)])
    }

    func testChangesGoWithTheirTranscript() async {
        await assertHolds([.step(.open), .step(.typeText), .step(.deleteElsewhere), .step(.quit)])
        await assertHolds([.step(.open), .step(.typeText), .step(.cleanUpHistory), .step(.quit)])
    }

    /// The rows are gone, but nobody was asked: the text is still there to copy.
    func testATranscriptThatDisappearedKeepsItsTextInTheEditor() throws {
        let (fixture, history, document) = try Self.transcript()
        defer { fixture.tearDown() }
        let drafts = fixture.container.navigation.drafts
        drafts.changeTranscript(document) { document, _ in document.turns[0].editedText = "Typed" }
        try history.deleteDocument(id: document.id)
        XCTAssertThrowsError(try drafts.saveTranscript(document.id, to: history)) { XCTAssertEqual($0 as? TranscriptDraftError, .deleted) }
        XCTAssertEqual(drafts.transcripts[document.id]?.document.turns[0].text, "Typed")
        XCTAssertNil(try history.document(id: document.id), "Saving must not bring it back")
    }

    func testAResetForgetsThem() async throws {
        let (fixture, _, document) = try Self.transcript()
        defer { fixture.tearDown() }
        let app = fixture.container
        app.navigation.drafts.changeTranscript(document) { document, _ in document.title = "Typed" }
        await app.performCleanup(.reset)
        XCTAssertEqual(app.cleanup.finishedScope, .reset)
        XCTAssertFalse(app.navigation.drafts.hasUnsavedTranscripts)
        XCTAssertEqual(QuitReview.pending(in: app), [])
    }

    // MARK: - Names

    /// Emptying a name that was never saved restores the usual label; Add Speaker saves an empty one.
    func testAnEmptiedNameIsNoChangeUnlessItAddsASpeaker() throws {
        let (fixture, history, document) = try Self.transcript()
        defer { fixture.tearDown() }
        let drafts = fixture.container.navigation.drafts
        XCTAssertNil(document.speakerNames["1"])
        drafts.changeTranscript(document) { document, _ in document.setSpeakerName("A", for: "1") }
        XCTAssertTrue(drafts.isEdited(transcript: document.id))
        drafts.changeTranscript(document) { document, _ in document.setSpeakerName("", for: "1") }
        XCTAssertFalse(drafts.isEdited(transcript: document.id))
        drafts.changeTranscript(document) { document, _ in document.setSpeakerName("", for: "2") }
        XCTAssertEqual(try drafts.saveTranscript(document.id, to: history)?.speakerNames, ["2": ""])
        XCTAssertFalse(drafts.hasUnsavedTranscripts)
    }

    // MARK: - Quitting

    func testQuittingSaysWhatWouldBeLost() throws {
        let (fixture, _, document) = try Self.transcript()
        defer { fixture.tearDown() }
        let app = fixture.container
        let first = QuitReview(work: QuitReview.pending(in: app), wait: .initial)
        XCTAssertFalse(first.shouldConfirm)
        app.navigation.drafts.changeTranscript(document) { document, _ in document.title = "Typed" }
        let work = QuitReview.pending(in: app)
        XCTAssertEqual(work, [.unsavedTranscripts])
        XCTAssertFalse(first.covers(work))
        let question = QuitReview(work: work, wait: .initial)
        XCTAssertTrue(question.shouldConfirm)
        XCTAssertEqual(question.message, "Changes to a transcript are not saved. If you quit now, they will be lost. "
                                       + "To keep them, open the transcript marked “Unsaved changes” and save.")
        XCTAssertEqual(question.quitTitle, "Quit and Discard")
        XCTAssertFalse(QuitReview(work: [.downloads], wait: .initial).covers(work), "An earlier answer did not cover them")
        app.navigation.drafts.discardTranscript(document.id)
        XCTAssertEqual(QuitReview.pending(in: app), [])
    }

    // MARK: - Running and shortening

    private static func transcript() throws -> (IsolatedContainer, HistoryStore, TranscriptDocument) {
        let fixture = IsolatedContainer(transcriber: { DraftSpeech(id: $0.engineID) })
        let history = try XCTUnwrap(fixture.container.history)
        let asset = try history.saveRecording(samples: [Float](repeating: 0.1, count: 1_600), source: .imported)
        var document = try history.createDocument(asset: asset, title: "Weekly", configuration: MediaConfiguration(identifySpeakers: true))
        document.words = [.init(start: 0, end: 0.4, text: "Hello", speaker: "1")]
        document.rebuildTurns()
        document.stage = .completed
        document.transcriptionComplete = true
        return (fixture, history, try history.updateDocument(document))
    }

    private static func violation(in steps: [DraftStep]) async -> (DraftViolation, Int)? {
        var count = 0
        do {
            let world = try TranscriptDraftWorld()
            defer {
                done.merge(world.done, uniquingKeysWith: +)
                world.close()
            }
            do {
                for step in steps {
                    count += 1
                    SequenceWatchdog.beat("step \(count) of \(steps)")
                    try await OperationDeadline.run(seconds: 20) { try await world.run(step) }
                }
                return nil
            } catch let violation as DraftViolation { return (violation, count) } catch {
                return (DraftViolation(rule: .stepsEnd, detail: "\(error)\n  \(world.state)"), count)
            }
        } catch { return (DraftViolation(rule: .stepsEnd, detail: "The test itself failed: \(error)"), count) }
    }

    /// Leaves out one step after another for as long as the same rule still breaks.
    private static func shorten(_ steps: [DraftStep], rule: DraftViolation.Rule) async -> [DraftStep] {
        let deadline = ContinuousClock.now + .seconds(60)
        var best = steps, index = 0
        while index < best.count, ContinuousClock.now < deadline {
            var fewer = best
            fewer.remove(at: index)
            if let (violation, count) = await violation(in: fewer), violation.rule == rule { best = Array(fewer.prefix(count)) } else { index += 1 }
        }
        return best
    }

    /// Every step must really run: a fixed test whose steps are skipped proves nothing.
    private func assertHolds(_ steps: [DraftStep], file: StaticString = #filePath, line: UInt = #line) async {
        let before = Self.done
        if let (violation, count) = await Self.violation(in: steps) {
            XCTFail("\(violation.rule.rawValue) after step \(count) of \(steps)\n \(violation.detail)", file: file, line: line)
            return
        }
        for (kind, group) in Dictionary(grouping: steps, by: \.kind) where Self.done[kind, default: 0] - before[kind, default: 0] < group.count {
            XCTFail("\(kind.rawValue) was skipped", file: file, line: line)
        }
    }

    /// Typing and coming back happen most; everything else comes in between.
    private static func steps(seed: UInt64) -> [DraftStep] {
        var random = EditSequenceGenerator(seed: seed)
        let often: [DraftStep.Kind] = [.open, .typeTitle, .typeName, .typeText, .assign, .assignAll]
        // What chance alone rarely puts together.
        let scenes: [[DraftStep.Kind]] = [
            [.leavePage, .open, .typeText, .typeSaved], [.leavePage, .open, .typeText, .sameElsewhere], [.leavePage, .open, .addSpeaker, .save],
            [.leavePage, .open, .typeText, .changeElsewhere, .loadSaved], [.leavePage, .open, .typeText, .changeUnnoticed, .save],
            [.leavePage, .open, .assignAll, .assign, .undo], [.leavePage, .open, .typeText, .discard],
        ]
        var steps: [DraftStep] = []
        while steps.count < 24 {
            let roll = Int.random(in: 0..<100, using: &random)
            let kinds = roll < 15 ? scenes.randomElement(using: &random) ?? [] : [(roll < 60 ? often : DraftStep.Kind.allCases).randomElement(using: &random) ?? .open]
            let item: DraftStep.Item = Int.random(in: 0..<3, using: &random) == 0 ? .second : .first
            let place: DraftStep.Item = Bool.random(using: &random) ? .second : .first
            steps += kinds.map { .step($0, item, place) }
        }
        return steps
    }
}
