import Foundation
#if os(macOS)
import CoreAudio
#endif

/// Decides when a running input that delivers no audio is restarted (AD-160).
///
/// Core Audio could start an AVAudioEngine whose tap never fired: the engine
/// reported running, its I/O thread ran, yet no buffer arrived, most often while
/// another app (a DAW) held the default interface. The recorder's own input unit
/// no longer builds that default route (AD-163); nothing would report a silent
/// input either, so the recorder still checks for buffers on a timer.
public struct CaptureStallPolicy: Sendable, Equatable {
    public enum Action: Sendable, Equatable { case wait, restart, giveUp }

    /// How long a fresh engine may take to deliver its first buffer. Wired inputs
    /// deliver one about 0.1 s after start.
    public var firstBufferDeadline: TimeInterval
    /// How long a running input may go without a buffer.
    public var stallDeadline: TimeInterval
    /// Fresh engines tried in a row without hearing anything before giving up.
    public var maximumRestarts: Int

    public init(firstBufferDeadline: TimeInterval, stallDeadline: TimeInterval = 1.5, maximumRestarts: Int = 2) {
        self.firstBufferDeadline = firstBufferDeadline
        self.stallDeadline = stallDeadline
        self.maximumRestarts = maximumRestarts
    }

    /// Frames the recorder's tap asks for per buffer.
    public static let tapFrames: Double = 4096

    /// Wired inputs start at once; Bluetooth, Continuity, virtual and unknown
    /// devices may take seconds to open. Slow sample rates get room for at
    /// least four tap buffers either way.
    public static func forInput(transport: UInt32, sampleRate: Double) -> CaptureStallPolicy {
        let buffers = sampleRate > 0 ? 4 * tapFrames / sampleRate : 0
        return CaptureStallPolicy(firstBufferDeadline: max(startsPromptly(transport) ? 0.5 : 2.5, buffers),
                                  stallDeadline: max(1.5, buffers))
    }

    static func startsPromptly(_ transport: UInt32) -> Bool {
        #if os(macOS)
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypePCI,
             kAudioDeviceTransportTypeFireWire, kAudioDeviceTransportTypeThunderbolt,
             kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeAVB:
            return true
        default:
            return false
        }
        #else
        return false
        #endif
    }

    /// `startedAt` is when the current engine started and `lastBufferAt` its
    /// latest buffer, nil until its first. `restartsWithoutAudio` counts fresh
    /// engines in a row that have not delivered a buffer yet.
    public func action(startedAt: TimeInterval, lastBufferAt: TimeInterval?, now: TimeInterval,
                       restartsWithoutAudio: Int) -> Action {
        if let lastBufferAt {
            return now - lastBufferAt >= stallDeadline ? .restart : .wait
        }
        guard now - startedAt >= firstBufferDeadline else { return .wait }
        return restartsWithoutAudio < maximumRestarts ? .restart : .giveUp
    }
}

/// Adds up the time a running recording received no audio (AD-298), whether the input
/// resumed by itself or on a fresh unit. Waiting for the first buffer is not a gap: that
/// is how long the microphone takes to open.
struct CaptureGap: Equatable {
    /// Shorter pauses are the buffers' own timing, not missing audio.
    static let shortest: TimeInterval = 0.25
    /// A gap still open when the recording stops counts from here on: slow inputs
    /// deliver their last buffer up to half a second before that.
    static let shortestAtStop: TimeInterval = 1

    private(set) var seconds: TimeInterval = 0
    private var lastAudioAt: TimeInterval?

    /// A buffer holding the last `duration` seconds arrived.
    mutating func received(at now: TimeInterval, duration: TimeInterval) {
        if let lastAudioAt, now - duration - lastAudioAt >= Self.shortest { seconds += now - duration - lastAudioAt }
        lastAudioAt = now
    }

    mutating func stopped(at now: TimeInterval) {
        if let lastAudioAt, now - lastAudioAt >= Self.shortestAtStop { seconds += now - lastAudioAt }
        lastAudioAt = nil
    }
}
