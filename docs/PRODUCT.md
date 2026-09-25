# Glyvox — product goals

Owner: Light. Personal macOS dictation app. This file states what the mature
version must be; read it before changing UI, settings, or prompt handling.

## Goals (from Light, 2026-09-13)

1. **Quality feel.** The interface is well designed and friendly. Minimal HUD,
   no alarming colours, consistent typography, nothing that looks like a debug tool.
2. **Local and remote, independently.** The Transcriber and the LLM each choose
   local or remote on their own; changing one never affects the other.
3. **Convenient, unified setup.** Configuration is preset-driven: pick a provider,
   pick a model from a list the endpoint reports, done. Users are never required to
   write a custom prompt to get a good result.
4. **Editable profiles.** Every LLM behaviour (Clean, Concise, Summary, …) is a
   Refinement Profile whose instructions the user can read and edit. The shared
   base system prompt is also editable in Profiles, after a warning about its
   effect on every profile that uses AI refinement.
5. **User-defined profiles.** Users can add, duplicate, and delete their own profiles.
6. **Safe to experiment.** One button restores every built-in profile and the shared
   base rules to defaults; a per-profile reset exists too.

Added 2026-09-21:

7. **App updates.** Signed updates installed on quit without interrupting dictation.
8. **Microphone choice.** Save a specific input as the default across restarts and reconnects.

9. **Clear permission setup.** Show permissions for the running copy, refresh
   after changes, and explain recovery from stale grants and duplicate builds.

Added 2026-09-24:

10. **Accessible account and microphone controls.** Keep a translucent sidebar;
    place account settings at its lower left, and show device choices with a live
    input-level preview in a spacious overlay.

## Installation experience

The DMG carries Glyvox's visual identity, presents an obvious drag to Applications,
and keeps the installation instructions legible within Finder.

## Status

| Goal | State (2026-09-25) |
|---|---|
| 1 | All page content cards share an 18-point continuous corner radius. Glyvox branding throughout the app, CLI and developer tools; the sidebar brand is a compact 51-by-25-point neumorphic capsule in a 30-point row, with an outline-only raised rim, an unfilled interior that exposes the sidebar directly, five raised waveform bars and a separated caret, and the accessible name Glyvox; compact Codex-inspired sidebar with monochrome symbols, quiet selection and a subtle half-point divider, a toggle beside the traffic lights, and a microphone picker above the bottom word count; content begins without an empty title row; native cards, key caps and theme/HUD previews with an edge-to-edge Auto theme split; dark recording pill at bottom centre with Classic / Mini / None. Configuration and Models share equal 16-point card insets, 32-point minimum heading rows with a 4-point leading text inset, 12-point heading gaps and 28-point section gaps; settings rows add no extra vertical inset. The menu bar keeps status labels compact and shows Unload models only when a managed model is loaded; full model details remain in the main window. Control + Option is the default hold-to-dictate shortcut; saved shortcuts are preserved. Existing settings and data survive the rename. Auto, Light and Dark update both the main app and isolated interactive preview windows immediately. Native Close and Minimize buttons have 16-point top and leading insets, with the sidebar toggle aligned to their centers in a 46-point titlebar. Onboarding still missing. |
| 2 | Done: `Transcriber` / `Refiner` protocols, `EngineFactory`, per-stage config. Ten speech engines kept (see `docs/model-atlas.html`); everything else was removed on purpose. |
| 3 | Provider presets, `/models` picker, one-click anonymous model downloads. Codex and Claude Code discover their model lists and per-model thinking levels from the installed CLI; custom model IDs remain available. CLI model and effort choices survive provider switches. First-run onboarding not yet built. Refinement includes dedicated Cerebras and Groq options with separate Keychain keys, live model discovery, provider-specific reasoning parameters, and migration of the former Groq server preset. |
| 4 | Done: `RefinementProfile` + `ProfileStore`; Profiles pairs a compact list with an open editor. The base system prompt is visible above the profile list and editor, with a warning before editing. The list provides the only profile title; the editor starts with Refine transcript, Profile instructions and optional Task. One menu holds profile actions and icon selection. The sidebar uses a document-and-pencil symbol. |
| 5 | Done: create, rename, duplicate and delete in Profiles. Duplication copies the selected profile, including Verbatim behavior, without activating it. Built-ins cannot be deleted. |
| 6 | Done: confirmed per-profile and full resets; the base system prompt editor supports Save, Cancel and Restore defaults. Changes apply only on Save; empty prompts cannot be saved. |
| 7 | Sparkle checks and verified installation on quit, with local builds for each main push. From 0.1.5, the release gate requires a pinned Apple Development certificate and a stable designated requirement, inspects the packaged DMG, and exercises real certificate-signed and legacy-migration updates. Developer ID/notarization and M5 permission continuity remain unverified; see `docs/updates.md`. |
| 8 | Device pickers in the sidebar, menu bar and Configuration save a persistent device UID. Multi-input devices also save an input channel in Configuration. Explicit channel mapping preserves microphone audio on discrete-channel interfaces without mixing loopback; unavailable channels fail visibly. Missing devices fail visibly without selecting another input; same-input audio reconfiguration recovers without clearing captured audio. Missing or changed inputs report a specific error; see `docs/microphones.md`. `com.ixchen.glyvox` imports legacy settings and credentials. |
| 9 | Live Accessibility/microphone state, running-copy diagnostics, and a separate Debug identity. The ad-hoc release defect is removed from 0.1.5; users migrating from older builds may need to grant access again. Later releases must preserve the approved signing identity. Verification on the affected M5 remains outstanding; see `docs/accessibility.md`. Keychain navigation/background reads are silent; selected-key approval is explicit, migration preserves inaccessible current entries, and key editors report write failures. Pending microphone requests cancel with shortcut release. See `docs/keychain-access.md`. |
| 10 | Implemented: macOS frosted sidebar material beneath a darker neutral layer that stays 70% opaque through the upper half and fades to fully opaque at the bottom, with a fully opaque Reduce Transparency fallback, a bottom-left settings button, a centered account/subscription overlay with labeled sample data, and a larger microphone chooser with a live input meter. The level preview retains no audio. |
| Installer | Implemented locally: a silver capsule installer with the shared outlined wordmark, real app and Applications icons, Retina background, and saved Finder positioning. Packaging verifies the image layout and signed app. The Finder preview uses an existing signed Release build; this change is not yet published. |

## Interface consistency

Standing requirement from Light, reaffirmed 2026-09-21:

- Page content cards use 18 pt continuous corners, defined once as
  `Theme.cardRadius`.
- Section cards have equal padding on all four sides: 16 pt, defined once as
  `Theme.cardPadding`. Vertical and horizontal padding must be the same.
- The card owns its outer insets. Settings rows inside it add no vertical padding;
  otherwise the first and last rows make the card look taller than its side insets.
- Configuration and Models use `PageSection` and `SettingsCard`, including
  microphone, updates, permissions, refinement and provider settings. New settings
  sections must use these components too.
- The sidebar uses native blur beneath a darker neutral layer that stays 70%
  opaque through the upper half, then fades to full opacity at the bottom.
  Reduce Transparency makes the entire background fully opaque.
  Sidebar content stays fully opaque. Its microphone capsule opens a device
  overlay with an input meter; its lower-left gear opens centered account settings.
- Section heading rows have a shared 32 pt minimum height, with titles and
  trailing controls vertically centered. Only the title text has a 4 pt leading
  inset for optical alignment. Use shared spacing: 12 pt from a section
  heading to its content, 28 pt between sections, and 12 pt between settings-card
  children. Keep content spacing separate
  from the card's outer padding. Table headers and rows own their equal 16 pt insets
  inside a zero-padding table container.
- Verify both light and dark appearances and scroll through lower sections. Before
  reporting a released fix, inspect the app built from the exact committed sources;
  a correct rendering of uncommitted changes does not prove the DMG contains them.

## Verification rules

- Every UI change is rendered with `--render-window all` and looked at before it is reported.
- Every pipeline change is exercised with `GLYVOX_SELFTEST=<wav>` and confirmed in the log and history.
- Shortcut backends log their registration. The default Control + Option shortcut uses the event tap and requires Accessibility; key combinations such as Option + Space use Carbon.

## Non-goals for now

Windows / iOS, App Store distribution (Accessibility rules it out), team features.
