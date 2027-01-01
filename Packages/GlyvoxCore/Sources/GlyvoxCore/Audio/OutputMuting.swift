#if os(macOS)
import CoreAudio
import Foundation
import os
import Synchronization

/// What muting the Mac's sound asks of macOS (AD-457). Only the app that a person uses gets `live`;
/// tests, renders and fixtures never reach a real output.
public struct OutputSystem: Sendable {
    public struct Device: Equatable, Sendable {
        /// macOS gives an output a new number each time it appears.
        public var id: AudioObjectID
        public var isMuted: Bool
        /// Some outputs, often displays, have no mute.
        public var canMute: Bool
        public var volume: Float?

        public init(id: AudioObjectID, isMuted: Bool, canMute: Bool, volume: Float?) {
            (self.id, self.isMuted, self.canMute, self.volume) = (id, isMuted, canMute, volume)
        }
    }

    /// The UID of the output that macOS plays to.
    public var current: @Sendable () -> String?
    /// Nil while no output with this UID is connected.
    public var device: @Sendable (_ uid: String) -> Device?
    /// False when macOS refused. What it accepts can still apply a moment later.
    public var setMuted: @Sendable (AudioObjectID, Bool) -> Bool
    /// Calls back on any thread when outputs come, go or take over. Returns what ends it.
    public var onDevicesChange: @Sendable (@escaping @Sendable () -> Void) -> () -> Void
    /// Calls back on any thread when the output is muted or unmuted. Returns what ends it.
    public var onMuteChange: @Sendable (AudioObjectID, @escaping @Sendable () -> Void) -> () -> Void
    public var now: @Sendable () -> Date
    public var later: @Sendable (_ seconds: Double, _ work: @escaping @Sendable () -> Void) -> Void

    public init(current: @escaping @Sendable () -> String?, device: @escaping @Sendable (String) -> Device?,
                setMuted: @escaping @Sendable (AudioObjectID, Bool) -> Bool,
                onDevicesChange: @escaping @Sendable (@escaping @Sendable () -> Void) -> () -> Void,
                onMuteChange: @escaping @Sendable (AudioObjectID, @escaping @Sendable () -> Void) -> () -> Void,
                now: @escaping @Sendable () -> Date,
                later: @escaping @Sendable (Double, @escaping @Sendable () -> Void) -> Void) {
        (self.current, self.device, self.setMuted) = (current, device, setMuted)
        (self.onDevicesChange, self.onMuteChange) = (onDevicesChange, onMuteChange)
        (self.now, self.later) = (now, later)
    }

    /// Has no outputs, so nothing is ever muted.
    public static var inert: OutputSystem {
        OutputSystem(current: { nil }, device: { _ in nil }, setMuted: { _, _ in false },
                     onDevicesChange: { _ in {} }, onMuteChange: { _, _ in {} }, now: { Date() }, later: { _, _ in })
    }

    /// This Mac's outputs.
    public static var live: OutputSystem {
        OutputSystem(current: OutputHardware.currentUID, device: OutputHardware.device, setMuted: OutputHardware.setMuted,
                     onDevicesChange: { onChange in
                         let listeners = DeviceListeners(object: AudioObjectID(kAudioObjectSystemObject), addresses: [
                             kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices,
                             kAudioHardwarePropertyServiceRestarted,
                         ].map(MicrophoneDevices.address), queue: OutputHardware.queue, onChange: onChange)
                         return { listeners.remove() }
                     },
                     onMuteChange: { id, onChange in
                         let listeners = DeviceListeners(object: id, addresses: [OutputHardware.mute], queue: OutputHardware.queue, onChange: onChange)
                         return { listeners.remove() }
                     },
                     now: { Date() },
                     later: { seconds, work in OutputHardware.queue.asyncAfter(deadline: .now() + seconds, execute: work) })
    }
}

/// The only code that mutes this Mac (`test-release.py` checks).
private enum OutputHardware {
    /// Not the main one: a busy window must not hide that the person turned the sound on.
    static var queue: DispatchQueue { .global(qos: .userInitiated) }
    static var mute: AudioObjectPropertyAddress { output(kAudioDevicePropertyMute) }

    private static func output(_ selector: AudioObjectPropertySelector,
                               channel: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: channel)
    }

    static func currentUID() -> String? {
        value(AudioObjectID(kAudioObjectSystemObject), MicrophoneDevices.address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0))
            .flatMap { $0 == kAudioObjectUnknown ? nil : MicrophoneDevices.string($0, kAudioDevicePropertyDeviceUID) }
    }

    static func device(_ uid: String) -> OutputSystem.Device? {
        var address = MicrophoneDevices.address(kAudioHardwarePropertyTranslateUIDToDevice)
        var name = uid as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &name) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        guard status == noErr, id != kAudioObjectUnknown else { return nil }
        var mute = mute
        var isSettable: DarwinBoolean = false
        let isMuted = value(id, mute, UInt32(0))
        let canMute = isMuted != nil && AudioObjectIsPropertySettable(id, &mute, &isSettable) == noErr && isSettable.boolValue
        // Many headsets have a volume for each side only.
        let volume = value(id, output(kAudioDevicePropertyVolumeScalar), Float(0))
            ?? value(id, output(kAudioDevicePropertyVolumeScalar, channel: 1), Float(0))
        return .init(id: id, isMuted: isMuted ?? 0 != 0, canMute: canMute, volume: volume)
    }

    static func setMuted(_ id: AudioObjectID, _ isMuted: Bool) -> Bool {
        var address = mute
        var value: UInt32 = isMuted ? 1 : 0
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private static func value<Value: BitwiseCopyable>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, _ initial: Value) -> Value? {
        var (address, value) = (address, initial)
        var size = UInt32(MemoryLayout<Value>.size)
        guard AudioObjectHasProperty(id, &address), AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
}

/// An output that Glyvox muted and has not yet seen unmuted again.
public struct OutputMark: Codable, Equatable, Sendable {
    public var uid: String
    /// Its volume when it was muted. Another one later means that somebody has used the output since.
    public var volume: Float?
    public var mutedAt: Date
}

/// Where marks outlive a crash.
public struct OutputMarks: Sendable {
    var load: @Sendable () -> [OutputMark]
    /// False when the marks could not be kept. Then nothing may be muted.
    var save: @Sendable ([OutputMark]) -> Bool

    /// Keeps nothing, so nothing is ever muted.
    public static var none: OutputMarks { OutputMarks(load: { [] }, save: { $0.isEmpty }) }

    /// The file exists only while something is muted. It holds nothing a person made, so a damaged
    /// one is simply replaced: without its marks nobody can tell who muted the sound.
    public static func file(_ url: URL) -> OutputMarks {
        OutputMarks(load: {
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([OutputMark].self, from: $0) } ?? []
        }, save: { marks in
            do {
                if !marks.isEmpty { try JSONEncoder().encode(marks).write(to: url, options: .atomic) }
                else if !UnreadableFile.isMissing(url) { try FileManager.default.removeItem(at: url) }
                return true
            } catch {
                OutputMuter.log.error("outputs: marks not saved: \(LogText.code(error), privacy: .public)")
                return false
            }
        })
    }
}

/// Mutes the Mac's sound while a dictation records, and always gives it back (AD-457).
///
/// It changes only the mute, never a volume. An output is written down before it is muted and
/// crossed out once macOS reports it unmuted, so a crash, a headset that left or a refused request
/// loses nothing. What the person had muted stays muted, and once they turn the sound on, it is theirs.
///
/// Unchecked: everything mutable is used on `queue` only, except `wanted`, which has its own lock.
public final class OutputMuter: @unchecked Sendable {
    /// After a longer time, a mute with the same volume may well be the person's own.
    static let validSeconds: TimeInterval = 3_600
    /// How often an output that stays muted is asked again, a second apart.
    static let attempts = 5
    fileprivate static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "outputs")

    private enum Phase {
        /// Asked to mute; not yet seen muted.
        case muting
        case muted
        /// Asked to unmute; not yet seen unmuted.
        case restoring
        /// Not connected, or left over from an earlier launch. Nobody watched what happened to it.
        case unwatched
    }

    private struct Entry {
        var mark: OutputMark
        var id: AudioObjectID = 0
        var phase: Phase
        var attempts = 0
        /// macOS accepted the mute and has not shown it yet, so an output that can be heard may
        /// still fall silent.
        var isMutePending = false
    }

    private let system: OutputSystem
    private let marks: OutputMarks
    private let queue = DispatchQueue(label: "com.ixchen.glyvox.outputs", qos: .userInitiated)
    /// The newest request, so that muting is skipped when the recording has already ended.
    private let wanted = Mutex((number: 0, isOn: false))
    private var entries: [String: Entry] = [:]
    private var isRecording = false
    /// The person turned the sound on during this recording, so nothing more is muted in it.
    private var isHandsOff = false
    /// Outputs that were muted when this recording first looked at them. That mute is the person's.
    private var personal: Set<AudioObjectID> = []
    private var stopListening: (() -> Void)?
    private var stopWatching: [String: () -> Void] = [:]
    private var settingsWatchers: [UUID: () -> Void] = [:]

    public init(system: OutputSystem, marks: OutputMarks) {
        (self.system, self.marks) = (system, marks)
    }

    /// Returns at once: the microphone is open already and never waits for an output.
    public func mute() {
        let number = wanted.withLock {
            $0 = ($0.number + 1, true)
            return $0.number
        }
        run { $0.begin(number) }
    }

    /// Also when nothing was muted, or more than once.
    public func restore() {
        wanted.withLock { $0.isOn = false }
        run { $0.end() }
    }

    /// Gives back what a crash left muted. Call once at launch, before the first recording.
    public func recover() {
        run { muter in
            for mark in muter.marks.load() where muter.entries[mark.uid] == nil {
                muter.entries[mark.uid] = Entry(mark: mark, phase: .unwatched)
            }
            muter.review()
        }
    }

    /// Returns when everything asked for so far has been done.
    public func finish() async {
        await withCheckedContinuation { done in queue.async { done.resume() } }
    }

    /// Whether the output in use can be muted, now and after each change, for Settings.
    public func canMuteUpdates() -> AsyncStream<Bool> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in self?.run { $0.settingsWatchers.removeValue(forKey: id)?() } }
            run { muter in
                muter.settingsWatchers[id] = muter.system.onDevicesChange { [weak muter] in muter?.run { $0.tell(continuation) } }
                muter.tell(continuation)
            }
        }
    }

    /// For tests: waits until the queue has nothing left to do.
    func drain() { for _ in 0..<5 { queue.sync {} } }

    /// For tests: requests made in `work` wait behind it.
    func whileBusy(_ work: () -> Void) { queue.sync(execute: work) }

    // MARK: - On the queue

    private func run(_ work: @escaping @Sendable (OutputMuter) -> Void) {
        queue.async { [self] in
            work(self)
            listen()
        }
    }

    private func tell(_ continuation: AsyncStream<Bool>.Continuation) {
        continuation.yield(system.current().flatMap(system.device)?.canMute ?? true)
    }

    private func begin(_ number: Int) {
        guard wanted.withLock({ $0.isOn && $0.number == number }) else { return }
        (isRecording, isHandsOff, personal) = (true, false, [])
        // First, so that no change of output goes unnoticed.
        listen()
        review()
    }

    private func end() {
        isRecording = false
        for uid in stopWatching.keys where entries[uid] == nil { stopWatching.removeValue(forKey: uid)?() }
        for uid in entries.keys.sorted() { giveBack(uid) }
    }

    /// Whether this output should be silent now.
    private func isWanted(_ uid: String) -> Bool { isRecording && !isHandsOff && system.current() == uid }

    /// Looks at every output again and, while recording, mutes the one in use and no other.
    private func review() {
        for uid in entries.keys.sorted() { check(uid) }
        guard isRecording, !isHandsOff else { return }
        let current = system.current()
        // The new one first: otherwise both could be heard for a moment.
        if let current { silence(current) }
        for uid in entries.keys.sorted() where uid != current && entries[uid]?.phase != .restoring { giveBack(uid) }
    }

    private func silence(_ uid: String) {
        // One that is still being given back from the last recording comes first. Seeing it restored brings us here again.
        guard entries[uid] == nil, let device = system.device(uid), device.canMute else { return }
        guard !device.isMuted else {
            // Watched as well, to know when the person turns it on.
            if personal.insert(device.id).inserted { watch(uid, device.id) }
            return
        }
        guard !personal.contains(device.id) else { isHandsOff = true; return }
        entries[uid] = Entry(mark: OutputMark(uid: uid, volume: device.volume, mutedAt: system.now()), id: device.id, phase: .muting)
        guard save() else { entries[uid] = nil; return }
        Self.log.notice("outputs: muting device=\(uid, privacy: .private)")
        watch(uid, device.id)
        mute(uid)
    }

    private func mute(_ uid: String) {
        guard let id = entries[uid]?.id else { return }
        let isAccepted = system.setMuted(id, true)
        entries[uid]?.isMutePending = isAccepted
        // Usually it has applied already. Otherwise macOS reports it, and only then does it count.
        check(uid)
        if !isAccepted { giveBack(uid) }
    }

    private func giveBack(_ uid: String) {
        guard let entry = entries[uid], entry.phase != .unwatched else { return }
        entries[uid]?.phase = .restoring
        entries[uid]?.attempts = 0
        unmute(uid)
    }

    private func unmute(_ uid: String) {
        guard let id = entries[uid]?.id else { return }
        _ = system.setMuted(id, false)
        check(uid)
        guard let left = entries[uid], left.phase == .restoring else { return }
        guard left.attempts < Self.attempts else {
            // The end of the next recording or the next launch tries again.
            Self.log.error("outputs: still muted device=\(uid, privacy: .private)")
            return
        }
        entries[uid]?.attempts += 1
        system.later(1) { [weak self] in self?.run { $0.tryAgain(uid) } }
    }

    private func tryAgain(_ uid: String) {
        guard entries[uid]?.phase == .restoring else { return }
        // A mute that has not shown itself in a second never will.
        entries[uid]?.isMutePending = false
        review()
        // In the next recording already: its end gives it back.
        if entries[uid]?.phase == .restoring, !isWanted(uid) { unmute(uid) }
    }

    /// Compares an output with what Glyvox last asked of it.
    private func check(_ uid: String) {
        guard let entry = entries[uid] else { return }
        let age = system.now().timeIntervalSince(entry.mark.mutedAt)
        if entry.phase == .unwatched, !(0...Self.validSeconds).contains(age) { return drop(uid) }
        guard let device = system.device(uid) else {
            entries[uid]?.phase = .unwatched
            stopWatching.removeValue(forKey: uid)?()
            return
        }
        if entry.phase == .unwatched {
            guard device.isMuted, device.canMute, Self.isSame(device.volume, entry.mark.volume) else { return drop(uid) }
            entries[uid] = Entry(mark: entry.mark, id: device.id, phase: .restoring)
            watch(uid, device.id)
            return unmute(uid)
        }
        if entry.id != device.id {
            // It left and came back at once, as a headset does when its microphone opens. Its mute is
            // a new one, which says nothing about the person.
            entries[uid]?.id = device.id
            entries[uid]?.isMutePending = false
            watch(uid, device.id)
            if entry.phase != .restoring {
                entries[uid]?.phase = .muting
                if !device.isMuted { return mute(uid) }
            } else if device.isMuted {
                return unmute(uid)
            }
        }
        if device.isMuted { entries[uid]?.isMutePending = false }
        switch (entries[uid]?.phase, device.isMuted) {
        case (.muting, true): entries[uid]?.phase = .muted
        case (.muted, false):
            Self.log.notice("outputs: turned on by the person device=\(uid, privacy: .private)")
            isHandsOff = true
            drop(uid)
        case (.restoring, false) where entries[uid]?.isMutePending == false:
            Self.log.notice("outputs: restored device=\(uid, privacy: .private)")
            drop(uid)
        default: break
        }
    }

    private func drop(_ uid: String) {
        entries[uid] = nil
        stopWatching.removeValue(forKey: uid)?()
        _ = save()
    }

    private func save() -> Bool { marks.save(entries.keys.sorted().compactMap { entries[$0]?.mark }) }

    private func watch(_ uid: String, _ id: AudioObjectID) {
        stopWatching.removeValue(forKey: uid)?()
        stopWatching[uid] = system.onMuteChange(id) { [weak self] in self?.run { $0.review() } }
    }

    /// Only while there is something to follow: an idle Mac is left alone.
    private func listen() {
        let isNeeded = isRecording || !entries.isEmpty
        if isNeeded, stopListening == nil {
            stopListening = system.onDevicesChange { [weak self] in self?.run { $0.review() } }
        } else if !isNeeded, let stop = stopListening {
            stopListening = nil
            stop()
        }
    }

    /// macOS gives back an untouched volume as it was. The smallest step of the keys is 1/64.
    private static func isSame(_ one: Float?, _ other: Float?) -> Bool {
        guard let one, let other else { return one == nil && other == nil }
        return abs(one - other) < 0.005
    }
}

/// Dictation's recorder, with the Mac's other sounds muted while it records (AD-457). Every way a
/// dictation can end stops, cancels or interrupts the recorder, so this is the one place to do it.
public final class MutingRecorder: AudioRecording {
    private let recorder: any AudioRecording
    private let outputs: OutputMuter
    private let isOn: @Sendable () -> Bool
    private let handler = Mutex<(@Sendable (AudioRecorderError) -> Void)?>(nil)

    /// `isOn` is read once for each recording. Turning the setting off meanwhile still restores the sound.
    public init(_ recorder: any AudioRecording, outputs: OutputMuter, isOn: @escaping @Sendable () -> Bool) {
        (self.recorder, self.outputs, self.isOn) = (recorder, outputs, isOn)
        // An interrupted recorder may not be recording any more, and then nobody stops it.
        recorder.interruptionHandler = { [outputs, weak self] reason in
            outputs.restore()
            self?.interruptionHandler?(reason)
        }
    }

    public func start(microphone: MicrophonePreference) throws {
        try recorder.start(microphone: microphone)
        if isOn(), recorder.isRecording { outputs.mute() }
    }

    public func stop() -> [Float] {
        defer { outputs.restore() }
        return recorder.stop()
    }

    public func cancel() {
        recorder.cancel()
        outputs.restore()
    }

    public var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)? {
        get { handler.withLock { $0 } }
        set { handler.withLock { $0 = newValue } }
    }
    public var isRecording: Bool { recorder.isRecording }
    public var missedSeconds: TimeInterval { recorder.missedSeconds }
    public var levelHandler: (@Sendable (Float) -> Void)? {
        get { recorder.levelHandler }
        set { recorder.levelHandler = newValue }
    }
    public var samplesHandler: (@Sendable ([Float]) -> Void)? {
        get { recorder.samplesHandler }
        set { recorder.samplesHandler = newValue }
    }
}
#endif
