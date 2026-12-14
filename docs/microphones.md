# Microphone recording

The selected input is stored by device UID. A missing selected device must fail
visibly; never substitute a different microphone during a recording.

## Picker previews

Opening the sidebar picker starts level meters for ordinary inputs. Continuity
microphones connect only when selected. This includes System Default when it
resolves to that microphone. An unselected iPhone stays in the list with an idle
meter; switching away stops its preview. Closing the picker or starting dictation
stops all previews, and System Default shares its device's capture.

Core Audio reports separate [wired](https://developer.apple.com/documentation/coreaudio/kaudiodevicetransporttypecontinuitycapturewired)
and [wireless](https://developer.apple.com/documentation/coreaudio/kaudiodevicetransporttypecontinuitycapturewireless)
Continuity transport types. Use those metadata values, never a device-name match,
before creating a preview recorder. Previously, opening the picker synchronously
opened every input on the main actor, including unselected iPhones. Their
connection negotiation could stall the picker and show the iPhone microphone UI.

`MicrophoneTests` covers both transports, explicit selection, System Default,
deselection, unavailable inputs and reconnects. Physical iPhone prompt and
connection timing checks remain separate from these automated tests.

## Input channels

Multi-input devices show an Input channel picker in Settings. The selection
is saved with the microphone; existing preferences start with Input 1. Choose
Input 2 if that is where the microphone is connected. Selecting another device
resets the channel to Input 1. An unavailable channel reports an error.

The recorder explicitly maps the selected hardware channel to 16 kHz mono with
[`AVAudioConverter.channelMap`](https://developer.apple.com/documentation/avfaudio/avaudioconverter/channelmap).
Discrete inputs have no speaker layout, so automatic mapping can select `-1`,
which means silence. This reproduced on the Scarlett 2i2 4th Gen's four-channel
format even though permission was granted and audio buffers were arriving.
Do not mix all device channels: on this interface, inputs 3 and 4 are
[computer-audio loopback](https://support.focusrite.com/hc/en-gb/articles/13414231413906-Can-I-Simultaneously-Record-All-4-Inputs-of-My-Scarlett-2i2-4th-Generation).

## Selecting a device

The recorder captures through its own AUHAL input unit (`CaptureUnit` in
`AudioRecorder.swift`, AD-163): input enabled, output disabled, and
`kAudioOutputUnitProperty_CurrentDevice` set to the selected device before the
unit initializes. It never opens the system default input, builds no
`CADefaultDeviceAggregate` and never follows the default device, so a recording
leaves every other device alone. System Default resolves to the default input's
device once, at start; the recording stays on that device if macOS changes its
default meanwhile. The client format is Float32 at the device's own rate and
channel count (`AudioRecorder.captureFormat`; formats above two channels use a
discrete layout), because the input unit converts samples but not the rate.

This replaced `AVAudioEngine`, which always opened the default input first,
wrapped it in a `CADefaultDeviceAggregate`, and re-selected that aggregate by
itself whenever the default device reconfigured. With a Bluetooth headset
(WF-1000XM6) as the default after the Scarlett 2i2 was unplugged, every recording
on the selected MacBook Pro Microphone switched the headset from A2DP to its
16 kHz call profile, and the profile change moved the input back to the headset's
aggregate within half a second: "The microphone input changed", or no buffers and
"No audio arrived". Relaunching did not help while the headset stayed the
default (2026-12-14). The same default route caused the earlier format mismatch
after a switch, the intermittent `'nope'` selection failures (AD-158) and the
silent starts while Ableton Live held the Scarlett (AD-160).

A device that is still settling can still refuse selection with
`kAudioHardwareIllegalOperationError` (`'nope'`). The recorder then discards
that unit and tries a fresh one, up to `AudioRecorder.deviceSelectionAttempts`
(3) times; any other failure is reported at once. Error messages show Core
Audio codes as four-character codes (`AudioErrorCode.text`: `'nope'`, not
1,852,797,029).

## Inputs that start silent

Core Audio could also start an engine whose tap never fired: `isRunning` was
true, the HAL I/O thread ran and the configuration check found the route and
format healthy, yet no buffer arrived. On 2026-12-08 it happened twice in about forty
recordings with Ableton Live holding the Scarlett as the default and the MacBook
Pro Microphone selected; both logs show the same setup as a working recording,
then `recorder: stopped frames=0` and no first-buffer timing (AD-160). The input
unit removes the default route behind it, and the check stays as a safety net:
nothing reports a silent input, so the recorder watches for buffers every 0.25 s. `CaptureStallPolicy`
allows the first buffer 0.5 s on built-in, USB, PCI, FireWire, Thunderbolt,
HDMI, DisplayPort and AVB inputs and 2.5 s on others (Bluetooth, Continuity,
virtual, aggregate, unknown), never less than four 4096-frame tap buffers at the
input's rate, and a running input 1.5 s without a buffer. Past a deadline the
recorder replaces the unit with a fresh one on the same preference, keeping the
samples already captured, and logs `recorder: no audio for …; restarting`. After
two fresh units in a row deliver nothing it reports
`AudioRecorderError.noAudio` ("No audio arrived from …"), which the pipeline
shows like any interruption. A dictation held 1 s or more that still captured no
samples shows the same message instead of ending silently like a short tap.

## Settings changes

The recorder listens to the capturing device itself: its removal
(`kAudioDevicePropertyDeviceIsAlive`), sample rate and input channels. Core Audio
delivers those on the main queue, where the recorder coalesces them for 100 ms
and checks the device's UID, the unit's current device, whether the unit runs,
and its format against the hardware. A healthy input keeps recording. A stopped
unit or a changed rate or channel count gets a fresh unit on the same device,
preserving accumulated samples. A missing or changed input, invalid format or
failed restart reports the specific error. Changes to other devices, including
the system default, never reach a recording.

## Verification

Run the Xcode-built app with `GLYVOX_SELFTEST=microphones`. Set
`GLYVOX_MICROPHONE_TEST_CYCLES=10` for repeated checks. The self-test uses the
system default and each available input, validates the actual hardware route,
simulates a device notification while recording, then stops only its own input
unit and simulates another. It checks that audio callbacks resume on the same
device, no interruption is reported and enough audio remains to include the
earlier capture.
It does not change macOS input/output settings.

To isolate a device, set `GLYVOX_MICROPHONE_TEST_DEVICE` to its name or UID.
`GLYVOX_MICROPHONE_TEST_CHANNEL` selects a one-based input number.
`GLYVOX_MICROPHONE_TEST_REQUIRE_SIGNAL=1` also fails a recording containing
only zeros. `GLYVOX_MICROPHONE_TEST_PREVIEWS=1` checks the picker previews
instead; with the signal requirement, every previewed device must report a level
above zero (a room's noise floor is never exact zero). The self-test never asks
for microphone access: without it, it logs UNVERIFIED and exits. Test a switched
device with a system default whose rate or channel count differs from it. Logs include the channel, frame count and signal peak, never audio.
`AudioRecorderTests` feeds known signals through the production converter at
44.1/48 kHz, checks that every selected discrete input reaches mono, and verifies
that unselected inputs, including loopback, remain excluded. Hardware signal
checks still need a person to speak into the selected microphone.

Read `microphone-test` and `recorder` messages under the `com.ixchen.glyvox`
log subsystem. A sample count alone cannot prove success: the earlier self-test
never installed an interruption handler, so it missed the app's false failures.

On the M4 development Mac, the regression scenarios failed before the fix and
passed in 20 consecutive recordings after it. This does not verify the affected
M5, physical unplugging, or every device's hardware format changes.

On 2026-09-23, the local channel-mapping fix passed 148 core tests with 3 skipped
and no failures. The rebuilt app passed nine real-device checks across Scarlett
Input 2, system-default Input 2 and the built-in microphone. Each checked a
nonzero signal and audio callbacks after engine recovery. Light/dark Settings
renders were inspected. These checks do not replace speaking while holding the
physical dictation shortcut, and this workspace build is not a published update.

## Temporary audio devices

The picker excludes hidden Core Audio devices and temporary `CADefaultDeviceAggregate` bridges created internally by audio engines. These inputs disappear with their owning engine and cannot be saved as a reliable microphone choice. User-created aggregate devices, including audio software inputs, remain available.
