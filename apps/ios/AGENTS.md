# Glyvox for iPhone

The iPhone app (AD-141): speech ▸ optional refinement ▸ text, recorded in the app
or requested from the Glyvox keyboard in any app. It is not a port of the Mac
app: iOS has no cursor insertion, global shortcuts or other apps' audio.

This file is the iOS contract. These root `CLAUDE.md` sections apply here too:
Maintainer environment, Checkouts and branches, Localization (languages, catalog
rules, terminology), Recording and recovery invariants (recording limits),
Speech language compatibility, Local speech output guards, Refinement fidelity,
Secrets, and the Swift 6 rules in Rules. These do not: Local releases, Sparkle,
No usage analytics, hotkeys, cursor insertion and delivery, the HUD, the menu bar,
onboarding steps, and the Mac window and sidebar rules.

Read `PRODUCT.md` before changing behavior and `DESIGN.md` before changing UI.

## Layout and commands

- `project.yml` (XcodeGen) defines `Glyvox` (app), `GlyvoxKeyboard`
  (keyboard extension), `GlyvoxWidgets` (Live Activity and controls) and
  `GlyvoxiOSTests`. `GlyvoxiOS.xcodeproj` is generated and git-ignored;
  `scripts/generate-project.py` uses the root's pinned XcodeGen and restores the
  root `Package.resolved` into it, so both apps build the same pinned graph.
- moon project `ios` (`moon.yml`): `generate`, `build` (simulator), `test`
  (`scripts/test.py`, an available iPhone simulator), `localization`. Root
  scripts: `pnpm build:ios`, `pnpm test:ios`. Xcode tasks share the
  `glyvox-xcode` mutex with the Mac app.
- `Glyvox/` app sources, `Keyboard/`, `Widgets/`, `Shared/` (compiled into
  the targets that list them in `project.yml`), `Tests/`, `Config/` (signing).
- `.github/workflows/ios.yml` builds and tests on the simulator; the Mac CI
  ignores `apps/ios/**`, and `release.py` treats `apps/ios/` like the website.

## Architecture

- `Packages/GlyvoxCore` builds for iOS 26. Mac-only code is in
  `#if os(macOS)`; iOS adds its own `AudioRecorder` (with a standby input and
  a streaming mode that retains nothing) and `MobileDictation`.
- `MobileDictation` (Core, tested on the Mac) is the iOS flow. It keeps the
  macOS pipeline's contracts: prerequisites before the microphone opens,
  speech-language and input-limit checks before inference, best-effort
  refinement with the raw transcript on any error, timeout or fidelity
  rejection, the Chinese script converter, then the dictionary last. Change
  both flows together when those rules change.
- `DictationController` runs recording for the app and the keyboard, the
  keyboard session, the Live Activity and delivery. `TranscribeController` runs
  imports and long recordings through Core's `MediaJobRunner`. Only one of them
  holds the microphone at a time.
- Failure sentences live in `PhoneFailure` (AD-312): what happened, whether the words or
  audio are safe, then Core's `FailureText` reason. Never show a bare
  `localizedDescription`, and read the code before saying that something is kept.
- Provider keys go through `ProviderKeyField`, which wraps Core's `CredentialEditor`
  (AD-351). What is typed belongs to one provider and is dropped when another is shown.
  Tests and screenshots inject a made-up Keychain. Keys are readable after the first unlock
  and stay on this iPhone (`CredentialStore.platformAccessibility`, AD-367): a dictation may
  end behind the lock screen.
- Nothing goes to an online service the person has not agreed to (AD-367). `OnlineService`
  names who receives speech or text, `ServiceConsents` keeps the answers, and
  `EngineFactory(agreed:)` is the last check. A new way to send either goes through the
  factory or asks `EngineFactory.refusal(to:)`. A refusal says why, keeps the recording and
  never changes the choice. Screens that choose a service use `ServiceConsents.asking`.
- Withdrawing also stops work under way (`ServiceConsents.onWithdraw`): speech recognition
  keeps its recording, refinement delivers the words as spoken, and a Transcribe job pauses
  while what the service holds of unfinished transcripts is deleted. New work that sends
  anything joins it.
- `OnlineService.addressProblem` names the server addresses that are never asked about or
  connected to: the iPhone itself, and plain http outside the local network, which iOS would
  let through to any numeric address.
- History reads through `HistoryList`, page by page. A transcript's list row and page show
  `TranscribeController.notice(for:)`, read from the saved document, so a reason outlives
  the app. Missing parts come from Core's `passages` and `gapNotice`, never from copy of
  the phone's own.
- The app has one Live Activity, `LiveActivityController.shared`; a long recording takes
  precedence. It is renewed while Glyvox runs, and a stale one (`Situation.closed`,
  `.interrupted`) never shows a time or an open microphone. Tests pass `FixtureActivities`.
- Work that ends after the app left the screen holds iOS's background time through Core's
  `BackgroundTime`, which always gives it back. The microphone never stays open for it.
- New setups start with Apple Speech (no download) and refinement Off. Saved
  choices are never rewritten.

## Keyboard

- A keyboard extension has no microphone. The app records during a keyboard
  session: `startSession()` opens the input in standby (iOS lets a background
  app record only from a running input) for the user's session length, shows a
  Live Activity, and preloads a local model. Sessions are started in the app,
  from Control Center or with the Action Button (`StartKeyboardSessionIntent`).
- The keyboard never opens other apps (Guideline 4.4.1). `KeyboardModel.nextStep` is the
  one place that says why it cannot dictate and what to do, such as starting a session. It
  dims the microphone key, which still takes a press and looks again.
- Only dictation needs Full Access, to reach the App Group; every other key works without it.
  `123` puts digits and a row of nine marks in the microphone's place, at the same height
  (AD-368). `KeyboardMarks` alone holds each interface language's two rows and the VoiceOver
  names. Which rows appear follows the interface language, the iPhone's languages and the
  field's keyboard type, never the text. While Glyvox records or writes, the microphone page
  stays. A new interface language needs its two rows, and every mark a name in every language
  (`KeyboardMarksTests`).
- `KeyboardBridge` is the only channel: state, one request and one delivery in
  the App Group defaults, Darwin notifications as change signals. A delivery
  is inserted only by the keyboard process that made the request, never in another
  field (`documentIdentifier`), stays at most
  60 seconds and is removed after the receipt. When no receipt arrives within
  `DictationController.receiptTimeout`, the text is copied instead and History
  records it as copied; a confirmed insertion is recorded as inserted.
- Read `documentIdentifier` only through `KeyboardModel.currentField()`: iOS may have none,
  and the Swift property crashes then. The keyboard stays open when the user moves to
  another field of the same app.
- While it records or writes, the app renews the shared state every `busyRenewal` (5 s).
  The keyboard stops waiting after `busyLifetime` (20 s) without one: iOS closed the app.
- The shared state is written in the same step as what it reports, never in a later `Task`: a late
  write can take away the message of a recording that ended meanwhile (AD-382). `MobileDictation.onProcessing`
  says when processing begins. A stop that has to wait goes through `stopSoon`, which ends only the
  recording it was asked for.
- When the keyboard goes away (`KeyboardModel.leave`), its recording is stopped and processed,
  never cancelled: a call or an accident must not cost the words. Its request is gone, so the
  text is copied like any other without a receipt. A request the app has not answered is
  withdrawn, so no recording begins that nobody would stop. A new dictation first settles the
  text that still waits for a receipt.
- Ending the session during a recording stops and processes it too, and the session stays over.
- `DictationController.discardRecording()` is the only way to throw away what is being said
  (AD-371), and only a person's press calls it: Cancel on Home, or the second press of the
  keyboard's Cancel (`KeyboardBridge.Signal.discard`). It does nothing once the recording
  ended, keeps the session and an earlier kept recording, and nothing may say that words
  already sent were taken back. Whatever changes the keyboard's mode takes its question back.

## Recording limit and kept recording

- The countdown and the reason a recording stopped are the Mac's
  `RecordingLimitCountdown` and `RecordingLimitStop` (AD-265). Never add a sound or a
  spoken countdown: the microphone would record it.
- Whatever ends a recording or the keyboard session without the person says so on Home and the
  keyboard (`PhoneFailure.Interruption`, beside `RecordingLimitStop`): why it stopped, after what
  became of the words, and never that they became text unless they did.
- After the text is made the keyboard says first what became of it, then the limit in one
  short sentence (`DictationController.keyboardMessage`). Home keeps the whole reason.
- A dictation that gave no text waits for a retry in `MobileDictation.kept`
  (AD-262): a failed transcription, or at least three seconds of sound without
  words. Its audio stays in memory: never write it to storage or a log.
- No sentence asks to close Glyvox while a recording waits. A failure that needs it is a
  `PhoneFailure.UntilReopened`, which picks its next step when shown, not when it happened.
- One recording waits at a time. Only a retry with a result, a confirmed discard
  or a later recording that itself has to be kept ends it. Starting, cancelling
  or finishing another recording, and a cancelled or failed retry, never do. A
  failure shorter than three seconds does not replace a waiting recording.
- A retry uses the settings of that moment, needs no microphone and delivers
  where a new recording from the same place would. The keyboard makes a new
  `Request` before it posts `.retry`.
- Home's card names the reason and says before the next recording what would
  replace it. The keyboard and the Live Activity mention it only while a session
  runs and nothing is being recorded or processed; discarding it is only on Home.
- New fields in `KeyboardBridge.State` and the activity's `ContentState` are
  optional, so values written by an earlier version still read.

## Times

- Every time of day uses the 24-hour clock through the Mac's `ClockTime`
  (`Sources/App/Views/ClockTime.swift`, compiled into the app), in every language
  and region and whatever iOS's 24-Hour Time setting says (AD-216). Dates keep the
  region's format; elapsed and remaining times use `.timer` or `Duration`. Never
  use `style: .time`, `.hour()` or a time style: `ClockTimeTests` scans the iOS
  sources for them.

## Models

- Offer only models that fit an iPhone: Apple Speech, the Core ML Parakeet
  models, Whisper Large v3 Turbo (626 MB) and small GGUF models (SenseVoice
  Small, Whisper Small and Base), plus cloud providers with the user's key.
  sherpa-onnx has no iOS slice and MLX models are not offered.
- None has been measured on an iPhone: show sizes and languages, never accuracy
  or speed claims, and no "recommended" label until a measured iOS rule exists
  (root First-run setup's evidence rule applies).
- Downloads start only from an explicit action. Model files are excluded from
  iCloud backup.
- Retiring cloud models follow the Mac's rules (AD-349): dates come only from
  Core's `SpeechModelRetirement.all` and `RefinementModelRetirement.all`, Home
  mentions only a model in use that stops working, and nothing is blocked,
  hidden or replaced. `-GlyvoxFailure retiring|switching` shows both kinds.
- The model page and the recording check, which Home shows, both ask Core's
  `EngineSetupFacts.localModel` whether a model's files are there, so they always agree
  (AD-351). Delete a model only through `MobileContainer.deleteModel`.
- `TranscribeModels` decides what Transcribe's menu lists: what can start now and the
  chosen model. Choose a refinement provider through `LLMConfig.selectOnPhone`, which never
  offers localhost and never changes a saved address.

## Verification

- Never record audio in the simulator: it opens the Mac's microphone and raises
  a macOS permission prompt. Recording, keyboard insertion on a device and
  memory use stay unverified until checked on an iPhone.
- Debug-only launch arguments render screens without tapping;
  `DebugLaunch.swift` and `DebugFailure.swift` hold every value.
  `-GlyvoxScreen <name>` opens a screen, `-GlyvoxSampleData` fills it, `-GlyvoxConfirm` shows
  its question, `-GlyvoxScroll <0…1>` opens it that far down, `-GlyvoxKeyboard…` sets what the
  `keyboard` screen shows and `-GlyvoxFailure <case>` shows one failure as people read it. Boot a
  simulator with `xcrun simctl boot`, install, launch with the arguments, and
  capture with `xcrun simctl io <device> screenshot`. Check light and dark,
  each shipped language (`-AppleLanguages`) and a large content size.
- Boot a simulator once per batch: run the tests and take every screenshot in the same
  boot, then shut it down. Each boot writes about 0.5 GB or more to the internal drive
  before the app starts (AD-315).
- Save `simctl io … screenshot` output on the internal drive and copy it afterwards. A path
  on another volume makes the simulator service raise a macOS permission prompt and hang.
- Long recordings go through Core's `MicrophoneRecording` (AD-317). Whatever ends one, what
  reached the disk is saved with the shared `MeetingAudioStore` recovery and the page says
  why it stopped. `TranscribeController.recoverInterrupted` saves unfinished drafts at launch
  and on return to the foreground; it never starts a transcription and never deletes a draft
  that holds a byte or cannot be read. Tests inject the recorder, the permission answer and
  `RecordingDisk`; never fill a real disk.
- Deleting a transcript deletes its recording through `deleteDocumentAndRecording` (AD-320):
  both go or both stay, a recording something else uses stays, and the confirmation says
  which. What an online service holds goes first. While `isDeleting`, nothing may resume,
  transcribe again or play. Recordings without a transcript are listed in Settings and only
  a person deletes them. Keep recordings follows `savedAudioCutoff()`.
- Read, share and copy a transcript's title through `TranscribeController.title(of:)` (AD-380); the
  saved one stays as it is.
- `RecordingPlayer` never plays while the microphone is in use, and whatever opens the
  microphone stops it first. Tests and renders use a silent transport.
- Unit tests keep settings in memory through `PhoneScratch.defaults(in:)` and never record audio. Only
  tests about sharing settings through the system open a file; `test-release.py` lists them.

## Release

- Ships through App Store Connect only. Never create a GitHub Release or a
  `v*` tag for iOS: Sparkle's feed reads the latest GitHub Release. Use
  `ios-v<version>-build.<n>` tags. iOS versions (`MARKETING_VERSION` in
  `project.yml`) are independent of the Mac's.
- Device and TestFlight builds need an Apple Developer team in the git-ignored
  `Config/Local.xcconfig`. Archive with `xcodebuild archive` and
  `-exportArchive`; no fastlane.
- No paywall, purchase or license check: Glyvox is free and open source
  (the 2026-12-17 decision, which replaces the 2026-11-01 deferral).

## Guidance files

Keep this file and `AGENTS.md` byte-for-byte identical, like every guidance pair.
