import Foundation
@testable import GlyvoxCore
import XCTest

/// Random orders of what people, the network, models and macOS do to the speech models, through
/// the app's own downloads, files, settings and engine factory (AD-323). `ModelViolation.Rule`
/// lists what must hold after every step. Nothing is downloaded and no real model is loaded.
///
/// A failure prints its seed and the shortest order that still breaks the rule. Paste that order
/// into a test below to keep it. `GLYVOX_LONG_TESTS=1` runs many more seeds;
/// `GLYVOX_SEQUENCE_SEEDS=12-40` runs some again.
@MainActor
final class ModelSequenceTests: XCTestCase {
    func testRandomOrdersKeepEveryModelUsable() async throws {
        let environment = ProcessInfo.processInfo.environment
        let isLong = environment["GLYVOX_LONG_TESTS"] == "1"
        var seeds: ClosedRange<UInt64> = 1...(isLong ? 500 : 12)
        if let range = environment["GLYVOX_SEQUENCE_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }), let first = range.first,
           let last = range.last, first <= last { seeds = first...last }

        var failures: [(seed: UInt64, steps: [ModelStep], violation: ModelViolation)] = []
        var reached: [String: Int] = [:]
        for seed in seeds {
            let steps = ModelSequenceGenerator.steps(seed: seed)
            if let result = await Self.violation(in: steps, reached: &reached) {
                failures.append((seed, Array(steps.prefix(result.count)), result.violation))
            }
        }
        // Situations count sequences, steps count each time one did something.
        let expected = ModelSequenceWorld.Situation.allCases.map(\.rawValue) + ModelStep.names.map { "." + $0 }
        let report = expected.map { "\($0) \(reached[$0] ?? 0)" }.joined(separator: ", ")
        XCTContext.runActivity(named: "\(seeds.count) sequences reached: \(report)") { _ in }
        if seeds.count >= 500 {
            let missing = expected.filter { reached[$0] == nil }
            XCTAssertTrue(missing.isEmpty, "The steps never reach \(missing), so these rules prove nothing there")
        }
        // One report per rule: the same fault breaks many seeds.
        for rule in ModelViolation.Rule.allCases {
            let found = failures.filter { $0.violation.rule == rule }
            guard let shortest = found.min(by: { $0.steps.count < $1.steps.count }) else { continue }
            let short = await Self.shorten(shortest.steps, rule: rule) ?? (shortest.steps, shortest.violation)
            XCTFail("""
            \(rule.rawValue): \(found.count) of \(seeds.count) seeds, such as \(found.prefix(8).map { String($0.seed) }.joined(separator: ", "))
            \(short.violation.detail)
            [\(short.steps.map(\.description).joined(separator: ", "))]
            """)
        }
    }

    // MARK: - Orders that once broke a rule

    func testChoosingAModelAgainWhileItsStoppedLoadEnds() async {
        await assertHolds([.download(.cohere), .loadAnswers(works: true), .download(.whisper), .stubborn(true), .loadAnswers(works: true),
                           .choose(.cohere), .choose(.whisper), .choose(.cohere), .loadAnswers(works: true), .loadAnswers(works: true)])
    }

    /// AD-423: every online request took the model out of memory, and a dictation waited for its answer.
    func testADictationRunsWhileTheQueueWaitsForAnOnlineService() async {
        await assertHolds([.download(.qwen), .loadAnswers(works: true), .askOnline, .dictate, .speechAnswers, .onlineAnswers],
                          reaches: .dictatedBesideOnline)
    }

    func testAStoppedLoadThatNeverEndsSaysSoOnlyUntilItEnds() async {
        await assertHolds([.stubborn(true), .download(.cohere), .wait(minutes: 3), .load, .wait(minutes: 3), .loadAnswers(works: true)])
    }

    /// Two loads of one model right after each other. It broke in about one run of many, when the
    /// first one's end arrived late; `EngineFactoryLeaseTests` keeps that moment itself.
    func testLoadingAgainRightAfterAStoppedLoad() async {
        await assertHolds([.download(.turbo), .loadAnswers(works: true), .download(.whisper), .loadAnswers(works: true), .bindProfile(.qwen),
                           .loadAnswers(works: true), .loadAnswers(works: true), .download(.cohere), .switchProfile, .load])
    }

    func testAModelThatArrivesDuringOtherWorkLoadsAfterwards() async {
        await assertHolds([.download(.cohere), .loadAnswers(works: true), .bindProfile(.cohere), .network(.waits), .download(.qwen),
                           .dictate, .network(.works), .speechAnswers, .bindProfile(nil)])
    }

    /// AD-347: the first download to end was used, and the one asked for last never was.
    func testTheDownloadAskedForLastIsUsedWhicheverEndsFirst() async {
        let both: [ModelStep] = [.download(.qwen), .loadAnswers(works: true), .network(.waits), .download(.cohere), .download(.whisper)]
        await assertHolds(both + [.arrive(.cohere), .arrive(.whisper), .loadAnswers(works: true)], reaches: .earlierDownloadFirst)
        await assertHolds(both + [.arrive(.whisper), .loadAnswers(works: true), .arrive(.cohere)], reaches: .newerChoiceKept)
        await assertHolds(both + [.cancel(.whisper), .arrive(.cohere)], reaches: .newerChoiceKept)
        await assertHolds(both + [.choose(.qwen), .arrive(.cohere), .arrive(.whisper)], reaches: .newerChoiceKept)
    }

    func testDeletingALoadedModelFreesItsMemory() async {
        await assertHolds([.download(.cohere), .loadAnswers(works: true), .download(.whisper), .loadAnswers(works: true),
                           .loadFromCommand(.cohere), .loadAnswers(works: true), .delete(.cohere)])
    }

    func testTheLastWhisperModelTakesTheTokenizerWithIt() async {
        await assertHolds([.download(.whisper), .loadAnswers(works: true), .download(.cohere), .loadAnswers(works: true), .delete(.whisper)])
    }

    func testAStoppedDownloadContinuesAfterARelaunch() async {
        await assertHolds([.network(.drops), .download(.whisper), .relaunch, .network(.waits), .download(.whisper), .relaunch,
                           .network(.works), .download(.whisper)])
    }

    /// A command that waited for a stopped load outlived the app here and loaded its model beside the
    /// next one. Really quitting ends the process, so the relaunch of these tests ends commands too.
    func testQuittingEndsACommandThatWaitsForAStoppedLoad() async {
        await assertHolds([.download(.qwen), .download(.parakeet), .loadAnswers(works: true), .stubborn(true), .choose(.qwen),
                           .choose(.parakeet), .choose(.qwen), .loadFromCommand(.qwen), .stubborn(false), .relaunch])
    }

    /// AD-480: here the command loaded its model again while the reset deleted the files.
    func testAResetEndsACommandThatWaitsForAStoppedLoad() async {
        await assertHolds([.download(.qwen), .download(.parakeet), .loadAnswers(works: true), .stubborn(true), .choose(.qwen),
                           .choose(.parakeet), .choose(.qwen), .loadFromCommand(.qwen), .stubborn(false), .resetData], reaches: .reset)
    }

    /// A second request for a finished model, such as one from the command line, must not leave
    /// it marked unfinished when it is cancelled.
    func testASecondDownloadOfAnInstalledModelKeepsIt() async {
        await inWorld { world in
            try await world.run(.download(.cohere))
            try await world.cancelASecondDownload(.cohere)
        }
    }

    /// On a busy Mac a load shows nothing for a while, whoever asked for it. A wait that ended then
    /// once stopped a release: the model was still "not loaded" (AD-348).
    func testALoadThatDoesNotShowYetIsWaitedFor() async {
        for step: ModelStep in [.load, .loadFromCommand(.cohere), .choose(.cohere), .dictate] {
            await inWorld { world in
                for step: ModelStep in [.download(.cohere), .loadAnswers(works: true), .download(.turbo), .loadAnswers(works: true), .unload] {
                    try await world.run(step)
                }
                world.delay(.cohere, by: .milliseconds(20))
                try await world.run(step)
                XCTAssertEqual(world.loads.count, 1, "\(step) is still on its way")
                try await world.finish()
            }
        }
    }

    /// AD-402: newer files never touch a model that is loaded, loading or dictating, and whatever
    /// stops them leaves the older ones as they were.
    func testNewerFilesReplaceOnlyAModelNothingUses() async {
        let older: [ModelStep] = [.installOlder, .choose(.parakeet), .loadAnswers(works: true)]
        await assertHolds(older + [.update, .loadAnswers(works: true)], reaches: .updated)
        await assertHolds(older + [.dictate, .update, .speechAnswers, .loadAnswers(works: true)], reaches: .updateWaited)
        await assertHolds(older + [.dictate, .update, .cancel(.parakeet), .speechAnswers, .update], reaches: .updateStopped)
        await assertHolds(older + [.download(.cohere), .transcribe(.cohere), .update, .loadAnswers(works: true), .speechAnswers], reaches: .updateWaited)
        // A stopped load can still read the files.
        await assertHolds([.installOlder, .stubborn(true), .choose(.parakeet), .unload, .update, .loadAnswers(works: true)], reaches: .updateWaited)
        // Chosen before its older files are there, as after a reset.
        await assertHolds([.download(.parakeet), .resetData, .installOlder, .loadAnswers(works: true), .update, .loadAnswers(works: true)], reaches: .updated)
        // Loading when the newer files arrive.
        await assertHolds([.installOlder, .choose(.parakeet), .update, .loadAnswers(works: true), .loadAnswers(works: true)], reaches: .updated)
    }

    func testStoppedNewerFilesContinueLater() async {
        await assertHolds([.installOlder, .network(.drops), .update, .relaunch, .network(.works), .update], reaches: .updated)
        await assertHolds([.installOlder, .network(.waits), .update, .cancel(.parakeet), .network(.works), .update], reaches: .updateStopped)
        await assertHolds([.installOlder, .network(.offline), .update, .delete(.parakeet), .network(.works), .download(.parakeet)], reaches: .updateStopped)
    }

    func testAResetWaitsForASpeakerModelDownload() async {
        await inWorld { try await $0.assertResetWaitsForTheSpeakerModel() }
    }

    /// The marker of an unfinished download counts for every engine, not only for the page.
    func testEnginesRefuseUnfinishedFiles() async {
        await inWorld { world in
            for model in [ModelStep.Model.qwen, .cohere] {
                try await world.run(.download(model))
                try await world.assertRealEngineRefusesUnfinishedFiles(model)
            }
        }
    }

    /// Reports a violation before the world closes: XCTest would name an error of the closing instead.
    private func inWorld(file: StaticString = #filePath, line: UInt = #line, _ work: (ModelSequenceWorld) async throws -> Void) async {
        let world = ModelSequenceWorld()
        defer { world.close() }
        do { try await work(world) } catch { XCTFail("\(error)", file: file, line: line) }
    }

    private func assertHolds(_ steps: [ModelStep], reaches situation: ModelSequenceWorld.Situation? = nil,
                             file: StaticString = #filePath, line: UInt = #line) async {
        var reached: [String: Int] = [:]
        guard let result = await Self.violation(in: steps, reached: &reached) else {
            if let situation { XCTAssertNotNil(reached[situation.rawValue], "Never reached: \(situation.rawValue)", file: file, line: line) }
            return
        }
        XCTFail("\(result.violation.rule.rawValue): \(result.violation.detail), after step \(result.count)", file: file, line: line)
    }

    // MARK: - Running

    /// Runs `steps`, then lets everything finish. Nil when every rule held.
    private static func violation(in steps: [ModelStep], reached: inout [String: Int]) async -> (violation: ModelViolation, count: Int)? {
        let world = ModelSequenceWorld()
        defer {
            for situation in world.reached { reached[situation.rawValue, default: 0] += 1 }
            for (step, count) in world.acted { reached["." + step, default: 0] += count }
            world.close()
        }
        var done = 0
        do {
            for step in steps {
                done += 1
                try await world.run(step)
            }
            try await world.finish()
            return nil
        } catch let violation as ModelViolation {
            return (violation, done)
        } catch {
            return (ModelViolation(rule: .workEnds, detail: "The test itself failed: \(error)"), done)
        }
    }

    /// Removes steps, large runs first, while the same rule still breaks.
    private static func shorten(_ failing: [ModelStep], rule: ModelViolation.Rule) async -> (steps: [ModelStep], violation: ModelViolation)? {
        var steps = failing, ignored: [String: Int] = [:]
        var last: ModelViolation?
        let started = ContinuousClock.now
        var size = max(1, steps.count / 2)
        while true {
            var start = 0, removedAny = false
            while start < steps.count {
                // A fault that hangs takes seconds per try; a longer order is still useful.
                if ContinuousClock.now - started > .seconds(40) { return last.map { (steps, $0) } }
                var fewer = steps
                fewer.removeSubrange(start..<min(start + size, steps.count))
                if let result = await violation(in: fewer, reached: &ignored), result.violation.rule == rule {
                    (steps, last, removedAny) = (Array(fewer.prefix(result.count)), result.violation, true)
                } else { start += size }
            }
            if size > 1 { size /= 2 } else if !removedAny { break }
        }
        return last.map { (steps, $0) }
    }
}

/// The same seed always gives the same steps, on every Mac.
struct ModelSequenceGenerator {
    private var state: UInt64

    private mutating func next() -> UInt64 {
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

    private mutating func model() -> ModelStep.Model { ModelStep.Model.allCases[Int(next() % UInt64(ModelStep.Model.allCases.count))] }

    /// Steps come in short scenes, since a purely random order rarely gets a model installed.
    static func steps(seed: UInt64) -> [ModelStep] {
        // Never a multiple of the step above: seeds would then share one stream, each a value later.
        var random = ModelSequenceGenerator(state: seed)
        let interruptions = random.pick([(1, UInt64(0)), (3, 15), (2, 35)])
        // Most orders begin with something installed.
        var steps: [ModelStep] = random.next() % 4 == 0 ? [] : [.download(random.model()), .loadAnswers(works: true), .download(random.model()), .loadAnswers(works: true)]
        for _ in 0..<(2 + random.next() % 5) {
            for step in random.scene() {
                if random.next() % 100 < interruptions { steps.append(random.interruption()) }
                steps.append(step)
            }
        }
        return steps
    }

    private mutating func scene() -> [ModelStep] {
        let a = model(), b = model()
        switch pick([(4, 0), (3, 1), (4, 2), (3, 3), (3, 4), (2, 5), (2, 6), (2, 7), (3, 8), (3, 9), (2, 10), (2, 11)]) {
        case 0:
            // A download that waits, stops or fails, and one that continues it.
            return [.network(pick([(3, .waits), (1, .offline), (3, .drops)])), next() % 3 == 0 ? .downloadChosen : .download(a),
                    pick([(2, .cancel(a)), (1, .relaunch), (1, .choose(b)), (1, .download(b)), (1, .delete(a))]),
                    .network(.works), .download(a), .loadAnswers(works: true)]
        case 1: return [.download(a), answer(), .choose(b), answer(), .choose(a), answer()]
        case 2: return [.stubborn(true), .choose(a), .choose(b), .choose(a), .stubborn(false), answer(), answer(), answer()]
        case 3: return [next() % 2 == 0 ? .dictate : .transcribe(a), answer(), interruption(), .speechAnswers]
        case 4: return [.loadFromCommand(a), answer(), .delete(a), .download(a), answer()]
        case 5: return [.wait(minutes: pick([(1, 1), (2, 31)])), next() % 2 == 0 ? .idleCheck : .memoryPressure]
        case 8:
            // Two downloads at once: the one asked for last counts, whichever ends first.
            return [.network(.waits), .download(a), .download(b), pick([(3, .arrive(a)), (1, .arrive(b)), (1, .cancel(b)), (1, .choose(model()))]),
                    answer(), .arrive(b), .arrive(a), .network(.works), answer()]
        case 9:
            // Newer files that stop on the way, and the attempt that continues them.
            return [.delete(.parakeet), .installOlder, .network(pick([(3, .works), (2, .waits), (1, .offline), (2, .drops)])), .update,
                    pick([(2, .cancel(.parakeet)), (1, .relaunch), (1, .choose(.parakeet)), (1, .delete(.parakeet)), (1, .download(b))]),
                    answer(), .network(.works), .update, answer()]
        case 10:
            // Newer files that arrive while the older ones are in use.
            return [.delete(.parakeet), .installOlder, .choose(.parakeet), answer(), next() % 2 == 0 ? .dictate : .transcribe(a), .update,
                    interruption(), .speechAnswers, answer(), answer()]
        case 11:
            // The queue waits for an online service while a dictation uses a model on this Mac.
            return [.askOnline, .dictate, answer(), interruption(), .speechAnswers, .onlineAnswers]
        case 6: return [.bindProfile(a), answer(), .download(b), .switchProfile, answer(), .switchProfile]
        default: return [.load, .wait(minutes: 3), .load, answer(), answer()]
        }
    }

    private mutating func answer() -> ModelStep { .loadAnswers(works: next() % 6 != 0) }

    private mutating func interruption() -> ModelStep {
        switch next() % 22 {
        case 0: .choose(model())
        case 1: .bindProfile(next() % 2 == 0 ? nil : model())
        case 2: .switchProfile
        case 3: .download(model())
        case 4: .cancel(model())
        case 5: .delete(model())
        case 6: .network(pick([(3, .works), (1, .waits), (1, .offline), (1, .drops)]))
        case 7: .load
        case 8: .unload
        case 9: .loadFromCommand(model())
        case 10: answer()
        case 11: .stubborn(next() % 2 == 0)
        case 12: next() % 2 == 0 ? .dictate : .transcribe(model())
        case 13: .speechAnswers
        case 14: .wait(minutes: pick([(1, 1), (1, 3), (1, 31)]))
        case 15: .idleCheck
        case 16: .memoryPressure
        case 17: .arrive(model())
        case 18: .update
        case 19: .installOlder
        case 20: next() % 2 == 0 ? .askOnline : .onlineAnswers
        default: next() % 3 == 0 ? .resetData : .relaunch
        }
    }
}
