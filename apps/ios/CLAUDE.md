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
- New setups start with Apple Speech (no download) and refinement Off. Saved
  choices are never rewritten.

## Keyboard

- A keyboard extension has no microphone. The app records during a keyboard
  session: `startSession()` opens the input in standby (iOS lets a background
  app record only from a running input) for the user's session length, shows a
  Live Activity, and preloads a local model. Sessions are started in the app,
  from Control Center or with the Action Button (`StartKeyboardSessionIntent`).
- The keyboard never opens other apps (Guideline 4.4.1): without a session it
  tells the user to start one. Space, delete, return and the globe key work
  without Full Access; dictation needs Full Access to reach the App Group.
- `KeyboardBridge` is the only channel: state, one request and one delivery in
  the App Group defaults, Darwin notifications as change signals. A delivery
  is inserted only by the keyboard process that made the request, stays at most
  60 seconds and is removed after the receipt. When no receipt arrives within
  `DictationController.receiptTimeout`, the text is copied instead and History
  records it as copied; a confirmed insertion is recorded as inserted.
- Leaving the field cancels a recording made for it.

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

## Verification

- Never record audio in the simulator: it opens the Mac's microphone and raises
  a macOS permission prompt. Recording, keyboard insertion on a device and
  memory use stay unverified until checked on an iPhone.
- Debug-only launch arguments render screens without tapping:
  `-GlyvoxScreen home|session|history|history-detail|transcribe|transcript|transcript-playing|transcript-deleting|settings|profiles|vocabulary|vocabulary-exists|speech|refinement|keyboard-setup|onboarding|keyboard`,
  `-GlyvoxConfirm` (the question before a deletion), `-GlyvoxSampleData` and `-GlyvoxKeyboardPhase ready|recording|off`. Boot a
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
- `RecordingPlayer` never plays while the microphone is in use, and whatever opens the
  microphone stops it first. Tests and renders use a silent transport.
- `-GlyvoxFailure <case>` (`DebugFailure`) shows one failure as people read it, and
  `-GlyvoxScroll <0…1>` opens a page that far down.
- Unit tests use disposable defaults suites and never record audio.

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
