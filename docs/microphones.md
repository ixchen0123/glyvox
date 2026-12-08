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

`AVAudioEngine` creates its input on the system default device. When the
selected microphone is a different device, the recorder switches the input's
HAL device, but the input keeps the previous device's client format. With a
Scarlett 2i2 (4 channels, 96 kHz) as the default, the 1-channel 48 kHz MacBook
Pro Microphone then failed with "Format mismatch" and "Failed to create tap": its
picker meter stayed empty, a selected recording captured nothing, and an engine
restart raised an uncaught exception. After every switch, and before rebuilding
the tap after a configuration change, the recorder sets the input's client format
to the new hardware's sample rate and channel count (`AudioRecorder.clientFormat`;
formats above two channels use a discrete layout). The route check still leaves
an input already routed to the selected device untouched.

Each new engine also builds its default-device route (a `CADefaultDeviceAggregate`)
on a Core Audio thread. A switch that lands while that route is still settling
fails with `kAudioHardwareIllegalOperationError` (`'nope'`, logged with "listener
was already added"), intermittently (twice on 2026-12-07) with the Scarlett as
the default and the MacBook Pro Microphone selected (AD-158). The recorder then
discards that engine and tries a fresh one, up to
`AudioRecorder.deviceSelectionAttempts` (3) times; any other failure is reported
at once. Error messages show Core Audio codes as four-character codes
(`AudioErrorCode.text`: `'nope'`, not 1,852,797,029).

## Inputs that start silent

Core Audio can also start an engine whose tap never fires: `isRunning` is true,
the HAL I/O thread runs and the configuration check finds the route and format
healthy, yet no buffer arrives. On 2026-12-08 it happened twice in about forty
recordings with Ableton Live holding the Scarlett as the default and the MacBook
Pro Microphone selected; both logs show the same setup as a working recording,
then `recorder: stopped frames=0` and no first-buffer timing (AD-160). Nothing
reports it, so the recorder watches for buffers every 0.25 s. `CaptureStallPolicy`
allows the first buffer 0.5 s on built-in, USB, PCI, FireWire, Thunderbolt,
HDMI, DisplayPort and AVB inputs and 2.5 s on others (Bluetooth, Continuity,
virtual, aggregate, unknown), never less than four 4096-frame tap buffers at the
input's rate, and a running input 1.5 s without a buffer. Past a deadline the
recorder replaces the engine with a fresh one on the same preference, keeping the
samples already captured, and logs `recorder: no audio for …; restarting`. After
two fresh engines in a row deliver nothing it reports
`AudioRecorderError.noAudio` ("No audio arrived from …"), which the pipeline
shows like any interruption. A dictation held 1 s or more that still captured no
samples shows the same message instead of ending silently like a short tap.

## Settings changes

Apple's [AVAudioEngine configuration notification](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/avaudioengineconfigurationchange)
can describe a change to input or output hardware. The notification alone does
not establish that the microphone disconnected. Apple also warns against tearing
down the engine inside its notification callback.

`AudioRecorder` leaves that callback queue and coalesces notifications on the
main queue. It checks the selected device's UID, actual Core Audio route and
current format. A healthy input keeps recording. A stopped engine or changed
format rebuilds the tap and converter for the same input, preserving accumulated
samples. A missing or changed input, invalid format or failed restart reports the
specific error. Private aggregate routes count as the selected input when they
contain that physical device.

## Verification

Run the Xcode-built app with `GLYVOX_SELFTEST=microphones`. Set
`GLYVOX_MICROPHONE_TEST_CYCLES=10` for repeated checks. The self-test uses the
system default and each available input, validates the actual hardware route,
posts a configuration notification while recording, then stops only its own
engine and posts another notification. It checks that audio callbacks resume, no
interruption is reported and enough audio remains to include the earlier capture.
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
