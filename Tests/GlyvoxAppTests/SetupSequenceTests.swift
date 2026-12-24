import Foundation
@testable import GlyvoxCore
import XCTest

/// Random orders of guided setup, practice and everything a user can change meanwhile (AD-347).
/// `SetupViolation.Rule` lists what must hold after every step.
///
/// A failure prints its seed and the shortest steps that repeat it, ready to paste into a test below.
/// `GLYVOX_LONG_TESTS=1` runs many more seeds; `GLYVOX_SEQUENCE_SEEDS=12-40` chooses them.
@MainActor
final class SetupSequenceTests: XCTestCase {
    private struct Failure { let seed: UInt64; let steps: [SetupStep]; let violation: SetupViolation }
    /// How often each step really did something, and how often each short situation came up. A step
    /// whose condition never holds would otherwise look tested.
    private static var done: [SetupStep.Kind: Int] = [:]
    private static var reached: [SetupSequenceWorld.Situation: Int] = [:]
    private static let isLong = ProcessInfo.processInfo.environment["GLYVOX_LONG_TESTS"] == "1"

    private static var seeds: ClosedRange<UInt64> {
        if let range = ProcessInfo.processInfo.environment["GLYVOX_SEQUENCE_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }),
           let first = range.first, let last = range.last, first <= last { return first...last }
        return 1...(isLong ? 1_000 : 80)
    }

    func testRandomOrdersKeepWhatTheUserChose() async throws {
        (Self.done, Self.reached) = ([:], [:])
        let seeds = Self.seeds
        let watchdog = SequenceWatchdog()
        defer { watchdog.stop() }
        let deadline = ContinuousClock.now + .seconds(Self.isLong ? 1_200 : 120)
        var failures: [Failure] = [], skipped = 0
        // One after another: the folder models are looked for in belongs to the whole process.
        for seed in seeds {
            guard ContinuousClock.now < deadline else { skipped += 1; continue }
            let steps = SetupSequenceGenerator.steps(seed: seed)
            if let (violation, count) = await Self.violation(in: steps) {
                failures.append(Failure(seed: seed, steps: Array(steps.prefix(count)), violation: violation))
            }
        }
        if skipped > 0 { XCTFail("Time ran out: \(skipped) of \(seeds.count) seeds were not run") }

        let counts = SetupStep.Kind.allCases.map { "\($0.rawValue) \(Self.done[$0] ?? 0)" }.joined(separator: ", ")
        let situations = SetupSequenceWorld.Situation.allCases.map { "\($0.rawValue) \(Self.reached[$0] ?? 0)" }.joined(separator: ", ")
        XCTContext.runActivity(named: "Seeds \(seeds.lowerBound)-\(seeds.upperBound) ran \(counts); reached \(situations)") { _ in }
        print("SetupSequenceTests steps: \(counts)")
        print("SetupSequenceTests situations: \(situations)")
        if seeds.count >= 80 {
            let missing = SetupStep.Kind.allCases.filter { Self.done[$0] == nil }
            XCTAssertTrue(missing.isEmpty, "No sequence ever ran \(missing.map(\.rawValue)), so these rules prove nothing there")
        }
        if seeds.count >= 1_000 {
            let missing = SetupSequenceWorld.Situation.allCases.filter { Self.reached[$0] == nil }
            XCTAssertTrue(missing.isEmpty, "No sequence ever reached: \(missing.map(\.rawValue))")
        }
        // One report for each rule: one fault breaks many seeds.
        for (rule, group) in Dictionary(grouping: failures, by: \.violation.rule).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            guard let first = group.min(by: { $0.steps.count < $1.steps.count }) else { continue }
            let shortest = await Self.shorten(first, until: .now + .seconds(60))
            XCTFail("\(rule.rawValue). \(group.count) of \(seeds.count) seeds: \(group.map(\.seed)).\n Seed \(shortest.seed): \(shortest.steps)\n \(shortest.violation.detail)")
        }
    }

    func testSeedsShareNoNumbers() {
        let numbers = (1...2_000 as ClosedRange<UInt64>).flatMap { seed in
            var random = SetupSequenceGenerator(seed: seed)
            return (0..<64).map { _ in random.next() }
        }
        XCTAssertEqual(Set(numbers).count, numbers.count)
    }

    // MARK: - Running and shortening

    /// The first broken rule and how many steps it took. A step that does not end breaks one too.
    private static func violation(in steps: [SetupStep]) async -> (SetupViolation, Int)? {
        var count = 0
        do {
            let world = try await SetupSequenceWorld()
            defer {
                done.merge(world.done, uniquingKeysWith: +)
                reached.merge(world.reached, uniquingKeysWith: +)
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
            } catch let violation as SetupViolation { return (violation, count) } catch {
                return (SetupViolation(rule: .stepsEnd, detail: "\(error)\n  \(world.state)"), count)
            }
        } catch { return (SetupViolation(rule: .stepsEnd, detail: "The test itself failed: \(error)"), count) }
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
    private func assertHolds(_ steps: [SetupStep], reaches situation: SetupSequenceWorld.Situation? = nil,
                             file: StaticString = #filePath, line: UInt = #line) async {
        let before = Self.done, situations = Self.reached
        if let (violation, count) = await Self.violation(in: steps) {
            XCTFail("\(violation.rule.rawValue) after step \(count) of \(steps)\n \(violation.detail)", file: file, line: line)
            return
        }
        for (kind, group) in Dictionary(grouping: steps, by: \.kind) where Self.done[kind, default: 0] - before[kind, default: 0] < group.count {
            XCTFail("\(kind.rawValue) was skipped", file: file, line: line)
        }
        if let situation, Self.reached[situation, default: 0] == situations[situation, default: 0] {
            XCTFail("Never reached: \(situation.rawValue)", file: file, line: line)
        }
    }

    /// A first setup up to Try It, with a small local model that has arrived.
    private static let toPractice: [SetupStep] = [
        .step(.advance), .step(.pickLocal, .second), .step(.advance), .step(.downloadArrives), .step(.grantAccess), .step(.advance), .step(.advance),
    ]
    private static let practise: [SetupStep] = [.step(.focusEditor), .step(.startDictation), .step(.finishDictation)]

    /// The rules themselves see an ordinary setup without complaint.
    func testAnOrdinarySetupBreaksNoRule() async {
        await assertHolds(Self.toPractice + Self.practise + [.step(.advance), .step(.useAppleIntelligence), .step(.advance), .step(.startDictation),
                                                            .step(.finishDictation), .step(.quit)], reaches: .practised)
    }

    // MARK: - Choices made during practice

    /// A first setup had nothing to restore, so practice ended with refinement off again.
    func testARefinementChosenAroundAFirstPracticeStays() async {
        await assertHolds([.step(.menuRefinement, .second), .step(.commandOutput)] + Self.toPractice + [.step(.back)])
        await assertHolds(Self.toPractice + [.step(.menuRefinement, .second), .step(.back)], reaches: .changedInPractice)
        await assertHolds(Self.toPractice + [.step(.menuRefinement, .second)] + Self.practise + [.step(.advance)])
        await assertHolds(Self.toPractice + [.step(.menuRefinement, .second), .step(.crash)], reaches: .crashedInPractice)
    }

    func testAnOutputChosenByACommandInPracticeStays() async {
        await assertHolds(Self.toPractice + [.step(.commandOutput), .step(.setUpLater)])
        await assertHolds(Self.toPractice + [.step(.commandRefinement, .second), .step(.closeWindow), .step(.openApp)])
    }

    /// An earlier version ended in the middle of practice and left its own values behind.
    func testChoicesReturnAfterAnEarlierVersionStoppedInPractice() async {
        await assertHolds([.step(.menuRefinement, .second), .step(.commandOutput), .step(.earlierPracticeCrash)])
    }

    // MARK: - The model chosen in setup

    /// Closing the last step by quitting left the choice behind for the next replay.
    func testReplayingSetupDoesNotBringBackAnOldModel() async {
        await assertHolds(Self.toPractice + [.step(.back), .step(.back), .step(.back), .step(.pickCloud), .step(.advance), .step(.advance), .step(.advance)]
            + Self.practise + [.step(.advance), .step(.quit), .step(.chooseInModels, .second), .step(.replay)])
    }

    func testAModelChosenWhileAnotherDownloadsIsKept() async {
        await assertHolds([.step(.advance), .step(.pickLocal, .second), .step(.advance), .step(.downloadArrives), .step(.back), .step(.pickLocal, .third),
                           .step(.advance), .step(.commandCloud), .step(.downloadArrives)], reaches: .overtaken)
    }

    func testALanguageChosenWhileAModelDownloadsIsKept() async {
        await assertHolds([.step(.advance), .step(.pickLocal, .third), .step(.advance), .step(.setLanguage, .second), .step(.downloadArrives)], reaches: .arrivedInSetup)
        await assertHolds([.step(.advance), .step(.pickLocal, .second), .step(.advance), .step(.setLanguage, .second), .step(.downloadArrives)], reaches: .wrongLanguage)
    }

    /// Try It once asked to download the default model, which nobody had chosen.
    func testAModelWaitsForALanguageItUnderstands() async {
        let waiting: [SetupStep] = [.step(.advance), .step(.pickLocal, .second), .step(.advance), .step(.setLanguage, .second), .step(.downloadArrives)]
        let toTryIt = waiting + [.step(.grantAccess), .step(.advance), .step(.advance)]
        await assertHolds(toTryIt + [.step(.setLanguage, .first)] + Self.practise + [.step(.advance)], reaches: .languageFits)
        await assertHolds(toTryIt + [.step(.crash), .step(.jumpBack, .second), .step(.setLanguage, .first), .step(.advance)], reaches: .languageFits)
        await assertHolds(waiting + [.step(.setUpLater), .step(.setLanguage, .first)], reaches: .wrongLanguage)
    }

    func testAModelThatArrivesAfterSetUpLaterChangesNothing() async {
        await assertHolds([.step(.advance), .step(.pickLocal, .second), .step(.advance), .step(.setUpLater), .step(.downloadArrives)], reaches: .arrivedAfterwards)
    }

    // MARK: - Several downloads at once

    /// A working setup in the main window that uses Parakeet, while SenseVoice downloads from Models.
    private static let downloading: [SetupStep] = [.step(.grantAccess), .step(.earlierSettings), .step(.downloadInModels, .third)]

    /// The download from Models ended first and took the place of the model chosen later in setup,
    /// which was then never used. The command line is in `ControlCommandTests`.
    func testAModelChosenInSetupIsNewerThanADownloadFromModels() async {
        await assertHolds(Self.downloading + [.step(.replay), .step(.advance), .step(.pickLocal, .first), .step(.advance),
                                              .step(.downloadArrives, .second), .step(.downloadArrives)], reaches: .waitedLonger)
    }

    func testKeepingTheModelInSetupEndsAnEarlierDownloadsClaim() async {
        await assertHolds(Self.downloading + [.step(.replay), .step(.advance), .step(.advance), .step(.downloadArrives)], reaches: .overtaken)
        await assertHolds(Self.downloading + [.step(.chooseInModels, .second), .step(.downloadArrives)], reaches: .overtaken)
    }

    /// Setup did not start this download, so nothing of setup's waited for its end.
    func testAModelAlreadyDownloadingIsUsedAlsoWithTheSetupWindowClosed() async {
        await assertHolds(Self.downloading + [.step(.replay), .step(.advance), .step(.pickLocal, .third), .step(.advance), .step(.closeWindow),
                                              .step(.downloadArrives)], reaches: .arrivedInSetup)
        // Not once another model was chosen after it.
        await assertHolds(Self.downloading + [.step(.replay), .step(.advance), .step(.pickLocal, .third), .step(.advance), .step(.closeWindow),
                                              .step(.commandCloud), .step(.downloadArrives)], reaches: .overtaken)
    }

    func testTheLastOfTwoDownloadsInModelsIsUsed() async {
        let both = Self.downloading + [.step(.downloadInModels, .first)]
        await assertHolds(both + [.step(.downloadArrives, .second), .step(.downloadArrives)], reaches: .waitedLonger)
        await assertHolds(both + [.step(.downloadArrives, .first), .step(.downloadArrives)], reaches: .overtaken)
    }

    /// Nothing takes the place of a model that did not come.
    func testAnEarlierDownloadDoesNotReplaceOneThatFailed() async {
        for ends: SetupStep in [.step(.downloadFails), .step(.cancelDownload)] {
            await assertHolds(Self.downloading + [.step(.downloadInModels, .first), ends, .step(.downloadArrives)], reaches: .overtaken)
            await assertHolds(Self.downloading + [.step(.replay), .step(.advance), .step(.pickLocal, .first), .step(.advance), ends, .step(.downloadArrives)],
                              reaches: .overtaken)
        }
    }

    func testADownloadFromModelsFollowsTheProfileAndTheLanguage() async {
        await assertHolds(Self.downloading + [.step(.bindSpeech), .step(.downloadArrives)], reaches: .arrivedInModels)
        await assertHolds([.step(.grantAccess), .step(.earlierSettings), .step(.bindSpeech), .step(.downloadInModels, .third), .step(.bindSpeech),
                           .step(.downloadArrives)], reaches: .overtaken)
        await assertHolds(Self.downloading + [.step(.setLanguage, .second), .step(.downloadArrives)], reaches: .arrivedInModels)
        await assertHolds(Self.downloading + [.step(.replay), .step(.setUpLater), .step(.downloadArrives)], reaches: .arrivedInModels)
    }

    // MARK: - Leaving practice

    /// What practice hides once counted as missing or present, so the next launch asked wrongly.
    func testPuttingOffSetupDuringPracticeRemembersWhatIsReallyMissing() async {
        await assertHolds(Self.toPractice + [.step(.bindSpeech), .step(.setUpLater), .step(.quit)])
        await assertHolds(Self.toPractice + [.step(.commandOutput), .step(.openPage), .step(.quit)])
    }

    func testClosingTheWindowInTryItEndsPracticeAndOpeningItAgainBeginsIt() async {
        await assertHolds(Self.toPractice + [.step(.closeWindow), .step(.startDictation), .step(.finishDictation), .step(.openApp)])
        await assertHolds(Self.toPractice + [.step(.closeWindow), .step(.openApp)] + Self.practise + [.step(.advance)], reaches: .practised)
    }

    func testWordsForAnEditorThatWentAwayAreCopied() async {
        await assertHolds(Self.toPractice + [.step(.focusEditor), .step(.startDictation), .step(.closeWindow), .step(.finishDictation)], reaches: .copiedInstead)
    }

    func testAFailedOrCancelledPracticeCompletesNothing() async {
        await assertHolds(Self.toPractice + [.step(.focusEditor), .step(.startDictation), .step(.cancelDictation), .step(.startDictation), .step(.failDictation),
                                            .step(.retryRecording)])
    }

    // MARK: - The last step

    func testAToolThatAnswersLateDoesNotReplaceANewerChoice() async {
        let toEnd = Self.toPractice + Self.practise + [.step(.advance)]
        await assertHolds(toEnd + [.step(.tryTool), .step(.menuRefinement, .second), .step(.toolAnswers)], reaches: .toolOvertaken)
        await assertHolds(toEnd + [.step(.tryTool), .step(.toolFails), .step(.tryTool), .step(.cancelTool), .step(.tryTool), .step(.toolAnswers)], reaches: .toolSaved)
    }
}

/// SplitMix64: the same seed gives the same steps on every Mac.
struct SetupSequenceGenerator: RandomNumberGenerator {
    private var state: UInt64
    /// In the first scene of a seed: how often that scene has come round. Its choices follow it,
    /// so few seeds already reach them all.
    private var round: Int?
    private static let scenes = 20

    /// Never a multiple of the step below: seed 6 would then be seed 5 without its first number.
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    static func steps(seed: UInt64) -> [SetupStep] {
        var random = Self(seed: seed)
        var steps: [SetupStep] = []
        /// How often something else happens between two steps of a scene, in percent.
        let disturbance = random.pick([(2, 0), (3, 12), (2, 35)])
        for index in 0..<random.pick([(2, 1), (3, 2), (2, 3), (1, 5)]) {
            random.round = index == 0 ? Int(seed / UInt64(scenes)) : nil
            // A later scene starts wherever the last one ended, or in guided setup again.
            if index > 0, Bool.random(using: &random) { steps += [.step(.openApp), .step(.replay), .step(.jumpBack)] }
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
    private mutating func one(_ kinds: SetupStep.Kind...) -> SetupStep { step(kinds[round.map { $0 % kinds.count } ?? Int.random(in: 0..<kinds.count, using: &self)]) }
    private mutating func step(_ kind: SetupStep.Kind) -> SetupStep { .step(kind, pick([(1, .first), (1, .second), (1, .third)])) }
    private mutating func steps(_ kinds: SetupStep.Kind...) -> [SetupStep] { kinds.map { step($0) } }

    /// From the first page to Permissions with a model chosen.
    private mutating func speech() -> [SetupStep] { [step(.advance), pick([(3, step(.pickLocal)), (1, step(.pickCloud))]), step(.advance)] }
    private mutating func practice() -> [SetupStep] { speech() + steps(.downloadArrives, .grantAccess, .advance, .advance) }
    private mutating func ending() -> [SetupStep] { practice() + steps(.focusEditor, .startDictation, .finishDictation, .advance) }

    /// A few steps that belong together.
    private mutating func scene(_ index: Int) -> [SetupStep] {
        switch index {
        case 0: // All the way through.
            return ending() + [one(.useAppleIntelligence, .toggleLogin, .tryTool), one(.advance, .quit, .closeWindow), step(.startDictation), step(.finishDictation)]
        case 1: // Own choices during practice.
            return practice() + [one(.menuRefinement, .commandRefinement, .commandOutput), one(.back, .setUpLater, .crash, .closeWindow, .openPage), step(.startDictation), step(.finishDictation)]
        case 2: // Speech and profile changed during practice.
            return practice() + [one(.bindSpeech, .switchProfile, .sendToCopy, .setLanguage, .commandModel), step(.focusEditor), step(.startDictation), step(.finishDictation),
                                 one(.advance, .setUpLater, .back)]
        case 3: // Practice that does not succeed.
            return practice() + [step(.focusEditor), step(.startDictation), one(.failDictation, .cancelDictation), one(.retryRecording, .advance), step(.startDictation), step(.finishDictation), step(.advance)]
        case 4: // The window goes away while recording.
            return practice() + [step(.focusEditor), step(.startDictation), one(.closeWindow, .openPage, .crash), step(.finishDictation), step(.openApp)]
        case 5: // The subscription tool.
            return ending() + [step(.tryTool), one(.menuRefinement, .useAppleIntelligence, .cancelTool, .commandRefinement), one(.toolAnswers, .toolFails), step(.tryTool), one(.toolAnswers, .toolFails), step(.advance)]
        case 6:
            return ending() + [step(.useAppleIntelligence), step(.turnOffRefinement), step(.tryTool), one(.closeWindow, .quit, .crash, .advance), step(.openApp)]
        case 7: // A download that fails.
            return speech() + [one(.downloadFails, .cancelDownload, .sourceOutOfReach), step(.retryDownload), step(.downloadArrives), step(.grantAccess), step(.advance)]
        case 8: // The other model that is offered.
            return [step(.advance), .step(.pickLocal, .first), step(.advance), step(.sourceOutOfReach), step(.back), step(.useAlternative), step(.advance), step(.downloadArrives)]
        case 9: // A newer choice while a model is on its way.
            return [step(.commandModel), step(.advance), .step(.pickLocal, .third), step(.advance), one(.commandCloud, .setLanguage, .setUpLater, .openPage), step(.downloadArrives), step(.startDictation), step(.finishDictation)]
        case 10: // Put off, and asked again.
            return [one(.setUpLater, .openPage), step(.quit), step(.grantAccess), step(.quit), step(.revokeAccess), step(.quit)]
        case 11: // Shown again after success.
            return ending() + [one(.quit, .advance), step(.openApp), step(.setUpLater), one(.chooseInModels, .commandModel), step(.replay)] + steps(.advance, .advance, .advance, .advance, .crash)
        case 12: // A working setup from before guided setup.
            return [step(.grantAccess), step(.earlierSettings), step(.startDictation), step(.replay), step(.advance), step(.advance), step(.advance), step(.advance), one(.crash, .setUpLater, .quit)]
        case 13:
            return [step(.menuRefinement), step(.commandOutput), step(.earlierPracticeCrash), one(.quit, .crash, .earlierPracticeCrash)]
        case 14: // Everything is erased.
            return practice() + [step(.menuRefinement), step(.reset), one(.quit, .crash), step(.openApp), step(.advance)]
        case 15:
            return speech() + [step(.downloadArrives), step(.cleanUpHistory), one(.quit, .openAtLogin), step(.openApp)]
        case 16: // A dictation outside setup.
            return speech() + [step(.downloadArrives), step(.grantAccess), step(.setUpLater), step(.menuRefinement), one(.switchProfile, .bindSpeech, .sendToCopy), step(.startDictation), step(.replay), step(.finishDictation)]
        case 17: // A language the model lacks, and then one it understands.
            return [step(.advance), .step(.pickLocal, .second), step(.advance), .step(.setLanguage, .second)] + steps(.downloadArrives, .grantAccess, .advance, .advance)
                + [.step(one(.setLanguage, .setUpLater, .crash).kind, .first), .step(.setLanguage, .first), step(.focusEditor), step(.startDictation), step(.finishDictation), step(.advance)]
        case 18: // Two models on their way, chosen in Models, in setup or in both.
            var steps: [SetupStep] = [step(.grantAccess), step(.earlierSettings), .step(.downloadInModels, .third)]
            if one(.replay, .downloadInModels).kind == .replay {
                let model: SetupStep.Item = pick([(2, .first), (1, .second)])
                steps += [step(.replay), step(.advance), .step(.pickLocal, model), step(.advance)]
            } else { steps.append(.step(.downloadInModels, .first)) }
            let kind: SetupStep.Kind = pick([(4, .downloadArrives), (1, .downloadFails), (1, .cancelDownload), (1, .setLanguage)])
            steps.append(kind == .downloadArrives ? .step(kind, .second) : step(kind))
            return steps + [step(.downloadArrives), step(.startDictation), step(.finishDictation)]
        default: // Back and forth.
            return practice() + [step(.back), step(.advance), step(.jumpBack), step(.advance), step(.advance), one(.openAtLogin, .closeWindow), step(.openApp)]
        }
    }

    /// Something that comes in between.
    private mutating func disturbance() -> SetupStep {
        step(pick([
            (2, .back), (1, .jumpBack), (2, .setUpLater), (2, .closeWindow), (4, .openApp), (3, .replay), (2, .openPage), (1, .toggleLogin),
            (2, .setLanguage), (2, .chooseInModels), (2, .downloadInModels), (2, .commandModel), (2, .commandCloud), (3, .downloadArrives), (1, .downloadFails), (1, .cancelDownload),
            (2, .startDictation), (3, .finishDictation), (1, .failDictation), (1, .cancelDictation), (1, .retryRecording), (2, .focusEditor),
            (3, .menuRefinement), (2, .commandRefinement), (2, .commandOutput), (2, .switchProfile), (2, .bindSpeech), (1, .sendToCopy),
            (3, .grantAccess), (1, .revokeAccess), (1, .cleanUpHistory), (1, .reset), (2, .quit), (2, .crash), (1, .openAtLogin), (1, .earlierPracticeCrash),
        ]))
    }
}
