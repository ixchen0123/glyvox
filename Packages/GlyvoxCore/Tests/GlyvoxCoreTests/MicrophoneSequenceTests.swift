#if os(macOS)
import XCTest
@testable import GlyvoxCore

/// AD-334: runs random orders of what microphones and people do through the production recorder and
/// pipeline, and checks after every step what must always hold (`MicrophoneViolation.Rule`). Every
/// microphone is fake: nothing here opens an input, asks for access or changes a device.
///
/// A failure prints its seed and the shortest sequence that still breaks the same rule. Paste that
/// sequence into a test below to keep it. `GLYVOX_LONG_TESTS=1` runs many more seeds;
/// `GLYVOX_SEQUENCE_SEEDS=<first>-<last>` runs exactly those.
@MainActor
final class MicrophoneSequenceTests: XCTestCase {
    func testRandomSequencesKeepTheirPromises() async throws {
        let seeds: ClosedRange<UInt64>
        if let range = ProcessInfo.processInfo.environment["GLYVOX_SEQUENCE_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }),
           let first = range.first, let last = range.last, first <= last {
            seeds = first...last
        } else {
            seeds = 1...(LongTests.enabled ? 2_000 : 40)
        }
        (Self.reached, Self.acted) = ([:], [:])
        let failures = await Self.failures(seeds: seeds)
        let (reached, acted) = (Self.reached, Self.acted)
        let report = MicrophoneSequenceWorld.Situation.allCases.map { "\($0.rawValue) \(reached[$0, default: 0])" }.joined(separator: ", ")
        XCTContext.runActivity(named: "\(seeds.count) sequences reached: \(report)") { _ in }
        XCTContext.runActivity(named: "Steps that had an effect: \(MicrophoneStep.names.map { "\($0) \(acted[$0, default: 0])" }.joined(separator: ", "))") { _ in }
        if seeds.count >= 1_000 {
            let missing = MicrophoneSequenceWorld.Situation.allCases.filter { reached[$0] == nil }.map(\.rawValue) + MicrophoneStep.names.filter { acted[$0] == nil }
            XCTAssertTrue(missing.isEmpty, "Never happened: \(missing.joined(separator: ", "))")
        }
        for (rule, found) in Dictionary(grouping: failures, by: \.violation.rule).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            var report = ["\(rule.rawValue): \(found.count) of \(seeds.count) seeds, such as \(found.prefix(8).map { String($0.seed) }.joined(separator: ", "))"]
            for failure in found.sorted(by: { $0.steps.count < $1.steps.count }).prefix(4) {
                let shortest = await Self.shorten(failure)
                report.append("Seed \(shortest.seed): [\(shortest.steps.map(\.description).joined(separator: ", "))]\n  \(shortest.violation.detail)")
            }
            XCTFail(report.joined(separator: "\n"))
        }
    }

    // MARK: - Sequences that broke a rule

    /// A silent input is opened again. macOS had another default by then, and the recording moved to it.
    func testARestartStaysOnTheSameMicrophone() async throws {
        let world = try MicrophoneSequenceWorld()
        defer { world.close() }
        for step: MicrophoneStep in [.press, .wait(2), .makeDefault(1), .stall(0), .wait(2), .resume(0), .wait(2), .release, .wait(1)] { try await world.run(step) }
        XCTAssertEqual(Set(world.microphones.inputs.map(\.device)), [0])
        XCTAssertGreaterThan(world.microphones.inputs.count, 1)
        XCTAssertEqual(world.speech.heard.value.count, 1)
    }

    /// What a restart drained from the converter went into the recording and not to live text, whose
    /// later windows then began a few milliseconds off (AD-421).
    func testLiveTextHearsEverySampleOfARestartedRecording() throws {
        for restarts in 0...2 {
            let time = Locked(0.0)
            let microphones = FakeMicrophones(now: { time.value })
            let recorder = AudioRecorder(surroundings: microphones.surroundings)
            let heard = Locked<[Float]>([])
            recorder.samplesHandler = { samples in heard.withLock { $0 += samples } }
            func run(until end: Double) {
                while let next = microphones.next, next <= end {
                    time.value = max(time.value, next)
                    microphones.runDue()
                }
                time.value = end
            }
            try recorder.start(microphone: MicrophonePreference(uid: "Built-in", name: "Built-in"))
            run(until: 1.03)
            for restart in 0..<restarts {
                let device = microphones.devices[0]
                microphones.apply(device.rate == 48_000 ? .rate96 : .rate48, to: 0)
                run(until: 2.07 + Double(restart))
            }
            XCTAssertEqual(microphones.inputs.count, restarts + 1)
            // As at the release: live text is detached, then the recording stops.
            recorder.samplesHandler = nil
            let recording = recorder.stop()
            XCTAssertGreaterThan(heard.value.count, 14_000)
            XCTAssertEqual(heard.value, Array(recording.prefix(heard.value.count)), "\(restarts) restarts")
            // Only the last converter's few milliseconds and the padding are missing.
            XCTAssertLessThan(recording.count - heard.value.count, Int(AudioRecorder.tailPaddingSeconds * 16_000) + 3_000)
        }
    }

    /// At 8 kHz the first buffer takes longer than a faster input may stay silent, so a working
    /// microphone was opened again and again until the recording ended.
    func testASlowerRateGetsTimeForItsFirstBuffer() async throws {
        for phase in 0..<25 {
            let world = try MicrophoneSequenceWorld()
            defer { world.close() }
            for step: MicrophoneStep in [.choose(2), .press, .wait(1 + Double(phase) / 100), .change(2, .rate8), .wait(4), .release, .wait(1)] { try await world.run(step) }
            XCTAssertEqual(world.microphones.inputs.count, 2, "Phase \(phase)")
            XCTAssertEqual(world.messages, [], "Phase \(phase)")
        }
    }

    /// The words were complete and only waited for their destination when the microphone left.
    func testAMicrophoneThatLeavesAfterTheReleaseTakesNoWords() async throws {
        for event: MicrophoneStep in [.disconnect(0), .stall(0), .stopInput] {
            let world = try MicrophoneSequenceWorld()
            defer { world.close() }
            for step: MicrophoneStep in [.leave, .press, .wait(2), .release, event, .wait(5), .arrive, .wait(1)] { try await world.run(step) }
            XCTAssertEqual(world.speech.heard.value.count, 1, "\(event)")
            XCTAssertEqual(Double(world.speech.heard.value.first?.count ?? 0) / 16_000, 2, accuracy: 0.45, "\(event)")
            XCTAssertEqual(world.desktop.pasted.count, 1, "\(event)")
        }
    }

    // MARK: - Running sequences

    private struct Failure {
        let seed: UInt64
        let steps: [MicrophoneStep]
        let violation: MicrophoneViolation
    }
    private static var reached: [MicrophoneSequenceWorld.Situation: Int] = [:]
    private static var acted: [String: Int] = [:]

    /// Runs `steps`, then lets everything finish. Nil when every rule held.
    static func violation(in steps: [MicrophoneStep]) async -> (violation: MicrophoneViolation, count: Int)? {
        var done = 0
        do {
            let world = try MicrophoneSequenceWorld()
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
        } catch let violation as MicrophoneViolation {
            return (violation, done)
        } catch {
            return (MicrophoneViolation(rule: .workEnds, detail: "The test itself failed: \(error)"), done)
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
            let steps = MicrophoneGenerator.steps(seed: seed)
            guard let result = await violation(in: steps) else { continue }
            found.append(Failure(seed: seed, steps: Array(steps.prefix(result.count)), violation: result.violation))
        }
        return found
    }

    private static func shorten(_ failure: Failure) async -> Failure {
        let steps = await shortened(failure.steps) { await violation(in: $0)?.violation.rule == failure.violation.rule }
        guard let result = await violation(in: steps) else { return failure }
        return Failure(seed: failure.seed, steps: Array(steps.prefix(result.count)), violation: result.violation)
    }
}

/// The same seed always gives the same steps, on every Mac.
private struct MicrophoneGenerator {
    private var random: SequenceGenerator
    private mutating func chance(_ percent: UInt64) -> Bool { random.next() % 100 < percent }
    private mutating func pick<T>(_ choices: [T]) -> T { choices[Int(random.next() % UInt64(choices.count))] }

    static func steps(seed: UInt64) -> [MicrophoneStep] {
        var generator = MicrophoneGenerator(random: SequenceGenerator(seed: seed))
        var steps: [MicrophoneStep] = []
        for _ in 0..<(2 + generator.random.next() % 4) { steps += generator.recording() }
        return steps
    }

    /// The person chooses a microphone, records while things happen to it, and stops somehow.
    private mutating func recording() -> [MicrophoneStep] {
        var steps: [MicrophoneStep] = []
        if chance(60) { steps.append(.choose(pick([nil, nil, 0, 1, 2, 2]))) }
        if chance(12) { steps.append(.chooseInput(pick([0, 1, 3]))) }
        for _ in 0..<pick([0, 0, 1, 2]) { steps.append(event()) }
        if chance(15) { steps.append(.speech(works: pick([true, true, false]))) }
        let findsDestinationLate = chance(25)
        if findsDestinationLate { steps.append(.leave) }
        steps.append(pick([.press, .press, .press, .toggle]))
        // An event may come at once, or between two of the recorder's own checks.
        for _ in 0..<pick([0, 1, 1, 2, 3, 4]) {
            if chance(80) { steps.append(pause()) }
            steps.append(event())
        }
        steps.append(.wait(pick([0.1, 0.4, 1, 2, 4, 8, 8, 35])))
        if findsDestinationLate, chance(50) { steps.append(.arrive) }
        steps.append(pick([.release, .release, .release, .release, .toggle, .cancel, .sleeps]))
        if chance(35) { steps += [.wait(pick([0.05, 0.2])), event()] }
        steps += [.wait(pick([0.4, 1, 3])), .arrive, .wait(pick([0.5, 1])), .wakes]
        if chance(30) { steps.append(.speech(works: true)) }
        return steps
    }

    private mutating func pause() -> MicrophoneStep { .wait(pick([0.05, 0.1, 0.3, 0.6, 1.2, 1.6, 2.2, 3, 6])) }

    private mutating func event() -> MicrophoneStep {
        let device = pick([0, 1, 2])
        switch pick([0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 6, 7, 8]) {
        case 0: return .disconnect(device)
        case 1: return .connect(device)
        case 2: return .makeDefault(device)
        case 3: return .change(device, pick(MicrophoneStep.Format.allCases))
        case 4: return .stall(device)
        case 5: return .resume(device)
        case 6: return .stopInput
        case 7: return .refuses(device, times: pick([1, 2, 3, 9]))
        default: return pick([.cancel, .press, .release, .wakes])
        }
    }
}
#endif
