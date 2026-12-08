import AVFoundation
#if os(macOS)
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
            let code = AudioErrorCode.text(code)
            return String(localized: "macOS could not open \(name) (audio error \(code)). Try System default or reconnect the microphone.", bundle: .module)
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
    func start(microphone: MicrophonePreference) throws
    func stop() -> [Float]
    func cancel()
}

public extension AudioRecording {
    var samplesHandler: (@Sendable ([Float]) -> Void)? { get { nil } set {} }
}

#if os(macOS)
/// Unchecked: the AVAudioEngine route, observers and interruption handler are
/// configured on the main thread by the owner, while the realtime tap touches
/// only `samples`, `converter`, `recording`, `lastBufferAt` and the sample/level callbacks under `lock`.
/// AVAudioEngine/AVAudioConverter are not Sendable, and an actor hop is not
/// allowed on the realtime audio thread.
public final class AudioRecorder: AudioRecording, @unchecked Sendable {
    public static let sampleRate: Double = 16_000
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "recorder")

    private var engine: AVAudioEngine?
    private let notifications: NotificationCenter
    private var configurationObserver: NSObjectProtocol?
    private var configurationCheck: DispatchWorkItem?
    /// Checks that the input keeps delivering buffers (AD-160); main queue.
    private var stallTimer: DispatchSourceTimer?
    private var stallPolicy = CaptureStallPolicy(firstBufferDeadline: 0.5)
    private var preference: MicrophonePreference?
    /// When the current engine started; main queue.
    private var engineStartedAt: TimeInterval = 0
    /// Fresh engines in a row that have not delivered a buffer; main queue.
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
    /// The current engine's latest accepted buffer, nil until its first; under `lock`.
    private var lastBufferAt: TimeInterval?

    /// Optional preview receives the same converted samples after the capture lock
    /// is released. Monitoring-only sessions never feed transcription.
    public var samplesHandler: (@Sendable ([Float]) -> Void)? {
        get { lock.withLock { sampleCallback } }
        set { lock.withLock { sampleCallback = newValue } }
    }

    /// Called on the audio thread with the RMS level of each buffer (0...1).
    /// Stored under the capture lock: the owner replaces it on the main thread
    /// while a late tap block may still be reading it on the audio thread.
    public var levelHandler: (@Sendable (Float) -> Void)? {
        get { lock.withLock { levelCallback } }
        set { lock.withLock { levelCallback = newValue } }
    }
    /// Delivered on the main queue if the active input is interrupted.
    public var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    public private(set) var activeMicrophone: Microphone?
    /// Actual HAL route, which may be AVAudioEngine's private aggregate device.
    public var inputRouteID: UInt32? { engine?.inputNode.auAudioUnit.deviceID }

    public convenience init() { self.init(notifications: .default) }

    public init(notifications: NotificationCenter) {
        self.notifications = notifications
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
        lock.unlock()

        guard let device = preference.resolve(in: MicrophoneDevices.available(), systemDefaultID: MicrophoneDevices.systemDefaultID) else {
            throw AudioRecorderError.microphoneUnavailable(preference.name)
        }
        let engine = try Self.makeEngine(for: device, preference: preference)
        let input = engine.inputNode
        inputChannelIndex = preference.channelIndex ?? 0
        try installCaptureTap(on: engine)
        self.engine = engine
        self.preference = preference
        activeMicrophone = device
        observeConfiguration(of: engine)

        do {
            engine.prepare()
            try engine.start()
        } catch {
            cancel()
            let code = (error as NSError).code
            Self.log.error("recorder: starting device=\(device.name, privacy: .public) id=\(device.id) failed code=\(AudioErrorCode.text(code), privacy: .public)")
            throw AudioRecorderError.deviceSetupFailed(device.name, code)
        }
        lock.lock(); recording = true; lock.unlock()
        let format = input.outputFormat(forBus: 0)
        stallPolicy = CaptureStallPolicy.forInput(transport: device.transportType, sampleRate: format.sampleRate)
        restartsWithoutAudio = 0
        restarts = 0
        startStallChecks()
        Self.log.notice("recorder: started device=\(device.name, privacy: .public) requested=\(device.id) route=\(input.auAudioUnit.deviceID) systemDefault=\(preference.uid == nil) input=\(self.inputChannelIndex + 1) channels=\(format.channelCount)")
    }

    /// Recreates the engine to discard the previous device's format and route.
    private static func makeEngine(for device: Microphone, preference: MicrophonePreference) throws -> AVAudioEngine {
        try retryingDeviceSelection { attempt in
            let engine = AVAudioEngine()
            let input = engine.inputNode
            // AVAudioEngine already follows the system input through a managed route.
            // Preserve that route when it already contains the selected input. Only
            // override it to select a different physical device.
            guard preference.uid != nil,
                  !MicrophoneDevices.route(input.auAudioUnit.deviceID, contains: device.id) else { return engine }
            do {
                try input.auAudioUnit.setDeviceID(device.id)
            } catch {
                let code = (error as NSError).code
                Self.log.error("recorder: selecting device=\(device.name, privacy: .public) id=\(device.id) attempt=\(attempt) failed code=\(AudioErrorCode.text(code), privacy: .public)")
                throw error
            }
            try Self.adoptHardwareFormat(of: input)
            return engine
        } failure: { error in
            .deviceSetupFailed(device.name, (error as NSError).code)
        }
    }

    /// Core Audio also posts this for output changes and startup negotiation.
    /// Leave its notification queue before touching or releasing the engine.
    private func observeConfiguration(of engine: AVAudioEngine) {
        if let configurationObserver { notifications.removeObserver(configurationObserver) }
        configurationObserver = notifications.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, weak engine] _ in
            DispatchQueue.main.async { [weak self, weak engine] in
                guard let self, let engine, self.engine === engine, self.isRecording else { return }
                self.configurationCheck?.cancel()
                let check = DispatchWorkItem { [weak self, weak engine] in
                    guard let self, let engine, self.engine === engine, self.isRecording else { return }
                    self.recoverConfiguration(of: engine)
                }
                self.configurationCheck = check
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100), execute: check)
            }
        }
    }

    // MARK: - Silent input (AD-160)

    private func startStallChecks() {
        stallTimer?.cancel()
        engineStartedAt = ProcessInfo.processInfo.systemUptime
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.checkForStall() }
        stallTimer = timer
        timer.resume()
    }

    private func checkForStall() {
        guard isRecording, let device = activeMicrophone else { return }
        let last = lock.withLock { lastBufferAt }
        if last != nil { restartsWithoutAudio = 0 }
        let now = ProcessInfo.processInfo.systemUptime
        switch stallPolicy.action(startedAt: engineStartedAt, lastBufferAt: last, now: now,
                                  restartsWithoutAudio: restartsWithoutAudio) {
        case .wait:
            return
        case .restart:
            restartsWithoutAudio += 1
            restarts += 1
            let silence = now - (last ?? engineStartedAt)
            Self.log.error("recorder: no audio for \(silence, format: .fixed(precision: 2))s device=\(device.name, privacy: .public) firstBuffer=\(last != nil); restarting attempt=\(self.restartsWithoutAudio)")
            restartInput()
        case .giveUp:
            stallTimer?.cancel()
            stallTimer = nil
            reportInterruption(.noAudio(device.name))
        }
    }

    /// Replaces a silent engine with a fresh one on the same preference,
    /// keeping the samples already captured.
    private func restartInput() {
        guard let old = engine, let preference else { return }
        configurationCheck?.cancel()
        configurationCheck = nil
        old.inputNode.removeTap(onBus: 0)
        old.stop()
        flushConverter()
        lock.withLock { lastBufferAt = nil }
        guard let device = preference.resolve(in: MicrophoneDevices.available(), systemDefaultID: MicrophoneDevices.systemDefaultID) else {
            stallTimer?.cancel()
            stallTimer = nil
            reportInterruption(.microphoneUnavailable(preference.displayName))
            return
        }
        do {
            let fresh = try Self.makeEngine(for: device, preference: preference)
            try installCaptureTap(on: fresh)
            engine = fresh
            activeMicrophone = device
            observeConfiguration(of: fresh)
            fresh.prepare()
            try fresh.start()
            engineStartedAt = ProcessInfo.processInfo.systemUptime
            Self.log.notice("recorder: restarted input device=\(device.name, privacy: .public) route=\(fresh.inputNode.auAudioUnit.deviceID)")
        } catch {
            stallTimer?.cancel()
            stallTimer = nil
            let reason = (error as? AudioRecorderError) ?? .deviceSetupFailed(device.name, (error as NSError).code)
            reportInterruption(reason)
        }
    }

    /// Fresh engines tried before a device switch fails (AD-158).
    static let deviceSelectionAttempts = 3

    /// Each new AVAudioEngine builds its default-device route on a Core Audio
    /// thread. A switch that lands while that is still settling fails with
    /// kAudioHardwareIllegalOperationError ('nope') and leaves the unit's
    /// listeners inconsistent, so retry on a fresh engine rather than the same one.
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

    private func installCaptureTap(on engine: AVAudioEngine) throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        let converter = try Self.captureConverter(from: inputFormat, channelIndex: inputChannelIndex)
        let targetFormat = converter.outputFormat
        lock.lock(); self.converter = converter; lock.unlock()

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.handle(buffer: buffer, converter: converter, targetFormat: targetFormat)
        }
    }

    /// Switching the HAL device keeps the previous device's client format: with a
    /// 4-channel 96 kHz default, a 1-channel 48 kHz microphone gets
    /// "Format mismatch", no tap and no audio. Give the input the new hardware's
    /// rate and channels before the tap reads its format.
    private static func adoptHardwareFormat(of input: AVAudioInputNode) throws {
        let hardware = input.inputFormat(forBus: 0)
        let client = input.outputFormat(forBus: 0)
        guard let format = clientFormat(hardware: hardware, client: client) else { return }
        guard let unit = input.audioUnit else { throw AudioRecorderError.formatUnavailable }
        var description = format.streamDescription.pointee
        let status = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                                          &description, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        guard status == noErr else {
            log.error("recorder: adopting hardware format rate=\(hardware.sampleRate) channels=\(hardware.channelCount) failed code=\(status)")
            throw AudioRecorderError.formatUnavailable
        }
        log.notice("recorder: adopted hardware format rate=\(hardware.sampleRate) channels=\(hardware.channelCount) replacing rate=\(client.sampleRate) channels=\(client.channelCount)")
    }

    /// The client format the input needs, or nil when it already matches the hardware.
    static func clientFormat(hardware: AVAudioFormat, client: AVAudioFormat) -> AVAudioFormat? {
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              client.sampleRate != hardware.sampleRate || client.channelCount != hardware.channelCount else { return nil }
        // Formats above two channels need a layout; interfaces expose discrete inputs.
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | hardware.channelCount)
        return hardware.channelCount <= 2
            ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hardware.sampleRate,
                            channels: hardware.channelCount, interleaved: false)
            : layout.map { AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hardware.sampleRate,
                                         interleaved: false, channelLayout: $0) }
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

    private func recoverConfiguration(of engine: AVAudioEngine) {
        guard let device = activeMicrophone else { return }
        guard MicrophoneDevices.available().contains(where: { $0.uid == device.uid && $0.id == device.id }) else {
            reportInterruption(.microphoneUnavailable(device.name))
            return
        }
        let input = engine.inputNode
        let route = input.auAudioUnit.deviceID
        guard MicrophoneDevices.route(route, contains: device.id) else {
            reportInterruption(.inputChanged)
            return
        }
        let format = input.outputFormat(forBus: 0)
        let matchesHardware = Self.clientFormat(hardware: input.inputFormat(forBus: 0), client: format) == nil
        if engine.isRunning, matchesHardware, format == converter?.inputFormat {
            Self.log.notice("recorder: configuration notification ignored; input is healthy device=\(device.name, privacy: .public)")
            return
        }
        // Keep the captured samples and the selected device. Only rebuild the tap
        // and converter if Core Audio stopped the engine or changed its format.
        engine.stop()
        input.removeTap(onBus: 0)
        flushConverter()
        do {
            try Self.adoptHardwareFormat(of: input)
            try installCaptureTap(on: engine)
            engine.prepare()
            try engine.start()
            Self.log.notice("recorder: resumed after configuration change device=\(device.name, privacy: .public) rate=\(format.sampleRate) channels=\(format.channelCount)")
        } catch {
            let reason = (error as? AudioRecorderError)
                ?? .deviceSetupFailed(device.name, (error as NSError).code)
            reportInterruption(reason)
        }
    }

    private func reportInterruption(_ reason: AudioRecorderError) {
        Self.log.error("recorder: input interrupted: \(reason.localizedDescription, privacy: .public)")
        interruptionHandler?(reason)
    }

    /// Trailing silence appended to every recording so the recogniser sees a
    /// clean end of speech instead of a hard cut in the middle of the last word.
    public static let tailPaddingSeconds: Double = 0.4

    /// Stops and returns everything captured since `start()`, plus tail padding.
    public func stop() -> [Float] {
        guard let engine else { return [] }
        stallTimer?.cancel()
        stallTimer = nil
        configurationCheck?.cancel()
        configurationCheck = nil
        if let configurationObserver { notifications.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        flushConverter()
        self.engine = nil
        activeMicrophone = nil
        preference = nil
        let restarts = self.restarts
        lock.lock(); defer { lock.unlock() }
        converter = nil
        recording = false
        monitoringOnly = false
        lastBufferAt = nil
        var out = samples
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        Self.log.notice("recorder: stopped frames=\(out.count) peak=\(peak) restarts=\(restarts)")
        samples.removeAll()
        if !out.isEmpty {
            out.append(contentsOf: [Float](repeating: 0, count: Int(Self.tailPaddingSeconds * Self.sampleRate)))
        }
        return out
    }

    /// The sample-rate converter keeps a few milliseconds internally; drain it.
    private func flushConverter() {
        lock.lock(); defer { lock.unlock() }
        guard let converter,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return }
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            outStatus.pointee = .endOfStream
            return nil
        }
        guard status != .error, out.frameLength > 0, let channel = out.floatChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
        if !monitoringOnly { samples.append(contentsOf: chunk) }
    }

    public func cancel() {
        _ = stop()
    }

    private func handle(buffer: AVAudioPCMBuffer, converter: AVAudioConverter, targetFormat: AVAudioFormat) {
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
        lastBufferAt = ProcessInfo.processInfo.systemUptime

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
#endif
