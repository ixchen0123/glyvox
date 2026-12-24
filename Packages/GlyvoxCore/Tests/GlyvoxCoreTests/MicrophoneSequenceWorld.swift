#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation
@testable import GlyvoxCore

/// Removes steps, large runs first, while the rest `fails` the same way.
@MainActor
func shortened<Step: Sendable>(_ steps: [Step], fails: @MainActor ([Step]) async -> Bool) async -> [Step] {
    var steps = steps
    var size = max(1, steps.count / 2)
    while true {
        var start = 0
        var removedAny = false
        while start < steps.count {
            var fewer = steps
            fewer.removeSubrange(start..<min(start + size, steps.count))
            if await fails(fewer) { steps = fewer; removedAny = true } else { start += size }
        }
        if size > 1 { size /= 2 } else if !removedAny { return steps }
    }
}

/// One thing that happens to a microphone, or that the person does meanwhile. Devices are numbered as
/// in `FakeMicrophones`. The description is the Swift that repeats it.
enum MicrophoneStep: Equatable, CustomStringConvertible {
    /// A new rate or a new number of inputs, with the notification macOS sends for it.
    enum Format: Equatable, CaseIterable { case rate8, rate16, rate48, rate96, oneInput, fourInputs }

    /// Nil is System Default.
    case choose(Int?), chooseInput(Int)
    case disconnect(Int), connect(Int), makeDefault(Int), change(Int, Format)
    /// Delivers nothing from now on, or goes on. Nothing announces it.
    case stall(Int), resume(Int)
    /// The open input ends by itself, as when an app takes the device.
    case stopInput
    /// How often opening the device fails: a few times while it settles, or every time.
    case refuses(Int, times: Int)
    case press, release, toggle, cancel, sleeps, wakes
    /// The person is between two apps, so the destination is not known yet.
    case leave, arrive
    case speech(works: Bool)
    case wait(Double)

    var description: String {
        switch self {
        case .choose(let device): ".choose(\(device.map(String.init) ?? "nil"))"
        case .chooseInput(let input): ".chooseInput(\(input))"
        case .disconnect(let device): ".disconnect(\(device))"
        case .connect(let device): ".connect(\(device))"
        case .makeDefault(let device): ".makeDefault(\(device))"
        case .change(let device, let format): ".change(\(device), .\(format))"
        case .stall(let device): ".stall(\(device))"
        case .resume(let device): ".resume(\(device))"
        case .refuses(let device, let times): ".refuses(\(device), times: \(times))"
        case .speech(let works): ".speech(works: \(works))"
        case .wait(let seconds): ".wait(\(seconds))"
        case .stopInput: ".stopInput"
        case .press: ".press"
        case .release: ".release"
        case .toggle: ".toggle"
        case .cancel: ".cancel"
        case .sleeps: ".sleeps"
        case .wakes: ".wakes"
        case .leave: ".leave"
        case .arrive: ".arrive"
        }
    }

    /// The step without its values: what a batch of sequences has to do at least once.
    var name: String { String(description.dropFirst().prefix { $0 != "(" }) }
    static let names = ["choose", "chooseInput", "disconnect", "connect", "makeDefault", "change", "stall", "resume", "stopInput", "refuses",
                        "press", "release", "toggle", "cancel", "sleeps", "wakes", "leave", "arrive", "speech", "wait"]
}

struct MicrophoneViolation: Error {
    enum Rule: String {
        case audioSurvives = "Audio that arrived is never lost"
        case oneMicrophone = "A recording never moves to another microphone"
        case missingIsExplained = "What was not recorded is explained"
        case endsByItself = "A recording without audio ends"
        case microphoneCloses = "The microphone is closed when nothing records"
        case continues = "A working microphone is never given up"
        case worksAgain = "The next recording works"
        case workEnds = "Work ends"
    }
    let rule: Rule
    let detail: String
}

/// Three microphones, their notifications and the recorder's timers. None of it is real.
/// Unchecked: used only on the main actor, like the recorder under test.
final class FakeMicrophones: @unchecked Sendable {
    struct Device {
        var id: AudioDeviceID
        let uid: String
        let transport: UInt32
        var channels: Int
        var rate: Double
        var isConnected = true
        var isStalled = false
        var refusals = 0
        /// The level of its audio, so a sample tells which microphone it came from.
        let level: Float
        var microphone: Microphone {
            Microphone(id: id, uid: uid, name: uid, inputChannelCount: channels, transportType: transport)
        }
    }
    private(set) var devices = [
        Device(id: 10, uid: "Built-in", transport: kAudioDeviceTransportTypeBuiltIn, channels: 1, rate: 48_000, level: 0.1),
        Device(id: 20, uid: "Headset", transport: kAudioDeviceTransportTypeBluetooth, channels: 1, rate: 48_000, level: 0.2),
        Device(id: 30, uid: "Interface", transport: kAudioDeviceTransportTypeUSB, channels: 4, rate: 48_000, level: 0.3),
    ]
    /// What an input that was not chosen carries.
    static let otherInput: Float = 0.9
    private(set) var defaultDevice = 0
    private var nextID: AudioDeviceID = 100
    let now: () -> TimeInterval
    init(now: @escaping () -> TimeInterval) { self.now = now }

    // MARK: Inputs

    final class Input: CaptureInput {
        let hardware: FakeMicrophones
        let device: Int
        let id: AudioDeviceID
        let format: AVAudioFormat
        let converter: AVAudioConverter
        let channel: Int
        weak var owner: AudioRecorder?
        private(set) var isRunning = false
        private(set) var isDisposed = false
        /// Frames the device produced that were not delivered yet.
        private var pending = 0.0
        private var producedAt: TimeInterval = 0

        init(_ hardware: FakeMicrophones, device: Int, channel: Int, owner: AudioRecorder) throws {
            let source = hardware.devices[device]
            guard let format = AudioRecorder.captureFormat(sampleRate: source.rate, channelCount: AVAudioChannelCount(source.channels)) else {
                throw AudioRecorderError.formatUnavailable
            }
            self.hardware = hardware
            self.device = device
            self.format = format
            self.channel = channel
            self.owner = owner
            id = source.id
            converter = try AudioRecorder.captureConverter(from: format, channelIndex: channel)
        }

        private var source: Device { hardware.devices[device] }
        var deviceID: AudioDeviceID? { isDisposed ? nil : id }
        var matchesHardware: Bool { !isDisposed && source.rate == format.sampleRate && source.channels == Int(format.channelCount) }
        private var flows: Bool { isRunning && source.isConnected && source.id == id && !source.isStalled && matchesHardware }
        /// When the next 4096 frames are complete.
        var due: TimeInterval? { flows ? producedAt + (CaptureStallPolicy.tapFrames - pending) / format.sampleRate : nil }

        /// Called before anything about the device changes, so each moment counts for what was true then.
        func produce() {
            if flows { pending += (hardware.now() - producedAt) * format.sampleRate }
            producedAt = hardware.now()
            if pending >= CaptureStallPolicy.tapFrames - 0.5 { deliver() }
        }
        private func deliver() {
            let frames = Int(pending.rounded())
            pending = 0
            guard frames > 0, let owner, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
            buffer.frameLength = AVAudioFrameCount(frames)
            for index in 0..<Int(format.channelCount) {
                buffer.floatChannelData![index].initialize(repeating: index == channel ? source.level : FakeMicrophones.otherInput, count: frames)
            }
            hardware.delivered.append((device, hardware.now(), Double(frames) / format.sampleRate))
            owner.handle(buffer: buffer, converter: converter, targetFormat: converter.outputFormat)
        }

        func start() throws { isRunning = true; producedAt = hardware.now() }
        func stop() { produce(); isRunning = false }
        func drain() { deliver() }
        func dispose() { stop(); isDisposed = true }
    }
    private(set) var inputs: [Input] = []
    var openInputs: [Input] { inputs.filter { !$0.isDisposed } }
    /// Every delivery: the device, when, and how many seconds of audio.
    private(set) var delivered: [(device: Int, at: TimeInterval, seconds: Double)] = []

    // MARK: Notifications and timers

    private var listeners: [UUID: (device: AudioDeviceID, call: @Sendable () -> Void)] = [:]
    private struct Timer { let id: UUID; var due: TimeInterval; let interval: Double?; let work: () -> Void }
    private var timers: [Timer] = []
    var leftovers: String? {
        let left = [(openInputs.count, "inputs"), (listeners.count, "listeners"), (timers.count, "timers")].filter { $0.0 > 0 }
        return left.isEmpty ? nil : left.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }

    var surroundings: CaptureSurroundings {
        var surroundings = CaptureSurroundings()
        surroundings.devices = { self.devices.filter(\.isConnected).map(\.microphone) }
        surroundings.systemDefaultID = { self.devices[self.defaultDevice].isConnected ? self.devices[self.defaultDevice].id : nil }
        surroundings.open = { microphone, channel, owner in
            guard let device = self.devices.firstIndex(where: { $0.id == microphone.id && $0.isConnected }) else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioHardwareBadDeviceError))
            }
            if self.devices[device].refusals > 0 {
                self.devices[device].refusals -= 1
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioHardwareIllegalOperationError))
            }
            let input = try Input(self, device: device, channel: channel, owner: owner)
            self.inputs.append(input)
            return input
        }
        surroundings.listen = { device, call in
            let id = UUID()
            self.listeners[id] = (device, call)
            return { self.listeners[id] = nil }
        }
        surroundings.uptime = { self.now() }
        surroundings.schedule = { seconds, repeats, work in
            let id = UUID()
            self.timers.append(Timer(id: id, due: self.now() + seconds, interval: repeats ? seconds : nil, work: work))
            return { self.timers.removeAll { $0.id == id } }
        }
        return surroundings
    }

    var next: TimeInterval? { (timers.map(\.due) + openInputs.compactMap(\.due)).min() }

    /// Delivers the audio and runs the timers that are due now.
    func runDue() {
        openInputs.forEach { $0.produce() }
        let due = timers.filter { $0.due <= now() + 1e-6 }
        for timer in due where timers.contains(where: { $0.id == timer.id }) {
            if let interval = timer.interval, let index = timers.firstIndex(where: { $0.id == timer.id }) {
                timers[index].due = now() + interval
            } else { timers.removeAll { $0.id == timer.id } }
            timer.work()
        }
    }

    // MARK: What happens to the devices

    private func change(_ device: Int, notifies: Bool = true, _ body: (inout Device) -> Void) {
        openInputs.forEach { $0.produce() }
        let id = devices[device].id
        body(&devices[device])
        if notifies { listeners.values.filter { $0.device == id }.forEach { $0.call() } }
    }
    func disconnect(_ device: Int) {
        guard devices[device].isConnected else { return }
        change(device) { $0.isConnected = false }
        // macOS moves its default to a device that is there.
        if defaultDevice == device, let other = devices.firstIndex(where: \.isConnected) { defaultDevice = other }
    }
    func connect(_ device: Int) {
        guard !devices[device].isConnected else { return }
        nextID += 1
        let id = nextID
        // The same device comes back with another number, and a headset becomes the default.
        change(device, notifies: false) { $0.isConnected = true; $0.id = id; $0.isStalled = false }
        if device == 1 { defaultDevice = device }
    }
    func makeDefault(_ device: Int) { if devices[device].isConnected { defaultDevice = device } }
    func apply(_ format: MicrophoneStep.Format, to device: Int) {
        change(device) {
            switch format {
            case .rate8: $0.rate = 8_000
            case .rate16: $0.rate = 16_000
            case .rate48: $0.rate = 48_000
            case .rate96: $0.rate = 96_000
            case .oneInput: $0.channels = 1
            case .fourInputs: $0.channels = 4
            }
        }
    }
    func stall(_ device: Int, _ isStalled: Bool) { change(device, notifies: false) { $0.isStalled = isStalled } }
    func refuse(_ device: Int, times: Int) { devices[device].refusals = times }
    func stopInput() { openInputs.forEach { $0.stop() } }
    func repair() {
        for device in devices.indices { connect(device); stall(device, false); refuse(device, times: 0) }
    }
}

/// Answers at once with one sentence and keeps the audio it was given.
final class MicrophoneSequenceSpeech: Transcriber {
    let id: String
    let heard = Locked<[[Float]]>([])
    let works = Locked(true)
    init(id: String) { self.id = id }
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        heard.withLock { $0.append(samples) }
        guard works.value else { throw TranscriberError.timedOut }
        return Transcript(text: "please send the notes to the team today", engine: id, latencyMs: 0)
    }
}

/// The production recorder and pipeline with fake microphones, engine, apps and clock.
@MainActor
final class MicrophoneSequenceWorld {
    enum Situation: String, CaseIterable {
        case delivered, keptAfterFailure, interrupted, interruptedWhileStarting, refusedToStart, neverHeard, restarted, gapExplained
        case formatChanged, defaultChanged, reconnected, cancelled, stoppedAtLimit, left, releasedWhileStarting
    }
    private(set) var reached: Set<Situation> = []
    private(set) var acted: [String: Int] = [:]

    private struct Recording {
        let microphone: Int
        let startedAt: TimeInterval
        let firstDelivery: Int
        let firstInput: Int
        let firstMessage: Int
        let heardBefore: Int
        let keptBefore: Set<UUID>
        var reachedRecording = false
        var endedAt: TimeInterval?
        var endedByPerson = false
        /// The person let go or left, so whatever ended the recording was not the recorder.
        var isReleased = false
        var releasedWhileStarting: TimeInterval?
        /// The last time something happened to a device: the recorder starts waiting again.
        var disturbedAt: TimeInterval
    }

    static let limit = 30
    let clock = SequenceClock()
    let desktop = SequenceDesktop()
    let microphones: FakeMicrophones
    let recorder: AudioRecorder
    let speech: MicrophoneSequenceSpeech
    let settings: AppSettings
    let pipeline: DictationPipeline
    private(set) var messages: [String] = []
    private var active: Recording?
    private let suite = "glyvox.microphones.\(UUID().uuidString)"
    private let directory: URL

    init() throws {
        directory = TestScratch.directory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet)
        settings.llm = LLMConfig(kind: .none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        let clock = clock
        microphones = FakeMicrophones(now: { MainActor.assumeIsolated { clock.now } })
        recorder = AudioRecorder(surroundings: microphones.surroundings)
        speech = MicrophoneSequenceSpeech(id: settings.asr.engineID)
        pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory), profiles: ProfileStore(directory: directory),
            history: try HistoryStore(inMemory: true),
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }, transcriberBuilder: { [speech] _ in speech }),
            recorder: recorder, inserter: desktop.inserter(clock: clock),
            recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        let began = Date()
        pipeline.clock = .init(uptime: { clock.now }, date: { began.addingTimeInterval(clock.now) }, sleep: { await clock.sleep($0) })
        pipeline.recordingLimitSeconds = { _, _ in Self.limit }
        pipeline.accessibilityAccess = { .full }
        pipeline.frontmostBundleID = { [desktop] in desktop.front.map { desktop.places[$0].bundleID } }
        pipeline.applicationName = { $0 }
        pipeline.modifierFlags = { 0 }
        pipeline.onStateChange = { [weak self] state in
            if self?.active?.reachedRecording == true, self?.active?.endedAt == nil, state != .recording { self?.active?.endedAt = clock.now }
            switch state {
            case .recording: self?.active?.reachedRecording = true
            case .failed(let text), .notice(let text, _): self?.messages.append(text)
            default: break
            }
        }
    }

    func close() {
        pipeline.cancel()
        desktop.close()
        try? FileManager.default.removeItem(at: directory)
        TestScratch.removeDefaults(suite)
    }

    // MARK: - Steps

    func run(_ step: MicrophoneStep) async throws {
        if acts(step) { acted[step.name, default: 0] += 1 }
        try await perform(step)
        try await settle()
        try check()
    }

    /// Whether `step` finds what it is about. A step that changes nothing proves nothing.
    private func acts(_ step: MicrophoneStep) -> Bool {
        let devices = microphones.devices
        return switch step {
        case .press: !pipeline.isBusy
        case .release, .stopInput: recorder.isRecording
        case .cancel: pipeline.isBusy
        case .disconnect(let device): devices[device].isConnected
        case .connect(let device): !devices[device].isConnected
        case .makeDefault(let device): microphones.defaultDevice != device && devices[device].isConnected
        case .stall(let device): !devices[device].isStalled
        case .resume(let device): devices[device].isStalled
        case .sleeps: !desktop.isAway
        case .wakes: desktop.isAway
        case .leave: desktop.front != nil
        case .arrive: desktop.front == nil
        case .speech(let works): works != speech.works.value
        case .choose, .chooseInput, .change, .refuses, .toggle, .wait: true
        }
    }

    private func perform(_ step: MicrophoneStep) async throws {
        switch step {
        case .choose(let device):
            settings.microphone = device.map { MicrophonePreference(uid: microphones.devices[$0].uid, name: microphones.devices[$0].uid) } ?? .systemDefault
        case .chooseInput(let input): settings.microphone.channelIndex = input
        case .press: begin(); pipeline.startRecording()
        case .toggle:
            // While starting, the second press gives up.
            if pipeline.recordingRequest != nil, !pipeline.isRecording { active?.endedByPerson = true } else if pipeline.isBusy { ending() } else { begin() }
            pipeline.toggle()
        case .release: ending(); pipeline.stopAndProcess()
        case .cancel:
            if pipeline.isBusy, !pipeline.deliveryCommitted { active?.endedByPerson = true; reached.insert(.cancelled) }
            pipeline.cancel()
        case .sleeps:
            desktop.isAway = true
            if recorder.isRecording { reached.insert(.left); ending() }
            pipeline.personLeft()
        case .wakes: desktop.isAway = false
        case .leave: desktop.front = nil
        case .arrive: desktop.front = desktop.front ?? 0
        case .speech(let works): speech.works.value = works
        case .wait(let seconds): try await advance(seconds)
        case .disconnect(let device): microphones.disconnect(device)
        case .connect(let device):
            if recorder.isRecording { reached.insert(.reconnected) }
            microphones.connect(device)
        case .makeDefault(let device):
            if recorder.isRecording { reached.insert(.defaultChanged) }
            microphones.makeDefault(device)
        case .change(let device, let format):
            if microphones.openInputs.contains(where: { $0.device == device }) { reached.insert(.formatChanged) }
            microphones.apply(format, to: device)
        case .stall(let device): microphones.stall(device, true)
        case .resume(let device): microphones.stall(device, false)
        case .stopInput: microphones.stopInput()
        case .refuses(let device, let times): microphones.refuse(device, times: times)
        }
        switch step {
        case .disconnect, .connect, .change, .stall, .resume, .stopInput, .refuses: active?.disturbedAt = clock.now
        default: break
        }
    }

    private func begin() {
        guard !pipeline.isBusy, active == nil else { return }
        let preference = settings.microphone
        let microphone = preference.uid.flatMap { uid in microphones.devices.firstIndex { $0.uid == uid } } ?? microphones.defaultDevice
        active = Recording(microphone: microphone, startedAt: clock.now, firstDelivery: microphones.delivered.count, firstInput: microphones.inputs.count,
                           firstMessage: messages.count, heardBefore: speech.heard.value.count, keptBefore: Set(pipeline.recoveries.map(\.info.id)),
                           disturbedAt: clock.now)
    }

    /// Before the recording began, a release within 0.3 s cancels, and a later one waits for the destination.
    private func ending() {
        active?.isReleased = true
        guard let recording = active, !recording.reachedRecording, recording.releasedWhileStarting == nil else { return }
        if clock.now - recording.startedAt < DictationPipeline.minimumRecordingSeconds { active?.endedByPerson = true } else {
            active?.releasedWhileStarting = clock.now
            reached.insert(.releasedWhileStarting)
        }
    }

    private func advance(_ seconds: Double) async throws {
        let end = clock.now + seconds
        while let next = [clock.next, microphones.next].compactMap({ $0 }).min(), next <= end + 1e-6 {
            clock.advance(to: next)
            let wasOpen = microphones.inputs.count
            let wasRecording = pipeline.isRecording
            microphones.runDue()
            while clock.wakeNext() { try await settle() }
            // An interruption reaches the pipeline through the main actor.
            if microphones.inputs.count != wasOpen || microphones.openInputs.isEmpty || !wasRecording { try await settle() } else {
                for _ in 0..<3 { await Task.yield() }
            }
        }
        clock.advance(to: end)
        microphones.runDue()
    }

    private var isSettled: Bool {
        if pipeline.recordingRequest != nil, !pipeline.isRecording { return recorder.isRecording && desktop.front == nil }
        return pipeline.isRecording || !(pipeline.isBusy || pipeline.isFinishingDelivery || pipeline.isSavingHistory)
    }

    func settle() async throws {
        let started = ContinuousClock.now
        var quiet = 0
        while quiet < 3 {
            await Task.yield()
            try await Task.sleep(for: .microseconds(200))
            quiet = isSettled ? quiet + 1 : 0
            if ContinuousClock.now - started > .seconds(20) {
                throw MicrophoneViolation(rule: .workEnds, detail: "Still busy: \(pipeline.state), starting \(pipeline.recordingRequest != nil)")
            }
        }
    }

    // MARK: - What must always hold

    /// Seconds that arrived for the recording, and the seconds missing between them and until now.
    private func arrived(_ recording: Recording) -> (seconds: Double, missing: Double, last: TimeInterval?) {
        var seconds = 0.0, missing = 0.0
        var last: TimeInterval?
        for delivery in microphones.delivered[recording.firstDelivery...] {
            if let last { missing += max(0, delivery.at - delivery.seconds - last) }
            seconds += delivery.seconds
            last = delivery.at
        }
        return (seconds, missing, last)
    }

    private func check() throws {
        func require(_ condition: Bool, _ rule: MicrophoneViolation.Rule, _ detail: @autoclosure () -> String) throws {
            if !condition { throw MicrophoneViolation(rule: rule, detail: detail()) }
        }
        let isOpen = pipeline.isRecording || pipeline.startingCapture != nil
        try require(isOpen == recorder.isRecording, .microphoneCloses, "Recorder open: \(recorder.isRecording), state \(pipeline.state)")
        try require(isOpen || microphones.leftovers == nil, .microphoneCloses, "\(microphones.leftovers ?? "") left, state \(pipeline.state)")
        try require(microphones.openInputs.count <= 1, .microphoneCloses, "\(microphones.openInputs.count) inputs open at once")
        guard let recording = active else { return }
        let inputs = microphones.inputs[recording.firstInput...]
        try require(inputs.allSatisfy { $0.device == recording.microphone }, .oneMicrophone,
                    "Started with \(microphones.devices[recording.microphone].uid), then opened \(inputs.map { microphones.devices[$0.device].uid }.joined(separator: ", "))")
        if inputs.count > 1 { reached.insert(.restarted) }
        let (seconds, missing, last) = arrived(recording)
        if pipeline.isBusy {
            // Three tries of at most 2.5 s, after 1.5 s without audio, with room for the checks between them.
            let waited = clock.now - max(last ?? recording.startedAt, recording.disturbedAt)
            try require(waited < 11, .endsByItself, "Recording for \(waited) s without any audio")
            return
        }
        active = nil
        let said = messages[recording.firstMessage...]
        let kept = pipeline.recoveries.filter { !recording.keptBefore.contains($0.info.id) }
        let audio = speech.heard.value.dropFirst(recording.heardBefore).first ?? kept.first?.samples
        if !kept.isEmpty { reached.insert(speech.heard.value.count > recording.heardBefore ? .keptAfterFailure : .interrupted) }
        else if audio != nil { reached.insert(.delivered) }
        if said.contains(where: { $0.contains("Recording stopped after") }) { reached.insert(.stoppedAtLimit) }
        if recording.endedByPerson { return }
        if inputs.isEmpty { reached.insert(.refusedToStart) }
        if !recording.reachedRecording, !inputs.isEmpty, audio == nil { reached.insert(.interruptedWhileStarting) }

        // Without the silence added to its end.
        let left = Double(audio?.filter { abs($0) > 0.001 }.count ?? 0) / AudioRecorder.sampleRate
        if let audio {
            let level = microphones.devices[recording.microphone].level
            // The converter rings for a moment where audio starts and ends.
            let strange = audio.filter { abs($0) > 0.001 && abs($0 - level) > 0.02 }.count
            try require(Double(strange) <= 400 * Double(inputs.count), .oneMicrophone, "\(strange) samples of \(audio.count) are not from the chosen input")
            // After a release while starting, only what was heard before it counts.
            let expected = min(seconds, recording.releasedWhileStarting.map { $0 - recording.startedAt } ?? .infinity)
            try require(left > expected - 0.05 * Double(inputs.count), .audioSurvives, "\(left) of \(seconds) s are left")
        } else {
            try require(seconds < 0.3 || !said.isEmpty, .audioSurvives, "\(seconds) s arrived and are gone without a word")
            // A microphone that failed while the destination was still being looked for.
            try require(seconds < 0.3 || !recording.reachedRecording && recording.releasedWhileStarting == nil, .audioSurvives,
                        "\(seconds) s arrived and are gone: \(said.joined(separator: " | "))")
        }
        let endedAt = recording.endedAt ?? recording.releasedWhileStarting ?? clock.now
        let held = endedAt - recording.startedAt
        if last == nil, held >= 1.5 {
            reached.insert(.neverHeard)
            try require(!said.isEmpty, .missingIsExplained, "Held for \(held) s, nothing arrived and nothing was said")
        }
        let silentEnd = last.map { endedAt - $0 } ?? 0
        if missing + (silentEnd >= 1.05 ? silentEnd : 0) >= 1.05 {
            let reasons = ["cut out", "No audio arrived", "is unavailable", "could not open", "input changed"]
            try require(said.contains { text in reasons.contains { text.contains($0) } }, .missingIsExplained,
                        "\(missing) s are missing, then \(silentEnd) s: \(said.isEmpty ? "nothing was said" : said.joined(separator: " | "))")
            if said.contains(where: { $0.contains("cut out") }) { reached.insert(.gapExplained) }
        }
        let device = microphones.devices[recording.microphone]
        let isHealthy = device.isConnected && !device.isStalled && device.refusals == 0
        try require(!(isHealthy && !recording.isReleased && endedAt - recording.disturbedAt >= 1 && said.contains { $0.contains("No audio arrived") }), .continues,
                    "\(device.uid) worked for \(endedAt - recording.disturbedAt) s: \(said.joined(separator: " | "))")
    }

    // MARK: - The end

    /// Whatever happened, the person can record again once the microphones work.
    func finish() async throws {
        if desktop.isAway { try await run(.wakes) }
        if desktop.front == nil { try await run(.arrive) }
        if recorder.isRecording { try await run(.release) }
        try await run(.wait(12))
        if pipeline.isBusy { throw MicrophoneViolation(rule: .workEnds, detail: "Never finished: \(pipeline.state)") }
        while !pipeline.canKeepAnotherRecording { pipeline.discardRecording() }
        speech.works.value = true
        microphones.repair()
        settings.microphone.channelIndex = nil
        let before = speech.heard.value.count
        for step: MicrophoneStep in [.press, .wait(2), .release, .wait(1)] { try await run(step) }
        guard speech.heard.value.count == before + 1 else {
            throw MicrophoneViolation(rule: .worksAgain, detail: messages.last ?? "Nothing was recorded")
        }
        try await run(.wait(10))
    }
}
#endif
