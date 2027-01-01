import Foundation
@testable import GlyvoxCore
import Synchronization
import XCTest

/// Random orders of editing and saving what people write in Glyvox: profiles, prompts, app rules,
/// vocabulary and settings (AD-326). `EditViolation.Rule` lists what must hold after every step.
///
/// A failure prints its seed and the shortest steps that repeat it, ready to paste into a test below.
/// `GLYVOX_LONG_TESTS=1` runs many more seeds; `GLYVOX_SEQUENCE_SEEDS=12-40` chooses them.
@MainActor
final class ProfileSequenceTests: XCTestCase {
    private struct Failure { let seed: UInt64; let steps: [EditStep]; let violation: EditViolation }
    /// How often each step really did something. A step whose condition never holds would
    /// otherwise look tested.
    private static var done: [EditStep.Kind: Int] = [:]
    private static let isLong = ProcessInfo.processInfo.environment["GLYVOX_LONG_TESTS"] == "1"

    private static var seeds: ClosedRange<UInt64> {
        if let range = ProcessInfo.processInfo.environment["GLYVOX_SEQUENCE_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }),
           let first = range.first, let last = range.last, first <= last { return first...last }
        return 1...(isLong ? 1_000 : 80)
    }

    func testRandomOrdersKeepWhatPeopleWrote() async throws {
        Self.done = [:]
        let seeds = Self.seeds
        let watchdog = SequenceWatchdog()
        defer { watchdog.stop() }
        let deadline = ContinuousClock.now + .seconds(Self.isLong ? 1_200 : 120)
        let (failures, skipped) = await Self.failures(seeds: Array(seeds), until: deadline)
        if skipped > 0 { XCTFail("Time ran out: \(skipped) of \(seeds.count) seeds were not run") }

        let counts = EditStep.Kind.allCases.map { "\($0.rawValue) \(Self.done[$0] ?? 0)" }.joined(separator: ", ")
        XCTContext.runActivity(named: "Seeds \(seeds.lowerBound)-\(seeds.upperBound) ran \(counts)") { _ in }
        print("ProfileSequenceTests steps: \(counts)")
        if seeds.count >= 80 {
            let missing = EditStep.Kind.allCases.filter { Self.done[$0] == nil }
            XCTAssertTrue(missing.isEmpty, "No sequence ever ran \(missing.map(\.rawValue)), so these rules prove nothing there")
        }
        // One report for each rule: one fault breaks many seeds.
        for (rule, group) in Dictionary(grouping: failures, by: \.violation.rule).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            guard let first = group.min(by: { $0.steps.count < $1.steps.count }) else { continue }
            let shortest = await Self.shorten(first, until: .now + .seconds(60))
            XCTFail("\(rule.rawValue). \(group.count) of \(seeds.count) seeds.\n Seed \(shortest.seed): \(shortest.steps)\n \(shortest.violation.detail)")
        }
    }

    /// Neighbouring seeds once shared all but one of their numbers, so many seeds tried little.
    func testSeedsShareNoNumbers() {
        let numbers = (1...2_000 as ClosedRange<UInt64>).flatMap { seed in
            var random = EditSequenceGenerator(seed: seed)
            return (0..<64).map { _ in random.next() }
        }
        XCTAssertEqual(Set(numbers).count, numbers.count)
    }

    // MARK: - Running and shortening

    private static func failures(seeds: [UInt64], until deadline: ContinuousClock.Instant) async -> ([Failure], skipped: Int) {
        let workers = 8
        let work = (0..<workers).map { worker in
            Task { @MainActor in
                var found: [Failure] = [], skipped = 0
                for index in stride(from: worker, to: seeds.count, by: workers) {
                    guard ContinuousClock.now < deadline else { skipped += 1; continue }
                    let steps = EditSequenceGenerator.steps(seed: seeds[index])
                    if let (violation, count) = await violation(in: steps) {
                        found.append(Failure(seed: seeds[index], steps: Array(steps.prefix(count)), violation: violation))
                    }
                }
                return (found, skipped)
            }
        }
        var found: [Failure] = [], skipped = 0
        for task in work {
            let part = await task.value
            found += part.0
            skipped += part.1
        }
        return (found, skipped)
    }

    /// The first broken rule and how many steps it took. A step that does not end breaks one too.
    private static func violation(in steps: [EditStep]) async -> (EditViolation, Int)? {
        var count = 0
        do {
            let world = try ProfileSequenceWorld()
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
                try await OperationDeadline.run(seconds: 20) { try await world.finish() }
                return nil
            } catch let violation as EditViolation { return (violation, count) } catch {
                return (EditViolation(rule: .stepsEnd, detail: "\(error)\n  \(world.state)"), count)
            }
        } catch { return (EditViolation(rule: .stepsEnd, detail: "The test itself failed: \(error)"), count) }
    }

    /// Leaves out steps for as long as the same rule still breaks.
    private static func shorten(_ failure: Failure, until deadline: ContinuousClock.Instant) async -> Failure {
        var best = failure
        var size = max(1, best.steps.count / 2)
        while true {
            var start = 0, removed = false
            while start < best.steps.count {
                guard ContinuousClock.now < deadline else { return best }
                var steps = best.steps
                steps.removeSubrange(start..<min(start + size, steps.count))
                if let (violation, count) = await violation(in: steps), violation.rule == best.violation.rule {
                    best = Failure(seed: best.seed, steps: Array(steps.prefix(count)), violation: violation)
                    removed = true
                } else { start += size }
            }
            if size == 1, !removed { return best }
            size = max(1, size / 2)
        }
    }

    /// Every step must really run: a fixed test whose steps are skipped proves nothing.
    private func assertHolds(_ steps: [EditStep], file: StaticString = #filePath, line: UInt = #line) async {
        let before = Self.done
        if let (violation, count) = await Self.violation(in: steps) {
            XCTFail("\(violation.rule.rawValue) after step \(count) of \(steps)\n \(violation.detail)", file: file, line: line)
            return
        }
        for (kind, group) in Dictionary(grouping: steps, by: \.kind) where Self.done[kind, default: 0] - before[kind, default: 0] < group.count {
            XCTFail("\(kind.rawValue) was skipped", file: file, line: line)
        }
    }

    /// The rules themselves see an ordinary day without complaint.
    func testAnOrdinaryDayBreaksNoRule() async {
        await assertHolds([.step(.newProfile), .step(.typeName), .step(.finishName), .step(.typeInstructions), .step(.useProfile),
                           .step(.openBase), .step(.typeBase), .step(.saveBase), .step(.typeWord), .step(.addWord), .step(.quit)])
    }

    // MARK: - What was typed

    func testAnUnfinishedPromptSurvivesLeavingThePage() async {
        await assertHolds([.step(.openBase), .step(.typeBase), .step(.leavePage)])
        await assertHolds([.step(.openNotes), .step(.typeNote, .first), .step(.leavePage), .step(.commandUse, .last)])
    }

    func testSavingOneNoteKeepsAnotherThatTheCommandChanged() async {
        await assertHolds([.step(.openNotes), .step(.typeNote, .first), .step(.commandSetNote, .last), .step(.saveNotes)])
    }

    func testAPromptChangedByTheCommandIsNotReplacedInSilence() async {
        await assertHolds([.step(.openBase), .step(.typeBase), .step(.commandSetBase), .step(.loadSavedBase)])
        await assertHolds([.step(.openNotes), .step(.typeNote, .last), .step(.commandSetNote, .last), .step(.loadSavedNote, .last)])
    }

    func testTextThatACommandSavedMeanwhileDoesNotTurnUpAgain() async {
        await assertHolds([.step(.openBase), .step(.typeBase, .shown, .plain), .step(.commandSetBase, .shown, .plain), .step(.leavePage),
                           .step(.addRule), .step(.commandResetPrompts)])
        await assertHolds([.step(.openNotes), .step(.typeNote, .first, .plain), .step(.commandSetNote, .first, .plain), .step(.leavePage),
                           .step(.addRule), .step(.commandResetPrompts)])
    }

    func testAnUntouchedEditorDoesNotUndoTheCommand() async {
        await assertHolds([.step(.openBase), .step(.commandSetBase), .step(.leavePage)])
    }

    func testATakenNameStaysInItsField() async {
        await assertHolds([.step(.newProfile), .step(.typeName, .shown, .taken), .step(.finishName), .step(.leavePage)])
        await assertHolds([.step(.newProfile), .step(.typeName, .shown, .taken), .step(.quit)])
        await assertHolds([.step(.newProfile), .step(.typeName, .shown, .taken), .step(.leavePage), .step(.beginRename)])
    }

    func testQuittingSavesANameThatIsStillBeingTyped() async {
        await assertHolds([.step(.newProfile), .step(.typeName), .step(.quit)])
    }

    func testAProfileDeletedByTheCommandLeavesThePageOnTheOneInUse() async {
        await assertHolds([.step(.newProfile), .step(.finishName), .step(.commandDelete), .step(.typeInstructions)])
        await assertHolds([.step(.newProfile), .step(.typeName), .step(.commandDelete), .step(.typeInstructions)])
    }

    func testAWordThatExistsStaysInItsRowWithTheReason() async {
        await assertHolds([.step(.typeWord, .shown, .plain), .step(.addWord), .step(.typeWord, .shown, .shouting), .step(.addWord)])
        await assertHolds([.step(.typeWord, .shown, .plain), .step(.addWord), .step(.typeWord, .shown, .wide), .step(.addWord)])
        await assertHolds([.step(.typeWord, .shown, .ano), .step(.addWord), .step(.typeWord, .shown, .año), .step(.addWord)])
        await assertHolds([.step(.typeWord, .shown, .spaces), .step(.addWord), .step(.crash)])
    }

    func testANumberFieldDoesNotUndoAChangeMadeElsewhere() async {
        await assertHolds([.step(.typeNumber), .step(.finishNumber), .step(.commandSetNumber, .first), .step(.leavePage)])
        await assertHolds([.step(.enterNumber), .step(.commandSetNumber, .first), .step(.leavePage)])
        await assertHolds([.step(.typeNumber, .first), .step(.leavePage)])
        await assertHolds([.step(.typeNumber, .first), .step(.quit)])
    }

    // MARK: - What was deleted

    func testUndoDoesNotBringBackWhatChangedMeanwhile() async {
        let word: [EditStep] = [.step(.typeWord, .shown, .plain), .step(.addWord)]
        await assertHolds(word + [.step(.removeWord), .step(.commandAddWord, .shown, .shouting), .step(.undoRemoval)])
        await assertHolds([.step(.commandAddWord), .step(.removeWord), .step(.commandEditWord), .step(.undoRemoval)])
        await assertHolds([.step(.commandAddWord), .step(.removeWord), .step(.commandRemoveWord), .step(.undoRemoval)])
    }

    func testNothingBringsDataBackAfterAReset() async {
        await assertHolds([.step(.newProfile), .step(.finishName), .step(.typeWord), .step(.addWord), .step(.reset),
                           .step(.commandCreate), .step(.commandAddWord), .step(.commandRetry), .step(.quit)])
        // The stores can still hold a change that never reached the disk.
        await assertHolds([.step(.diskFails), .step(.typeInstructions), .step(.commandAddWord), .step(.diskWorks), .step(.reset),
                           .step(.commandRetry), .step(.quit)])
        // The typed name was taken when the page went away and is free again now.
        await assertHolds([.step(.newProfile), .step(.typeName, .shown, .taken), .step(.leavePage), .step(.commandRename, .first), .step(.reset),
                           .step(.quit)])
    }

    // MARK: - Names, rules and settings

    func testOneAppHasOneRuleHoweverItsIdentifierIsWritten() async {
        await assertHolds([.step(.addRule, .first), .step(.newProfile), .step(.addRule, .last)])
        await assertHolds([.step(.addRule, .first), .step(.newProfile), .step(.toggleRules), .step(.addRule, .last),
                           .step(.startDictation, .first), .step(.finishDictation)])
    }

    func testResettingAProfileTakesNoNameThatIsInUse() async {
        await assertHolds([.step(.commandRename, .first), .step(.commandCreate, .shown, .taken), .step(.commandResetProfile, .first)])
        await assertHolds([.step(.commandRename, .first), .step(.newProfile), .step(.typeName, .shown, .taken), .step(.finishName),
                           .step(.chooseProfile, .first), .step(.resetProfile)])
    }

    func testARefinementChoiceDuringPracticeIsKept() async {
        await assertHolds([.step(.beginPractice), .step(.chooseRefinement, .last), .step(.endPractice)])
        await assertHolds([.step(.beginPractice), .step(.chooseRefinement, .first), .step(.crash)])
    }

    func testImportingAWordDoesNotSwallowAnother() async {
        await assertHolds([.step(.commandAddWord, .shown, .ano), .step(.commandImportWords, .shown, .año)])
    }

    // MARK: - A list of words

    func testSeveralPastedLinesOpenTheListAndStayUntilTheyAreAdded() async {
        await assertHolds([.step(.typeWord, .shown, .lines), .step(.leavePage), .step(.quit), .step(.openList), .step(.cancelList)])
        await assertHolds([.step(.openList), .step(.typeList), .step(.leavePage), .step(.commandAddWord, .shown, .plain), .step(.openList), .step(.addList), .step(.crash)])
    }

    func testTakingBackAListKeepsWhatCameFromElsewhere() async {
        await assertHolds([.step(.commandAddWord, .shown, .plain), .step(.openList), .step(.typeList, .shown, .shouting), .step(.addList), .step(.commandEditWord, .last),
                           .step(.commandImportList, .first, .plain), .step(.undoList), .step(.crash)])
        await assertHolds([.step(.openList), .step(.typeList, .shown, .año), .step(.addList), .step(.commandRemoveWord, .first), .step(.undoList)])
    }

    func testAFileThatArrivesAfterItsWindowClosedIsLeftOut() async throws {
        let drafts = EditingDrafts(), file = TestScratch.directory.appendingPathComponent("words-\(UUID().uuidString).txt")
        try "Glyvox".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let cancelled = drafts.wordListID
        await drafts.openList(file, for: cancelled)
        XCTAssertEqual(drafts.wordList.text, "Glyvox")
        drafts.discardList()
        await drafts.openList(file, for: cancelled)
        await drafts.openList(file.appendingPathExtension("missing"), for: cancelled)
        XCTAssertTrue(drafts.wordList.isEmpty)
        XCTAssertNil(drafts.wordListProblem)

        drafts.typeList("Kestrel")
        let closed = drafts.wordListID
        drafts.closeList()
        await drafts.openList(file, for: closed)
        XCTAssertEqual(drafts.wordList.text, "Kestrel", "What was typed is there when the window opens again")
    }

    /// A pipe that nobody has written to yet is like a file that iCloud still has to download.
    func testAFileThatTakesLongNeverReplacesWhatCameAfterIt() async throws {
        let folder = TestScratch.directory.appendingPathComponent("words-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pipe = folder.appendingPathComponent("slow.txt"), file = folder.appendingPathComponent("words.txt")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        try "Glyvox".write(to: file, atomically: true, encoding: .utf8)
        func read(_ drafts: EditingDrafts, meanwhile: () async -> Void) async throws -> String {
            let slow = Task { await drafts.openList(pipe, for: drafts.wordListID) }
            while drafts.listBeingRead == nil { await Task.yield() }
            await meanwhile()
            let writer = try FileHandle(forWritingTo: pipe)
            try writer.write(contentsOf: Data("Kestrel".utf8))
            try writer.close()
            await slow.value
            XCTAssertNil(drafts.listBeingRead)
            return drafts.wordList.text
        }
        let waited = EditingDrafts(), typed = EditingDrafts(), chosen = EditingDrafts()
        let arrived = try await read(waited) {}
        XCTAssertEqual(arrived, "Kestrel")
        let kept = try await read(typed) { typed.typeList("Chen") }
        XCTAssertEqual(kept, "Chen")
        let last = try await read(chosen) { await chosen.openList(file, for: chosen.wordListID) }
        XCTAssertEqual(last, "Glyvox")
    }

    func testOnlyTheListThatWasShownIsAdded() async throws {
        let folder = TestScratch.directory.appendingPathComponent("words-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let drafts = EditingDrafts(), store = DictionaryStore(directory: folder)
        drafts.typeList("Glyvox")
        let found = await drafts.wordList.checked(against: store.entries), shown = try XCTUnwrap(found)
        drafts.typeList("Glyvox\nChen")
        XCTAssertNil(drafts.addList(shown, to: store))
        drafts.typeList("Glyvox")
        store.add(spelling: "Kestrel")
        XCTAssertNil(drafts.addList(shown, to: store), "Vocabulary changed meanwhile")
        XCTAssertEqual(store.entries.map(\.term), ["Kestrel"])
        XCTAssertEqual(drafts.wordList.text, "Glyvox")
        XCTAssertNil(drafts.wordListProblem)
    }

    func testAListThatCannotBeSavedAddsNothing() async {
        await assertHolds([.step(.openList), .step(.typeList), .step(.diskFails), .step(.addList), .step(.commandImportList), .step(.diskWorks), .step(.addList), .step(.crash)])
        await assertHolds([.step(.blockVocabulary), .step(.commandImportList), .step(.openList), .step(.typeList), .step(.addList), .step(.cancelList), .step(.unblock), .step(.reload)])
    }

    // MARK: - A word picked in History

    /// It waits while the person looks elsewhere, and becomes their own word, not one of a list (AD-461).
    func testAPickedWordWaitsAndBecomesThePersonsOwn() async {
        await assertHolds([.step(.pickWord), .step(.typeCorrection), .step(.typeWord), .step(.addWord), .step(.quit), .step(.addCorrection), .step(.crash)])
        await assertHolds([.step(.pickWord), .step(.typeCorrection), .step(.addCorrection), .step(.pickWord, .first), .step(.typeCorrection), .step(.addCorrection),
                           .step(.cancelCorrection), .step(.quit)])
        await assertHolds([.step(.openList), .step(.typeList, .shown, .plain), .step(.addList), .step(.pickWord), .step(.typeCorrection, .shown, .plain), .step(.addCorrection), .step(.crash)])
        await assertHolds([.step(.pickWord), .step(.typeCorrection), .step(.diskFails), .step(.addCorrection), .step(.diskWorks), .step(.addCorrection), .step(.crash)])
        await assertHolds([.step(.pickWord), .step(.typeCorrection), .step(.cleanUpHistory), .step(.quit)])
        // The same word in both fields replaces nothing.
        await assertHolds([.step(.pickWord, .shown, .año), .step(.typeCorrection, .last, .año), .step(.addCorrection)])
    }

    // MARK: - Files

    func testAFileThatCannotBeReadIsExplainedUntilSomeoneHasReadIt() async {
        await assertHolds([.step(.damageProfiles), .step(.typeInstructions), .step(.dismissNotices), .step(.quit)])
        await assertHolds([.step(.damageVocabulary), .step(.typeWord), .step(.addWord), .step(.dismissNotices)])
        await assertHolds([.step(.damageProfiles), .step(.crash), .step(.commandRetry)])
    }

    /// Trying to save again could never help, and quitting warned about changes that nobody had made (AD-358).
    func testAFileThatCouldNotBeReadIsReadAgain() async {
        await assertHolds([.step(.commandCreate), .step(.commandSetBase), .step(.blockProfiles), .step(.quit), .step(.reload), .step(.unblock), .step(.reload), .step(.crash)])
        await assertHolds([.step(.commandAddWord), .step(.blockVocabulary), .step(.quit), .step(.reload), .step(.unblock), .step(.commandRetry), .step(.commandAddWord), .step(.crash)])
        // What was changed meanwhile goes only when the person says so.
        await assertHolds([.step(.commandCreate), .step(.blockProfiles), .step(.typeInstructions), .step(.quit), .step(.unblock), .step(.commandRetry), .step(.reload),
                           .step(.reloadAnyway), .step(.typeInstructions), .step(.crash)])
        await assertHolds([.step(.commandAddWord), .step(.blockVocabulary), .step(.typeWord), .step(.addWord), .step(.removeWord), .step(.unblock), .step(.reload),
                           .step(.reloadAnyway), .step(.commandAddWord), .step(.crash)])
        await assertHolds([.step(.blockVocabulary), .step(.commandAddWord), .step(.unblock), .step(.quitAnyway), .step(.commandAddWord)])
        // Nothing comes back after a reset.
        await assertHolds([.step(.commandCreate), .step(.blockProfiles), .step(.reset), .step(.commandRetry), .step(.quit)])
    }

    func testAFullDiskIsToldAndTriedAgain() async {
        await assertHolds([.step(.diskFails), .step(.typeInstructions), .step(.commandAddWord), .step(.diskWorks), .step(.retrySave), .step(.crash)])
    }

    func testRepeatingACommandDoesNotHideThatItsChangeIsNotSaved() async {
        await assertHolds([.step(.commandSetBase), .step(.diskFails), .step(.commandResetPrompts), .step(.commandResetPrompts)])
        await assertHolds([.step(.diskFails), .step(.commandRename, .first, .plain), .step(.commandRename, .first, .plain)])
        await assertHolds([.step(.diskFails), .step(.commandUse, .last), .step(.commandUse, .last), .step(.commandResetProfile, .last)])
    }

    func testANewerVersionKeepsItsFields() async {
        await assertHolds([.step(.newerProfiles), .step(.typeInstructions), .step(.commandRename, .last), .step(.addRule), .step(.crash)])
        await assertHolds([.step(.commandAddWord), .step(.newerVocabulary), .step(.commandEditWord), .step(.typeWord), .step(.addWord), .step(.crash)])
        // Seed 2258: a reset drops them, also when it reaches the disk only later.
        await assertHolds([.step(.newerProfiles), .step(.commandRename, .first, .ano), .step(.diskFails), .step(.commandResetProfile, .first),
                           .step(.diskWorks), .step(.retrySave), .step(.crash)])
    }

    // MARK: - Dictation

    func testADictationKeepsTheSetupItBeganWith() async {
        await assertHolds([.step(.commandAddWord, .shown, .plain), .step(.startDictation), .step(.typeInstructions), .step(.commandSetBase),
                           .step(.commandSetNote), .step(.commandRemoveWord), .step(.toggleRefine), .step(.bindSpeech), .step(.finishDictation)])
    }

    // MARK: - The number field

    func testANumberDraftSavesOnlyWhatWasTyped() {
        var draft = NumberDraft(600)
        draft.follow(from: 600, to: 120, isEditing: false)
        XCTAssertEqual(draft.text, "120")
        XCTAssertNil(draft.commit(over: 120, in: 10...600))
        // The keyboard may be in the field although nothing was typed.
        draft.follow(from: 120, to: 90, isEditing: true)
        XCTAssertNil(draft.commit(over: 90, in: 10...600), "Leaving an untouched field undoes nothing")
        draft.follow(from: 90, to: 120, isEditing: true)
        draft.type("45")
        draft.follow(from: 120, to: 300, isEditing: true)
        XCTAssertEqual(draft.commit(over: 300, in: 10...600), 45, "A typed number is kept")
        draft.type("9999")
        XCTAssertEqual(draft.commit(over: 45, in: 10...600), 600)
        draft.type("soon")
        XCTAssertNil(draft.commit(over: 600, in: 10...600))
        XCTAssertEqual(draft.text, "600", "What cannot be saved does not stay in the field")
    }
}

/// Ends a test whose main thread no longer answers, naming the step, instead of waiting for hours.
/// A step that only waits is stopped by its own deadline.
final class SequenceWatchdog: Sendable {
    private static let last = Mutex<(step: String, time: ContinuousClock.Instant)>(("nothing yet", .now))
    private let isRunning = Mutex(true)

    static func beat(_ step: String) { last.withLock { $0 = (step, .now) } }

    init(limit: Duration = .seconds(90)) {
        Self.beat("the first step")
        Thread.detachNewThread { [weak self] in
            while self?.isRunning.withLock(\.self) == true {
                Thread.sleep(forTimeInterval: 1)
                let last = Self.last.withLock(\.self)
                if ContinuousClock.now - last.time > limit, self?.isRunning.withLock(\.self) == true { fatalError("Stuck for \(limit) in \(last.step)") }
            }
        }
    }

    func stop() { isRunning.withLock { $0 = false } }
}

/// SplitMix64: the same seed gives the same steps on every Mac.
struct EditSequenceGenerator: RandomNumberGenerator {
    private var state: UInt64
    /// In the first scene of a seed: how often that scene has come round. Its choices follow it,
    /// so few seeds already reach them all.
    private var round: Int?
    private static let scenes = 25

    /// Never a multiple of the step below: seed 6 would then be seed 5 without its first number.
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    static func steps(seed: UInt64) -> [EditStep] {
        var random = Self(seed: seed)
        var steps: [EditStep] = []
        /// How often something else happens between two steps of a scene, in percent.
        let disturbance = random.pick([(1, 0), (3, 20), (2, 45)])
        for index in 0..<random.pick([(2, 2), (2, 3), (2, 4), (1, 6)]) {
            random.round = index == 0 ? Int(seed / UInt64(scenes)) : nil
            for step in random.scene(index == 0 ? Int(seed % UInt64(scenes)) : Int.random(in: 0..<scenes, using: &random)) {
                if Int.random(in: 0..<100, using: &random) < disturbance { steps.append(random.disturbance()) }
                steps.append(step)
            }
        }
        return steps
    }

    private mutating func pick<T>(_ choices: [(Int, T)]) -> T {
        var left = Int.random(in: 0..<choices.reduce(0) { $0 + $1.0 }, using: &self)
        for (weight, value) in choices {
            if left < weight { return value }
            left -= weight
        }
        return choices[0].1
    }
    private mutating func one(_ kinds: EditStep.Kind...) -> EditStep { step(kinds[round.map { $0 % kinds.count } ?? Int.random(in: 0..<kinds.count, using: &self)]) }
    private mutating func item() -> EditStep.Item { pick([(3, .shown), (2, .first), (2, .last)]) }
    private mutating func text() -> EditStep.Text {
        pick([(6, .fresh), (3, .plain), (2, .shouting), (1, .wide), (1, .ano), (1, .año), (2, .taken), (1, .original), (1, .empty), (1, .spaces), (1, .lines), (1, .long)])
    }
    private mutating func step(_ kind: EditStep.Kind) -> EditStep { .step(kind, item(), text()) }
    private mutating func steps(_ kinds: EditStep.Kind...) -> [EditStep] { kinds.map { step($0) } }

    /// A few steps that belong together.
    private mutating func scene(_ index: Int) -> [EditStep] {
        switch index {
        case 0: // A name.
            return steps(.chooseProfile, .beginRename, .typeName) + [one(.finishName, .leavePage, .chooseProfile, .quit, .openBase, .cancelName)]
        case 1: // A profile of one's own.
            return [step(.newProfile), step(.typeName), step(.finishName), step(.typeInstructions), one(.toggleRefine, .sendToCopy, .bindSpeech),
                    step(.useProfile), step(.duplicateProfile), one(.deleteProfile, .resetProfile)]
        case 2: // The base prompt, changed by the command meanwhile.
            return steps(.openBase, .typeBase, .commandSetBase) + [one(.loadSavedBase, .saveBase, .leavePage), step(.openBase), step(.typeBase),
                    step(.restoreBase), one(.saveBase, .cancelBase)]
        case 3: // A note, changed by the command meanwhile.
            let language = item()
            return [step(.openNotes), .step(.typeNote, language, text()), step(.typeNote), .step(.commandSetNote, language), .step(.loadSavedNote, language),
                    one(.saveNotes, .cancelNotes)]
        case 18: // Emptied, saved, and wanted back.
            let language = item()
            return [step(.openNotes), .step(.typeNote, language, .empty), step(.saveNotes), step(.openNotes), .step(.restoreNote, language), step(.saveNotes)]
        case 19: // Left in the middle and found again.
            return [one(.openBase, .openNotes), step(.typeBase), step(.typeNote), one(.leavePage, .quit), step(.chooseProfile), step(.typeBase),
                    one(.saveBase, .restoreBase), step(.saveBase), step(.saveNotes)]
        case 20: // A new name, dropped or taken.
            return [step(.newProfile), .step(.typeName, .shown, pick([(1, .taken), (1, .fresh), (1, .empty)])), one(.cancelName, .finishName), step(.typeName),
                    one(.cancelName, .leavePage, .quit)]
        case 21: // The setup itself, then the same again after a restart.
            return [step(.newProfile), step(.sendToCopy), step(.bindSpeech), step(.toggleRefine), step(.useProfile), one(.quit, .crash),
                    step(.startDictation), one(.sendToCopy, .bindSpeech, .toggleRefine), step(.finishDictation)]
        case 22: // A file that cannot be read, then can again.
            return [one(.blockProfiles, .blockVocabulary), one(.typeInstructions, .commandAddWord, .leavePage, .commandSetBase), one(.reload, .quit, .crash, .commandRetry),
                    step(.unblock), one(.reload, .commandRetry, .crash), step(.reloadAnyway), one(.commandSetBase, .commandAddWord)]
        case 23: // Words from another app.
            return [pick([(2, step(.openList)), (1, .step(.typeWord, .shown, .lines))]), step(.typeList), one(.leavePage, .commandImportList, .diskFails, .quit), step(.openList),
                    step(.addList), one(.undoList, .commandEditWord, .commandRemoveWord, .commandImportList), one(.undoList, .cancelList), step(.undoList)]
        case 24: // A word picked in a dictation.
            return [pick([(3, step(.pickWord)), (1, .step(.commandAddWord))]), step(.pickWord), step(.typeCorrection), one(.addCorrection, .leavePage, .quit, .diskFails, .cleanUpHistory),
                    step(.pickWord), step(.typeCorrection), step(.addCorrection), one(.cancelCorrection, .removeWord, .addCorrection), step(.pickWord), step(.cancelCorrection)]
        case 4: // Rules.
            return steps(.toggleRules, .addRule, .addRule) + [one(.pointRule, .removeRule, .deleteProfile), one(.commandPointRule, .commandRemoveRule)]
        case 5: // Words, some of them known already.
            return steps(.typeWord, .addWord, .typeWord, .typeReplacement, .addWord) + [one(.leavePage, .quit, .addWord)]
        case 6: // A word removed and wanted back.
            return steps(.typeWord, .addWord, .removeWord) + [one(.commandAddWord, .commandImportWords, .commandRemoveWord), step(.undoRemoval)]
        case 7: // A number.
            return [one(.typeNumber, .enterNumber), one(.commandSetNumber, .finishNumber), one(.finishNumber, .leavePage, .quit)]
        case 8: // Practice.
            return steps(.chooseRefinement, .beginPractice, .chooseRefinement) + [pick([(3, step(.endPractice)), (1, step(.crash))])]
        case 9: // The command changes the profile on screen.
            return steps(.commandCreate, .chooseProfile, .beginRename, .typeName) + [one(.commandRename, .commandDelete, .commandResetProfile), one(.finishName, .leavePage)]
        case 10:
            return steps(.commandDuplicate, .commandEdit, .commandUse, .commandImportProfiles) + [one(.commandResetAll, .resetAllProfiles, .commandResetPrompts)]
        case 11:
            return steps(.commandAddWord, .commandEditWord, .commandImportWords, .commandRemoveWord, .commandAddRule, .commandPointRule, .commandRemoveRule)
        case 12: // The disk fills up and has room again.
            return [step(.diskFails), one(.typeInstructions, .useProfile, .addRule), one(.commandAddWord, .commandRename, .commandSetBase),
                    pick([(2, step(.commandRetry)), (1, step(.quit)), (1, step(.crash))]), step(.diskWorks), pick([(3, step(.retrySave)), (1, step(.reset))]),
                    step(.commandRetry)]
        case 13:
            return [one(.damageProfiles, .damageVocabulary), one(.typeInstructions, .commandAddWord), one(.quit, .crash, .commandRetry, .dismissNotices), step(.dismissNotices)]
        case 14:
            return [step(.commandAddWord), one(.newerProfiles, .newerVocabulary), one(.typeInstructions, .commandEditWord, .commandRename, .resetProfile), one(.quit, .crash)]
        case 15: // Everything a dictation uses changes while it runs.
            return [step(.startDictation), one(.typeInstructions, .toggleRefine, .bindSpeech, .commandSetNote), one(.commandSetBase, .commandAddWord, .commandUse),
                    one(.chooseRefinement, .deleteProfile, .commandDelete), step(.finishDictation)]
        case 16:
            return [step(.reset), one(.commandCreate, .commandAddWord, .commandSetBase), one(.commandRetry, .commandAddRule), one(.quit, .crash)]
        default:
            return [step(.typeInstructions), step(.cleanUpHistory), one(.commandResetPrompts, .commandResetAll), step(.quitAnyway)]
        }
    }

    /// Something that comes in between.
    private mutating func disturbance() -> EditStep {
        let kind: EditStep.Kind = pick([
            (3, .leavePage), (3, .chooseProfile), (2, .quit), (2, .crash), (1, .quitAnyway), (1, .typeName), (1, .typeWord), (1, .typeInstructions),
            (2, .commandRename), (2, .commandDelete), (2, .commandEdit), (1, .commandCreate), (1, .commandImportProfiles), (1, .commandResetProfile),
            (2, .commandSetBase), (2, .commandSetNote), (1, .commandResetPrompts), (2, .commandAddRule), (1, .commandRemoveRule), (2, .commandAddWord),
            (2, .commandEditWord), (1, .commandRemoveWord), (1, .commandImportWords), (1, .commandImportList), (1, .commandSetNumber), (1, .commandRetry), (1, .diskFails),
            (2, .diskWorks), (2, .retrySave), (1, .startDictation), (2, .finishDictation), (1, .chooseRefinement), (1, .duplicateProfile),
            (1, .deleteProfile), (1, .dismissNotices), (1, .cleanUpHistory), (1, .undoRemoval),
        ])
        return step(kind)
    }
}
