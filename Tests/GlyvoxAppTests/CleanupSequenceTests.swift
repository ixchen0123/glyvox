import Foundation
@testable import GlyvoxCore
import XCTest

/// Random orders of what people, the disk, providers and macOS do around Remove Data and Reset App,
/// run through the real app container on disposable folders (AD-331). Set
/// `GLYVOX_SEQUENCE_SEEDS=<first>-<last>` to choose the seeds; a failure prints its seed and the
/// shortest steps that repeat it.
@MainActor
final class CleanupSequenceTests: XCTestCase {
    private typealias World = CleanupSequenceWorld
    private struct Failure { let seed: UInt64; let steps: [CleanupStep]; let violation: CleanupViolation }
    private static var reached: [World.Situation: Int] = [:]
    private static var acted: [CleanupStep.Kind: Int] = [:]
    private static let isLong = ProcessInfo.processInfo.environment["GLYVOX_LONG_TESTS"] == "1"

    private static var seeds: ClosedRange<UInt64> {
        if let range = ProcessInfo.processInfo.environment["GLYVOX_SEQUENCE_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }),
           let first = range.first, let last = range.last, first <= last { return first...last }
        return 1...(isLong ? 1_000 : 30)
    }

    func testRandomSequencesKeepTheirPromises() async throws {
        (Self.reached, Self.acted) = ([:], [:])
        let seeds = Self.seeds
        var failures: [Failure] = []
        for seed in seeds {
            let steps = CleanupSequenceGenerator.steps(seed: seed)
            if let (violation, count) = await Self.violation(in: steps) {
                failures.append(Failure(seed: seed, steps: Array(steps.prefix(count)), violation: violation))
            }
        }
        let counts = World.Situation.allCases.map { "\($0.rawValue): \(Self.reached[$0] ?? 0)" }.joined(separator: ", ")
        XCTContext.runActivity(named: "Seeds \(seeds.lowerBound)-\(seeds.upperBound) reached \(counts)") { _ in }
        let steps = CleanupStep.Kind.allCases.map { "\($0.rawValue): \(Self.acted[$0] ?? 0)" }.joined(separator: ", ")
        XCTContext.runActivity(named: "Steps that had an effect: \(steps)") { _ in }
        if seeds.count >= 1_000 {
            for situation in World.Situation.allCases where Self.reached[situation] == nil { XCTFail("No sequence reached: \(situation.rawValue)") }
            for step in CleanupStep.Kind.allCases where Self.acted[step] == nil { XCTFail("No sequence did: \(step.rawValue)") }
        }
        for (rule, group) in Dictionary(grouping: failures, by: \.violation.rule).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            var shortest: Failure?
            for failure in group.sorted(by: { $0.steps.count < $1.steps.count }).prefix(3) {
                let found = await Self.shorten(failure)
                if found.steps.count < shortest?.steps.count ?? .max { shortest = found }
            }
            guard let shortest else { continue }
            XCTFail("\(rule.rawValue). \(group.count) of \(seeds.count) seeds.\n Seed \(shortest.seed): \(shortest.steps)\n \(shortest.violation.detail)")
        }
    }

    func testSeedsShareNoNumbers() {
        let numbers = (1...2_000 as ClosedRange<UInt64>).flatMap { seed in
            var random = CleanupSequenceGenerator(seed: seed)
            return (0..<64).map { _ in random.next() }
        }
        XCTAssertEqual(Set(numbers).count, numbers.count)
    }

    /// Everything Glyvox keeps, and each cleanup without any trouble.
    func testEachCleanupDeletesItsPartOfEverything() async {
        for scope in DataCleanupScope.allCases {
            await assertHolds(CleanupStep.Thing.allCases.map(CleanupStep.add) + [.ask(scope, counts: true), .cancel, .ask(scope, counts: true), .confirm, .saveAgain, .quit])
        }
    }

    /// The app ends before, after and between the steps of every cleanup.
    func testACleanupGoesOnAfterACrashAtAnyStep() async {
        for scope in DataCleanupScope.allCases {
            for index in scope.stepIDs.indices {
                for moment in CleanupStep.Moment.allCases {
                    await assertHolds(CleanupStep.Thing.allCases.map(CleanupStep.add) + [.crash(index, moment), .ask(scope, counts: true), .confirm, .retry])
                }
            }
        }
    }

    /// Reset empties the folder, but this copy still holds the vocabulary: a command wrote all of it back.
    func testNothingIsSavedAfterAResetUntilGlyvoxIsOpenedAgain() async {
        await assertHolds([.add(.vocabulary), .ask(.reset, counts: true), .confirm, .command])
    }

    /// The record of the cleanup could not be written, and Glyvox stayed locked with nothing deleted.
    func testACleanupThatCannotBeginChangesNothing() async {
        for scope in DataCleanupScope.allCases {
            await assertHolds([.add(.dictation), .lock(.folder, true), .ask(scope, counts: true), .confirm, .lock(.folder, false), .add(.dictation), .retry, .confirm])
        }
    }

    /// A damaged database fails the same way every time.
    func testADamagedDatabaseCanBeLeftOrReset() async {
        for damage in [CleanupStep.Damage.names, .transcripts, .database] {
            let start: [CleanupStep] = [.add(.dictation), .add(.cloudTranscript), .damage(damage)]
            await assertHolds(start + [.ask(.reset, counts: true), .confirm])
            for scope in [DataCleanupScope.history, .audio, .historyAndAudio] {
                await assertHolds(start + [.ask(scope, counts: true), .confirm, .retry, .stop, .add(.dictation), .ask(.reset, counts: true), .confirm])
            }
        }
        await assertHolds([.add(.dictation), .crash(1, .starting), .ask(.historyAndAudio, counts: true), .confirm, .damage(.record), .stop])
    }

    /// The counts file stayed, and the cleanup said it was done.
    func testCountsThatCannotBeDeletedAreNotCalledGone() async {
        await assertHolds([.add(.counts), .lock(.counts, true), .ask(.history, counts: true), .confirm, .lock(.counts, false), .retry])
    }

    /// Reset never looked whether the settings were gone, and macOS reports nothing (AD-346).
    func testSettingsThatStayAreClearedAgainOrNotCalledGone() async {
        Self.reached = [:]
        for count in 1...2 {
            await assertHolds([.add(.profile), .settingsStay(count), .ask(.reset, counts: true), .confirm, .retry, .quit])
        }
        await assertHolds([.settingsStay(4), .ask(.reset, counts: true), .confirm, .retry, .stop, .command, .quit])
        XCTAssertGreaterThanOrEqual(Self.reached[.settingsRepeated] ?? 0, 1)
        XCTAssertGreaterThanOrEqual(Self.reached[.settingsStayed] ?? 0, 2)
    }

    /// Retry in Settings had no cleanup to repeat.
    func testRetryAsksAgain() async {
        await assertHolds([.add(.dictation), .ask(.audio, counts: false), .retry, .confirm])
        await assertHolds([.add(.dictation), .otherCopy(true), .ask(.audio, counts: true), .confirm, .otherCopy(false), .retry, .confirm])
        await assertHolds([.add(.cloudTranscript), .provider(works: false), .ask(.reset, counts: true), .confirm, .provider(works: true), .retry, .confirm])
    }

    // MARK: - Running and shortening

    /// The first broken rule and how many steps it took.
    private static func violation(in steps: [CleanupStep]) async -> (CleanupViolation, Int)? {
        var count = 0
        do {
            let world = try await World()
            defer {
                for situation in world.reached { reached[situation, default: 0] += 1 }
                acted.merge(world.acted, uniquingKeysWith: +)
                world.close()
            }
            do {
                for step in steps { count += 1; try await world.run(step) }
                try await world.finish()
                return nil
            } catch let violation as CleanupViolation { return (violation, count) } catch {
                return (CleanupViolation(rule: .ends, detail: "The test itself failed: \(error)\n  \(world.state)"), count)
            }
        } catch { return (CleanupViolation(rule: .ends, detail: "The test itself failed: \(error)"), count) }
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

    private func assertHolds(_ steps: [CleanupStep], file: StaticString = #filePath, line: UInt = #line) async {
        guard let (violation, count) = await Self.violation(in: steps) else { return }
        XCTFail("\(violation.rule.rawValue) after \(count) of \(steps)\n \(violation.detail)", file: file, line: line)
    }
}

struct CleanupSequenceGenerator: RandomNumberGenerator {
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

    static func steps(seed: UInt64) -> [CleanupStep] {
        var random = Self(seed: seed)
        var steps: [CleanupStep] = []
        let trouble = random.pick([(1, 0), (3, 25), (2, 50)])
        for _ in 0..<random.pick([(2, 1), (3, 2), (1, 3)]) {
            for _ in 0..<random.pick([(1, 2), (2, 4), (1, 8)]) { steps.append(.add(random.any(CleanupStep.Thing.allCases))) }
            for step in random.cleanup() {
                if Int.random(in: 0..<100, using: &random) < trouble { steps.append(random.trouble()) }
                steps.append(step)
            }
        }
        return steps
    }

    private mutating func any<T>(_ list: [T]) -> T { list.randomElement(using: &self)! }
    private mutating func pick<T>(_ choices: [(Int, T)]) -> T {
        var left = Int.random(in: 0..<choices.reduce(0) { $0 + $1.0 }, using: &self)
        for (weight, value) in choices {
            if left < weight { return value }
            left -= weight
        }
        return choices[0].1
    }

    private mutating func cleanup() -> [CleanupStep] {
        let scope = pick([(2, DataCleanupScope.history), (2, .audio), (2, .historyAndAudio), (3, .reset)])
        var steps: [CleanupStep] = [.ask(scope, counts: next() % 6 != 0)]
        if next() % 8 == 0 { return steps + [.cancel] }
        if next() % 3 == 0 { steps.insert(.crash(Int.random(in: 0..<scope.stepIDs.count, using: &self), any(CleanupStep.Moment.allCases)), at: 0) }
        steps += [.confirm, .retry]
        if next() % 3 == 0 { steps.append(.stop) }
        if next() % 2 == 0 { steps += [.saveAgain, .command] }
        if next() % 2 == 0 { steps.append(.quit) }
        return steps
    }

    private mutating func trouble() -> CleanupStep {
        let on = next() % 3 != 0
        return pick([(5, .lock(any(CleanupStep.Place.allCases), on)), (2, .damage(any(CleanupStep.Damage.allCases))), (3, .provider(works: !on)),
                     (2, .keychain(works: !on)), (2, .permissions(works: !on)), (1, .otherCopy(on)), (2, .settingsStay(any([1, 2]))),
                     (3, .dictate(after: any([0, 1, 5, 20, 80, 300]))), (2, .quit), (1, .retry), (1, .stop), (1, .command)])
    }
}
