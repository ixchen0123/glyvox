# Experimental features on macOS

Settings → Experimental features lists optional capabilities that users can
try and leave without losing data. Each switch starts off, also after an
upgrade from a build without that switch. The list of enabled IDs lives in
the app's local defaults. There is no remote configuration, assignment,
telemetry, developer override or additional update request. Removing a
feature or changing its availability requires an app update.

## Active experiments

| Stable ID | Owner and work | Off / opt-in | Review before graduation |
| --- | --- | --- | --- |
| `speaker-identification` | Transcribe maintainer, AD-208 / AD-119 | Timed text without speaker detection / offer a per-recording choice for local and Soniox jobs | Review at each app release. Compare speaker count, missed speech and attribution per speaker across languages, natural long sessions, overlap and brief interruptions. Check manual corrections and exports. Keep experimental while regressions remain. |

Existing experimental **model** badges describe model-specific evidence in Models.
They do not control access to installed models. Permanent user choices such as
Review before pasting stay with their profiles. Permissions, privacy protections,
safe delivery and data recovery must work with every experiment off.

## Development

1. In the Work item record the user benefit, owner, evidence gap, stable ID,
   safe fallback, effects on data and active jobs, and exit criteria. Add the
   row above. Prefer an ordinary setting for a permanent preference.
2. Register a case on `ExperimentalFeature` in
   `Sources/App/App/ExperimentalFeatures.swift`. Supply a localized name and
   a short consequence or limitation in all shipped languages. The Settings
   section, search and persistence use this catalog. Never reuse a retired ID.
3. Read `container.experiments[.caseName]` at the control and when accepting
   work. Sanitize stale inputs. Preserve completed content and define how to
   resume earlier jobs. An opt-in never implies permission to upload, install
   a model or run the action. Use in-memory state for isolated fixtures.
4. Cover both states, upgrades, turning off, stale requests, resume, and
   existing documents in `ExperimentalFeatureTests`. Add feature-specific
   case names to `EXPERIMENT_TESTS` in `scripts/test-local-e2e.py`.
   Check Settings search, VoiceOver names and both appearances.

## Release and retirement

Run `pnpm test:local` and `python3 -B scripts/test-release.py`. CI and both
app release test scopes read the executed XCTest results. Missing, skipped
or failed required cases block the release. Inspect `app-tests.json` beside
the test results. Review each row and record keep, graduate or retire with
evidence in its Work item. Document changes to defaults, the opt-in path and
limitations in release notes and the affected guides when publishing.

On graduation decide the permanent default and migration explicitly. On
retirement preserve access to existing material. Remove the case, conditional
branches, obsolete UI and tests together, retain regression coverage for the
chosen behavior and update the release checks. Unknown saved IDs are inert.
When the last case leaves, remove the empty section and its search fixtures.
