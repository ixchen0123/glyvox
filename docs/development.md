# Development guide

A short map of Glyvox's code and the rules most changes touch. Start with
[CONTRIBUTING.md](../CONTRIBUTING.md) for setup, tests and pull requests. The
complete contract, including every interface measurement, is
[`CLAUDE.md`](../CLAUDE.md); when this guide and that file disagree, that file wins.

## Layout

| Path | Contents |
|---|---|
| `Packages/GlyvoxCore` | Engine-agnostic logic: speech and refinement providers, the dictation pipeline, insertion, history, settings and media. It builds for macOS and iOS; Mac-only code sits in `#if os(macOS)`. Its tests live in its `Tests/`. |
| `Packages/GlyvoxControl` | What the app and the `glyvox` command share: the command and settings catalogs, the socket protocol and the installers. Foundation only. |
| `Sources/CLI` | The `glyvox` command, a thin client of the running app ([cli.md](cli.md)). |
| `Sources/App` | The SwiftUI shell: `App/` (entry point, `AppContainer`, `ModelLifecycle`), `Hotkeys/`, `HUD/` (recording window), `Views/` (one file per page; shared components in `Theme.swift` and `SoftControls.swift`) and `Debug/` (renders and fixtures, compiled only into Debug builds). |
| `Tests/GlyvoxAppTests` | Logic tests for App-only code; they never launch the app. |
| `apps/ios` | The iPhone app, with its own Xcode project and `CLAUDE.md`. |
| `apps/marketing` | The Astro website; read its `PRODUCT.md` and `DESIGN.md` first. |
| `eval/` | Prompt and speech-model evaluations with their datasets and results. |
| `skills/glyvox` | The public agent skill for the `glyvox` command, bundled in the app. |
| `scripts/` | Project generation, release, fixtures and their tests. |
| `docs/` | Product goals, design notes and implementation contracts. |

A dictation flows through `DictationPipeline`: capture, speech recognition
(`Transcriber`), optional refinement (`Refiner`), dictionary post-processing,
then delivery (cursor, clipboard, file or script), and finally history.

## Architectural rules

- **Provider-agnostic engines.** A new speech or refinement engine implements
  `Transcriber` or `Refiner`, gets an `ASRProviderKind` or `LLMProviderKind` case
  and is wired in `EngineFactory`. Never hard-code a provider in the pipeline or
  views. `ASRConfig.engineID` must equal the `id` of the transcriber the factory
  builds (`EngineFactoryTests` checks this). Each cloud provider uses its own
  native API contract; a new refinement wire needs a request-shape test in
  `RefinerWireTests`.
- **Refinement is best-effort.** Any refinement error, timeout, incomplete
  response or fidelity failure must still deliver the raw transcript, except over
  selected text: a failed Edit changes nothing, and a dictation whose context holds a
  selection is copied instead of pasted (AD-261). Keep the
  one-time minimal-body retry after a provider rejects an optional field.
  `DictionaryPostProcessor.apply` runs last, after refinement.
- **Local models never download by themselves.** They load only from the app's
  model folders. A download starts only when someone asks for it, on the Models page,
  in setup, in Transcribe's options or with `glyvox models download`. It goes through
  `ModelDownloader`, which checks every pinned file by size and SHA-256 before it is
  installed. Unpinned models are refused.
- **Secrets stay in the Keychain** (service `com.ixchen.glyvox`), never in
  preferences, files or logs. Passive access never prompts: use
  `Keychain.presence` for badges and `CredentialEditor` for key fields. Provider
  requests go through `ProviderTransport` (no cache, cookies or cross-host
  redirects). Logs carry durations and identifiers, never audio, text or keys.
- **Concurrency.** Every target builds in Swift 6 language mode, so data races
  are compile errors. Keep `@MainActor` on UI-facing classes and `Sendable` on protocol types, and prefer actors, `Mutex`
  and `sending` to locks. Every `@unchecked Sendable` or `nonisolated(unsafe)`
  names the lock or queue that confines its state.
  Tasks share about as many threads as the Mac has cores, and AVFoundation and
  `DispatchQueue.global()` need them too. Code that waits on such a thread for other work can
  stop for good (AD-332): give it a queue of its own through `BlockingWorkQueue`. Tests take
  the shared threads away with `FewThreads`, since a Mac with many cores hides the fault.
- **Sessions own their work.** Each dictation captures its profile, speech
  model, refinement and output settings when recording starts and uses that
  snapshot throughout. Stale asynchronous work must never change a newer session
  or insert text.
- **Any order of events keeps the words.** `PipelineSequenceTests` runs the real
  pipeline through random sequences (presses, cancels, app switches, failures, retries,
  cleanup, quitting) against fakes and checks after every step that the words survive,
  are pasted at most once and in the right place, that the microphone closes, that a
  failure is explained and that no message replaces another before it can be read
  or points to another text. A failure prints its seed and the shortest sequence as Swift
  steps: fix the cause and keep that sequence as a test of its own. The normal run
  uses 160 fixed seeds and `GLYVOX_LONG_TESTS=1` uses 2,000; that long run
  also fails when a kind of step or situation never happened. Set
  `GLYVOX_SEQUENCE_SEEDS=<first>-<last>` for others, with the prefix `TEST_RUNNER_`
  when you start the tests with `xcodebuild`. A new step or outcome in the pipeline
  belongs in `PipelineSequenceWorld`.
  `TranscribeSequenceTests` does the same for recording, importing, the transcription
  queue, summaries, cleanup and restarts: recorded audio is never lost without a word,
  what was deleted stays deleted, no late result replaces an edit, one transcript never
  runs twice, every failure says why, unfinished work can be finished after a crash, and
  no provider keeps audio that no transcript names. Its normal run uses 30 seeds and the
  long one 1,000; a new step or outcome belongs in `TranscribeSequenceWorld`.
  `CleanupSequenceTests` does it for Remove Data and Reset App (`docs/data-cleanup.md`),
  also with 30 and 1,000 seeds; a new step or outcome belongs in `CleanupSequenceWorld`.
  `HotkeySequenceTests` (300 and 20,000 seeds) does it for shortcuts, and
  `ModelSequenceTests` (12 and 500) for downloading, loading and deleting speech models.
- **Setup and practice change only what the user chose.** Practice never writes a setting:
  `AppSettings.recordingRefinement` and `effectiveProfile`, which also says where words go,
  answer differently while it runs. `OnboardingFlow` holds what the setup window's buttons do, and
  `SetupSequenceTests` (80 and 1,000 seeds) presses them in random orders with downloads,
  dictations, commands, cleanup, quitting and crashes in between. After every step the
  refinement, output, profile and speech model are the user's own, in memory and on disk,
  only a delivered dictation completes setup, and guided setup and the main window are never
  both open. A new step belongs in `SetupSequenceWorld`.
- **What people wrote stays.** Text typed on Profiles and Vocabulary lives in
  `EditingDrafts`, which belongs to `Navigation`, until it is saved: leaving the page,
  closing the window or a command never drops it, quitting asks first, and an editor says
  when the saved text changed meanwhile. `ProfileSequenceTests` runs random orders of
  editing, importing lists of words, commands, full disks, damaged and newer files, cleanup, Reset, dictation,
  quitting and crashes through the production stores, drafts and command router. After
  every step the page, the file and an independent record of what was asked for agree, a
  failed save says so, deleted things stay deleted, rules name existing profiles and
  fields of a newer version stay. It counts the steps that really ran and fails when one
  kind never did, and every step has a deadline. The normal run uses 80 seeds and the long
  one 1,000; a new edit, command or outcome belongs in `ProfileSequenceWorld`.
  Changes to a transcript live there too (AD-363). `TranscriptDraftTests` (60 and 1,000
  seeds) types, leaves, saves and deletes while commands and summaries change the same
  transcripts; a new step belongs in `TranscriptDraftWorld`.
  Drafts are not written to disk, so a crash loses what was not saved.
- **Insertion pastes once and verifies.** Both insertion settings paste exactly
  once into the captured field and confirm by reading the text back; never retry
  a posted paste or probe an editor with an Accessibility text write. A receiver
  that cannot confirm keeps the transcript on the clipboard with a recovery
  notice, except the self-drawing editors listed in
  `TextInserter.selfDrawingEditorBundlePrefixes`, the terminals in
  `caretTerminalBundlePrefixes`, xterm.js terminal fields (`isXtermInput`) and the
  hidden input of Google Docs, Slides and Sheets (`googleInput`), which are recorded as sent unverified.
  A web area without a caret, such as the body of a message in Mail, is confirmed only when its
  text gained the words (`bodyReadBack`). `TextDeliveryRegressionTests` covers these paths; keep it passing.
  Read what another app copied only through `ClipboardReader` (AD-447): an app that hangs would
  otherwise stop Glyvox as well. Tests get their clipboard from `TestScratch.clipboard()`.
- **Profiles, not modes.** Refinement behaviors are `RefinementProfile`s in
  `ProfileStore`. Built-ins keep stable IDs and stay resettable. Setup stays
  preset-driven: users never have to write a prompt to get a good result.
- **Debug-only test paths.** Renders, self-tests and `--e2e-local` fixtures
  compile only into Debug builds and use disposable data directories. Without `--e2e-local`
  they stop before any data is opened (`DebugLaunch`; `docs/local-e2e.md`). Views read
  `RenderMode`, never process arguments or environment variables directly.

## Interface conventions

Interface consistency is a product requirement. Read the Interface consistency
section of [PRODUCT.md](PRODUCT.md) before a UI change. The essentials:

- Text uses the `TextStyle` tokens through `.appFont(_:)`, never a fixed
  `.system(size:)`, so Settings > Appearance > Text size scales it. At Larger,
  text wraps rather than truncates in the fixed 784-point window.
- Settings and Models sections use `PageSection` and `SettingsCard`, with 16 pt
  card insets and 18 pt corners from `Theme`. Rows inside a card add no extra
  vertical padding; use the shared spacing tokens.
- Controls come from `SoftControls.swift` and `Theme.swift`: `SoftButtonStyle`, `.primaryButtonStyle()`
  for the one primary action, `SoftPicker`, `SoftSegmentedPicker`,
  `.toggleStyle(.softSwitch)`, `SoftSlider`, `.softField()` and
  `SettingsNumberStepper`. Reuse `StatusDot`, `RefreshButton`, `OverlayPanel`,
  `NoticeRow`, `InlineNotice` and `APIKeyField` instead of page-specific variants.
- Flat is the default interface style: check a change there first, then in Neumorphism
  (`GLYVOX_RENDER_INTERFACE_STYLE=neumorphism`). Neumorphic light always comes from
  the top left in both appearances. Use `SurfaceShadows` for outer shadows.
- Buttons and menu items use title case; section headings use sentence case.
  Keep descriptions to one short phrase that helps a decision.
- Every control has a VoiceOver name and state, section titles are headings,
  and spatial animation has a Reduce Motion branch; see
  [accessibility.md](accessibility.md).

Check light and dark renders of the pages you touched at the 784-point width.
When copy changes, add Larger text and each language it changed in.

## Localization

The app ships the languages in `Config/languages.json` (English, Spanish,
Japanese, Simplified and Traditional Chinese) through the String Catalogs
`Sources/App/Localizable.xcstrings`, `Sources/App/InfoPlist.xcstrings`,
`Sources/App/AppShortcuts.xcstrings` and GlyvoxCore's
`Resources/Localizable.xcstrings`. [localization.md](localization.md) covers the
translation workflow and each language's conventions.

- Write copy as localizable literals: SwiftUI `Text` and `Button` literals,
  `String(localized:)` in the app and `String(localized:, bundle: .module)` in
  GlyvoxCore. Pass runtime text through the `String` or `.verbatim(_:)`
  overloads.
- Write both branches of a ternary as explicit localized values; the compiler
  extracts only the first branch of a `LocalizedStringResource` ternary.
- Native menus resolve SwiftUI keys without the app's locale, so their titles
  and items must be `String(localized:)` values.
- Never localize prompts, identifiers, saved values, model or provider names, or
  key names, and never compare against displayed text. App Shortcut phrases keep
  `${applicationName}` in every language.
- After a Debug build, run `python3 scripts/localization.py sync`, translate the
  new keys into every shipped language, and run `check`. `audit` lists literals that
  bypass localization. `LocalizationCatalogTests` fails on missing, stale or
  placeholder-mismatched entries.

## Prompts

Refinement prompts are assembled by `PromptBuilder`. A prompt change bumps
`PromptBuilder.version` and is scored with `eval/run_correction_eval.py` on
`eval/correction_cases.json`, the held-out `eval/holdout_cases.json` and
`eval/multilingual_cases.json` (and `eval/context_correction_cases.json` for
correction rules), with LM Studio running. Do not ship a prompt that loses a
held-out or multilingual case.

## Further reading

- [PRODUCT.md](PRODUCT.md): product goals, implemented behavior and interface rules
- [local-e2e.md](local-e2e.md): credential-free fixtures and live checks
- [transcription-apis.md](transcription-apis.md) and
  [refinement-providers.md](refinement-providers.md): provider contracts
- [local-speech-models.md](local-speech-models.md): local models, pins and downloads
- [keychain-access.md](keychain-access.md): credential access rules
- [media-transcription.md](media-transcription.md) and
  [meeting-recording.md](meeting-recording.md): importing and recording in Transcribe
- [automation.md](automation.md): Shortcuts and script output
- [updates.md](updates.md): versions, signing and releases
