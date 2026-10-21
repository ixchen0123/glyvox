# Glyvox — product goals

Owner: Light. Personal macOS dictation app. This file states what the mature
version must be; read it before changing UI, settings, or prompt handling.

## Goals (from Light, 2026-09-13)

1. **Quality feel.** The interface is well designed and friendly. Minimal HUD,
   no alarming colours, consistent typography, nothing that looks like a debug tool.
2. **Local and remote, independently.** The Transcriber and the LLM each choose
   local or remote on their own; changing one never affects the other.
3. **Convenient, unified setup.** Settings is preset-driven: pick a provider,
   pick a model from a list the endpoint reports, done. Users are never required to
   write a custom prompt to get a good result.
4. **Editable profiles.** Every LLM behaviour (Clean, Concise, Summary, …) is a
   Refinement Profile whose instructions the user can read and edit. The shared
   base system prompt is also editable in Profiles, after a warning about its
   effect on every profile that uses AI refinement.
5. **User-defined profiles.** Users can add, duplicate, and delete their own profiles.
   Each profile can optionally bind a speech model, or follow the app default.
   Language and script preferences remain shared; switching profiles preserves the app default.
6. **Safe to experiment.** One button restores every built-in profile and the shared
   base rules to defaults; a per-profile reset exists too.

Added 2026-09-18:

7. **A matching marketing website.** A minimal Astro site on Cloudflare that
   carries Glyvox's neumorphic identity, in the app window's own neutral material,
   and explains the app's model choices.
   Static setup and decision guides explain offline dictation, local/cloud data
   flow and the source/official build choices. Search metadata, canonical routes
   and discovery files share a build-time validation contract.

Added 2026-09-21:

8. **App updates.** Manual checks and optional automatic downloads, with verified
   updates installed on quit without interrupting dictation.

9. **Microphone choice.** Select an input and save it as the app default, independent
   of the system input. Preserve the choice across restarts and reconnects.

10. **Clear permission setup.** Show permissions for the running copy, refresh
    after changes, and explain recovery from stale grants and duplicate builds.

Added 2026-09-24:

11. **Accessible license and microphone controls.** Keep a translucent sidebar;
    place license settings at its lower left, and show a compact device list with
    a live ten-cell input-level meter beside every microphone option.

12. **First-run setup.** Teach a first-time, non-technical user to dictate by
    doing it: what Glyvox does, where speech is processed, permissions, the
    shortcut and a real first dictation, ending with how to use it in other apps.
    Every step is optional. Remember skipping, allow replay, and preserve
    returning users’ refinement and output settings.

13. **Official-build licensing.** Offer an explicit full-feature trial and Polar
    activation. Keep source builds fully functional and data accessible after expiry.

## Installation experience

The DMG carries Glyvox's visual identity, presents an obvious drag to Applications,
and keeps the installation instructions legible within Finder.

## Status

| Goal | Implemented behavior |
|---|---|
| Navigation | Sidebar order is Home, Profiles, Vocabulary, History, Meetings, then Models and Settings. History contains dictations; Meetings contains recorded meetings and imported media. Global data cleanup belongs to Settings, whose confirmation names both dictation and meeting data. |
| Settings search | Settings's heading has a recessed search field. It searches section names, setting names and full descriptions, with case/diacritic-insensitive terms and exact-name priority. Matches stay in place with recessed highlights; the active match scrolls clear of the header. A result count, previous/next, Command-F, Return/arrow navigation, Escape and clear support keyboard use. Conditional controls become discoverable with prerequisite guidance without changing settings. Typing is debounced; scrolling does no search/index work. |
| App icons | Pure Wave, Carved Wave and Night Wave share Carved Wave's exact bar width, spacing, heights and position. Pure Wave and Carved Wave use dark bars on light tiles; Night Wave uses bright bars on a dark tile. Settings > Appearance offers the three icons independently for light and dark themes. Defaults are Carved Wave in light and Night Wave in dark. The running Dock icon follows the effective app appearance, including Auto system changes, and restores saved choices at launch. The bundled Finder icon is Carved Wave; runtime changes never modify the app bundle. |
| Trigger Delay | Settings > Keyboard shortcuts offers a 0–1000 ms hold threshold, default 0, with direct entry and 50 ms steps. Short presses retain their normal action; a qualified hold starts dictation once. Hold release and Toggle stop remain immediate. Ordinary key events are buffered until the decision; modifier events pass through. Delayed shortcuts require Accessibility. Pending holds cancel on typing another key, chord/setup changes, focus changes and monitor interruption. Menu and automation actions remain immediate. |
| Meeting recording | Meetings owns recording, imports, saved audio, transcript versions and interrupted-draft recovery. Every saved recording remains independently transcribable after restart. The compact Record Meeting sheet selects app audio and optional microphone; its 320-point picker sizes its list to up to seven complete rows and preserves visible choices during refresh. Capture uses the microphone picker's shared linear ten-cell meters. New and recovered WAVs put the same microphone-plus-app mix in both stereo channels; existing files retain their bytes. The flow's primary buttons use the shared blue neumorphic button. Capture records gaps and stops at two hours without cursor insertion. Each library card shows the title, one metadata line, a status dot, a two-line preview and one player row ending in the next step (Transcribe, Resume or Open Transcript); versions, audio export, Finder and deletion sit in its actions menu. New transcripts take the library title (Meeting or Imported Recording) instead of repeating the date. The transcript editor has a fixed header and footer around Summary, Speakers and one Transcript card, and opens without a focused title. See `meeting-recording.md`. |
| Media documents | Meetings imports audio/video of up to two hours. Local speaker identification works with Whisper Large v3, standard and compressed Turbo, both Qwen3-ASR sizes, Cohere Transcribe, SenseVoice, FireRedASR2, Parakeet, Apple Speech and eight Core ML Parakeet/Ultra/Redux/Phonon/Japanese choices, Orukeet, four English-only Distil-Whisper choices and the 69 pinned GGUF choices (including Moonshine, Breeze, Canary, Nemotron, Fun-ASR, GigaAM, Voxtral and Granite), with explicit model setup and language validation. Whisper retains word timing; other local models retain speaker-aligned segment timing. All versions keep editable speakers, original text, resumable stages, subtitle exports and optional summaries. Explicit Soniox remains available. See `media-transcription.md`. |
| Recording limit | Microphone dictation auto-stops and processes at the selected limit, capped at 600 seconds. Settings accepts 10–600 seconds, defaults to 300, and clamps older saved values above the cap. Shorter provider limits still apply. Imported audio retains its provider's input limits. |
| Provider transport | Sensitive provider sessions disable persistent cache, cookies and credential storage, and follow redirects only within the original scheme, host and effective port. Anonymous model downloads retain separate CDN-capable sessions. |
| App context | Read app context defaults to off for new and existing installations without a saved choice. Saved on/off choices are preserved. Enabling it supplies app, nearby and selected text to refinement and permits selected-text editing. Browser metadata retains only HTTP(S) scheme, host and explicit port for new prompts/history; existing history is unchanged. Cursor insertion works independently. |
| 13 | Implemented trial, Keychain license storage, Polar public API activation/validation/deactivation and new-work access checks. Two-Mac and five-Mac products have separate allowed benefits and share a checkout link with plan selection; the live prices and device policies were read back. Debug is restricted to Sandbox and Release to production, with separate license receipts and a dedicated licensed Debug build command; ordinary source builds remain unlocked. Sandbox test-card purchases and issued keys for both plans now pass app activation, restart persistence, 2/5-device limits, rotation, portal deactivation and refund revocation. Actual disconnected restart and disposable-user Keychain denial remain separate acceptance checks. This is not a published paid release; see `licensing.md`. |
| 12 | Implemented optional six-step onboarding: Welcome (an animated hold–speak–release demonstration), Speech (On this Mac recommended by system language, or an online service with the user's key), Permissions (live microphone level for the dictation input and an illustrated Accessibility guide that updates by itself), Shortcut (practice key caps that sink as the real keys are held, named in words, with dictation paused; hold/toggle, recorder, Esc and fn-key conflict guidance), Try It (a scripted sentence, then a free-form repetition; only real pipeline delivery counts) and Ready (use it in a real app, plus menu bar, History, Esc and refinement tips). The step rail reuses the sidebar's sliding well. An explicitly started local download continues through later steps with rail progress and becomes the default only when complete; Try It waits for it. Practice uses the explicitly selected default speech engine, temporarily bypasses saved profile bindings without mutating them, disables refinement and restores normal precedence on exit. Legacy three-step progress migrates; replay after success restarts at Welcome. Unsupported language offers explicit repair; real spoken practice and permission approval remain device-dependent. Ready offers one-click Apple Intelligence refinement when the system reports it available, otherwise a plain reason and Open Models; welcome key caps show full key names. Before the first dictation, Home's hero shows a first-dictation headline instead of zero metrics, and the sidebar footer shows Finish Setup while Home lists setup issues. |
| 1 | Descriptions use a shared 11-point secondary style and concise copy across pages; recovery messages share a row with their actions, and all Home readiness rows have separators. All page content cards share an 18-point continuous corner radius. Glyvox branding throughout the app, CLI and developer tools; the sidebar brand is a compact neumorphic capsule scaled proportionally by 1.4 to about 57 by 28 points in a 30-point branding row, raised by soft shadows alone, without an edge outline, its unfilled face showing the sidebar directly, with five waveform bars and a separated caret carved into it as grooves, without visible lettering; native materials adapt to light/dark and increased contrast, and its accessible name is Glyvox; 180-point expanded sidebar with monochrome symbols and quiet selection. Pages, including onboarding, sit on one rounded content island with 12-point corners, inset 10 points into the opaque window chrome on its top, trailing and bottom edges, without a sidebar divider; in both appearances it uses a gray darker than the chrome and just below the Home hero's surface. The recording HUD remains separate from the window shell. Collapsing keeps an approximately 97-point icon rail derived from the unchanged brand width plus equal 20-point side insets; navigation, microphone and available account icons are centered horizontally without changing their vertical positions. Control + Option is the default hold-to-dictate shortcut; saved shortcuts are preserved. The main window stays 784 points wide, allows vertical resizing from 600 points, and keeps only the close and minimize traffic lights. The native window buttons have 16-point top and leading insets in a 46-point titlebar; in both sidebar states the sidebar toggle sits outside the sidebar in the island's heading row, beside the page title, with its symbol aligned to the content leading inset; its bottom holds the microphone picker above the dictation word count. Page titles use 18-point semibold type; headings and actions have a 32-point row with 16 points above inside the island and 12 points below; the island clips the sticky header and its blur. The 60-point sticky header has an 80-point blur extending 20 points below it, with the heading row and controls fixed in place. The bottom 5 points feather into a visible 1 pt blur, increasing quadratically to 32 pt at the very top; header text and controls remain sharp, with no opacity gradient or tinted plate. The isolated compositor filter is undocumented; unsupported systems fall back to standard material. Reduce Transparency provides a solid fallback. The sidebar toggle has its own space beside the heading in both sidebar states. Every page header shows its name on the left and controls on the right. Page filters and search share a compact style; Profiles actions stay together on the right. Selected sidebar destinations are an opaque recessed well at 2.5-point depth, 34 points high; the microphone is its inverse, a raised 38-point button with a recessed icon socket, sharing the 12-point corners, width and label start, and the selection slides between rows when the page changes. Both appearances use top-left lighting, with shared outer shadows that preserve their direction in live windows and saved renders. Neumorphic accents also extend to the sidebar microphone capsule, per-device level meters, shortcut keycaps, appearance previews, Home summary tracks and the recording HUD; selection cues, shared insets and live waveform contrast are preserved. The microphone button is raised and sinks into a well while pressed. Home summary fills are raised neutral gray pills in inset tracks. Sidebar symbols are 13 points. Native cards, key caps and theme/HUD previews with an edge-to-edge Auto theme split; dark recording pill at bottom centre with Classic / Cube / Sonic / Orbit / Silk / None. Successful delivery starts a 0.5-second fade from the final processing display, before clipboard restoration or history saving; idle never brings back the recording timer, and a new recording cancels an unfinished fade. The capsule fits its enabled timer or current label, with equal six-point outer insets around the waveform well and no reserved status width. Settings, Models and History share 16-point card insets on every side, 32-point minimum heading rows with a 4-point leading text inset, 12-point heading gaps and 28-point section gaps. Page content and section controls use the available width consistently; visible picker edges align with their card insets, and stepped numeric settings accept typing. History prepares each database page off the main actor, isolates timeline updates, and bounds collapsed transcript layout with explicit native clipping to keep text clear of card controls; expansion and version choices survive lazy row eviction. It creates only visible cards as the user scrolls and has a fixed 52-point timeline column with calendar-date day headings such as Sep 25, plus one timestamp and horizontal tick per transcription. Today and Yesterday remain only in the main card column. Selecting a tick jumps to its entry; the active tick follows scrolling, returning to the top restores the first day heading in both columns, and search filters both columns. Pointer clicks clear stale control focus; keyboard and VoiceOver overlay dismissal restore focus to the trigger. Model tables share their columns, selection controls and segmented meters. Both speech tables default to All providers, filter independently of the active model, and cap their scrolling rows at 300 points with fixed headers. They create rows lazily and check installed files off the main actor; short and empty results shrink to fit. Compact rows use model or creator branding and identify cloud hosting providers. Brand icons have 24-point white backgrounds and 6-point continuous rounded corners in both appearances, including transparent artwork. The native menu bar menu groups recording (Start Dictation, Record Meeting), History and Settings first, current microphone/profile/refinement choices and Models second, and app commands last. It has no permanent status header; the recording row carries a display-only shortcut badge and changes to the current processing stage while busy. Recovery and shortcut setup appear only when needed. Models holds role-labeled state, Manage Models and Unload Models only when a managed model is loaded; active dictation disables unloading. Profile speech bindings and refinement opt-out determine the displayed state. Every dynamic title is fitted to a measured 190-point limit, keeping the menu about 270 points wide; tooltips and Home keep full details. Existing settings and data survive the rename. Home always opens with its hero: the four headline metrics use 23-point numbers in one row of equal-width columns above the icon's pressed-in capsule, whose raised neumorphic bars are built from the user's own dictations on a grayscale surface; bars, the hovered bar and the raised caret are all neutral gray, with no brand hue; the card's edge highlight is faint. The hero card is raised with top-left lighting, casting a soft highlight up-left and a shade down-right. Light-mode bars have darker silver faces, and the well is 60 points tall with 24-point minimum horizontal inner insets to bring the waveform closer to its edges. The entrance waits for the first history load, then scales the real bars once without animating their layout height or replacing animated placeholders. Each real bar toggles its delivered text inside the hero, with a persistent neutral highlight and dot; another bar switches records, and Close or Escape dismisses the text. The selectable preview uses History's six-line layout with Show More and full-text Copy. Bars support keyboard and accessibility activation, use saved record IDs, and clear selection when the period changes or the record leaves the overview. Empty-state bars stay decorative. A collapsible readiness card follows, then a locally computed summary (top apps, streak, active days, longest dictation); the hero's empty state doubles as a first-dictation prompt. A setup problem opens the readiness card below the hero rather than displacing it; an installed, idle-unloaded speech model counts as ready ("Loads when you dictate"), and the pipeline summary shows catalogue model names with runtime or host, and refinement provider plus readable model, with raw identifiers on hover; the shortcut hint says Hold or Press to match the selected behavior, and refinement that is off reads as off rather than as a problem. Status dots, refresh buttons, disclosure headers, overlays and API-key rows each use one shared component; buttons use title case and headings sentence case. ⌘, opens Settings and ⌘1–⌘7 switch pages; history and vocabulary rows have context menus. Deleting a model or a history entry asks first, and downloads can be cancelled. Auto, Light and Dark update both the main app and isolated interactive preview windows immediately. Six-step onboarding now teaches speech setup, permissions, the shortcut and a real first dictation; see goal 12. |
| 2 | Done: `Transcriber` / `Refiner` protocols, `EngineFactory`, per-stage config. 92 local model choices (including runtime and compression variants) plus eleven direct cloud APIs: Soniox v5, Groq Turbo, Scribe v2, GPT-Transcribe, Nova-3, AssemblyAI Universal-3.5 Pro and Universal-3.6 Pro batch preview, Cartesia Ink-Whisper, Speechmatics Enhanced, Grok Voice Transcribe 2.0, Mistral Voxtral Mini and Gemini 3.5 Transcribe. OpenRouter is the twelfth cloud speech choice through its dedicated transcription endpoint and live STT model catalog. Cartesia requires an explicit language; new providers use native API contracts and separate Keychain references. Speech and refinement selections are independent; both can use the same OpenRouter Keychain key. See `docs/transcription-apis.md` for roles and evidence. |
| 3 | Cloud speech providers have API-key connection tests and model comparison tables with source links and billing details. Eleven direct-provider file-transcription choices/modes are curated; OpenRouter adds a filtered live STT catalog with documented fallback choices. Its model prices can use audio duration or tokens, so the UI links to current pricing without an unsupported hourly conversion. Cloud meters use documented numeric benchmarks where available and explicitly show Not rated otherwise; local ratings remain relative guidance. Speech and refinement providers now use matching compact section pickers; each provider still shows its own model and settings below. Model choices survive provider switches and reloads. Connection tests check authenticated API access without uploading audio; they do not certify billing or speech permissions. Refinement includes dedicated Cerebras and Groq options with separate Keychain keys, live model discovery, provider-specific reasoning parameters, and migration of the former Groq server preset. OpenRouter refinement adds a model-specific inference-provider picker with remembered routing and optional host fallback; transcription does not support those per-request routing controls. Selected refinement endpoints show reported output speed, latency, uptime, token pricing, context/output limits and precision; missing data is explicit. Provider restrictions survive compatibility retries. Response metadata identifies the served host when available; authenticated live routing and transcription remain unverified. Refinement retains its `/models` picker; local models retain one-click anonymous downloads. Whisper and sherpa archives report received bytes during each file; Whisper includes tokenizer assets in its total. Models and onboarding share fractional percentages, transferred byte counts when available, and indeterminate preparation, verification and extraction stages. Startup shows activity without zero percent; tiny transfers read <0.1%. Measured percentage and fill animate together over 0.2 seconds, stop at the reported value during network pauses, and update directly with Reduce Motion. Codex and Claude Code discover their model lists and per-model thinking levels from the installed CLI; custom model IDs remain available. CLI model and effort choices survive provider switches. First-run onboarding reuses these providers and model presets; see goal 12. |
| 4 | Done: `RefinementProfile` + `ProfileStore`; Profiles is one column. A compact picker in the Profile section heading chooses the profile, followed by a card with Name, Dictation (In Use or Use Profile) and Refine transcript, then a Speech model section with Use App Default or a local/cloud model, followed by Instructions with an optional Task. The shared base system prompt is the last section, with a warning before editing. One menu holds profile actions. The sidebar uses a document-and-pencil symbol. The p14 default prompt distinguishes recognition corrections from literal identifiers and filenames, including in Clean and coding destinations. A code-assembled output-language rule keeps the speaker's languages even with edited base rules, and recent same-app dictations reach the prompt only as names and terms. Refinement output that repeats an earlier dictation or changes the transcript's language is discarded for the raw transcript. Saved profile instructions and base rules remain editable and resettable. |
| 5 | Done: create, rename, duplicate and delete in Profiles. Duplication copies the selected profile, including Verbatim behavior and its optional speech model, without activating it. Existing profiles inherit the app default. Speech bindings survive restart and clear on reset; active bindings drive model loading, preflight, recording limits and Home/menu status. Each recording snapshots its profile, speech model, refinement and output settings through preflight, prewarming and processing; explicit retries use the current profile. Models keeps editing the app default and indicates active overrides. Downloads preserve the default during an active override; default and active bound models are protected from deletion, and bound Apple Speech exposes its shared locale. Built-ins cannot be deleted. The bound speech model row shows the catalogue name with runtime or host. |
| 6 | Done: confirmed per-profile and full resets; the base system prompt editor supports Save, Cancel and Restore defaults. Changes apply only on Save; empty prompts cannot be saved. |
| 7 | Astro marketing site uses the native neutral material with static product content, independent model explanations, pricing and source-build choices, troubleshooting, and a release changelog. A guide hub explains offline setup, local/cloud data flow and source versus official builds. Shared metadata, factual JSON-LD, canonical redirects, sitemap, crawler rules, social previews, release feed and an optional agent directory support discovery. Builds validate generated HTML and discovery files; IndexNow submission is a separate explicit command. Optional PostHog website analytics use consent, explicit production configuration and an event allowlist; the privacy page provides revocation. See `../apps/marketing/SEARCH.md` and `../apps/marketing/ANALYTICS.md`; deployment and analytics verification belong in the vault. |
| 8 | Sparkle checks and verified installation on quit, with local builds for each main push. From 0.1.5, the release gate requires a pinned Apple Development certificate and a stable designated requirement, inspects the packaged DMG, and exercises real certificate-signed and legacy-migration updates. Developer ID/notarization and M5 permission continuity remain unverified; see `docs/updates.md`. |
| 9 | Device pickers in the sidebar, menu bar and Settings save a persistent device UID. Multi-input devices also save an input channel in Settings. Explicit channel mapping preserves microphone audio on discrete-channel interfaces without mixing loopback; unavailable channels fail visibly. Missing devices fail visibly without selecting another input; same-input audio reconfiguration recovers without clearing captured audio. Missing or changed inputs report a specific error; see `docs/microphones.md`. The new bundle ID `com.ixchen.glyvox` imports legacy preferences and credentials. |
| 10 | Live Accessibility/microphone state, running-copy diagnostics, and a separate Debug identity. The ad-hoc release defect is removed from 0.1.5; users migrating from older builds may need to grant access again. Later releases must preserve the approved signing identity. Verification on the affected M5 remains outstanding; see `docs/accessibility.md`. Cursor insertion validates the destination and uses one paste operation for both persisted method settings. The speculative AX text-write path and its setting are removed. Only read-back of the expected text in the original field confirms delivery and permits clipboard restoration. Ignored, delayed or unobservable pastes into a field with a caret keep the transcript on the clipboard and show a recovery notice, with undelivered status and diagnostic in History; read-back tolerates editor-normalized line endings, curly quotes and non-breaking spaces. A paste into a validated caretless editor is recorded as sent unverified (Pasted, unconfirmed) without an error or notice, and the user's clipboard returns after 2 s unless replaced. Newer clipboard content is preserved. Confirmation and restoration wait through cancellation after posting; uncertain pastes are never repeated. Target capture supports system-wide focus and a single alternate selection range, enables missing Electron editor accessibility, and waits for native/web field and caret readiness even when the app is already frontmost. Before recording starts, app switches and initially stale focus settle within one bounded capture window; system editor focus takes precedence over cached application focus. Delivery keeps the captured destination fixed, waits for asynchronous activation, and retries transient final reads. Editors that draw their own text and expose no caret, such as Zed and Warp, are verified by process, focused window and system focus ownership, then pasted; capture stops waiting for their caret after 250 ms of stable focus. Confirmed delivery returns the pipeline to idle before clipboard restoration and history saving, so the next shortcut press records immediately; a newer paste takes over the clipboard an older restore would have replaced. Sixty-two mandatory insertion regressions exercise production capture/insert and context-off pipeline delivery through History; local and release gates require their executed xcresult passes. The read-only running-app check compares loaded executable/core/UI UUIDs and rejects duplicate or stale processes; the Debug insertion fixture checks actual text in a marked external-editor field. From 0.4.2, release preparation checks actual TextEdit and Chrome insertion for both saved preferences, with exact Debug binary hashes; unavailable acceptance is recorded as commit-bound unverified coverage under the user's release policy. Keychain navigation/background reads are silent; selected-key approval is explicit, migration preserves inaccessible current entries, and key editors report write failures. Pending microphone requests cancel with shortcut release. See `docs/keychain-access.md`. |
| 11 | Implemented: the window chrome around the sidebar and page island is one fully opaque neutral color without translucency or desktop blur; the sidebar opens the real License sheet in all builds, showing the self-built edition or official trial/license state without sample account data. The sheet is plain text under the sidebar brand mark, one headline and one sentence, with a single prominent action per state, 440 points wide and as tall as its content. The microphone capsule opens a compact panel of device choices (336 points wide, 32-point rows, 8-point inset), each with a live ten-cell input meter on its right. Decorative descriptions and the separate meter card are removed; permission actions and device errors appear only when needed. Each eligible device is monitored once, System Default shares its device's meter, and previews stop when the overlay closes or any dictation/startup, media, meeting or maintenance operation is busy. Device and channel changes use the same aggregate guard. Wired and wireless Continuity microphones stay disconnected with idle meters unless selected, including when System Default resolves to them; switching away stops their preview. Opening the picker no longer starts an unselected iPhone connection. Device choice remains persistent; the level preview retains no audio. |
| Localization | The app, including its menu bar and app menus, GlyvoxCore messages and permission prompts ship in English and Traditional Chinese (Taiwan), following the macOS language. Built-in profile instructions, prompts and App Shortcut phrases remain English. The marketing site has Traditional Chinese homepage, pricing and guide pages under `/zh-tw/`, plus an app comparison guide. |
| Automation | Start, Stop and Cancel Dictation in Apple Shortcuts, plus an optional executable script output destination. Final text goes through standard input once, with a timeout and no automatic retries. Destination choices are fixed per recording; history keeps delivery status and failures. See `automation.md`. |
| Live preview | Optional on-device Apple Speech preview in the recording HUD, with an independent language and explicit asset installation in Models. The final transcript still uses the selected ASR provider. Bounded preview buffering, provisional-text replacement and cancellation cannot interfere with final transcription. |
| Parakeet | Local Parakeet TDT 0.6B v3 INT8 through the existing sherpa-onnx runtime. Explicit model download; English and 24 other European languages. No Chinese support. See `parakeet.md` for model attribution and validation. |
| Audio history | Opt-in local WAV retention (1, 7 or 30 days, or until deleted). History has All/Recordings filters, play/pause/seek, byte-preserving Save Audio, Show in Finder and recording-only deletion. Independent recordings remain browsable after text-only removal. Retranscription opens a copyable review with the current model/profile, without changing history or inserting elsewhere. Turning retention Off removes saved dictation audio while keeping text. |
| Data cleanup | Settings provides Remove History, Remove Audio Files, Remove History and Audio Files, and Reset App. Native confirmations show scope, counts and estimated storage. Cleanup and journaled retries prepare remaining remote resources before deleting recovery IDs; preparation failure preserves recovery data. Interrupted cleanup retains its fence and skips completed deletion phases. Failed preparation with retained remote IDs offers explicit provider-access repair inside the recovery sheet. One copy owns the shared data directory for its full lifetime, including cleanup/reset; blocked copies cannot read or repair shared JSON. Unavailable data has its own heading and a working Quit action without a false unfinished-history warning; recovery and completion sheets allow quitting, while active cleanup prevents it. Reset removes app setup and managed models, preserves license/trial records and external files, and attempts scoped permission reset with manual Accessibility recovery. See `data-cleanup.md`. |
| Offline cleanup | Apple Intelligence is available in Models → Refinement on supported Macs running macOS 26+. It uses the on-device Foundation Models system model, existing profiles and shared prompts, without keys or a separate server. Readiness is shown before capture; refinement errors preserve the raw transcript. Outputs that copied an earlier dictation or translated Chinese speech into English are prevented by p14 and rejected by the shared fidelity check. |
| Production repairs | Local remediation adds recording prerequisites, session ownership, verified insertion targets, incomplete-response rejection, bounded refinement, audio retry, explicit storage failures, engine leases, persistent downloads, complete history pagination and calendar-day statistics. Known missing permissions, credentials, devices and models block capture before it starts. Core regression tests and render checks pass; public notarization and physical end-to-end acceptance remain separate release requirements. See `production-repairs.md`. Kept recordings no longer block new dictation: up to three recordings or 900 seconds of audio wait for retry, each with its own destination, and cancellation never discards them. An active dictation pins its local speech model and owned warm CLI session against idle expiry. Official-build access checks wait briefly for the launch license read instead of opening the License sheet. |
| Local verification | `pnpm build:app` and `pnpm test:local` use the pinned local Moon tool and shared Xcode mutex; generation accepts installed or existing bundled XcodeGen. The credential-free suite includes onboarding and isolated licensing contracts and rejects known provider-key/credential suites. All build paths restore committed SwiftPM pins, and release preparation verifies native input provenance and the final package graph. Debug E2E reports failed refinement separately from successful raw-text recovery and exits nonzero on verification/report failures. Credential-free Debug E2E fixtures isolate preferences, history, audio and downloaded models. The allowlisted core suite, native behavior/lifecycle fixtures and disposable updater checks support repeated testing. Live and unavailable coverage remain explicit; see `local-e2e.md` and the [2026-09-26 audit](testing/2026-09-26-local-e2e.md). |
| Installer | Implemented locally: a silver capsule installer with the shared outlined wordmark, real app and Applications icons, Retina background, and saved Finder positioning. Packaging verifies the image layout and signed app. The Finder preview uses an existing signed Release build; this change is not yet published. |
| HUD visualizers | Classic is the default scrolling waveform; saved Mini selections migrate to Classic while older Classic selections and timer preferences are retained. Classic, Cube, Sonic, Orbit and Silk share an 82-by-22-point well and a 34-point capsule with six-point outer insets. Cube has rotating silver face plates; Sonic has braided ribbons; Orbit has interlocking silver gyroscope rings; Silk has a folded metallic ribbon. Existing microphone levels drive spatial motion with fast attack and slower release, without another audio input or spectrum claims. The independent timer defaults off, persists on the chosen Left or Right side, and updates previews. Processing labels remain visible with the timer off. Text retains its 12-point exposed-edge inset. Delivery freezes animation before fading; Reduce Motion stops autonomous motion while retaining static level response. Settings shows all five animated synthetic specimens and None in three columns below the setting title, with a shared 0.78 specimen scale and 115.2-by-72-point preview faces, 1.2 times the former spatial specimen and preview face. Preview motion pauses for renders, inactive scenes and Reduce Motion. |
| HUD Disco | Settings > Appearance offers Disco, off by default and saved independently across Classic, Cube, Sonic, Orbit and Silk. It colors only animated artwork with a shared continuous palette: smoothed voice energy controls saturation and color travel, syllable attacks add an accent, and silence settles and holds the palette. Each style retains its geometry and shading. All five previews reflect the switch using synthetic input. None hides the switch without resetting it; search reveals it disabled with prerequisite guidance. Reduce Motion retains static level-driven color without travel, and delivery freezes the exact color envelope and palette together with geometry. |
| HUD diagnostics | Errors and recovery notices expand with animation to show complete wrapping text. Message text is vertically centered; only errors show a centered trailing Copy Message icon. Notices and copied-text confirmations have no copy action or reserved button space, preserving the delivered transcript on the clipboard. Oversized diagnostics scroll within screen bounds. All messages remain readable through the pipeline's earlier idle reset, then fade over 0.5 seconds after a five-second display. New operations cancel old timers; idle and appearance updates never restart expired messages. Error copying preserves the full diagnostic without taking focus. Reduce Motion disables spatial expansion. |
| Speech language | A shared model/runtime policy validates the active profile before capture and transcription, including retry and history review. Models filters language choices without changing saved preferences on model/profile switches. Cohere requires a supported fixed language; SenseVoice applies language changes to its recognizer; Qwen uses upstream language names; Apple displays and validates its fixed locale. Known unsupported combinations such as Parakeet with Mandarin are rejected; unknown custom models remain explicitly unverified. |
| Speech model readiness | Dictation automatically loads the installed local speech model before opening the microphone, sharing any load already in progress. All visible HUD styles show Loading. Cancellation and setup changes prevent stale recording. Speech loading has a 120-second limit; cancellation or timeout frees other model selections while late native work is isolated and cleaned up. The same model cannot reload or have its files deleted until that cleanup finishes. Active transcription remains protected from unloading. Idle unloading defaults to 30 minutes; Models > Memory offers 5, 10, 30 minutes and Never, preserving saved choices. Missing assets still require an explicit download. |
| Processing latency | Preparation and recognition share one request-scoped engine. Refinement prepares one captured refiner during recording or ASR; same-model LM Studio loads are joined, with no completed readiness cache. Confirmed LM Studio also warms the captured prompt prefix with a one-token request; warm output is discarded and failure leaves formal refinement available. Cloud/unmanaged servers skip prefix warmup. Rules, vocabulary and app-context consent stay fixed for the recording. Cancelled or skipped work discards its CLI warm session. ASR duration includes queueing and preparation; refinement duration measures remaining preparation plus requests/retries/failures. Separate stage timings expose setup, load, prefix, request, postprocessing, delivery and history; stop-to-delivery ends at confirmed delivery. Successful provider compatibility negotiations are remembered for five minutes per endpoint/model/credential/options, avoiding a repeated rejected request. |

## Interface consistency

Standing requirement from Light, reaffirmed 2026-09-21:

- Page content cards use 18 pt continuous corners, defined once as
  `Theme.cardRadius`.
- Section cards have equal padding on all four sides: 16 pt, defined once as
  `Theme.cardPadding`. Vertical and horizontal padding must be the same.
- The card owns its outer insets. Settings rows inside it add no vertical padding;
  otherwise the first and last rows make the card look taller than its side insets.
- Settings and Models use `PageSection` and `SettingsCard`, including
  microphone, updates, permissions, refinement and provider settings. New settings
  sections must use these components too.
- Page content fills the width available after the shared 24 pt page inset. Do
  not cap it at a left-aligned width that leaves a second, unexplained right
  margin. Section headings, heading controls and cards end on the same right edge.
  Inside a card, the visible edge of each trailing control ends at its 16 pt inset;
  a fixed-width invisible picker frame must not make the control look indented.
  Settings pickers use the raised `SoftPicker` control for this alignment.
- Buttons, menu buttons, pickers, segmented controls, search fields and text
  inputs share one corner: 8 pt continuous (`SoftControl.radius`), never a
  capsule. Prominent and native primary buttons use the same radius. Switch and
  slider tracks stay round.
  Focused controls never show the system's blue focus ring.
- Numeric settings that have stepper arrows also accept typed values. Use
  `SettingsNumberStepper` to keep keyboard entry, bounds and arrow behavior
  consistent across pages.
- Use one compact provider picker in each stage. Place a refresh action directly
  beside the picker it updates. Do not fill a selector's unused width with
  decorative provider cards or leave a large gap between related controls.
- A description earns space only when it helps the user choose or act. Remove
  text that repeats the selected provider, announces that its model list is
  visible, or explains what a clearly labeled control already does. Preserve
  concise warnings, errors, permission guidance, and material cost or behavior
  differences when they affect a decision.
- Descriptions use `.supportingText()`: 11 pt regular in the native secondary color,
  beneath 13 pt setting titles. Prefer one short phrase; remove redundant copy.
  Keep privacy, cost and recovery guidance explicit, with extended explanations
  in existing details disclosures. Do not shrink editable text or primary content.
- Error notices place the message and action in one horizontal row. Short setup
  errors fit on one line; long diagnostics wrap beside the action. Separate every
  expanded Home readiness row with `RowDivider`, even without a trailing button.
  Separators inside cards are engraved neumorphic grooves, not flat hairlines.
- HUD errors and recovery notices animate from the compact capsule into complete,
  wrapping text centered vertically in the panel. Only errors show Copy Message
  at the far right, centered beside the text. Notices and informational confirmations
  have no copy action or reserved button space, so they cannot overwrite the transcript.
  All errors, recovery
  notices and informational confirmations show for five seconds, then fade over
  0.5 seconds. Preserve the snapshot across an earlier pipeline idle reset; do not
  restart the timer on style changes or let old timers dismiss newer operations.
  Scroll only beyond the screen-bound height and copy the entire diagnostic without
  moving focus. Recording stays click-through; Reduce Motion skips spatial expansion.
  All visible HUD styles show Loading while an installed speech model loads before
  recording. Recovery details remain on Home and in History where applicable.
- Profiles uses one compact picker in its Profile section heading, like the
  provider pickers on Models, instead of a secondary list column. Names carry the
  picker; profile-specific icons add no useful distinction. The Name field commits
  on Return or when focus leaves it, and an empty draft restores the saved name.
- Every page header shows its destination name in 18 pt semibold on the left and its controls on
  the right, centered in a 32 pt row with 16 pt above inside the page island and
  12 pt below. Keep the 60 pt header fixed. Its backdrop blur extends 20 pt beyond
  it for a total of 80 pt, while the heading row and controls stay in place.
  The bottom 5 pt feather into a visible 1 pt blur; increase
  quadratically to 32 pt at the top. Preserve background color instead of fading
  in a tint or opaque material. Keep header controls sharp. Suppress
  hard scroll-edge separators; Reduce Transparency uses a solid fill. Keep the 24 pt
  content inset inside each scroll view so it does not block the underlap. The sidebar toggle occupies its
  own space before the heading in both sidebar states; collapsing does not shift content vertically.
  Search and filter controls share one compact style; Profiles keeps
  its create button and action menu together in the right-side control group.
  The sidebar microphone control is a padded capsule above the footer, without
  a separating line. It opens a compact device list (336 pt wide, 32 pt rows, 8 pt inset, left-aligned with
  the capsule) with a ten-cell live level meter at the
  right of every row, without decorative descriptions or a separate meter card. A bottom-left license button opens the native License sheet;
  it shows the actual distribution and access state, never sample subscription data, as plain text under the sidebar brand mark, with a single prominent action per state. The window
  chrome behind the sidebar and around the page island is one fully opaque
  neutral color, lighter than the island in both appearances, with no
  translucency or desktop blur.
- Pages sit on one rounded content island, including onboarding: 12 pt continuous
  corners, inset 10 pt (the sidebar's content inset) from the window's top,
  trailing and bottom edges, with the sidebar's own inset as its leading gutter.
  In both appearances it stays darker than the chrome and just below the Home
  hero's gray, never white or near-black. A hairline edge replaces the sidebar
  divider. The island clips its page, including the sticky header blur, without
  sampling the chrome. The recording HUD stays outside this shell.
- The expanded sidebar is 180 pt wide. Collapsing leaves an icon rail whose width is the unchanged brand
  width plus 20 pt on each side, about 91 pt total. Center navigation, microphone
  and available account icons horizontally without changing their vertical
  positions, row heights or group spacing. Hide labels and footer text while
  retaining tooltips and accessible names. The toggle stays outside the rail
  in the island's heading row, as when expanded, with its symbol aligned to the page leading inset
  and its center on the heading's centerline. Page content starts below the shared
  sticky page header in both sidebar states.
- Neumorphism covers every page: cards are raised with the Home hero's light and
  shade at half its spread, and buttons, fields, editors, pickers, segmented
  controls, switches, sliders and steppers are raised at a quarter, all lit from
  the top left; the single primary action stays a native prominent button. The
  sidebar brand, wells, meters, keycaps, preview frames, Home tracks and the HUD keep
  their own neumorphic materials; retain clear
  selection, keyboard focus, disabled states and live audio contrast. The brand
  capsule keeps its interior unfilled, with outer shadows excluded from that area.
  Selected sidebar page items are an opaque recessed well at 2.5-point depth,
  34 points high. The microphone button is its inverse, a raised 38-point button
  with a recessed icon socket and chevron, so it never reads as a page; both share
  12-point continuous corners, one width and one label start. One well slides
  between rows on a 0.36-second ease-in-out curve when the page changes. The
  selected icon rests on a flat island that follows the well's rounded shape and
  fills its height like a switch knob, with its light and shade clipped inside the
  well and the symbol carved deep into it; the island follows the well 300 ms later;
  the microphone's raised button holds its symbol in a recessed socket instead. Segmented thumbs and switch
  knobs keep their shading inside their tracks, and History's scroll column never
  clips its cards' light and shade. Light comes
  from the top left in both appearances. Raised faces cast down-right shadows;
  recessed tracks shade their inner top-left edge. Verify live and saved renders.
- History keeps a compact 52-point timeline beside the scrolling transcription
  cards, with a timestamp and horizontal tick for each entry. Clicking a tick
  jumps to its card; scrolling updates the active tick, and the timeline moves
  only when that tick reaches its visible edge, not for every entry. Both columns share day
  grouping and search results, and cards continue to load lazily. Returning the
  cards to the top restores the timeline's first day heading, including when the
  first entry was already active. Prepare and cache labels, day groups, text
  previews and audio availability outside rendering. Scrolling must not regroup
  the history, scan all records or measure hidden full transcripts. Preserve the
  complete text for Copy and expansion. Clip native text drawing and selection to
  the measured text area so they cannot cover expansion or card controls. Verify
  drawing bounds as well as line counts. See `history-performance.md` for evidence.
- Pointer clicks clear stale control focus while clicks inside the active text
  editor preserve editing and selection. Keyboard and VoiceOver dismissal of an
  overlay return focus to its trigger; mouse dismissal leaves no trigger outline.
- One component per concept: `StatusDot` for every ready/attention/off state,
  `RefreshButton` beside any reloadable list, `.settingsDisclosure()` for
  collapsible settings, `OverlayPanel` for floating panels, and the `APIKeyField`
  row plus a Connection row for every provider key. Buttons and menu items use
  title case; section headings use sentence case.
- Section heading rows have a shared 32 pt minimum height, with titles and
  trailing controls vertically centered. Only the title text has a 4 pt leading
  inset for optical alignment. Use shared spacing: 12 pt from a section
  heading to its content, 28 pt between sections, and 12 pt between settings-card
  children. Keep content spacing separate
  from the card's outer padding. Table headers and rows own their equal 16 pt insets
  inside a zero-padding table container.
- Verify both light and dark appearances at the fixed 784-point window width,
  at minimum and taller heights. Inspect every page, including lower sections. Before
  reporting a released fix, inspect the app built from the exact committed sources;
  a correct rendering of uncommitted changes does not prove the DMG contains them.

## Verification rules

The marketing website is a separate surface at `apps/marketing`, with its own
`PRODUCT.md` and design system. It uses the app window's neutral neumorphism (no
hue, light and dark), Home's waveform card as its hero, an illustrative dictation
preview, and a source-build CTA until a binary release exists. Its Moon tasks and
browser verification run independently of the native app.

- Every native UI change is rendered with `--render-window all` and looked at before it is reported.
- Website UI changes are inspected in the browser at desktop and mobile widths.
- Every pipeline change is exercised with `GLYVOX_SELFTEST=<wav>` (Debug builds) and confirmed in the log and history.
- Shortcut backends log their registration. The default Control + Option shortcut and all shortcuts with Trigger Delay use the event tap and require Accessibility; immediate key combinations such as Option + Space use Carbon.

## Non-goals for now

Windows / iOS, App Store distribution (Accessibility rules it out), team features.
