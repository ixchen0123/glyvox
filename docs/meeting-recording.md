# Audio recording in Transcribe

Record Audio on the Transcribe page (named Meetings before 0.18.0) captures app audio and an optional microphone on macOS 15 or
later. It saves an independent recording before offering transcription. Starting
or stopping capture never starts ASR, uploads audio, inserts text or changes
dictation statistics.

## Capture and controls

Transcribe is a dedicated sidebar page below History and above Models / Settings.
Its header contains Import and Record Audio; the menu bar opens the same flow.
The compact setup sheet selects All Apps or one running app and an optional
microphone. Clicking App audio opens a 320-point chooser with 32-point app rows
and 4-point gaps. Its list has an explicit height derived from its content,
capped at seven complete rows, or 248 points. Empty states omit the scroll view;
loading, empty and permission messages resize the popup. Refresh keeps existing
rows visible and retains the selected app, marking it unavailable if it exits.
Browser selection includes all that browser's audio. Glyvox
excludes its own process audio. Microphone capture uses the device and optional
channel selected in the sidebar when recording starts.

`MeetingCaptureSession` uses ScreenCaptureKit `.audio` and `.microphone` outputs
on one serial queue. It registers no screen output and retains no video frames.
Screen & System Audio Recording permission is required; microphone access is
requested only when enabled. A missing selected device or app produces an error.
There is no echo cancellation: use headphones when microphone and speaker audio could feed back. The sheet
asks that people being recorded know about it.

Start closes setup and shows elapsed time plus Receiving/Waiting meters on
Transcribe. Each source reuses the microphone picker's `MicrophoneLevelMeter`,
with ten fixed-height cells. `AudioLevel.meter` applies the same linear RMS × 8
response, clamped to 0...1, once in both microphone and Transcribe capture. The view
adds no gain or logarithmic curve; Receiving/Waiting describes buffer receipt
independently of the level. Leaving the page keeps recording; Transcribe and the menu bar provide
Stop and Save. Starting offers Cancel; finishing shows saving progress.
The saved recording appears immediately with its date, duration and Transcribe
action, before any ASR runs. It remains in the library after restarting the app. Recording work
shares the pipeline busy gate with dictation, media jobs and data cleanup.

Record Audio, Start Recording, Stop and Save, Transcribe and Save Changes use
the shared `SoftButtonStyle(prominent: true)`: blue fill and white type with the
same raised 8-point control shape, pressed well and disabled geometry as
secondary buttons.
The header actions share the 28-point control height.

## Timeline, storage and limits

- Capture normalizes each source to 16 kHz mono PCM using bounded buffers. Input
  presentation timestamps share one clock; late duplicate samples never overwrite
  accepted audio. Gaps remain on the timeline as sparse zero-filled regions.
  Differences too small to be a gap add up, so a track more than 50 ms from its
  timestamps is put back in place (AD-334).
- `MeetingStaging/<UUID>/` holds private raw 16-bit PCM files and session metadata.
  Recovery derives duration from file lengths, without needing a finalized WAV
  header. Directories use 0700 and files 0600 permissions.
- Stop drains callbacks and converter tails, closes the separate source files,
  then writes a 16 kHz, 16-bit stereo WAV in one-second buffers. Both channels
  contain the same microphone-plus-app mix. Each output sample is
  `(microphone + app audio) / N`, where `N` is the number of source files that
  contain samples. Two sources are averaged for headroom; a missing source does
  not halve the surviving source. Gaps and a shorter track contribute silence.
  The source count stays fixed for that recording.
- New captures and recovered drafts use this combined-channel format. It
  supersedes microphone-left/app-audio-right output; previously saved WAVs keep
  their original bytes. Separate source PCM and clocks remain internal to
  capture and recovery. Neither output channel identifies a speaker.
- The draft UUID is the recording ID. Adoption checks for an existing managed
  asset before completing recovery, preventing a duplicate after interruption.
  Staging is removed only after adoption; failed saves remain recoverable.
- Capture stops at two hours. Start requires 2,000,000,000 available bytes when
  capacity is reported; periodic writer checks stop below 256 MiB plus the size of
  the finished WAV, which is written beside the tracks before they are removed. There
  is no whole-recording sample array in capture or WAV finalization.
- Recovery checks for that room before it writes, and a failed attempt removes its
  unfinished WAV, so trying again never fills the disk.
- Fifteen seconds without received audio buffers stops capture; this is not a
  silence detector. Capture more than five seconds behind the host clock also
  stops. Gaps over 0.25 seconds, missing sources and early track endings become
  recording details; interruption may leave an incomplete tail.
- A microphone that delivered no buffers for three seconds or more is told once after the
  recording stops, also after the user's own stop, with the time in the recording from
  which it is missing (`MeetingLoss`, AD-377). Breaks after which it went on are added up
  from one second each; the first five seconds, in which it opens, are not a break.
  When it came and went before it was gone for good, only the last is told; the details
  name every gap.
  Only buffers count, never their level, so a muted or quiet microphone is not a loss.
  When both sources fell silent together, the time of the stop shows it. Nothing is said
  while recording: the microphone could record it.
- App audio that ended early or paused is only written in the recording details, never
  told. Whether macOS keeps delivering buffers while the apps play nothing has not been
  measured; if it does not, every quiet end of a call would be reported as a loss.
- App audio that is nothing but zeros is noted like app audio that never arrived,
  with no level threshold. With All Apps it is noted only when the microphone heard
  nothing either: a conversation in the room has no app audio to miss.
- The other person may be missing from ScreenCaptureKit audio in FaceTime calls and in
  iPhone calls answered on the Mac, All Apps included (AD-379). Other projects report it on
  macOS 27.2.1 and 27.3; a report from June 2026 predates macOS 27 without naming its
  version, and it was not tested here. WhatsApp, Zoom and Google Meet calls were recorded
  normally in the same reports.
- The setup sheet says so while FaceTime or Phone is chosen, or runs with All Apps, and
  Start Recording stays available. With All Apps, one that opens after the recording began is
  told once in the recording window, never spoken, because the microphone could record it.
  Not when FaceTime or Phone already ran at the start: the sheet or the command named both.
  The recording card repeats the first sentence until the stop, and `glyvox record start`
  returns the text as `notice`. Both apps are known by bundle ID (`CallApp`). Call Recording,
  the way to get both sides, is named from macOS 26, where Apple added it.
- When only zeros arrive from FaceTime or Phone, the details say that the other person may be
  missing. The draft remembers that choice, so a recovered recording says the same.
- A microphone that delivered nothing but zeros is noted the same way, unless Include
  Microphone was off. When both are missing, one sentence says so. A system error that
  ends a recording is told as a sentence, with the system's own text last.
- A recording that low disk space ended usually still fits as a finished file, so it says
  only why it stopped and that it is saved. Only a save that fails too asks to recover it.
  When just the name cannot be saved, the message says that the recording is there.

Sleep or capture failure cancels an unfinished start; during capture it stops
and saves. Normal Quit cancels an unfinished start, stops recording
and waits for finalization. After a process interruption, Transcribe lists
individual dated drafts with a Recover Recording action. `scanDrafts` isolates
unreadable session metadata, preserving corrupt files while listing other valid
drafts. A separate recovery issue offers Retry to rescan. Recovery saves the
available audio without creating a transcript. A draft cut off before any audio
arrived has nothing to save: recovering it says so and removes it. Only a draft whose
two track files are both there and hold no byte is removed; one byte, a missing file
or a file that cannot be read keeps it.

On iPhone, Transcribe records the microphone alone through `MicrophoneRecording`
(AD-317), which writes the same draft and saves it with the same recovery code. It
starts with 500,000,000 available bytes. The first write that fails, too little space, a call, Siri
or another app taking the microphone, ten seconds without a buffer and the two-hour
limit all end the recording at once. What reached the disk becomes a normal recording,
is listed and transcribed, and the page says why it stopped. A headset that
disconnects does not end it: the recorder opens the input iOS offers next. When saving
fails, the draft stays. `TranscribeController.recoverInterrupted` tries again at launch and
whenever the app returns to the foreground: it saves each draft, removes empty ones and
lists the result as ready to transcribe. Nothing starts by itself, since a transcription
may be what ended the app. A draft that cannot be read is mentioned once and never deleted.

`MeetingFailure.swift` words each failure by the step it happened in: before a
recording nothing exists, during one everything until then is kept, and after a
failed save the audio waits in Transcribe. The system's own text goes last, and
`MediaError`, which speaks about a chosen file, never shows for a recording.
Dismiss clears such a message. When the list cannot be read, Transcribe says so
with Retry instead of showing an empty list.

A recording that ends without the user stopping it (sleep, a switch to another
user, a capture failure, fifteen seconds without buffers or the two-hour limit) is told once in the
recording window, for five seconds and by VoiceOver: why it stopped, and that
what was recorded is in Transcribe. The message shows in Classic when the
recording window is None. `ScreenPresence` holds it while the Mac or its displays
sleep or the session is locked. A save that fails is told the same way, also after
the user's own stop, and so is a microphone that stopped delivering audio. Any other normal
stop says nothing, and Quit never does. The menu keeps Recording Stopped…
until Transcribe is the page in an active window. The lock alone ends nothing, so a
call goes on behind it; `glyvox record start` is refused while the Mac is locked,
asleep or shows another user (`user_away`). Drafts found at launch
use the same menu item without a message; it promises audio to recover only when one
of them holds some.

## Transcription and deletion

Every saved recording has a Transcribe action for that recording, never for the
most recent capture. It starts at once with Text only, dictation's speech model and
profile, and no refinement (AD-288). `MediaImportSheet` opens instead, with the recording as an
immutable payload, for an upload, a missing or unusable model or when With timestamps
was chosen last; Transcription Options… always opens it. With timestamps takes any
supported local model or Soniox. Telling speakers apart is an experimental feature
there. A cloud upload still requires Upload and Transcribe. Local ASR reads a bounded stereo-to-mono average; SpeakerKit
uses the same downmix for its separate whole-session stage and memory preflight.
See [media transcription](media-transcription.md).

The library includes untranscribed audio, all transcript versions and transcripts
whose audio has been removed. Show in Finder opens the actual managed WAV;
Save Audio exports a byte-preserving copy. Managed data uses the
`~/Library/Application Support/Glyvox/` root, with WAVs in `Recordings/` and
interrupted sessions in `MeetingStaging/`.

Recorded assets ignore dictation retention and remain until explicit audio
removal. Save Audio preserves both WAV channels. Global cleanup is in Settings, with
confirmations naming dictation and Transcribe data; History has no global-delete
action. Text-only cleanup preserves
recordings and interrupted drafts; audio-only, combined cleanup and Reset remove
them. Transcripts follow the existing independent text/audio deletion rules.
Schema v6 adds optional capture details to the recording asset.

## Verification boundary

Core tests exercise synthetic source clocks, gaps, resampling and tails,
interruption recovery, idempotent adoption, two-hour writing and cleanup. App
fixtures inject capture without opening input or output devices. These checks do
not establish actual OS permission behavior, simultaneous microphone/system
capture, drift, device changes or echo quality. Those results and release status
belong in the vault.
