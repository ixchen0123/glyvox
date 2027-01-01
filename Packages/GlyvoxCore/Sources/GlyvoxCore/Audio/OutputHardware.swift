#if os(macOS)
import CoreAudio
import Foundation

extension OutputSystem {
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
#endif
