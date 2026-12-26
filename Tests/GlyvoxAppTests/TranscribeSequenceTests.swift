import Foundation
@testable import GlyvoxCore
import XCTest

/// Random orders of what people, services and the Mac do to Transcribe, run through the production
/// recording, transcription, queue and cleanup code (AD-322). Set `GLYVOX_SEQUENCE_SEEDS=<first>-<last>`
/// to choose the seeds; a failure prints its seed and the shortest steps that repeat it.
@MainActor
final class TranscribeSequenceTests: XCTestCase {
    private typealias World = TranscribeSequenceWorld
    private struct Failure { let seed: UInt64; let steps: [TranscribeStep]; let violation: TranscribeViolation }
    private static var reached: [World.Situation: Int] = [:]
    private static var acted: [TranscribeStep.Kind: Int] = [:]
    private static let isLong = ProcessInfo.processInfo.environment["GLYVOX_LONG_TESTS"] == "1"

    private static var seeds: ClosedRange<UInt64> {
        if let range = ProcessInfo.processInfo.environment["GLYVOX_SEQUENCE_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }),
           let first = range.first, let last = range.last, first <= last { return first...last }
        return 1...(isLong ? 1_000 : 30)
    }

    func testRandomSequencesKeepTheirPromises() async throws {
        (Self.reached, Self.acted) = ([:], [:])
        let seeds = Self.seeds
        let failures = await Self.failures(seeds: Array(seeds))
        let counts = World.Situation.allCases.map { "\($0.rawValue): \(Self.reached[$0] ?? 0)" }.joined(separator: ", ")
        XCTContext.runActivity(named: "Seeds \(seeds.lowerBound)-\(seeds.upperBound) reached \(counts)") { _ in }
        let steps = TranscribeStep.Kind.allCases.map { "\($0.rawValue): \(Self.acted[$0] ?? 0)" }.joined(separator: ", ")
        XCTContext.runActivity(named: "Steps that had an effect: \(steps)") { _ in }
        if seeds.count >= 1_000 {
            for situation in World.Situation.allCases where Self.reached[situation] == nil { XCTFail("No sequence reached: \(situation.rawValue)") }
            for step in TranscribeStep.Kind.allCases where Self.acted[step] == nil { XCTFail("No sequence did: \(step.rawValue)") }
        }
        for (rule, group) in Dictionary(grouping: failures, by: \.violation.rule).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            var shortest: Failure?
            for failure in group.sorted(by: { $0.steps.count < $1.steps.count }).prefix(4) {
                let found = await Self.shorten(failure)
                if found.steps.count < shortest?.steps.count ?? .max { shortest = found }
            }
            guard let shortest else { continue }
            XCTFail("\(rule.rawValue). \(group.count) of \(seeds.count) seeds.\n Seed \(shortest.seed): \(shortest.steps)\n \(shortest.violation.detail)")
        }
    }

    /// The same promises with one shared thread left. A Mac with many cores hides work that waits on such
    /// a thread for another one; on GitHub's small machines every import stopped (AD-332). One order at a
    /// time, so that a stopped one can go on when the limit gives the threads back, however small the Mac.
    func testSequencesEndWithFewSharedThreads() async {
        let failures = await FewThreads.leave(1, atMost: 60) { await Self.failures(seeds: Array(1...16), workers: 1) }
        for failure in failures {
            XCTFail("\(failure.violation.rule.rawValue). Seed \(failure.seed): \(failure.steps)\n \(failure.violation.detail)")
        }
    }

    /// Neighbouring seeds once shared all but one of their numbers, so many seeds tried little.
    func testSeedsShareNoNumbers() {
        let numbers = (1...2_000 as ClosedRange<UInt64>).flatMap { seed in
            var random = TranscribeSequenceGenerator(seed: seed)
            return (0..<64).map { _ in random.next() }
        }
        XCTAssertEqual(Set(numbers).count, numbers.count)
    }

    /// Seed 5562: a file that failed starts over when it is tried again with another setup.
    func testAFailedFileStartsOverAfterTheSetupChanged() async {
        await assertHolds([.history(refuses: .changes), .submit(2, .text, .all), .changeSetup])
    }

    /// Seed 294: a finished file's recording stays until the list is saved. Transcribed again meanwhile,
    /// it is no longer the queue's to delete, also not after a restart.
    func testARecordingTranscribedAgainStaysWhenTheListIsSaved() async {
        for keep in [TranscriptionJobOptions.Keep.text, .none] {
            for again: [TranscribeStep] in [[.submitRecording(.newest, .cloud)], [.transcribe(.newest, .words)], [.transcribe(.newest, .words), .finishWork]] {
                await assertHolds([.list(works: false), .submit(1, .words, keep), .finishWork, again[0]] + again.dropFirst()
                                  + [.list(works: true), .submit(1, .text, .all), .finishWork, .quit, .finishWork])
            }
        }
    }

    /// AD-339: a recording ends when the Mac sleeps or shows another user, is saved and says why.
    func testLeavingEndsARecordingAndKeepsIt() async {
        for leaving in [TranscribeStep.sleeps, .switchesUser] {
            await assertHolds([.record, .sound(3), leaving, .transcribe(.newest, .text), .finishWork, .record, .sound(1), .stopRecording])
            await assertHolds([.recordSlowly, leaving, .answer(.works), .record, .sound(1), .stopRecording])
        }
    }

    /// Whisper tells speakers apart after the words are written. Whatever stops that step, the words can
    /// be kept, or the step tried again or left out.
    func testWordsWithoutSpeakersCanBeKept() async throws {
        for stop: [TranscribeStep] in [[.answer(.fails)], [.answer(.nothing)], [.cancelWork], [.crash]] {
            for next: TranscribeStep in [.keepAsIs(.newest), .resume(.newest), .resumeWithoutSpeakers(.newest)] {
                await assertHolds([.importFile(.wordsAndSpeakers), .answer(.works)] + stop + [next, .finishWork, .quit])
            }
        }
    }

    /// AD-353: the words are saved before the provider's copy is deleted, so nothing that happens to the
    /// copy takes them back. Without a list to leave it to, the transcript goes on naming it.
    func testAFinishedTranscriptStaysFinishedWhateverHappensToItsCopy() async {
        let work: [TranscribeStep] = [.importFile(.cloud), .submit(1, .cloud, .all), .submit(1, .cloud, .text), .submit(1, .cloud, .none)]
        for start in work {
            let words = [start, .answer(.works), .answer(.works)]
            await assertHolds(words + [.finishWork, .deleteCopies])
            await assertHolds(words + [.crash, .finishWork])
            for end: TranscribeStep in [.answer(.fails), .cancelWork, .cancelJob(.newest), .crash, .quit] {
                await assertHolds([.copies(works: false)] + words + [end, .finishWork, .deleteTranscript(.newest), .answer(.fails)])
                await assertHolds([.copies(works: false)] + words + [end, .copies(works: true), .crash, .finishWork])
            }
            // Seeds 554 and 336: a day later, once its job was removed or without its audio, what it left
            // behind was no longer mentioned.
            for later: TranscribeStep in [.wait(90_000), .removeJob(.newest), .cleanUp(.audio, stopsBefore: 3), .cleanUp(.audio, stopsBefore: nil)] {
                await assertHolds([.copies(works: false)] + words + [.answer(.fails), later, .submit(1, .text, .all), .finishWork, .quit])
            }
        }
    }

    /// AD-413: the words are there and refinement is under way. Whatever stops it, the speech is not sent
    /// again, and the words are refined later.
    func testWordsStoppedDuringRefinementAreRefinedLaterAndNotHeardAgain() async {
        let work: [(start: TranscribeStep, pause: TranscribeStep, goOn: TranscribeStep)] = [
            (.importFile(.refined), .cancelWork, .resume(.newest)),
            (.submit(1, .refined, .all), .cancelJob(.newest), .resumeJob(.newest)),
            (.submit(1, .refined, .none), .cancelJob(.newest), .resumeJob(.newest)),
        ]
        for (start, pause, goOn) in work {
            let heard = [start, .answer(.works)]
            for stop in [pause, .dictate, .quit, .crash] {
                for next: [TranscribeStep] in [[], [goOn], [.crash]] {
                    await assertHolds(heard + [stop] + next + [.finishWork, .wait(10), .finishWork])
                }
            }
            for answer: TranscribeStep in [.answer(.fails), .answer(.nothing)] { await assertHolds(heard + [answer, .finishWork, .quit]) }
            await assertHolds([.history(refuses: .changes)] + heard + [.answer(.works), .history(refuses: .nothing), .finishWork])
            await assertHolds([start, .history(refuses: .changes), .answer(.works), .answer(.works), .history(refuses: .nothing), .finishWork])
        }
    }

    /// AD-423: a service has the whole section when a dictation begins. Its answer is saved whatever
    /// follows, and what ends the wait leaves the file to be continued.
    func testAServiceFinishesASectionDuringADictation() async {
        for mode in [TranscribeStep.Mode.text, .refined] {
            for next: [TranscribeStep] in [[.answer(.works)], [.answer(.fails), .retryJob(.newest)], [.answer(.nothing)], [.cancelDictation],
                                           [.cancelDictation, .dictate], [.cancelJob(.newest), .resumeJob(.newest)], [.quit], [.crash],
                                           [.cleanUp(.history, stopsBefore: nil)], [.deleteTranscript(.newest), .answer(.works)], [.history(refuses: .changes), .answer(.works), .history(refuses: .nothing)]] {
                await assertHolds([.submit(2, mode, .all), .dictate] + next + [.finishWork, .wait(10), .finishWork])
            }
        }
    }

    /// AD-431: files that a service turned away wait for it, and none is sent again once it may have cost.
    func testFilesWaitForAServiceThatTurnsThemAway() async {
        for mode in [TranscribeStep.Mode.text, .refined, .cloud] {
            for answer in [TranscribeStep.Answer.limited, .locked, .down] {
                for next: [TranscribeStep] in [[], [.wait(400)], [.continueHeld], [.quit, .wait(400)], [.crash, .wait(2_000)], [.dictate, .wait(400), .finishWork, .wait(10)],
                                               [.changeModel, .wait(4)], [.cancelJob(.newest)], [.cleanUp(.audio, stopsBefore: nil)], [.retryJob(.newest)]] {
                    await assertHolds([.submit(3, mode, .all), .answer(answer)] + next + [.answer(answer), .wait(2_000), .answer(answer), .wait(4_000), .finishWork])
                }
            }
            await assertHolds([.network(works: false), .submit(3, mode, .all), .wait(20_000), .quit, .network(works: true), .wait(4), .finishWork])
            await assertHolds([.service(refuses: true), .submit(3, mode, .all), .wait(20_000), .crash, .service(refuses: false), .continueHeld, .finishWork])
        }
        // Files on this Mac go on meanwhile.
        await assertHolds([.service(refuses: true), .submit(2, .text, .all), .submit(2, .words, .all), .finishWork])
    }

    /// The rule about paying twice sees a queue that sends such a file again by itself.
    func testSendingAPaidFileAgainBreaksTheRule() async {
        let steps: [TranscribeStep] = [.submit(1, .text, .all), .answer(.down), .wait(400)]
        await assertHolds(steps)
        let found = await Self.violation(in: steps, hidesCharges: true)
        XCTAssertEqual(found?.0.rule, .paidOnce, found?.0.detail ?? "Nothing was found")
    }

    /// The same for a provider's job that ended without text: the queue's own try makes no other one, and
    /// a person's does.
    func testReplacingAnEndedJobUnaskedBreaksTheRule() async {
        let ended: [TranscribeStep] = [.submit(1, .cloud, .all), .answer(.works), .answer(.down), .wait(400), .answer(.nothing)]
        await assertHolds(ended)
        await assertHolds(ended + [.retryJob(.newest), .finishWork])
        await assertHolds([.submit(1, .cloud, .all), .answer(.works), .answer(.locked), .continueHeld, .answer(.nothing), .finishWork])
        let found = await Self.violation(in: ended, alwaysOrdersAgain: true)
        XCTAssertEqual(found?.0.rule, .paidOnce, found?.0.detail ?? "Nothing was found")
    }

    // MARK: - Running and shortening

    private static func failures(seeds: [UInt64], workers: Int = 8) async -> [Failure] {
        let work = (0..<workers).map { worker in
            Task { @MainActor in
                var found: [Failure] = []
                for index in stride(from: worker, to: seeds.count, by: workers) {
                    let steps = TranscribeSequenceGenerator.steps(seed: seeds[index])
                    if let (violation, count) = await violation(in: steps) {
                        found.append(Failure(seed: seeds[index], steps: Array(steps.prefix(count)), violation: violation))
                    }
                }
                return found
            }
        }
        var found: [Failure] = []
        for task in work { found += await task.value }
        return found
    }

    /// The first broken rule and how many steps it took.
    private static func violation(in steps: [TranscribeStep], hidesCharges: Bool = false, alwaysOrdersAgain: Bool = false) async -> (TranscribeViolation, Int)? {
        var count = 0
        do {
            let world = try World()
            world.launch.desk.hidesCharges.withLock { $0 = hidesCharges }
            world.launch.desk.alwaysOrdersAgain.withLock { $0 = alwaysOrdersAgain }
            defer {
                for situation in world.reached { reached[situation, default: 0] += 1 }
                acted.merge(world.acted, uniquingKeysWith: +)
                world.close()
            }
            do {
                for step in steps { count += 1; try await world.run(step) }
                try await world.finish()
                return nil
            } catch let violation as TranscribeViolation { return (violation, count) } catch {
                return (TranscribeViolation(rule: .workEnds, detail: "The test itself failed: \(error)\n  \(world.state)"), count)
            }
        } catch { return (TranscribeViolation(rule: .workEnds, detail: "The test itself failed: \(error)"), count) }
    }

    /// Leaves out steps for as long as the same rule still breaks.
    private static func shorten(_ failure: Failure) async -> Failure {
        var best = failure
        var size = max(1, best.steps.count / 2)
        while true {
            var start = 0, removed = false
            while start < best.steps.count {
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

    private func assertHolds(_ steps: [TranscribeStep], file: StaticString = #filePath, line: UInt = #line) async {
        if let (violation, count) = await Self.violation(in: steps) {
            XCTFail("\(violation.rule.rawValue) after step \(count) of \(steps)\n \(violation.detail)", file: file, line: line)
        }
    }

    /// The rules themselves see an ordinary day without complaint.
    func testAnOrdinaryDayBreaksNoRule() async {
        await assertHolds([.record, .sound(3), .stopRecording, .transcribe(.newest, .text), .finishWork, .edit(.newest),
                           .summarize(.newest), .finishWork, .submit(2, .words, .all), .finishWork, .deleteRecording(.oldest), .quit])
    }

    /// AD-410: every step checks that the Mac is kept awake exactly while something works.
    func testTheMacStaysAwakeOnlyWhileSomethingWorks() async {
        for start: TranscribeStep in [.importFile(.text), .importFile(.words), .importFile(.speakers), .importFile(.cloud), .submit(2, .text, .all)] {
            for end: TranscribeStep in [.finishWork, .answer(.fails), .cancelWork, .cancelJob(.newest), .cleanUp(.historyAndAudio, stopsBefore: nil), .quit, .crash] {
                await assertHolds([start, end, .finishWork])
            }
        }
        for end: TranscribeStep in [.finishWork, .answer(.fails), .answer(.nothing), .cancelWork] {
            await assertHolds([.importFile(.text), .finishWork, .summarize(.newest), end])
        }
        // The queue makes room for a dictation and goes on after it.
        await assertHolds([.submit(2, .words, .all), .dictate, .wait(10), .finishWork, .wait(10), .finishWork])
    }

    // MARK: - Found by random sequences

    func testACrashDuringAnImportLeavesNoWorkingCopy() async {
        await assertHolds([.importFile(.text), .crash])
        await assertHolds([.submit(1, .speakers, .text), .crash])
    }

    func testAFinishedFileKeepsItsAudioUntilTheListIsSaved() async {
        await assertHolds([.list(works: false), .submit(2, .words, .none), .crash, .finishWork, .crash])
    }

    func testTheListIsSavedAgainBeforeQuitting() async {
        await assertHolds([.list(works: false), .submit(2, .text, .none), .finishWork])
        await assertHolds([.list(works: false), .submit(2, .text, .all), .finishWork])
    }

    func testRemovingHistoryInTheMiddleOfAFileImportsItOnce() async {
        await assertHolds([.submit(2, .cloud, .text), .cleanUp(.history, stopsBefore: 0)])
        await assertHolds([.submit(1, .words, .none), .cleanUp(.history, stopsBefore: nil)])
    }

    func testAFileWhoseRecordingIsGoneStartsAgainFromItsCopy() async {
        await assertHolds([.history(refuses: .changes), .submit(2, .words, .none), .deleteRecording(.newest)])
    }

    func testAFinishedFileIsDeletedAtTheProviderBeforeItsTranscriptGoes() async {
        await assertHolds([.submit(3, .cloud, .none), .answer(.works), .answer(.works), .history(refuses: .everything), .record])
        for answers in 1...3 {
            for keep in [TranscriptionJobOptions.Keep.none, .text] {
                await assertHolds([.submit(1, .cloud, keep)] + Array(repeating: .answer(.works), count: answers) + [.crash, .finishWork])
            }
        }
    }

    func testRetryingARecordingWhoseAudioIsMissingMakesNoSecondTranscript() async {
        let recorded: [TranscribeStep] = [.record, .sound(3), .stopRecording]
        for mode in [TranscribeStep.Mode.text, .words, .cloud] {
            await assertHolds(recorded + [.submitRecording(.newest, mode), .answer(.fails), .hideAudio(.newest),
                                          .retryJob(.newest), .retryJob(.newest), .returnAudio, .retryJob(.newest), .finishWork])
        }
        // The setup changed too: what there is stays until it can start over.
        await assertHolds(recorded + [.submitRecording(.newest, .text), .answer(.fails), .hideAudio(.newest), .changeSetup,
                                      .retryJob(.newest), .retryJob(.newest)])
        // Missing before the first try.
        await assertHolds(recorded + [.dictate, .submitRecording(.newest, .text), .hideAudio(.newest), .answer(.works), .wait(4),
                                      .retryJob(.newest), .retryJob(.newest)])
    }

    func testAFinishedFileLeavesNothingBehindWhenItsJobGoesBeforeTheListIsSaved() async {
        for keep in [TranscriptionJobOptions.Keep.text, .none] {
            for removal in [TranscribeStep.cleanUp(.history, stopsBefore: nil), .removeJob(.newest)] {
                // With another job the list is written again, without one its file goes.
                for others in [[], [TranscribeStep.submit(1, .text, .all), .cancelJob(.newest)]] {
                    await assertHolds(others + [.submit(1, .words, keep), .list(works: false), .finishWork, .list(works: true), removal])
                }
            }
        }
    }

    func testTryingAgainWhileTheListCannotBeSavedChangesNothing() async {
        await assertHolds([.submit(2, .words, .all), .answer(.fails), .answer(.fails), .list(works: false), .retryJob(.newest)])
        await assertHolds([.submit(1, .speakers, .all), .answer(.works), .answer(.fails), .list(works: false), .retryWithoutSpeakers(.newest)])
        await assertHolds([.submit(2, .words, .all), .cancelJob(.newest), .list(works: false), .resumeJob(.newest)])
    }

    // MARK: - Suspected while reading

    func testARecordingThatLowDiskSpaceEndsIsNotCalledUnsaved() async {
        await assertHolds([.record, .sound(3), .disk(.low), .sound(3)])
        await assertHolds([.record, .sound(3), .disk(.full), .sound(3), .disk(.fine), .recover(.newest)])
    }

    func testASavedRecordingThatCannotBeNamedIsNotCalledUnsaved() async {
        await assertHolds([.submit(1, .text, .all), .finishWork, .history(refuses: .names), .record, .sound(3), .stopRecording])
    }

    func testResumingATranscriptThatIsBeingDeleted() async {
        for answers in [[TranscribeStep.answer(.works)], [.answer(.works), .answer(.works)], [.answer(.works), .answer(.works), .answer(.works)]] {
            await assertHolds([.importFile(.cloud), .answer(.works), .cancelWork, .deleteTranscript(.newest), .resume(.newest)] + answers + [.finishWork])
        }
    }
}

/// SplitMix64: the same seed gives the same steps on every Mac.
struct TranscribeSequenceGenerator: RandomNumberGenerator {
    private var state: UInt64
    /// Never a multiple of the step below: seed 6 would then be seed 5 without its first number.
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    static func steps(seed: UInt64) -> [TranscribeStep] {
        var random = Self(seed: seed)
        var steps: [TranscribeStep] = []
        /// How often something else happens between two steps of a scene, in percent.
        let disturbance = random.pick([(1, 0), (3, 20), (2, 45)])
        for _ in 0..<random.pick([(1, 2), (2, 3), (2, 4), (1, 6)]) {
            for step in random.scene() {
                if Int.random(in: 0..<100, using: &random) < disturbance { steps.append(random.disturbance()) }
                steps.append(step)
            }
        }
        if random.next() % 5 == 0 { steps.append(.quit) }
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
    private mutating func which() -> TranscribeStep.Pick { pick([(3, .newest), (1, .oldest)]) }
    private mutating func mode() -> TranscribeStep.Mode { pick([(3, .text), (2, .refined), (2, .words), (2, .wordsAndSpeakers), (1, .segments), (2, .speakers), (3, .cloud)]) }
    private mutating func answer() -> TranscribeStep { .answer(pick([(8, .works), (3, .fails), (2, .nothing), (1, .limited), (1, .locked), (1, .down)])) }

    /// How work that has begun goes on.
    private mutating func ending() -> [TranscribeStep] {
        switch pick([(5, 0), (2, 1), (2, 2), (1, 3), (1, 4)]) {
        case 0: [.finishWork]
        case 1: [answer(), .finishWork]
        case 2: [answer(), .cancelWork, .resume(which()), .finishWork]
        case 3: [answer(), pick([(1, .quit), (1, .crash)]), .resume(which()), .finishWork]
        default: [.answer(.fails), .resume(which()), .finishWork]
        }
    }

    /// A few steps that belong together.
    private mutating func scene() -> [TranscribeStep] {
        switch pick([(4, 0), (3, 1), (3, 2), (5, 3), (2, 4), (2, 5), (3, 6), (2, 7), (2, 8), (1, 9), (2, 10), (1, 11), (1, 12), (2, 13), (4, 14)]) {
        case 0: // Record.
            var steps: [TranscribeStep] = [pick([(4, .record), (1, .recordSlowly)])]
            if steps[0] == .recordSlowly { steps.append(pick([(3, answer()), (1, .cancelStart)])) }
            steps.append(.sound(pick([(3, 3), (1, 1), (1, 5)])))
            if next() % 4 == 0 { steps.append(.sound(2)) }
            steps.append(pick([(6, .stopRecording), (2, .interrupt), (1, .reachLimit), (1, .sleeps), (2, .switchesUser), (1, .crash), (1, .quit)]))
            if next() % 2 == 0 { steps.append(.recover(which())) }
            return steps
        case 1: return [.importFile(mode())] + ending()
        case 2: return [.transcribe(which(), mode())] + ending()
        case 3: // The queue.
            var steps: [TranscribeStep] = [.submit(pick([(2, 1), (3, 2), (1, 3)]), mode(), pick([(3, .all), (1, .text), (1, .none)]))]
            if next() % 2 == 0 { steps.append(answer()) }
            steps.append(pick([(4, .finishWork), (2, .cancelJob(which())), (1, .dictate), (1, .quit), (1, .crash)]))
            steps.append(pick([(2, .wait(4)), (2, .resumeJob(which())), (2, .retryJob(which())), (1, .retryWithoutSpeakers(which())), (1, .removeJob(which()))]))
            if next() % 2 == 0 { steps.append(.finishWork) }
            if next() % 3 == 0 { steps.append(.collect(which())) }
            return steps
        case 4: return [.submitRecording(which(), mode()), answer(), .finishWork]
        case 5: return [.edit(which()), pick([(2, .summarize(which())), (1, .summarizeFirst(which()))]), answer()]
        case 6: // Trouble that ends again.
            let trouble: (TranscribeStep, TranscribeStep) = pick([(2, (.disk(.full), .disk(.fine))),
                (1, (.history(refuses: .everything), .history(refuses: .nothing))), (1, (.history(refuses: .newTranscripts), .history(refuses: .nothing))),
                (1, (.history(refuses: .changes), .history(refuses: .nothing))), (1, (.history(refuses: .names), .history(refuses: .nothing))), (2, (.list(works: false), .list(works: true))),
                (2, (.copies(works: false), .copies(works: true))),
                (2, (.hideAudio(which()), .returnAudio))])
            return [trouble.0] + shortScene() + [trouble.1]
        case 7: return [pick([(2, .deleteTranscript(which())), (2, .deleteRecording(which()))]), answer()]
        case 8: // Cleanup, sometimes cut short.
            let scope: DataCleanupScope = pick([(2, .history), (2, .audio), (1, .historyAndAudio)])
            let cut: Int? = pick([(3, nil), (1, 0), (1, 1), (1, 2), (1, 3)])
            return [.cleanUp(scope, stopsBefore: cut), .finishWork] + (cut == nil ? [] : [pick([(1, .cleanUpAgain), (1, .crash)]), .cleanUpAgain, .finishWork])
        case 11: return [.submit(1, mode(), .all), .dictate, pick([(2, .cancelDictation), (1, .wait(4))]), .finishWork]
        case 12: // The words are there, but not who said them.
            return [.importFile(.wordsAndSpeakers), .answer(.works), pick([(2, .answer(.fails)), (1, .answer(.nothing)), (1, .cancelWork), (1, .crash)]),
                    pick([(2, .keepAsIs(.newest)), (1, .resume(.newest)), (1, .resumeWithoutSpeakers(.newest))]), .finishWork]
        case 10: // The disk fills up while recording.
            return [.record, .sound(3), .disk(pick([(1, .low), (1, .full)])), .sound(3), .stopRecording, .disk(.fine), .recover(which())]
        case 13: // The words are there, and the provider keeps its copy.
            let work: TranscribeStep = pick([(2, .importFile(.cloud)), (1, .transcribe(which(), .cloud)),
                                             (2, .submit(1, .cloud, pick([(2, .all), (1, .text), (1, .none)])))])
            return [.copies(works: false), work, .answer(.works), .answer(.works), pick([(3, .answer(.fails)), (1, .cancelWork), (1, .cancelJob(.newest)), (1, .crash), (1, .quit)]),
                    pick([(1, .copies(works: true)), (1, .deleteTranscript(.newest)), (1, .finishWork)]), pick([(1, .crash), (1, .quit), (1, .answer(.fails))]), .finishWork]
        case 14: // A service turns files away, one after another, and then no longer.
            let cloud: TranscribeStep.Mode = pick([(3, .text), (1, .refined), (2, .cloud)])
            let (trouble, end): ([TranscribeStep], [TranscribeStep]) = pick([
                (3, ([.service(refuses: true)], [.service(refuses: false)])), (3, ([.network(works: false)], [.network(works: true)])), (4, ([], []))])
            let answers: [TranscribeStep] = trouble.isEmpty ? [.answer(pick([(2, .limited), (1, .locked), (3, .down)]))] : []
            var steps = trouble + [.submit(pick([(1, 2), (2, 3), (1, 4)]), cloud, pick([(3, .all), (1, .none)]))] + answers
            for _ in 0..<pick([(2, 1), (2, 2), (1, 5)]) {
                steps.append(pick([(4, .wait(400)), (3, .wait(2_000)), (1, .wait(9_000)), (1, .dictate), (2, .continueHeld), (1, .changeModel),
                                   (1, .quit), (1, .crash), (1, .retryJob(which())), (1, .cancelJob(which())), (1, .submit(1, mode(), .all))]))
                steps += answers
            }
            return steps + end + [pick([(2, .wait(2_000)), (1, .continueHeld), (1, .changeModel)]), .finishWork]
        default: return [.slowToStop(true), .importFile(mode()), .cancelWork, .answerLate, .slowToStop(false)]
        }
    }
    private mutating func shortScene() -> [TranscribeStep] {
        switch pick([(3, 0), (2, 1), (3, 2), (1, 3), (1, 4), (2, 5)]) {
        case 0: [.record, .sound(3), .stopRecording]
        case 1: [.importFile(mode()), .finishWork]
        case 2: [.submit(2, mode(), pick([(2, .all), (1, .none)])), .finishWork]
        case 3: [.edit(which())]
        case 5: [.submitRecording(which(), mode()), answer(), .retryJob(.newest), .retryJob(.newest)]
        default: [.resume(which()), .finishWork]
        }
    }
    /// Something that comes in between.
    private mutating func disturbance() -> TranscribeStep {
        pick([(4, answer()), (3, .cancelWork), (3, .dictate), (1, .cancelDictation), (3, .cancelJob(which())), (2, .resumeJob(which())),
              (2, .retryJob(which())), (1, .removeJob(which())), (2, .edit(which())), (2, .summarizeFirst(which())), (2, .deleteTranscript(which())),
              (2, .deleteRecording(which())), (2, .resume(which())), (1, .resumeWithoutSpeakers(which())), (1, .keepAsIs(which())),
              (1, .changeSetup), (1, .changeModel), (1, .continueHeld), (1, .service(refuses: next() % 2 == 0)), (1, .network(works: next() % 2 == 0)),
              (2, .interrupt), (1, .stopRecording), (1, .recover(which())), (3, .wait(4)), (1, .wait(90_000)),
              (2, .quit), (2, .crash), (1, .slowToStop(true)), (1, .answerLate), (1, .hideAudio(which())), (1, .returnAudio), (1, .deleteCopies), (2, .submit(1, mode(), .all)), (1, .cleanUp(.audio, stopsBefore: nil))])
    }
}
