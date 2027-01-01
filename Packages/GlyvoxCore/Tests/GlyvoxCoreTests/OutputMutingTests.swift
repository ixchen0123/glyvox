#if os(macOS)
@testable import GlyvoxCore
import XCTest

/// AD-457. Every output here exists only in memory: no test reads or changes this Mac's sound.
final class OutputMutingTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("muted-outputs.json") }

    override func setUpWithError() throws {
        directory = TestScratch.directory.appendingPathComponent("outputs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func marks() throws -> [OutputMark] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([OutputMark].self, from: Data(contentsOf: file))
    }

    /// A dictation's recorder over stand-in outputs, as the app puts them together.
    private struct Rig {
        let outputs: FakeOutputs
        let microphone = FakeMicrophone()
        let setting = Locked(true)
        let muter: OutputMuter
        let recorder: MutingRecorder

        init(_ outputs: FakeOutputs, _ marks: OutputMarks) {
            self.outputs = outputs
            muter = OutputMuter(system: outputs.system, marks: marks)
            recorder = MutingRecorder(microphone, outputs: muter, isOn: { [setting] in setting.value })
            microphone.onStart = { [outputs] in outputs.note("microphone") }
        }

        func start() throws {
            try recorder.start(microphone: .systemDefault)
            muter.drain()
        }

        func stop() {
            _ = recorder.stop()
            muter.drain()
        }
    }

    private func rig(_ outputs: FakeOutputs = FakeOutputs()) -> Rig { Rig(outputs, .file(file)) }

    // MARK: - How a recording ends

    func testSoundIsMutedAfterTheMicrophoneOpensAndReturnsHoweverTheRecordingEnds() throws {
        for isCancelled in [false, true] {
            let rig = rig()
            rig.outputs.onWrite = { [file, outputs = rig.outputs] in
                if FileManager.default.fileExists(atPath: file.path) { outputs.note("written down") }
            }
            try rig.start()
            XCTAssertTrue(rig.outputs.isMuted("speakers"))
            XCTAssertEqual(rig.outputs.log, ["microphone", "written down", "mute speakers"])
            XCTAssertEqual(try marks().map(\.uid), ["speakers"])
            if isCancelled { rig.recorder.cancel(); rig.muter.drain() } else { rig.stop() }
            XCTAssertFalse(rig.outputs.isMuted("speakers"))
            XCTAssertEqual(rig.outputs.volume("speakers"), 0.5)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Nothing is muted, so nothing is written down")
            XCTAssertEqual(rig.outputs.watchers, 0, "An idle Mac is left alone")
        }
    }

    func testAnInterruptionRestoresTheSoundAlthoughNobodyStopsTheRecorder() throws {
        // While a dictation starts, the pipeline cancels only a recorder that is still recording.
        for isStillRecording in [false, true] {
            for hasHandler in [false, true] {
                let rig = rig()
                let heard = Locked(0)
                if hasHandler { rig.recorder.interruptionHandler = { _ in heard.withLock { $0 += 1 } } }
                try rig.start()
                rig.microphone.interrupt(isStillRecording: isStillRecording)
                rig.muter.drain()
                XCTAssertEqual(rig.recorder.isRecording, isStillRecording)
                XCTAssertFalse(rig.outputs.isMuted("speakers"))
                XCTAssertEqual(heard.value, hasHandler ? 1 : 0)
                XCTAssertEqual(try marks(), [])
            }
        }
    }

    func testAMicrophoneThatDoesNotOpenMutesNothing() throws {
        let rig = rig()
        rig.microphone.works.value = false
        XCTAssertThrowsError(try rig.recorder.start(microphone: .systemDefault))
        rig.muter.drain()
        XCTAssertEqual(rig.outputs.log, [])
        // It opened, and was interrupted before `start` returned.
        rig.microphone.works.value = true
        rig.microphone.onStart = { [microphone = rig.microphone] in microphone.interrupt(isStillRecording: false) }
        try rig.start()
        XCTAssertEqual(rig.outputs.log, [])
    }

    func testTheSettingCountsWhenTheRecordingBegins() throws {
        let rig = rig()
        rig.setting.value = false
        try rig.start()
        rig.setting.value = true
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
        rig.stop()
        try rig.start()
        rig.setting.value = false
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        rig.stop()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
    }

    func testARecordingThatHasEndedIsNotMutedLate() throws {
        let rig = rig()
        rig.muter.whileBusy {
            try? rig.recorder.start(microphone: .systemDefault)
            _ = rig.recorder.stop()
        }
        rig.muter.drain()
        XCTAssertEqual(rig.outputs.log, ["microphone"])
        // Only the second of two recordings is still going on.
        rig.muter.whileBusy {
            try? rig.recorder.start(microphone: .systemDefault)
            _ = rig.recorder.stop()
            try? rig.recorder.start(microphone: .systemDefault)
        }
        rig.muter.drain()
        XCTAssertEqual(rig.outputs.log.filter { $0 == "mute speakers" }.count, 1)
        rig.stop()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
    }

    func testEverythingTheRecorderSaysAndHearsPassesThrough() throws {
        let rig = rig()
        let heard = Locked<[String]>([])
        rig.recorder.levelHandler = { _ in heard.withLock { $0.append("level") } }
        rig.recorder.samplesHandler = { _ in heard.withLock { $0.append("samples") } }
        XCTAssertFalse(rig.recorder.isRecording)
        try rig.start()
        XCTAssertTrue(rig.recorder.isRecording)
        rig.microphone.levelHandler?(0.5)
        rig.microphone.samplesHandler?([0])
        XCTAssertEqual(heard.value, ["level", "samples"])
        XCTAssertNotNil(rig.recorder.levelHandler)
        XCTAssertNotNil(rig.recorder.samplesHandler)
        XCTAssertEqual(rig.recorder.stop(), FakeMicrophone.samples)
        XCTAssertEqual(rig.recorder.missedSeconds, FakeMicrophone.missed)
    }

    // MARK: - What belongs to the person

    func testWhatThePersonMutedStaysMuted() throws {
        let rig = rig()
        rig.outputs.personMutes("speakers")
        try rig.start()
        XCTAssertEqual(try marks(), [])
        rig.stop()
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        XCTAssertEqual(rig.outputs.log, ["microphone"])
    }

    func testTurningTheSoundOnTakesItOver() throws {
        let rig = rig()
        try rig.start()
        rig.outputs.personUnmutes("speakers")
        rig.muter.drain()
        XCTAssertEqual(try marks(), [], "A crash now must not touch it either")
        // Nothing else is muted in this dictation.
        rig.outputs.use("headset")
        rig.muter.drain()
        XCTAssertFalse(rig.outputs.isMuted("headset"))
        rig.outputs.use("speakers")
        rig.muter.drain()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
        // Muted again by the person: that is theirs as well.
        rig.outputs.personMutes("speakers")
        rig.stop()
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        // The next dictation mutes as usual.
        rig.outputs.personUnmutes("speakers")
        try rig.start()
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        rig.stop()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
    }

    func testSoundThatThePersonHadMutedAndTurnsOnIsNotMutedInThatRecording() throws {
        let rig = rig()
        rig.outputs.personMutes("speakers")
        try rig.start()
        rig.outputs.personUnmutes("speakers")
        rig.outputs.use("headset")
        rig.muter.drain()
        rig.outputs.use("speakers")
        rig.muter.drain()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
        XCTAssertFalse(rig.outputs.isMuted("headset"), "The sound is theirs in this recording")
        rig.stop()
        XCTAssertEqual(rig.outputs.watchers, 0)
        // Muted, and reconnected with its sound on: nobody turned that on.
        rig.outputs.personMutes("speakers")
        try rig.start()
        rig.outputs.reconnect("speakers")
        rig.muter.drain()
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        rig.stop()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
        try rig.start()
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        rig.stop()
    }

    func testOnlyAnotherVolumeStillRestoresTheSoundAndKeepsThatVolume() throws {
        let rig = rig()
        try rig.start()
        rig.outputs.personSetsVolume("speakers", 0.2)
        rig.muter.drain()
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        rig.stop()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
        XCTAssertEqual(rig.outputs.volume("speakers"), 0.2)
    }

    // MARK: - Outputs

    func testAnotherOutputIsMutedAndTheFirstOneRestored() throws {
        let rig = rig()
        try rig.start()
        rig.outputs.use("headset")
        rig.muter.drain()
        XCTAssertTrue(rig.outputs.isMuted("headset"))
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
        XCTAssertEqual(rig.outputs.log, ["microphone", "mute speakers", "mute headset", "unmute speakers"])
        XCTAssertEqual(try marks().map(\.uid), ["headset"])
        rig.stop()
        XCTAssertFalse(rig.outputs.isMuted("headset"))
        XCTAssertEqual(try marks(), [])
    }

    func testAHeadsetPulledOutIsRestoredWhenItReturns() throws {
        for seconds in [60.0, 3_700] {
            let rig = rig()
            rig.outputs.use("headset")
            try rig.start()
            rig.outputs.disconnect("headset")
            rig.outputs.use("speakers")
            rig.muter.drain()
            XCTAssertTrue(rig.outputs.isMuted("speakers"), "The sound must not burst out of the speakers")
            XCTAssertEqual(try marks().map(\.uid), ["headset", "speakers"])
            rig.stop()
            XCTAssertFalse(rig.outputs.isMuted("speakers"))
            XCTAssertEqual(try marks().map(\.uid), ["headset"])
            rig.outputs.pass(seconds)
            rig.outputs.connect("headset")
            rig.muter.drain()
            XCTAssertEqual(rig.outputs.isMuted("headset"), seconds > 3_600)
            XCTAssertEqual(try marks(), [])
            XCTAssertEqual(rig.outputs.watchers, 0)
        }
    }

    func testAHeadsetThatReconnectsBecauseItsMicrophoneOpenedIsMutedAgain() throws {
        let rig = rig()
        rig.outputs.use("headset")
        try rig.start()
        rig.outputs.reconnect("headset")
        rig.muter.drain()
        XCTAssertTrue(rig.outputs.isMuted("headset"), "Nobody turned the sound on")
        rig.stop()
        XCTAssertFalse(rig.outputs.isMuted("headset"))
        XCTAssertEqual(try marks(), [])
    }

    func testAnOutputWithoutMuteIsLeftAlone() throws {
        let rig = rig()
        rig.outputs.use("display")
        try rig.start()
        XCTAssertTrue(rig.recorder.isRecording)
        XCTAssertEqual(rig.outputs.log, ["microphone"])
        XCTAssertEqual(rig.recorder.stop(), FakeMicrophone.samples)
        rig.outputs.use(nil)
        try rig.start()
        rig.stop()
        XCTAssertEqual(rig.outputs.log, ["microphone", "microphone"])
    }

    func testARefusedRequestNeverStopsARecordingOrLeavesSilence() throws {
        let rig = rig()
        rig.outputs.refuse(1)
        try rig.start()
        XCTAssertTrue(rig.recorder.isRecording)
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
        XCTAssertEqual(try marks(), [])
        rig.stop()

        // Refused while restoring: asked again each second.
        try rig.start()
        rig.outputs.refuse(3)
        rig.stop()
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        for _ in 0..<2 { rig.outputs.fireTimers(); rig.muter.drain() }
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        rig.outputs.fireTimers()
        rig.muter.drain()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))

        // Not for ever, but the next recording ends it.
        try rig.start()
        rig.outputs.refuse(.max)
        rig.stop()
        for _ in 0..<20 { rig.outputs.fireTimers(); rig.muter.drain() }
        XCTAssertEqual(rig.outputs.timers, 0)
        XCTAssertEqual(try marks().map(\.uid), ["speakers"])
        rig.outputs.refuse(0)
        try rig.start()
        rig.stop()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
        XCTAssertEqual(try marks(), [])
    }

    func testTheNextRecordingWaitsForTheLastOneToBeRestored() throws {
        // macOS accepts a request and applies it later. The output then still reads as muted.
        let rig = rig()
        rig.outputs.isLate = true
        try rig.start()
        rig.outputs.deliver()
        rig.muter.drain()
        rig.stop()
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        try rig.start()
        // The last recording's sound returns, and only then is it muted for this one.
        for _ in 0..<2 { rig.outputs.deliver(); rig.muter.drain() }
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        XCTAssertEqual(rig.outputs.log.suffix(3), ["unmute speakers", "microphone", "mute speakers"])
        rig.stop()
        rig.outputs.deliver()
        rig.muter.drain()
        XCTAssertFalse(rig.outputs.isMuted("speakers"), "That was no mute of the person's")
        XCTAssertEqual(try marks(), [])

        // Ended before the first request applied, and restoring is refused: the mute can still come.
        try rig.start()
        rig.outputs.refuse(1)
        rig.stop()
        XCTAssertEqual(try marks().map(\.uid), ["speakers"])
        rig.outputs.deliver()
        rig.muter.drain()
        XCTAssertTrue(rig.outputs.isMuted("speakers"))
        rig.outputs.fireTimers()
        rig.muter.drain()
        rig.outputs.deliver()
        rig.muter.drain()
        XCTAssertFalse(rig.outputs.isMuted("speakers"))
        XCTAssertEqual(try marks(), [])

        // It never came: after a second nobody waits for it.
        rig.outputs.forgets = true
        try rig.start()
        rig.stop()
        XCTAssertEqual(try marks().map(\.uid), ["speakers"])
        rig.outputs.fireTimers()
        rig.muter.drain()
        XCTAssertEqual(try marks(), [])
    }

    // MARK: - After a crash

    private func afterACrash(_ meanwhile: (FakeOutputs) throws -> Void) throws -> FakeOutputs {
        let outputs = FakeOutputs()
        try rig(outputs).start()
        XCTAssertTrue(outputs.isMuted("speakers"))
        outputs.crash()
        try meanwhile(outputs)
        let muter = OutputMuter(system: outputs.system, marks: .file(file))
        muter.recover()
        muter.drain()
        return outputs
    }

    func testTheNextLaunchRestoresWhatACrashLeftMuted() throws {
        let outputs = try afterACrash { $0.pass(3_500) }
        XCTAssertFalse(outputs.isMuted("speakers"))
        XCTAssertEqual(try marks(), [])
        XCTAssertEqual(outputs.watchers, 0)
    }

    func testTheNextLaunchLeavesAloneWhatMayBeThePersonsOwn() throws {
        let cases: [(String, (FakeOutputs) throws -> Void, Bool)] = [
            ("another volume", { $0.personSetsVolume("speakers", 0.6) }, true),
            ("after an hour", { $0.pass(3_601) }, true),
            ("a clock set back", { $0.pass(-10) }, true),
            ("sound on already", { $0.personUnmutes("speakers") }, false),
            ("a damaged file", { [file] _ in try Data("[{".utf8).write(to: file) }, true),
        ]
        for (name, meanwhile, staysMuted) in cases {
            let outputs = try afterACrash(meanwhile)
            XCTAssertEqual(outputs.isMuted("speakers"), staysMuted, name)
            XCTAssertFalse(outputs.log.contains("unmute speakers"), name)
            if name != "a damaged file" { XCTAssertEqual(try marks(), [], name) }
            try? FileManager.default.removeItem(at: file)
        }
    }

    func testAnOutputThatIsAwayAtLaunchIsRestoredWithinTheHour() throws {
        for seconds in [60.0, 3_700] {
            let outputs = FakeOutputs()
            outputs.use("headset")
            try rig(outputs).start()
            outputs.crash()
            outputs.disconnect("headset")
            outputs.use("speakers")
            let muter = OutputMuter(system: outputs.system, marks: .file(file))
            muter.recover()
            muter.drain()
            XCTAssertEqual(try marks().map(\.uid), ["headset"])
            outputs.pass(seconds)
            outputs.connect("headset")
            muter.drain()
            XCTAssertEqual(outputs.isMuted("headset"), seconds > 3_600)
            XCTAssertEqual(try marks(), [])
        }
    }

    func testNothingIsMutedThatCannotBeWrittenDown() throws {
        let outputs = FakeOutputs()
        for marks in [OutputMarks.none, .file(directory.appendingPathComponent("missing/muted-outputs.json"))] {
            let rig = Rig(outputs, marks)
            try rig.start()
            XCTAssertTrue(rig.recorder.isRecording)
            rig.stop()
        }
        XCTAssertEqual(outputs.log, ["microphone", "microphone"])
    }

    // MARK: - Settings

    func testSettingsFollowsWhetherTheOutputCanBeMuted() async throws {
        let outputs = FakeOutputs()
        let muter = OutputMuter(system: outputs.system, marks: .none)
        let seen = Locked<[Bool]>([])
        let following = Task { for await canMute in muter.canMuteUpdates() { seen.withLock { $0.append(canMute) } } }
        try await waitUntil { seen.value == [true] }
        outputs.use("display")
        try await waitUntil { seen.value == [true, false] }
        outputs.use("headset")
        try await waitUntil { seen.value == [true, false, true] }
        following.cancel()
        await following.value
        try await waitUntil { outputs.watchers == 0 }
    }

    func testTheStandInHasNothingToMute() {
        XCTAssertNil(OutputSystem.inert.current())
        XCTAssertNil(OutputSystem.inert.device("speakers"))
        XCTAssertFalse(OutputSystem.inert.setMuted(1, true))
    }

    // MARK: - Any order

    /// Recordings, outputs, the person, refusals, late answers, crashes and the clock in random order.
    func testNoOrderLeavesTheMacSilentOrTouchesWhatThePersonDid() throws {
        let isLong = LongTests.enabled
        var acted: [OutputSequence.Step: Int] = [:]
        for seed in 1...UInt64(isLong ? 20_000 : 400) {
            let sequence = OutputSequence(seed: seed)
            if let failure = sequence.run(steps: 40) { return XCTFail("Seed \(seed): \(failure)\n\(sequence.history.joined(separator: "\n"))") }
            acted.merge(sequence.acted, uniquingKeysWith: +)
        }
        XCTAssertEqual(OutputSequence.Step.allCases.filter { acted[$0] == nil }, [], "These steps never had an effect")
    }
}

// MARK: - Stand-ins

extension OutputMarks {
    /// Marks that outlive a muter, without a file for each change.
    static func inMemory(_ saved: Locked<[OutputMark]> = Locked([])) -> OutputMarks {
        OutputMarks(load: { saved.value }, save: { saved.value = $0; return true })
    }
}

/// Outputs in memory: speakers and a headset that can be muted, and a display that cannot.
/// Each knows whose mute it has.
final class FakeOutputs: Sendable {
    enum Hand: Sendable { case person, glyvox }

    struct Output: Sendable {
        var id: UInt32
        var mutedBy: Hand?
        var canMute = true
        var volume: Float? = 0.5
        var isConnected = true
    }

    private struct State: Sendable {
        var outputs = ["speakers": Output(id: 1), "headset": Output(id: 2), "display": Output(id: 3, canMute: false, volume: nil)]
        var current: String? = "speakers"
        var nextID: UInt32 = 10
        var nextWatcher = 0
        var deviceWatchers: [Int: @Sendable () -> Void] = [:]
        var muteWatchers: [Int: (id: UInt32, tell: @Sendable () -> Void)] = [:]
        var timers: [@Sendable () -> Void] = []
        var log: [String] = []
        var refusals = 0
        var refused = 0
        var isLate = false
        var forgets = false
        var late: [(uid: String, isMuted: Bool)] = []
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var touchedThePersons = false
        var onWrite: (@Sendable () -> Void)?
    }

    private let state = Locked(State())

    var system: OutputSystem {
        OutputSystem(current: { [state] in state.value.current },
                     device: { [state] uid in
                         state.value.outputs[uid].flatMap { $0.isConnected ? .init(id: $0.id, isMuted: $0.mutedBy != nil, canMute: $0.canMute, volume: $0.volume) : nil }
                     },
                     setMuted: { [self] in setMuted($0, $1) },
                     onDevicesChange: { [state] tell in
                         let number = state.withLock { $0.nextWatcher += 1; $0.deviceWatchers[$0.nextWatcher] = tell; return $0.nextWatcher }
                         return { state.withLock { $0.deviceWatchers[number] = nil } }
                     },
                     onMuteChange: { [state] id, tell in
                         let number = state.withLock { $0.nextWatcher += 1; $0.muteWatchers[$0.nextWatcher] = (id, tell); return $0.nextWatcher }
                         return { state.withLock { $0.muteWatchers[number] = nil } }
                     },
                     now: { [state] in state.value.now },
                     later: { [state] _, work in state.withLock { $0.timers.append(work) } })
    }

    var log: [String] { state.value.log }
    var watchers: Int { state.withLock { $0.deviceWatchers.count + $0.muteWatchers.count } }
    var timers: Int { state.withLock { $0.timers.count } }
    var current: String? { state.value.current }
    var refused: Int { state.value.refused }
    /// Glyvox changed a mute that the person had made.
    var touchedThePersons: Bool { state.value.touchedThePersons }
    var now: Date { state.value.now }
    var isLate: Bool { get { state.value.isLate } set { state.withLock { $0.isLate = newValue } } }
    /// macOS accepts requests, and nothing follows.
    var forgets: Bool { get { state.value.forgets } set { state.withLock { $0.forgets = newValue } } }
    var onWrite: (@Sendable () -> Void)? { get { state.value.onWrite } set { state.withLock { $0.onWrite = newValue } } }
    func output(_ uid: String) -> Output { state.value.outputs[uid]! }
    func isMuted(_ uid: String) -> Bool { output(uid).mutedBy != nil }
    func volume(_ uid: String) -> Float? { output(uid).volume }
    func note(_ text: String) { state.withLock { $0.log.append(text) } }

    private func setMuted(_ id: UInt32, _ isMuted: Bool) -> Bool {
        let (uid, isLate, onWrite): (String?, Bool, (@Sendable () -> Void)?) = state.withLock { state in
            guard let uid = state.outputs.first(where: { $0.value.id == id && $0.value.isConnected && $0.value.canMute })?.key else { return (nil, false, nil) }
            guard state.refusals == 0 else {
                state.refusals -= 1
                state.refused += 1
                return (nil, false, nil)
            }
            if state.outputs[uid]?.mutedBy == .person { state.touchedThePersons = true }
            // Requests apply in the order they were made.
            let isLate = state.isLate || !state.late.isEmpty
            if isLate, !state.forgets { state.late.append((uid, isMuted)) }
            return (uid, isLate || state.forgets, isMuted ? state.onWrite : nil)
        }
        guard let uid else { return false }
        onWrite?()
        note("\(isMuted ? "mute" : "unmute") \(uid)")
        if !isLate { apply(uid, isMuted ? .glyvox : nil) }
        return true
    }

    private func apply(_ uid: String, _ hand: Hand?) {
        let tell = state.withLock { state -> [@Sendable () -> Void] in
            guard let output = state.outputs[uid], (output.mutedBy == nil) != (hand == nil) else { return [] }
            state.outputs[uid]?.mutedBy = hand
            return state.muteWatchers.values.filter { $0.id == output.id }.map(\.tell)
        }
        for tell in tell { tell() }
    }

    /// What macOS accepted applies now, in order.
    func deliver() {
        let late = state.withLock { state in
            defer { state.late = [] }
            return state.late
        }
        for write in late where output(write.uid).isConnected { apply(write.uid, write.isMuted ? .glyvox : nil) }
    }

    func refuse(_ count: Int) { state.withLock { $0.refusals = count } }

    func fireTimers() {
        let timers = state.withLock { state in
            defer { state.timers = [] }
            return state.timers
        }
        for timer in timers { timer() }
    }

    func pass(_ seconds: TimeInterval) { state.withLock { $0.now += seconds } }
    func personMutes(_ uid: String) { apply(uid, .person) }
    func personUnmutes(_ uid: String) { apply(uid, nil) }
    func personSetsVolume(_ uid: String, _ volume: Float) { state.withLock { $0.outputs[uid]?.volume = volume } }

    private func changeDevices(_ change: (inout State) -> Void) {
        let tell = state.withLock { state in
            change(&state)
            return Array(state.deviceWatchers.values)
        }
        for tell in tell { tell() }
    }

    func use(_ uid: String?) { changeDevices { $0.current = uid } }
    func disconnect(_ uid: String) { changeDevices { $0.outputs[uid]?.isConnected = false } }
    /// `beforeNotice` runs once it is connected, and before anybody hears of it.
    func connect(_ uid: String, beforeNotice: () -> Void = {}) {
        state.withLock { state in
            state.nextID += 1
            state.outputs[uid]?.isConnected = true
            state.outputs[uid]?.id = state.nextID
        }
        beforeNotice()
        changeDevices { _ in }
    }
    /// Leaves and returns before anybody looks, with its sound on.
    func reconnect(_ uid: String) {
        changeDevices { state in
            state.nextID += 1
            state.outputs[uid]?.id = state.nextID
            state.outputs[uid]?.mutedBy = nil
        }
    }

    /// The app is gone: nobody listens, and no timer fires.
    func crash() { state.withLock { ($0.deviceWatchers, $0.muteWatchers, $0.timers) = ([:], [:], []) } }
}

private final class FakeMicrophone: AudioRecording, @unchecked Sendable {
    static let samples: [Float] = [0.1, 0.2]
    static let missed: TimeInterval = 1.5
    var levelHandler: (@Sendable (Float) -> Void)?
    var samplesHandler: (@Sendable ([Float]) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    let works = Locked(true)
    var onStart: () -> Void = {}
    private(set) var isRecording = false
    var missedSeconds: TimeInterval { Self.missed }

    func start(microphone: MicrophonePreference) throws {
        guard works.value else { throw AudioRecorderError.formatUnavailable }
        isRecording = true
        onStart()
    }
    func stop() -> [Float] { isRecording = false; return Self.samples }
    func cancel() { isRecording = false }
    func interrupt(isStillRecording: Bool) {
        isRecording = isStillRecording
        interruptionHandler?(.inputChanged)
    }
}

/// One random life of the app beside a person who uses the Mac's sound.
private final class OutputSequence {
    enum Step: String, CaseIterable {
        case start, stop, cancel, interrupt, use, disconnect, connect, reconnect, mute, unmute, volume
        case refuse, late, deliver, timers, minutes, hour, crash, launch, setting
    }

    private var random: UInt64
    private let outputs = FakeOutputs()
    private let saved = Locked<[OutputMark]>([])
    private let setting = Locked(true)
    private var microphone = FakeMicrophone()
    private var muter: OutputMuter!
    private var recorder: MutingRecorder!
    private var isRunning = true
    /// This recording should be silent: the setting was on, and nobody turned the sound on since.
    private var expectsSilence = false
    private var refusedBefore = 0
    /// Something was still being given back when this recording began.
    private var beganUnfinished = false
    /// What was written down when Glyvox lost sight of a mute of its own.
    private var unwatched: [String: OutputMark] = [:]
    /// Of those, the ones that may rightly stay muted.
    private var givenUp: Set<String> = []
    /// The same, as they were when Glyvox saw them again: it must leave them muted.
    private var mustStay: Set<String> = []
    /// Turned on by the person in this recording.
    private var turnedOn: Set<String> = []
    private(set) var acted: [Step: Int] = [:]
    private(set) var history: [String] = []

    /// The seed itself: a multiple of the generator's step would only shift the same sequence.
    init(seed: UInt64) {
        random = seed
        launch()
    }

    private func next(_ count: Int) -> Int {
        random &+= 0x9E37_79B9_7F4A_7C15
        var z = random
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(count))
    }

    private func launch() {
        microphone = FakeMicrophone()
        muter = OutputMuter(system: outputs.system, marks: .inMemory(saved))
        recorder = MutingRecorder(microphone, outputs: muter, isOn: { [setting] in setting.value })
        muter.recover()
        isRunning = true
    }

    /// The first broken rule, if any.
    func run(steps: Int) -> String? {
        for _ in 0..<steps {
            let step = Step.allCases[next(Step.allCases.count)]
            let uid = ["speakers", "headset"][next(2)]
            guard perform(step, uid) else { continue }
            acted[step, default: 0] += 1
            history.append("\(step.rawValue) \(uid)")
            if ![.mute, .unmute, .volume, .crash].contains(step) {
                // Sometimes the next step comes before the app has reacted, or before macOS has.
                let pace = next(4)
                if pace == 1 { muter.drain() }
                if pace < 2 { continue }
            }
            if let failure = check(isFinal: false) { return failure }
        }
        if !isRunning { noteWhatMustStay(["speakers", "headset"]); launch(); history.append("launch") }
        if recorder.isRecording { _ = recorder.stop(); history.append("stop") }
        (expectsSilence, turnedOn) = (false, [])
        for uid in ["speakers", "headset"] where !outputs.output(uid).isConnected { connect(uid); history.append("connect \(uid)") }
        return check(isFinal: true)
    }

    private func perform(_ step: Step, _ uid: String) -> Bool {
        let output = outputs.output(uid)
        switch step {
        case .start:
            guard isRunning, !recorder.isRecording else { return false }
            (expectsSilence, refusedBefore, turnedOn) = (setting.value, outputs.refused, [])
            beganUnfinished = !saved.value.isEmpty
            try? recorder.start(microphone: .systemDefault)
        case .stop, .cancel, .interrupt:
            guard isRunning, recorder.isRecording else { return false }
            (expectsSilence, turnedOn) = (false, [])
            switch step {
            case .stop: _ = recorder.stop()
            case .cancel: recorder.cancel()
            default: microphone.interrupt(isStillRecording: false)
            }
        case .use:
            let choices = ["speakers", "headset", "display"].filter { outputs.output($0).isConnected && $0 != outputs.current }
            guard !choices.isEmpty else { return false }
            outputs.use(choices[next(choices.count)])
        case .disconnect:
            guard output.isConnected else { return false }
            settle()
            loseSight(of: uid)
            outputs.disconnect(uid)
            if outputs.current == uid { outputs.use("display") }
            // Noticed: `reconnect` is for what comes back sooner.
            muter.drain()
        case .connect:
            guard !output.isConnected else { return false }
            connect(uid)
        case .reconnect:
            guard output.isConnected else { return false }
            settle()
            mustStay.remove(uid)
            outputs.reconnect(uid)
        case .mute:
            settle()
            // While one is written down, the same mute at the same volume cannot be told apart.
            guard output.isConnected, outputs.output(uid).mutedBy == nil, !saved.value.contains(where: { $0.uid == uid }) else { return false }
            outputs.personMutes(uid)
        case .unmute:
            settle()
            guard output.isConnected, outputs.output(uid).mutedBy != nil else { return false }
            if isRunning, recorder.isRecording {
                expectsSilence = false
                // After a refusal Glyvox cannot tell whose doing it is, and may mute it once more.
                if outputs.current == uid, outputs.refused == refusedBefore, !beganUnfinished { turnedOn.insert(uid) }
            }
            mustStay.remove(uid)
            outputs.personUnmutes(uid)
        case .volume:
            guard output.isConnected else { return false }
            settle()
            outputs.personSetsVolume(uid, Float(next(10)) / 10)
        case .refuse: outputs.refuse(1 + next(8))
        case .late: outputs.isLate.toggle()
        case .deliver: outputs.deliver()
        case .timers:
            guard outputs.timers > 0 else { return false }
            // What macOS accepted applies within the second that a timer takes.
            outputs.deliver()
            outputs.fireTimers()
        case .minutes: outputs.pass(Double(60 * (1 + next(20))))
        case .hour: outputs.pass(3_700)
        case .crash:
            guard isRunning else { return false }
            settle()
            for uid in ["speakers", "headset"] { loseSight(of: uid) }
            (isRunning, expectsSilence, turnedOn) = (false, false, [])
            outputs.crash()
        case .launch:
            guard !isRunning else { return false }
            noteWhatMustStay(["speakers", "headset"])
            launch()
        case .setting: setting.withLock { $0.toggle() }
        }
        return true
    }

    private var outputThatCanBeHeard: String? {
        guard expectsSilence, recorder.isRecording, outputs.refused == refusedBefore, let current = outputs.current else { return nil }
        let output = outputs.output(current)
        return output.canMute && output.isConnected && output.mutedBy == nil ? current : nil
    }

    private func loseSight(of uid: String) {
        guard outputs.output(uid).mutedBy == .glyvox, let mark = saved.value.first(where: { $0.uid == uid }) else { return }
        unwatched[uid] = mark
    }

    private func connect(_ uid: String) {
        outputs.connect(uid) { [self] in if isRunning { noteWhatMustStay([uid]) } }
    }

    private func noteWhatMustStay(_ uids: [String]) {
        for uid in uids where outputs.output(uid).isConnected && outputs.output(uid).mutedBy == .glyvox && mayBeThePersons(uid) { mustStay.insert(uid) }
    }

    /// Glyvox lost sight of it, and its volume changed or an hour passed.
    private func mayBeThePersons(_ uid: String) -> Bool {
        guard let mark = unwatched[uid] else { return false }
        return outputs.volume(uid) != mark.volume || outputs.now.timeIntervalSince(mark.mutedAt) > OutputMuter.validSeconds
    }

    /// Everything asked for has reached the outputs and been noticed.
    private func settle() {
        for _ in 0..<4 {
            muter.drain()
            outputs.deliver()
            muter.drain()
        }
    }

    private func check(isFinal: Bool) -> String? {
        settle()
        if isFinal {
            outputs.refuse(0)
            for _ in 0..<8 { outputs.fireTimers(); settle() }
            // Refused too often: the next recording gives it back, as it ends.
            if outputs.refused >= OutputMuter.attempts {
                setting.value = true
                try? recorder.start(microphone: .systemDefault)
                settle()
                _ = recorder.stop()
                for _ in 0..<8 { outputs.fireTimers(); settle() }
            }
        }
        if let uid = mustStay.first(where: { !outputs.isMuted($0) }) { return "\(uid) was turned on, although that mute may be the person's" }
        if outputs.touchedThePersons { return "Changed a mute that the person had made" }
        guard isRunning else { return nil }
        for uid in ["speakers", "headset"] {
            let output = outputs.output(uid)
            guard output.isConnected else { continue }
            guard output.mutedBy == .glyvox else {
                unwatched[uid] = nil
                givenUp.remove(uid)
                continue
            }
            if turnedOn.contains(uid) { return "\(uid) was muted after the person turned it on" }
            let isMarked = saved.value.contains { $0.uid == uid }
            if !isMarked, mustStay.contains(uid) || mayBeThePersons(uid) { givenUp.insert(uid) }
            if recorder.isRecording, expectsSilence, outputs.refused == refusedBefore, !beganUnfinished, uid != outputs.current,
               !givenUp.contains(uid), unwatched[uid] == nil { return "\(uid) stays muted, and another output plays" }
            if isMarked || givenUp.contains(uid) { continue }
            return "\(uid) stays muted, and nobody will restore it"
        }
        if !recorder.isRecording, isFinal {
            let left = ["speakers", "headset"].filter { outputs.output($0).mutedBy == .glyvox && !givenUp.contains($0) }
            if !left.isEmpty || !saved.value.isEmpty { return "Still muted after the last recording: \(left), marks \(saved.value.map(\.uid))" }
            if outputs.watchers > 0 { return "Still listening to the outputs" }
        }
        // At once, or a second later when the last recording's mute has not shown itself.
        if outputThatCanBeHeard != nil { outputs.fireTimers(); settle() }
        return outputThatCanBeHeard.map { "\($0) can be heard while recording" }
    }
}
#endif
