import AVFoundation
#if os(macOS)
import AudioToolbox
import CoreAudio
#endif
import Foundation
import os

public enum AudioRecorderError: Error, LocalizedError {
    case microphoneDenied
    case formatUnavailable
    case alreadyRecording
    case microphoneUnavailable(String)
    case deviceSetupFailed(String, Int)
    case inputChanged
    case inputChannelUnavailable(Int)
    /// The input started but no audio arrived, even from fresh engines (AD-160).
    case noAudio(String)
    /// iOS could not activate the audio session or start the input.
    case sessionUnavailable(Int)

    public var errorDescription: String? {
        switch self {
        case .microphoneDenied: return String(localized: "Microphone access was denied.", bundle: .module)
        case .formatUnavailable: return String(localized: "The microphone's audio format is unavailable. Reconnect it or choose another microphone.", bundle: .module)
        case .alreadyRecording: return String(localized: "Already recording.", bundle: .module)
        case .inputChanged: return String(localized: "The microphone input changed. Record again.", bundle: .module)
        case .inputChannelUnavailable(let channel):
            return String(localized: "Input \(channel) is unavailable on this microphone. Choose an input channel in Settings.", bundle: .module)
        case .microphoneUnavailable(let name): return String(localized: "\(name) is unavailable. Reconnect it or choose another microphone.", bundle: .module)
        case .noAudio(let name): return String(localized: "No audio arrived from \(name). Record again, or choose another microphone.", bundle: .module)
        case .sessionUnavailable(let code):
            let code = AudioErrorCode.text(code)
            return String(localized: "The microphone could not start (audio error \(code)). Try again.", bundle: .module)
        case .deviceSetupFailed(let name, let code):
            return FailureText.adding(AudioErrorCode.text(code), to: String(localized: "macOS could not open \(name). Try System Default or reconnect the microphone.", bundle: .module))
        }
    }
}

/// Core Audio reports four-character codes: show `'nope'`, not a grouped
/// decimal such as 1,852,797,029. Other codes stay plain integers.
public enum AudioErrorCode {
    public static func text(_ code: Int) -> String {
        guard let fourCC = fourCharacterCode(code) else { return String(code) }
        return "'\(fourCC)'"
    }

    static func fourCharacterCode(_ code: Int) -> String? {
        guard code > 0, code <= Int(UInt32.max) else { return nil }
        let bytes = withUnsafeBytes(of: UInt32(code).bigEndian, Array.init)
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Captures the selected input device and resamples to 16 kHz mono Float32,
/// which is what every ASR engine here expects.
public protocol AudioRecording: AnyObject, Sendable {
    var isRecording: Bool { get }
    var levelHandler: (@Sendable (Float) -> Void)? { get set }
    var samplesHandler: (@Sendable ([Float]) -> Void)? { get set }
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)? { get set }
    /// Seconds of the last recording that never arrived although the input was open.
    /// Read it after `stop()`.
    var missedSeconds: TimeInterval { get }
    func start(microphone: MicrophonePreference) throws
    func stop() -> [Float]
    func cancel()
}

public extension AudioRecording {
    var samplesHandler: (@Sendable ([Float]) -> Void)? { get { nil } set {} }
    var missedSeconds: TimeInterval { 0 }
}

#if os(macOS)
/// One open input, in production a `CaptureUnit`. The owner uses it on the main queue.
protocol CaptureInput: AnyObject {
    var format: AVAudioFormat { get }
    var converter: AVAudioConverter { get }
    var deviceID: AudioDeviceID? { get }
    var isRunning: Bool { get }
    var matchesHardware: Bool { get }
    func start() throws
    func stop()
    func drain()
    func dispose()
}

/// Everything the recorder asks of the Mac: its devices, their notifications and the time.
/// Tests replace it with devices that fail on cue, so none of them opens a microphone (AD-334).
struct CaptureSurroundings {
    var devices: () -> [Microphone] = { MicrophoneDevices.available() }
    var systemDefaultID: () -> AudioDeviceID? = { MicrophoneDevices.systemDefaultID }
    var open: (Microphone, Int, AudioRecorder) throws -> any CaptureInput = {
        try CaptureUnit.open(device: $0, channelIndex: $1, owner: $2)
    }
    /// Calls back on the main queue when the device leaves or changes its format. Returns what ends it.
    var listen: (AudioDeviceID, @escaping @Sendable () -> Void) -> () -> Void = { device, onChange in
        let listeners = DeviceListeners(object: device, addresses: DeviceListeners.input, onChange: onChange)
        return { listeners.remove() }
    }
    /// Read on the audio thread too.
    var uptime: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Runs on the main queue after the seconds, once or repeatedly. Returns what ends it.
    var schedule: (_ seconds: Double, _ repeats: Bool, _ work: @escaping () -> Void) -> () -> Void = { seconds, repeats, work in
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let interval = DispatchTimeInterval.milliseconds(Int(seconds * 1_000))
        timer.schedule(deadline: .now() + interval, repeating: repeats ? interval : .never, leeway: .milliseconds(repeats ? 50 : 0))
        timer.setEventHandler(handler: work)
        timer.resume()
        return { timer.cancel() }
    }
}

/// Unchecked: the capture unit, device listeners, timers and interruption handler
/// are configured on the main thread by the owner, while the HAL input callback
/// touches only `samples`, `converter`, `monitoringOnly`, `lastBufferAt`, `gap` and
/// the sample/level callbacks under `lock`. AVAudioConverter is not Sendable, and an
/// actor hop is not allowed on the realtime audio thread.
public final class AudioRecorder: AudioRecording, @unchecked Sendable {
    public static let sampleRate: Double = 16_000
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "recorder")

    /// The AUHAL capturing the selected device (AD-163); main queue.
    private var capture: (any CaptureInput)?
    private let surroundings: CaptureSurroundings
    /// Ends listening for the capturing device's removal and format changes; main queue.
    private var stopListening: (() -> Void)?
    private var cancelConfigurationCheck: (() -> Void)?
    /// Ends checking that the input keeps delivering buffers (AD-160); main queue.
    private var cancelStallChecks: (() -> Void)?
    private var stallPolicy = CaptureStallPolicy(firstBufferDeadline: 0.5)
    /// When the current unit started; main queue.
    private var engineStartedAt: TimeInterval = 0
    /// Fresh units in a row that have not delivered a buffer; main queue.
    private var restartsWithoutAudio = 0
    private var restarts = 0
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private var sampleCallback: (@Sendable ([Float]) -> Void)?
    private var levelCallback: (@Sendable (Float) -> Void)?
    private let lock = NSLock()
    private var recording = false
    private var monitoringOnly = false
    private var inputChannelIndex = 0
    /// The current unit's latest accepted buffer, nil until its first; under `lock`.
    private var lastBufferAt: TimeInterval?
    /// Outlives a restarted unit, unlike `lastBufferAt`; under `lock`.
    private var gap = CaptureGap()

    public var missedSeconds: TimeInterval { lock.withLock { gap.seconds } }

    /// Optional preview receives the same converted samples after the capture lock
    /// is released. Monitoring-only sessions never feed transcription.
    public var samplesHandler: (@Sendable ([Float]) -> Void)? {
        get { lock.withLock { sampleCallback } }
        set { lock.withLock { sampleCallback = newValue } }
    }

    /// Called on the audio thread with the RMS level of each buffer (0...1).
    /// Stored under the capture lock: the owner replaces it on the main thread
    /// while a late input callback may still be reading it on the audio thread.
    public var levelHandler: (@Sendable (Float) -> Void)? {
        get { lock.withLock { levelCallback } }
        set { lock.withLock { levelCallback = newValue } }
    }
    /// Delivered on the main queue if the active input is interrupted.
    public var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    public private(set) var activeMicrophone: Microphone?
    /// The Core Audio device the input unit actually captures.
    public var inputRouteID: UInt32? { capture?.deviceID }

    public convenience init() { self.init(surroundings: CaptureSurroundings()) }

    init(surroundings: CaptureSurroundings) { self.surroundings = surroundings }

    deinit {
        cancelStallChecks?()
        cancelConfigurationCheck?()
        stopListening?()
    }

    public var isRecording: Bool {
        lock.lock(); defer { lock.unlock() }
        return recording
    }

    public static func requestMicrophoneAccess() async -> Bool {
        await MicrophonePermission.shared.request()
    }

    public func start(microphone preference: MicrophonePreference = .systemDefault) throws {
        try start(microphone: preference, monitoringOnly: false)
    }

    /// Opens the selected input for a live level preview without retaining audio.
    public func startLevelMonitoring(microphone preference: MicrophonePreference) throws {
        try start(microphone: preference, monitoringOnly: true)
    }

    private func start(microphone preference: MicrophonePreference, monitoringOnly: Bool) throws {
        lock.lock()
        if recording { lock.unlock(); throw AudioRecorderError.alreadyRecording }
        samples.removeAll(keepingCapacity: true)
        self.monitoringOnly = monitoringOnly
        lastBufferAt = nil
        gap = CaptureGap()
        lock.unlock()
        closeCapture()

        // System Default resolves to a device once, here: the recording stays on it
        // even if macOS changes its default input meanwhile.
        guard let device = preference.resolve(in: surroundings.devices(), systemDefaultID: surroundings.systemDefaultID()) else {
            throw AudioRecorderError.microphoneUnavailable(preference.name)
        }
        inputChannelIndex = preference.channelIndex ?? 0
        do {
            try startCapture(on: device)
        } catch {
            Self.log.error("recorder: starting device=\(device.logText, privacy: .public) name=\(device.name, privacy: .private) failed: \(LogText.code(error), privacy: .public)")
            throw error
        }
        lock.lock(); recording = true; lock.unlock()
        let format = capture?.format
        restartsWithoutAudio = 0
        restarts = 0
        startStallChecks()
        Self.log.notice("recorder: started device=\(device.logText, privacy: .public) name=\(device.name, privacy: .private) route=\(self.inputRouteID ?? 0) systemDefault=\(preference.uid == nil) input=\(self.inputChannelIndex + 1) channels=\(format?.channelCount ?? 0) rate=\(format?.sampleRate ?? 0)")
    }

    /// Opens a fresh unit on `device` and starts it, replacing the current one.
    private func startCapture(on device: Microphone) throws {
        let capture = try openCapture(on: device)
        // The converter is current before the first buffer arrives.
        lock.withLock { converter = capture.converter }
        do {
            try capture.start()
        } catch {
            capture.dispose()
            lock.withLock { converter = nil }
            throw AudioRecorderError.deviceSetupFailed(device.name, (error as NSError).code)
        }
        self.capture = capture
        activeMicrophone = device
        // Measured anew: a slower rate takes longer to fill its first buffer.
        stallPolicy = CaptureStallPolicy.forInput(transport: device.transportType, sampleRate: capture.format.sampleRate)
        stopListening = surroundings.listen(device.id) { [weak self] in
            self?.scheduleConfigurationCheck()
        }
    }

    /// Stops and releases the current unit, draining its converter into the samples.
    private func closeCapture() {
        stopListening?()
        stopListening = nil
        guard let capture else { return }
        capture.stop()
        capture.drain()
        flushConverter()
        capture.dispose()
        self.capture = nil
    }

    private func openCapture(on device: Microphone) throws -> any CaptureInput {
        try Self.retryingDeviceSelection { attempt in
            do {
                return try surroundings.open(device, inputChannelIndex, self)
            } catch {
                let code = (error as NSError).code
                Self.log.error("recorder: opening device=\(device.logText, privacy: .public) attempt=\(attempt) failed code=\(AudioErrorCode.text(code), privacy: .public)")
                throw error
            }
        } failure: { error in
            .deviceSetupFailed(device.name, (error as NSError).code)
        }
    }

    /// Core Audio reports the device's removal and rate or channel changes on the
    /// main queue; coalesce them before touching the unit.
    private func scheduleConfigurationCheck() {
        guard capture != nil, isRecording else { return }
        cancelConfigurationCheck?()
        cancelConfigurationCheck = surroundings.schedule(0.1, false) { [weak self] in
            guard let self, self.isRecording else { return }
            self.recoverConfiguration()
        }
    }

    // MARK: - Silent input (AD-160)

    private func startStallChecks() {
        cancelStallChecks?()
        engineStartedAt = surroundings.uptime()
        cancelStallChecks = surroundings.schedule(0.25, true) { [weak self] in self?.checkForStall() }
    }

    private func stopStallChecks() {
        cancelStallChecks?()
        cancelStallChecks = nil
    }

    private func checkForStall() {
        guard isRecording, let device = activeMicrophone else { return }
        let last = lock.withLock { lastBufferAt }
        if last != nil { restartsWithoutAudio = 0 }
        let now = surroundings.uptime()
        switch stallPolicy.action(startedAt: engineStartedAt, lastBufferAt: last, now: now,
                                  restartsWithoutAudio: restartsWithoutAudio) {
        case .wait:
            return
        case .restart:
            restartsWithoutAudio += 1
            restarts += 1
            let silence = now - (last ?? engineStartedAt)
            Self.log.error("recorder: no audio for \(silence, format: .fixed(precision: 2))s device=\(device.logText, privacy: .public) firstBuffer=\(last != nil); restarting attempt=\(self.restartsWithoutAudio)")
            restartInput()
        case .giveUp:
            reportInterruption(.noAudio(device.name))
        }
    }

    /// Replaces a silent unit with a fresh one on the same microphone, keeping the
    /// samples already captured. System Default may be another device by now, and a
    /// recording never moves to one the person did not choose (AD-334).
    private func restartInput() {
        guard let recorded = activeMicrophone else { return }
        cancelConfigurationCheck?()
        cancelConfigurationCheck = nil
        closeCapture()
        lock.withLock { lastBufferAt = nil }
        guard let device = surroundings.devices().first(where: { $0.uid == recorded.uid }) else {
            reportInterruption(.microphoneUnavailable(recorded.name))
            return
        }
        do {
            try startCapture(on: device)
            engineStartedAt = surroundings.uptime()
            Self.log.notice("recorder: restarted input device=\(device.logText, privacy: .public) route=\(self.inputRouteID ?? 0)")
        } catch {
            let reason = (error as? AudioRecorderError) ?? .deviceSetupFailed(device.name, (error as NSError).code)
            reportInterruption(reason)
        }
    }

    /// Fresh units tried before opening a device fails (AD-158).
    static let deviceSelectionAttempts = 3

    /// A device that is still settling (just connected, or reconfigured by another
    /// app) can refuse selection with kAudioHardwareIllegalOperationError ('nope').
    /// Retry on a fresh unit rather than the same one.
    static func retryingDeviceSelection<T>(
        attempts: Int = deviceSelectionAttempts,
        _ body: (Int) throws -> T,
        failure: (any Error) -> AudioRecorderError
    ) throws -> T {
        var attempt = 1
        while true {
            do {
                return try body(attempt)
            } catch where attempt < attempts && isTransientDeviceSelection(error) {
                attempt += 1
            } catch let error as AudioRecorderError {
                throw error
            } catch {
                throw failure(error)
            }
        }
    }

    static func isTransientDeviceSelection(_ error: any Error) -> Bool {
        guard !(error is AudioRecorderError) else { return false }
        return (error as NSError).code == Int(kAudioHardwareIllegalOperationError)
    }

    /// The client format the input needs, or nil when it already matches the hardware.
    static func clientFormat(hardware: AVAudioFormat, client: AVAudioFormat) -> AVAudioFormat? {
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              client.sampleRate != hardware.sampleRate || client.channelCount != hardware.channelCount else { return nil }
        return captureFormat(sampleRate: hardware.sampleRate, channelCount: hardware.channelCount)
    }

    /// Float32 non-interleaved at the hardware's rate and channel count: the input
    /// unit converts samples, never the rate, and every hardware input stays
    /// selectable. Formats above two channels need a layout; interfaces expose
    /// discrete inputs.
    static func captureFormat(sampleRate: Double, channelCount: AVAudioChannelCount) -> AVAudioFormat? {
        guard sampleRate > 0, channelCount > 0 else { return nil }
        guard channelCount > 2 else {
            return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                 channels: channelCount, interleaved: false)
        }
        return AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channelCount).flatMap {
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, interleaved: false, channelLayout: $0)
        }
    }

    /// Frames the input unit may deliver per callback: the device's largest I/O
    /// buffer, at least 4096 and at most 16384 frames.
    static func renderCapacity(deviceMaximum: Double?) -> AVAudioFrameCount {
        AVAudioFrameCount(max(4096, min(deviceMaximum ?? 0, 16_384)))
    }

    static func captureConverter(from inputFormat: AVAudioFormat, channelIndex: Int) throws -> AVAudioConverter {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: false
        ) else { throw AudioRecorderError.formatUnavailable }
        guard channelIndex >= 0, channelIndex < Int(inputFormat.channelCount) else {
            throw AudioRecorderError.inputChannelUnavailable(channelIndex + 1)
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw AudioRecorderError.formatUnavailable
        }
        // Discrete hardware inputs have no speaker layout. Automatic conversion
        // can map mono to -1 (silence), even while buffers keep arriving. Select
        // the microphone explicitly; mixing all inputs would include loopback.
        converter.channelMap = [NSNumber(value: channelIndex)]
        return converter
    }

    /// A healthy input keeps recording. A stopped unit or a changed rate or
    /// channel count gets a fresh unit on the same device, keeping the samples.
    private func recoverConfiguration() {
        guard let capture, let device = activeMicrophone else { return }
        guard surroundings.devices().contains(where: { $0.uid == device.uid && $0.id == device.id }) else {
            reportInterruption(.microphoneUnavailable(device.name))
            return
        }
        guard capture.deviceID == device.id else {
            reportInterruption(.inputChanged)
            return
        }
        if capture.isRunning, capture.matchesHardware {
            Self.log.notice("recorder: configuration notification ignored; input is healthy device=\(device.logText, privacy: .public)")
            return
        }
        closeCapture()
        lock.withLock { lastBufferAt = nil }
        do {
            try startCapture(on: device)
            engineStartedAt = surroundings.uptime()
            let format = self.capture?.format
            Self.log.notice("recorder: resumed after configuration change device=\(device.logText, privacy: .public) rate=\(format?.sampleRate ?? 0) channels=\(format?.channelCount ?? 0)")
        } catch {
            let reason = (error as? AudioRecorderError)
                ?? .deviceSetupFailed(device.name, (error as NSError).code)
            reportInterruption(reason)
        }
    }

    private func reportInterruption(_ reason: AudioRecorderError) {
        stopStallChecks()
        Self.log.error("recorder: input interrupted: \(LogText.code(reason), privacy: .public)")
        interruptionHandler?(reason)
    }

    // MARK: - Self-test hooks (Debug builds only)

    /// What a Core Audio device notification does: check the input on the main queue.
    @_spi(SelfTest) public func simulateConfigurationChange() {
        scheduleConfigurationCheck()
    }

    /// Stops the input unit the way Core Audio can, without the recorder noticing.
    @_spi(SelfTest) public func interruptInput() {
        capture?.stop()
    }

    @_spi(SelfTest) public var isInputRunning: Bool { capture?.isRunning ?? false }

    /// Trailing silence appended to every recording so the recogniser sees a
    /// clean end of speech instead of a hard cut in the middle of the last word.
    public static let tailPaddingSeconds: Double = 0.4

    /// Stops and returns everything captured since `start()`, plus tail padding.
    public func stop() -> [Float] {
        stopStallChecks()
        cancelConfigurationCheck?()
        cancelConfigurationCheck = nil
        // A failed restart leaves no unit, but the recording and its samples remain.
        let hadCapture = capture != nil
        closeCapture()
        activeMicrophone = nil
        let restarts = self.restarts
        lock.lock(); defer { lock.unlock() }
        let wasActive = recording || hadCapture
        converter = nil
        recording = false
        monitoringOnly = false
        lastBufferAt = nil
        gap.stopped(at: surroundings.uptime())
        guard wasActive else {
            samples.removeAll()
            return []
        }
        var out = samples
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        Self.log.notice("recorder: stopped frames=\(out.count) peak=\(peak) restarts=\(restarts) missed=\(self.gap.seconds, format: .fixed(precision: 2))s")
        samples.removeAll()
        if !out.isEmpty {
            out.append(contentsOf: [Float](repeating: 0, count: Int(Self.tailPaddingSeconds * Self.sampleRate)))
        }
        return out
    }

    /// The sample-rate converter keeps a few milliseconds internally; drain it. Live text gets them
    /// too: a restart goes on recording, and its samples must stay where the recording has them (AD-421).
    private func flushConverter() {
        let (chunk, preview) = lock.withLock { () -> ([Float], (@Sendable ([Float]) -> Void)?) in
            let chunk = drainedSamples()
            guard !monitoringOnly else { return ([], nil) }
            samples.append(contentsOf: chunk)
            return (chunk, sampleCallback)
        }
        if !chunk.isEmpty { preview?(chunk) }
    }

    /// Call with the lock held.
    private func drainedSamples() -> [Float] {
        guard let converter,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return [] }
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            outStatus.pointee = .endOfStream
            return nil
        }
        guard status != .error, out.frameLength > 0, let channel = out.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
    }

    public func cancel() {
        _ = stop()
    }

    /// Runs on the HAL input thread with the unit's rendered buffer.
    func handle(buffer: AVAudioPCMBuffer, converter: AVAudioConverter, targetFormat: AVAudioFormat) {
        lock.lock()
        guard self.converter === converter, buffer.format == converter.inputFormat else {
            lock.unlock()
            return
        }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            lock.unlock()
            return
        }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = out.floatChannelData?[0] else {
            lock.unlock()
            return
        }

        let count = Int(out.frameLength)
        let chunk = Array(UnsafeBufferPointer(start: channel, count: count))
        let now = surroundings.uptime()
        lastBufferAt = now
        gap.received(at: now, duration: Double(buffer.frameLength) / buffer.format.sampleRate)

        if !monitoringOnly { samples.append(contentsOf: chunk) }
        let preview = monitoringOnly ? nil : sampleCallback
        let levelHandler = levelCallback
        lock.unlock()
        if !chunk.isEmpty { preview?(chunk) }

        if let levelHandler, count > 0 {
            levelHandler(AudioLevel.meter(chunk))
        }
    }
}

/// One AUHAL input unit bound to one device (AD-163).
///
/// AVAudioEngine always opens the system default input first, builds a
/// `CADefaultDeviceAggregate` around it, and re-selects that aggregate by itself
/// whenever the default device reconfigures. With a Bluetooth headset as the
/// default, every recording switched the headset to its call profile, and the
/// profile change moved the selected MacBook microphone back to the headset's
/// aggregate within half a second ("The microphone input changed"), or left it
/// delivering nothing. This unit enables input only, selects the device before it
/// initializes, and never follows the default, so other devices stay untouched.
///
/// Unchecked: every stored property except `disposed` is set before the unit
/// initializes and never changes; `buffer` and `pending` are written only by the
/// HAL input callback, and by `drain()` once `stop()` has ended that callback,
/// before `dispose()` releases the unit. The owner calls everything else on the
/// main queue.
private final class CaptureUnit: CaptureInput, @unchecked Sendable {
    private static let inputElement: AudioUnitElement = 1
    private static let outputElement: AudioUnitElement = 0
    /// Frames gathered before each delivery: the 4096-frame buffers that levels,
    /// the HUD's level history, live preview and stall checks were tuned for,
    /// whatever the device's I/O size (often 512 frames).
    private static let deliveryFrames = AVAudioFrameCount(CaptureStallPolicy.tapFrames)

    let unit: AudioUnit
    /// The client format: Float32 at the hardware's rate and channel count.
    let format: AVAudioFormat
    let converter: AVAudioConverter
    private let targetFormat: AVAudioFormat
    /// One callback's frames, rendered by the unit.
    private let buffer: AVAudioPCMBuffer
    /// Rendered frames waiting for the next delivery.
    private let pending: AVAudioPCMBuffer
    private weak var owner: AudioRecorder?
    private var disposed = false

    private init(unit: AudioUnit, format: AVAudioFormat, converter: AVAudioConverter,
                 buffer: AVAudioPCMBuffer, pending: AVAudioPCMBuffer, owner: AudioRecorder) {
        self.unit = unit
        self.format = format
        self.converter = converter
        targetFormat = converter.outputFormat
        self.buffer = buffer
        self.pending = pending
        self.owner = owner
    }

    deinit { dispose() }

    static func open(device: Microphone, channelIndex: Int, owner: AudioRecorder) throws -> CaptureUnit {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw osStatusError(kAudioHardwareUnspecifiedError)
        }
        var instance: AudioUnit?
        try check(AudioComponentInstanceNew(component, &instance))
        guard let unit = instance else { throw osStatusError(kAudioHardwareUnspecifiedError) }

        let format: AVAudioFormat
        let converter: AVAudioConverter
        let buffer: AVAudioPCMBuffer
        let pending: AVAudioPCMBuffer
        do {
            // Input on, output off, then the device: the unit never opens another one.
            try setProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, inputElement, UInt32(1))
            try setProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, outputElement, UInt32(0))
            try setProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device.id)
            let hardware = try hardwareFormat(of: unit)
            guard let client = AudioRecorder.captureFormat(sampleRate: hardware.mSampleRate,
                                                           channelCount: hardware.mChannelsPerFrame) else {
                throw AudioRecorderError.formatUnavailable
            }
            format = client
            converter = try AudioRecorder.captureConverter(from: client, channelIndex: channelIndex)
            try setProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, inputElement,
                            client.streamDescription.pointee)
            let frames = AudioRecorder.renderCapacity(deviceMaximum: maximumBufferFrames(of: device.id))
            try setProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, frames)
            guard let rendered = AVAudioPCMBuffer(pcmFormat: client, frameCapacity: frames),
                  let gathered = AVAudioPCMBuffer(pcmFormat: client, frameCapacity: frames + deliveryFrames) else {
                throw AudioRecorderError.formatUnavailable
            }
            buffer = rendered
            pending = gathered
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }

        let capture = CaptureUnit(unit: unit, format: format, converter: converter, buffer: buffer,
                                  pending: pending, owner: owner)
        do {
            try setProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                            AURenderCallbackStruct(inputProc: captureInput,
                                                   inputProcRefCon: Unmanaged.passUnretained(capture).toOpaque()))
            try check(AudioUnitInitialize(unit))
        } catch {
            capture.dispose()
            throw error
        }
        return capture
    }

    func start() throws {
        try Self.check(AudioOutputUnitStart(unit))
    }

    /// Returns once the HAL input thread no longer calls the unit.
    func stop() {
        guard !disposed else { return }
        AudioOutputUnitStop(unit)
    }

    /// Delivers frames still waiting after `stop()`, so the end of speech is kept.
    func drain() {
        guard !disposed else { return }
        deliverPending()
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    var isRunning: Bool {
        guard !disposed else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0, &running, &size)
        return status == noErr && running != 0
    }

    var deviceID: AudioDeviceID? {
        guard !disposed else { return nil }
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    /// Whether the client format still matches the device's rate and channel count.
    var matchesHardware: Bool {
        guard !disposed, let hardware = try? Self.hardwareFormat(of: unit),
              let current = AudioRecorder.captureFormat(sampleRate: hardware.mSampleRate,
                                                        channelCount: hardware.mChannelsPerFrame) else { return false }
        return AudioRecorder.clientFormat(hardware: current, client: format) == nil
    }

    /// The HAL input thread's callback: render the device's frames, gather them,
    /// and deliver every 4096 frames.
    fileprivate func render(flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                            timeStamp: UnsafePointer<AudioTimeStamp>, bus: UInt32, frames: UInt32) -> OSStatus {
        guard frames > 0, frames <= buffer.frameCapacity else { return noErr }
        buffer.frameLength = frames
        guard AudioUnitRender(unit, flags, timeStamp, bus, frames, buffer.mutableAudioBufferList) == noErr else {
            return noErr
        }
        if pending.frameLength + frames > pending.frameCapacity { deliverPending() }
        guard let source = buffer.floatChannelData, let target = pending.floatChannelData else { return noErr }
        let offset = Int(pending.frameLength)
        for channel in 0..<Int(format.channelCount) {
            (target[channel] + offset).update(from: source[channel], count: Int(frames))
        }
        pending.frameLength += frames
        if pending.frameLength >= Self.deliveryFrames { deliverPending() }
        return noErr
    }

    private func deliverPending() {
        guard pending.frameLength > 0 else { return }
        owner?.handle(buffer: pending, converter: converter, targetFormat: targetFormat)
        pending.frameLength = 0
    }

    /// The device side of the input element.
    private static func hardwareFormat(of unit: AudioUnit) throws -> AudioStreamBasicDescription {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input,
                                       inputElement, &format, &size))
        return format
    }

    private static func maximumBufferFrames(of device: AudioDeviceID) -> Double? {
        var address = MicrophoneDevices.address(kAudioDevicePropertyBufferFrameSizeRange)
        var range = AudioValueRange()
        var size = UInt32(MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &range) == noErr else { return nil }
        return range.mMaximum
    }

    private static func setProperty<T: BitwiseCopyable>(_ unit: AudioUnit, _ property: AudioUnitPropertyID, _ scope: AudioUnitScope,
                                       _ element: AudioUnitElement, _ value: T) throws {
        var value = value
        try check(AudioUnitSetProperty(unit, property, scope, element, &value, UInt32(MemoryLayout<T>.size)))
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw osStatusError(status) }
    }

    private static func osStatusError(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}

/// `AURenderCallback` for `CaptureUnit`; the refcon is the unit's unretained owner,
/// alive until `dispose()` has stopped the input.
private func captureInput(_ refCon: UnsafeMutableRawPointer,
                          _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                          _ timeStamp: UnsafePointer<AudioTimeStamp>,
                          _ bus: UInt32, _ frames: UInt32,
                          _ data: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
    Unmanaged<CaptureUnit>.fromOpaque(refCon).takeUnretainedValue()
        .render(flags: flags, timeStamp: timeStamp, bus: bus, frames: frames)
}

/// Core Audio listeners on one object, such as the capturing device: its removal, or a
/// change to its rate or input channels. The callback leaves Core Audio's notification
/// thread for `queue` before anybody looks at anything.
///
/// The C listener API, not the block one: Swift wraps a closure in a new block on
/// every call, so `AudioObjectRemovePropertyListenerBlock` never matched the block
/// that was added and the listener kept firing after removal.
final class DeviceListeners {
    private let object: AudioObjectID
    private let addresses: [AudioObjectPropertyAddress]
    private let target: Unmanaged<DeviceListenerTarget>
    private var removed = false

    /// What ends or changes a recording from an input.
    static var input: [AudioObjectPropertyAddress] {
        var channels = MicrophoneDevices.address(kAudioDevicePropertyStreamConfiguration)
        channels.mScope = kAudioDevicePropertyScopeInput
        return [MicrophoneDevices.address(kAudioDevicePropertyDeviceIsAlive),
                MicrophoneDevices.address(kAudioDevicePropertyNominalSampleRate),
                channels]
    }

    init(object: AudioObjectID, addresses: [AudioObjectPropertyAddress], queue: DispatchQueue = .main,
         onChange: @escaping @Sendable () -> Void) {
        (self.object, self.addresses) = (object, addresses)
        target = Unmanaged.passRetained(DeviceListenerTarget(queue: queue, onChange: onChange))
        for var address in addresses {
            AudioObjectAddPropertyListener(object, &address, deviceListener, target.toOpaque())
        }
    }

    deinit { remove() }

    func remove() {
        guard !removed else { return }
        removed = true
        for var address in addresses {
            AudioObjectRemovePropertyListener(object, &address, deviceListener, target.toOpaque())
        }
        // A notification already running on Core Audio's thread may still read the
        // target; release it once that has certainly finished.
        let target = target
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) { target.release() }
    }
}

/// Unchecked: immutable after creation.
private final class DeviceListenerTarget: @unchecked Sendable {
    let queue: DispatchQueue
    let onChange: @Sendable () -> Void
    init(queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) { (self.queue, self.onChange) = (queue, onChange) }
}

private func deviceListener(_ object: AudioObjectID, _ count: UInt32,
                            _ addresses: UnsafePointer<AudioObjectPropertyAddress>,
                            _ clientData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let clientData else { return noErr }
    let target = Unmanaged<DeviceListenerTarget>.fromOpaque(clientData).takeUnretainedValue()
    target.queue.async { target.onChange() }
    return noErr
}
#endif
