# Microphone recording

The selected input is stored by device UID. A missing selected device must fail
visibly; never substitute a different microphone during a recording.

## Picker previews

Opening the sidebar picker starts level meters for ordinary inputs. Continuity
microphones connect only when selected. This includes System Default when it
resolves to that microphone. An unselected iPhone stays in the list with an idle
meter; switching away stops its preview. Closing the picker or starting dictation
stops all previews, and System Default shares its device's capture. The lock, sleep
and a switch to another user close them at once; they open again when someone is back.

Core Audio reports separate [wired](https://developer.apple.com/documentation/coreaudio/kaudiodevicetransporttypecontinuitycapturewired)
and [wireless](https://developer.apple.com/documentation/coreaudio/kaudiodevicetransporttypecontinuitycapturewireless)
Continuity transport types. Use those metadata values, never a device-name match,
before creating a preview recorder: opening an unselected iPhone can stall the
picker while it connects and show the iPhone microphone UI.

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
which means silence even though permission is granted and buffers arrive.
Do not mix all device channels: on the Scarlett 2i2 4th Gen, for example, inputs
3 and 4 are [computer-audio loopback](https://support.focusrite.com/hc/en-gb/articles/13414231413906-Can-I-Simultaneously-Record-All-4-Inputs-of-My-Scarlett-2i2-4th-Generation).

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

Do not use `AVAudioEngine` here. It always opens the default input first, wraps it
in a `CADefaultDeviceAggregate`, and re-selects that aggregate by itself whenever
the default device reconfigures. With a Bluetooth headset as the default, every
recording on another selected microphone switched the headset to its 16 kHz call
profile and moved the input back to the headset within half a second. The same
default route caused format mismatches after a switch, intermittent `'nope'`
selection failures (AD-158) and silent starts while another audio app held the
default interface (AD-160).

A device that is still settling can still refuse selection with
`kAudioHardwareIllegalOperationError` (`'nope'`). The recorder then discards
that unit and tries a fresh one, up to `AudioRecorder.deviceSelectionAttempts`
(3) times; any other failure is reported at once. Error messages show Core
Audio codes as four-character codes (`AudioErrorCode.text`: `'nope'`, not
1,852,797,029).

## Inputs that start silent

Core Audio can start an input that never delivers a buffer while its route and
format look healthy (AD-160). Nothing reports a silent input, so the recorder
watches for buffers every 0.25 s. `CaptureStallPolicy` allows the first buffer 0.5 s on built-in, USB, PCI, FireWire, Thunderbolt,
HDMI, DisplayPort and AVB inputs and 2.5 s on others (Bluetooth, Continuity,
virtual, aggregate, unknown), never less than four 4096-frame tap buffers at the
input's rate, and a running input 1.5 s without a buffer. The limits are worked out
again for every unit, since a device can change its rate while it records. Past a
deadline the recorder replaces the unit with a fresh one on the same microphone, even
if System Default means another one by now (AD-334), keeping the
samples already captured, and logs `recorder: no audio for …; restarting`. After
two fresh units in a row deliver nothing it reports
`AudioRecorderError.noAudio` ("No audio arrived from …"), which the pipeline
shows like any interruption. A dictation held 1 s or more that still captured no
samples shows the same message instead of ending silently like a short tap.

Audio that goes missing while a recording runs is counted (`CaptureGap`, AD-298),
whether the input resumed by itself, was restarted or was still silent at the stop.
Waiting for the first buffer is not a gap. From 1 s in total, the notice after
delivery says how long the microphone was silent, together with a stop at the limit
if there was one. Such a dictation may miss words, so it is never sent automatically
and never replaces selected text.

An input can also deliver nothing but silence: muted, or not the one the user
speaks into. A dictation without any sound (`AudioActivity.isSilent`) is not
recognized. Like one in which no words were recognized, it is not kept, whatever its
length (AD-435). From 3 s it says why: no sound was heard from that microphone
(AD-266), or no speech was recognized. A shorter one ends quietly, except on a retry and
in guided setup's Try It, which always explain it.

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

An interruption while the destination is still being found cancels the dictation and
says why. After the shortcut was let go the speech is complete, so it is processed as
usual once the destination is known (AD-334).

## Muting other sounds

`behavior.mute-while-dictating` (off by default) mutes the Mac's output while a
dictation records (AD-457). Transcribe's recordings are never muted. `MutingRecorder`
wraps the dictation recorder, so stopping, cancelling and an interruption all restore the
sound, before recognition begins and without waiting for the pipeline. `OutputMuter`
does the work on a queue of its own: the microphone never waits for an output, and a
refused request changes nothing about the recording.

- Only the output's mute changes, never a volume. An output without a mute is left alone.
- An output is written to `muted-outputs.json` before it is muted and crossed out once macOS
  reports it unmuted. If it cannot be written down, it is not muted.
- After a crash the next launch restores it, if it is still muted at the same volume and no
  more than an hour has passed. Otherwise the mute may be the person's own, and it stays.
  The same holds for an output that was disconnected, when it returns.
- What was muted before the recording stays muted. Once the person turns the sound on,
  nothing more is muted in that recording. Another volume alone changes nothing.
- When the output changes during a recording, the new one is muted and the old one restored.
  A headset that reconnects because its microphone opened is muted again.
- The next recording mutes an output only after the last one's restoring was confirmed.

If macOS refuses to restore an output, it is asked again each second, five times, then at the
end of the next recording and at the next launch. While that lasts Glyvox cannot tell who
turned the sound on and may mute it once more.

`OutputMutingTests` covers this with outputs that exist only in memory, also in random
orders. A change to `OutputMuting.swift` or `OutputHardware.swift` runs it with `GLYVOX_LONG_TESTS=1`. Tests, renders
and `--e2e-local` never reach a real output (`test-release.py` checks). Real headsets,
displays and a real crash need a check by hand.

## Random orders

`MicrophoneSequenceTests` runs random orders of disconnecting, reconnecting, new
defaults, rate and channel changes, silent inputs, failed opens, releases, cancels, the
recording limit and sleep through the production recorder and pipeline (AD-334). The
recorder reaches the Mac only through `CaptureSurroundings`, which the tests replace
with fake microphones and a fake clock, so no input is opened. After every step: audio
that arrived is processed or kept, all of it comes from the microphone the recording
began with, missing audio is explained, and the microphone is closed once nothing
records. `MeetingMicrophoneSequenceTests` does the same for Transcribe's recordings,
from the buffers on: what ScreenCaptureKit does when a device leaves is not covered.

A change to `AudioRecorder`, `CaptureStallPolicy`, `CaptureGap` or
`MeetingCaptureSession` runs both with `GLYVOX_LONG_TESTS=1`. Keep the shortest
sequence of each fault as a fixed test.

## Verification

Run the Xcode-built app with `--e2e-local <disposable-dir>` and `GLYVOX_SELFTEST=microphones`. Set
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
log subsystem. `recorder` names an input by its connection and Core Audio number
(`device=bluetooth id=57`), the same in every line until the device is connected
again. Its name is private, since people paste this log into public reports and a
microphone often carries its owner's name (AD-361). A sample count alone cannot prove success: also check interruption
callbacks, resumed capture and the route. The self-test does not cover physical
unplugging or speaking while holding the real shortcut.

## Temporary audio devices

The picker excludes hidden Core Audio devices and temporary `CADefaultDeviceAggregate` bridges created internally by audio engines. These inputs disappear with their owning engine and cannot be saved as a reliable microphone choice. User-created aggregate devices, including audio software inputs, remain available.
