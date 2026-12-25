# App updates

Glyvox embeds Sparkle 2.10.0. The menu bar, application menu, and Settings
page expose **Check for Updates…**. Automatic checks default to once a day while
the app runs. Automatic downloading is opt-in under Settings → Updates;
downloaded updates install when the app quits. Sparkle persists these preferences.

A daily check that finds a newer version opens no window: that window would sit behind the
app in use, and Sparkle would count the check as running until someone closed it.
`updater(_:shouldProceedWithUpdate:updateCheck:)` ends the check instead and
`AppUpdater.reminder` keeps the version until Glyvox quits. The menu then starts with
**Update to X…** and the idle menu-bar icon gets a small dot. Choosing it, or **Check for
Updates…**, looks again, so the newest version installs, and removes the dot until a later
version appears. What `glyvox updates check` finds shows there too, since that check puts
off the daily one. Skipping the version, or a check that finds none, removes the menu item.
With automatic downloads on, the item reads **X Installs on Quit…** once Sparkle has the
update ready, without a dot. The few windows Sparkle would open by itself, such as after
a downloaded update has waited a week, are left to the menu too
(`SPUStandardUserDriverDelegate`).
Never add a system notification or bring a window forward for an update.

Checks are skipped while Glyvox dictates, records, transcribes, summarizes, installs a
model or manages its data; requested restarts wait for that to finish. Meanwhile a sheet
on Sparkle's window names the work, and the menu says **Updates When This Finishes**. Files in
the transcription queue do not hold up a restart: they stop where they are and go on
afterwards. Sparkle counts a
refused or failed check as done and waits a day, so `AppUpdater` makes up for it once:
after ten seconds idle and online, only with automatic checks on. When that fails too, the
next daily check has to do. **Last checked** and `glyvox updates status` give the time the
feed last answered (`updates.lastCheckedAt`), not Sparkle's date. Quitting still
goes through `AppDelegate.applicationShouldTerminate` and `ModelLifecycle.shutdown`.
Renders and self-tests do not start the production updater.

## Feed and signing

`project.yml` is the source of truth for `SUFeedURL`, `SUPublicEDKey`, and Sparkle's
defaults. The configured feed is the `appcast.xml` asset of the latest stable
GitHub release:

https://github.com/ixchen0123/glyvox/releases/latest/download/appcast.xml

It must be accessible without a browser login. The local push hook prepares its assets; the GitHub push workflow publishes them.
The standalone packaging script only prepares files.

Both the feed and update archive require Sparkle Ed25519 signatures. The private
key is in the macOS Keychain under Sparkle's account
`com.ixchen.glyvox.sparkle`. Only the public key is in the repository.
A release Mac whose item has another account name sets `GLYVOX_SPARKLE_ACCOUNT`.
Use Sparkle's `generate_keys --account com.ixchen.glyvox.sparkle -p` to
check the public key. Keep a secure backup using Sparkle's documented key-export
procedure. Never commit or log the private key, and never generate a replacement
key to resolve a missing-key error for an already distributed app.

Sparkle signing is separate from Apple Developer ID signing and notarization.
macOS privacy grants depend on the app’s code-signing designated requirement.
Sparkle’s signatures do not preserve that identity. Releases through 0.1.4 were
ad-hoc signed: each binary had a different hash-based requirement. That was a
release defect, not something a permission refresh could fix.

From 0.28.1, releases are signed with the Developer ID Application certificate
pinned in `scripts/release-signing.json` and notarized by Apple (see
[Signing and notarization](#signing-and-notarization)). Releases 0.1.5 through
0.28.0 used an Apple Development certificate and were not notarized; 0.28.1, since
withdrawn, used the Developer ID of another team. The Developer ID certificate
expires on January 18, 2028; packaging stops when fewer than 30
days remain. A renewed Developer ID certificate of the same team satisfies the
same designated requirement, so only `certificateSHA1` changes; verify that before
changing the policy. Never replace it automatically or fall back to ad-hoc.
Debug builds use a separate `com.ixchen.glyvox.debug` identity and the
name **Glyvox Debug**. Builds from source sign ad-hoc unless the git-ignored
`Config/Local.xcconfig` names a team (see `Config/Local.xcconfig.example`);
`scripts/generate-project.py` creates it for the team in
`scripts/development-signing.json` on a Mac that holds that certificate; it is a
different team from the release one. Release builds ignore it and pass the pinned identity,
team and Hardened Runtime explicitly. `Config/Signing.xcconfig` enables Hardened
Runtime for every team-signed build and leaves it off for team-less ad-hoc builds:
library validation would otherwise refuse their own frameworks, which carry no
Team ID. Those builds are development-only; `scripts/verify-adhoc-launch.py`
launches one from a disposable clone. Its negative control re-signs a copy with
Hardened Runtime and requires dyld to refuse it wherever the host enforces
library validation, as measured first by a tiny ad-hoc + Hardened Runtime probe
that links an ad-hoc dylib. Hosted CI VMs that do not enforce it (the probe
launches) record the control as not applicable in `negative-control.json`; a probe
that disagrees with the re-signed app fails in either direction, and
`--require-library-validation` turns a non-enforcing host into a failure. They do
not install public Sparkle releases. See [Accessibility access](accessibility.md)
for migration and recovery steps when System Settings shows an enabled switch
but the running app is untrusted.

Release preparation also requires actual insertion into disposable TextEdit and
Chrome fields from the committed Debug build, with both saved insertion
preferences. Missing, failed or stale binary evidence blocks packaging unless
`--unverified-live-insertion` records the reason; publication requires the
commit-bound summary in `release.json`. See [local verification](local-e2e.md)
for the fixture and evidence paths.

## Homebrew tap

[`ixchen0123/homebrew-tap`](https://github.com/ixchen0123/homebrew-tap) installs the
published DMG with `brew install --cask ixchen0123/tap/glyvox` and links the bundled
`glyvox` command. Its own workflow checks GitHub Releases every six hours, installs
a new version on a hosted Mac, verifies the pinned team, notarization and command,
and only then commits the new version and SHA-256. Releases need no extra step and
no shared credential; run its **Update cask** workflow to publish sooner. It relies on
the tag `v<version>-build.<build>`, the asset `Glyvox-<version>-<build>-arm64.dmg`
and the release team: change the tap in the same task when any of them changes.

## Version policy

Choose the display version from the product changes before preparing a release.
While Glyvox is below 1.0:

- Increment the minor version and reset the patch for substantial new features,
  broad UI or workflow redesigns, or deliberately incompatible behavior.
  The provider, recovery and interface overhaul is **0.2.0**, following 0.1.9.
  Apple Intelligence, saved audio, live transcription preview and dictation
  automation form feature release **0.3.0**.
  Guided onboarding and official-build licensing form **0.4.0**.
  The `glyvox` command, its agent skill and the transcription queue form **0.33.0**.
- Increment the patch for focused fixes and small refinements within that feature
  set, such as 0.2.0 to 0.2.1.
- Keep the display version only for rebuilds or packaging-only revisions with the
  same product changes. A larger build number never substitutes for a feature
  release's minor-version bump.

`project.yml` owns `CFBundleShortVersionString`; run XcodeGen after changing it
and commit the regenerated `Sources/App/Info.plist`. `CFBundleVersion` remains
the increasing full Git commit count used by Sparkle. Version 1.0 is a separate
product-readiness milestone. Version numbers do not change the signing and
distribution requirements below.

## Experimental features

Follow [the experiment checklist](feature-flags.md) before releasing the Mac app.
Both test scopes and CI check the executed App test identifiers, including local
opt-in and the speaker import and resume cases. Review the `experiments` list
in `app-tests.json` and record each experiment’s release decision.

## Automatic releases from this Mac

The project-local [`push-and-release` skill](../.agents/skills/push-and-release/SKILL.md)
coordinates an authorized release through these scripts. It adds the test-and-repair
loop, E2E verification of committed sources before pushing, and verification of the
published DMG and live update feed. Saying "push and release" invokes this skill
and authorizes execution through publication without another approval request or
verification blocker, unless the user explicitly specifies one. Record unavailable
checks and their reasons, complete the release, then notify the user. Fix actionable
failures and continue; never describe unverified or failed checks as passed.
Creating or editing the skill alone does not publish an app.

Run once after cloning on the release Mac:

```sh
moon run glyvox:prepare
moon run glyvox:release-setup
```

The second command installs `.git/hooks/pre-push`. It refuses to overwrite an unrelated hook. It does
not change global Git configuration. Requirements: macOS, Xcode, Python 3.12+,
`uv`, `gh auth login`, the pinned Developer ID and Apple Development certificates
with their private keys, the notarization login described under
[Signing and notarization](#signing-and-notarization), and the existing Sparkle
signing key. Public certificate fingerprints are committed;
private keys stay in Keychain. Release preparation uses only the pinned XcodeGen
2.46.0: a copy on PATH counts only when its whole extracted tree and version match
the pin (`XCODEGEN_TREE_SHA256`), otherwise the archive downloads into `dist/tools`
with its pinned SHA-256. A non-pinned `dist/tools/xcodegen` is refused, never used.

Then commit and push normally:

```sh
git add <the files to release>
TZ=UTC git commit -m "feat: describe the change"
git push origin main
```

The hook refuses new commits dated outside UTC when their committer is the clone's
`git config user.email`; an outside contributor's commits keep their dates. On a
release Mac whose Sparkle key has another Keychain account name, export
`GLYVOX_SPARKLE_ACCOUNT` first; preparation looks the item up before building.

Every push to `origin/main` that can change the app performs the steps below.
The hook compares the pushed commit with the commit of the latest published
release (its `release.json`). When every changed path is the website
(`apps/marketing/`), the iPhone app (`apps/ios/`) or Markdown guidance (root `*.md` files and `docs/`), or a
`pnpm-lock.yaml` change that leaves its root importer (moon, the only package the
app's tooling installs) unchanged, nothing in the Mac app can differ, so the hook
prints that and lets the push through without building, and the publish workflow
finds no draft and stops without failing.
Deploy the website separately (`pnpm --dir apps/marketing run deploy`). A released
commit that is not an ancestor of the push counts as an app change.
`GLYVOX_RELEASE_FORCE=1 git push origin main` releases regardless.

`python3 scripts/release.py rehearse <commit>` runs these steps for any local commit,
except that it skips Apple's notary service, the public distribution gate and GitHub.
It writes to `dist/rehearsal-<tag>` and produces no `release.json`, so its DMG cannot be
published. `rehearsal.json` holds what `release.json` would, without the notarization
record, and passes the same check.

For an app release, the hook performs these steps:

1. Export the exact pushed commit to ignored `dist/release-source`. Uncommitted
   app and website changes cannot enter the DMG.
2. Run release-gate, cross-identity Keychain fixture, and core tests (in parallel test clones, with the
   full-length tests on). Run the classes that have a shorter version once more without
   that switch, from the same products: GitHub runs the short version, whose own checks
   would otherwise fail only after the push. `test-local-e2e.py` finds those classes in the
   sources; `release.json` lists them with their counts under `shortTests`. Run every
   native check of `verify-native-checks.py` against the Debug app those tests built, about six
   minutes in both test scopes: they use no keys, stay off the screen and make no sound. One that
   fails or does not finish stops the release and is named, with its log in
   `native-check-<name>.log`; `release.json` lists them under `nativeChecks`. Then build an optimized Apple Silicon app
   with the pinned Developer ID. Sign its nested code again, deepest first. Verify its bundle ID, team, certificate, default
   designated requirement, validity, and absence of debugger entitlements or a
   device provisioning profile. Exercise real Sparkle installs with both a
   certificate-signed source and a legacy ad-hoc source. Xcode keeps
   one reusable DerivedData tree for that snapshot; no build tree is placed in Git.
   The built Release app itself is temporary: it is unregistered from Launch
   Services as soon as it is built and deleted after packaging. It shares the
   installed app's bundle ID, so a copy opened from DerivedData and replaced by the
   next release could no longer update itself.
   The Release build maps source and build folders out of `__FILE__` in every C and
   C++ target, packages included. Before signing, `strip -S` removes the linker's debug
   map from the app, the `glyvox` command and `GlyvoxCore`. Function names stay, so
   crash reports read as before; line numbers come from
   `dist/releases/<tag>/Glyvox-<version>-<build>-dSYMs.zip`, which is kept for the
   newest three releases and never published. The appcast and the DMG are written in UTC
   (HFS+ stores a volume's creation date in local time). `scripts/reproducible.py check`
   stops the release when the committed sources, the signed app, the DMG and its
   contents, `appcast.xml`, `release.json` or the release notes contain a user's folder,
   an external volume or a date with a UTC offset. Swift cannot map `#filePath`: use
   `#fileID` in shipping code.
3. Use the complete Git commit count as the increasing `CFBundleVersion`.
   The display version comes from `project.yml`. For example, version `0.1.1`,
   build `3` produces tag `v0.1.1-build.3`. Each push gets a distinct build without
   a generated build-number commit. Choose the display version using the version
   policy above before preparing the release.
4. Notarize and staple the app, create the DMG, mount it read-only, and verify the
   bundled app’s signing identity again. Sign the DMG, notarize and staple it, and
   run the public distribution gate. Sign the archive and `appcast.xml` with Sparkle, and attach a
   SHA-256 manifest identifying the source commit and Apple signing identity.
   From 0.26.0 the release also carries `Glyvox.dmg`, a byte-identical copy of
   the versioned DMG, so
   https://github.com/ixchen0123/glyvox/releases/latest/download/Glyvox.dmg
   always downloads the current app. The manifest lists its SHA-256, which must
   equal the versioned DMG's; the appcast still points at the versioned DMG.
   Upload them to a draft, download them, check every checksum and inspect the
   downloaded DMG before allowing the push to continue.
5. After Git accepts the push, `.github/workflows/release.yml` verifies the draft
   against the pushed SHA, binds its tag to that SHA, and publishes it as latest.
   The signing key stays in this Mac's Keychain; GitHub performs no macOS build.

Ad-hoc releases are rejected even by the standalone packager. Certificate, team,
bundle ID or designated-requirement changes block publication. GitHub verifies
the signing metadata against the committed policy and the downloaded asset
hashes; the local Mac performs the actual code-signature checks.
The DMG contains Glyvox and an Applications shortcut. It requires
Apple Silicon and macOS 15 or later. Local models remain separate downloads.
Build logs and artifacts are under `dist/releases/<tag>/`.
Xcode resolves public dependencies with its `netrc` authorization provider so
package downloads do not request Keychain access. Root `Package.resolved` is the
reviewed graph. Project generation restores it, builds prohibit automatic version
changes, and preparation compares/copies the final resolution into the release
evidence. A missing or drifted lock fails rather than resolving newer versions.

Native speech input versions and archive hashes are committed in
`Packages/SherpaOnnxKit/native-inputs.json`. Preparation verifies each archive
before unpacking and publishes a complete derived tree only after successful
repackaging. Before linking Vendor into an exported commit, release preparation
runs that commit’s `scripts/native_inputs.py verify --vendor <path>` against
input identities, recipe and all derived files. A missing, stale or changed tree
requires rerunning `moon run glyvox:prepare`; signing cannot substitute for
input verification.

If a release request excludes API-key and credential tests, select that scope
explicitly for both preparation and the push hook:

```sh
python3 scripts/release.py prepare HEAD --test-scope credential-free
GLYVOX_RELEASE_TEST_SCOPE=credential-free git push origin main
```

This scope uses the committed local test allowlist and a minimal test environment;
it omits cloud/credential tests and the cross-identity login-Keychain fixture.
`release.json` records those exclusions. The default remains the
full suite. An unknown scope fails, and a credential-free draft cannot be reused
as evidence of full verification. The official distribution flag, pinned identity,
Hardened Runtime, both actual updater installations, packaging and downloaded
asset validation run in either scope. Updater fixtures use `--ephemeral-key` so
they do not read the production Sparkle key; the final release archive and feed
still use the existing production signing key.

When live native/browser insertion acceptance cannot be completed, apply the
user's release policy without requesting another confirmation:

```sh
python3 scripts/release.py prepare HEAD --unverified-live-insertion "Describe the missing check and reason"
GLYVOX_UNVERIFIED_LIVE_INSERTION="Describe the missing check and reason" git push origin main
```

Combine these options with the selected test scope. The verifier still runs and
retains its original failure report. `release.json` records `liveInsertion.status`
as `unverified`, the exact commit, reason and `report-unverified-after-release`
policy, and the release's vault record reports the gap. Publication accepts this explicit record;
it does not count it as passed acceptance. Successful live evidence remains passed
even when this option is supplied. Signing and artifact identity checks still run.

`--insertion-matrix` (or `GLYVOX_INSERTION_MATRIX=1`) additionally runs the
optional live matrix in `scripts/verify-insertion-matrix.py` against the candidate
Debug build before the mandatory gate. Its TextEdit and Chrome cases are written
into `insertion-e2e/`, where the unchanged four-case gate validates them; cases for
other installed editors only add `insertionMatrix` to `release.json`, with the evidence
folder relative to the release's own. An incomplete or failed matrix never stops
preparation by itself.
It needs the operator at the Mac to focus each prepared field; see
[Local feature verification](local-e2e.md#live-insertion-matrix).

A failed push leaves a draft, never a public release. Retrying reuses verified
assets. A failed build blocks the push. The publisher refuses to publish a stale
commit after main moves. Feature branch and tag pushes do not build releases.
The hook applies to this clone; install it on each release Mac. Web merges and
pushes from a machine without the hook fail publication with a missing-draft
message, because no local Mac has built their DMG.

To recover after a push or workflow failure:

```sh
moon run glyvox:release-prepare  # prepare HEAD's draft if needed
moon run glyvox:release-publish  # only publishes if HEAD is current remote main
```

This workflow uploads a complete feed for the current Apple Silicon release.
Never edit the XML after signing. Other architectures or separate release
channels will need separate compatible feed entries before they are supported.

## Release notes

The release notes come from the website changelog (AD-222). The English entry
for the version in `apps/marketing/src/data/changelog.ts` is the one source:
`scripts/release_notes.py` renders it as the GitHub release notes and as the
appcast item's embedded description, which Sparkle shows before an update.

- Give the entry a title and every change a `kind`: `new`, `improved` or
  `fixed`. The notes group changes under New, Improved and Fixed and leave out
  empty groups. Translate the entry in the four other changelogs as usual.
- Thank outside contributors under `thanks` (name, GitHub login, what they
  did as a phrase after "for", and `pr` when there is one), with each
  language's words in its `thanks` list. The release finds contributors in the
  commits since the previous release: authors other than the maintainer,
  merged pull requests, and `Contributed-by: Name <login>` trailers. When you
  rewrite someone's pull request, add that trailer to the commit;
  `Co-Authored-By` trailers of coding agents are not contributors.
- `release.py prepare` builds the notes before anything else and stops when
  the version has no entry, a change has no kind, or a detected contributor
  has no thanks item. Preview them with
  `python3 scripts/release_notes.py <version> --previous <tag> --tag HEAD`
  (add `--html` for the appcast fragment).
- Public notes end with how to install, the system requirements, Apple
  notarization and a link comparing the previous tag. Test scope, acceptance
  gaps, the insertion matrix and the build commit stay in `release.json` and
  the vault, never in the notes.
- `package-update.py --release-notes` places the HTML fragment beside the DMG
  for `generate_appcast --embed-release-notes`, so the feed signature covers it,
  and checks the signed feed embeds it. Every value is HTML-escaped; a DOCTYPE,
  `html`, `body` or `script` tag is refused.
- `generate_appcast` keeps an unpacked copy of every build it lists in
  `~/Library/Caches/Sparkle_generate_appcast`. After the feed is verified,
  `appcast_cache.py` removes Glyvox's own copies except the newest three builds, and
  those of finished updater tests. Other apps' copies are never touched. Run it alone
  to list what would go.

## App identity migration

The bundle identifier is `com.ixchen.glyvox`. On first launch, existing
`com.lightiichen.transcribar` preferences are imported once without overwriting
values already stored under the new identifier. API credentials are copied into
the new Keychain service when first used. Explicitly deleting a credential removes
both copies. Models, profiles, dictionaries and history live in
`~/Library/Application Support/Glyvox/`.

macOS treats the new identifier as a different app for Microphone and
Accessibility permission. Grant those permissions again when requested.

## Verify the integration

```sh
python3 scripts/verify-updater.py --sparkle /path/to/Sparkle-2.10.0
```

This compiles the production updater into a disposable app with its own settings
domain. It verifies preference persistence, dictation guards, deferred restart
and cancellation, acceptance of signed feeds, and rejection of altered feeds and
downloads. It installs a certificate-signed update on quit using Sparkle’s real
helper, verifies that the installed app still satisfies the old designated
requirement, and launches it. Add `--legacy-source` to verify that an old ad-hoc
app can install the new certificate-signed release. This migration changes the
old identity and cannot transfer its permissions. A local HTTP server supplies test fixtures;
the production feed requires HTTPS. Glyvox's settings, history, models, and
installed app are not modified by this test.

Signing compatibility and a successful fixture installation do not establish
that a user’s Accessibility or Microphone grant survived on another Mac. To check
one, grant the release once, install a later update, and test the physical
shortcut, capture, and insertion. See [Accessibility access](accessibility.md) for migration recovery.

References: [Sparkle setup](https://sparkle-project.org/documentation/),
[publishing updates](https://sparkle-project.org/documentation/publishing/),
[update preferences](https://sparkle-project.org/documentation/customization/).

## Installer presentation

`package-update.py` builds the designed Finder disk image through
`scripts/build-dmg.py` before signing the Sparkle feed. The builder uses
[dmgbuild](https://dmgbuild.readthedocs.io/en/v1.6.7/settings.html) 1.6.7;
`uv run --locked` pins its dependencies with `scripts/build-dmg.py.lock`.
No Finder automation or Accessibility permission is needed to package it.

The silver capsule background is generated from code by
`scripts/render-dmg-background.swift`, using the shared outlined wordmark.
`scripts/dmg-layout.json` owns the window and icon coordinates. The TIFF contains
1x and 2x representations. Its bottom bleed accommodates Finder's path and status
bars when the user's preferences override the saved visibility flags.

To inspect artwork or build a local installer from an existing signed Release app:

```sh
swift scripts/render-dmg-background.swift dist/dmg-artwork
uv run --locked scripts/build-dmg.py --app /path/to/glyvox.app --output dist/Glyvox-Preview.dmg
```

The output path must be new. Packaging verifies the disk image, its embedded
background and icon positions, the Applications link, and the app's strict code
signature against the input identity before making the output available. Do not
set FinderInfo on the signed app to hide its extension; this breaks strict code
signature validation. Finder already displays the app's localized name.

Open the actual DMG in Finder and inspect the full window before releasing a
layout change. Background renders alone do not prove icon alignment or visible
instructions. A preview built from an existing app validates packaging, not a new
app release. See [installer design](installer/DESIGN.md).

## Production readiness gates

Before packaging a new release, `release.py` runs `scripts/verify-prompt.py` against
its exported, committed sources. The evidence in `eval/results/prompt-validation.json`
must bind three-run correction, holdout, multilingual and context-correction
evaluations to the current prompt version, base rules, assembly sources and datasets. Every
context-correction run must pass, including preservation of valid words and literal
identifiers, commands and filenames. Each case must match or improve
its recorded baseline. A higher total cannot conceal a regressed case. Rebuild the
CLI and rerun `eval/run_correction_eval.py` after changing any bound source.

`release_signing.inspect_app` also requires the Hardened Runtime flag on the actual
signed artifact. A matching certificate alone is insufficient.

### Signing and notarization

`scripts/notarization.py` prepares an app for Apple's notary service.

- **Signing.** Xcode signs the app and embedded frameworks but leaves the helpers
  inside Sparkle (Autoupdate, Updater.app and two XPC services) ad-hoc signed,
  which Apple rejects. `sign_app` signs every nested program, then the app, with
  the pinned Developer ID, Hardened Runtime and a secure timestamp, keeping each
  one's identifier and entitlements. `inspect_code` verifies all of them. The
  bundled `glyvox` command is the exception: Xcode adds an application identifier
  to it, which `sign_app` drops and `inspect_command` refuses.
- **Order.** The app is notarized and stapled before the DMG is built. The DMG is
  then signed, notarized and stapled. Stapling changes the DMG's bytes, so it comes
  before Sparkle signs the feed and before any SHA-256 is recorded.
- **Evidence.** `release.json` records Apple's two submission IDs under
  `notarization`; from 0.28.1 a manifest without them is refused. The release Mac
  also runs the public distribution gate on the downloaded DMG.
- **Keychain.** `~/.config/glyvox/signing.json` (or `GLYVOX_SIGNING_CONFIG`) may name
  a dedicated keychain for the Developer ID: `keychain` and `passwordFile`, both
  paths. `release_signing.release_keychain` unlocks it and adds it to the search list
  only while a release script runs, so signing never prompts and the login keychain
  stays as it was. Without the file the identity must be in a listed keychain.
- **Login.** An App Store Connect API key of the release team. `~/.config/glyvox/notary.json`
  (or `GLYVOX_NOTARY_CONFIG`) holds `KEY_ID` and `ISSUER_ID`; the key file is
  `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8`. Never commit, print or log
  them. Preparation checks the login before the long build.
- **Waiting.** Apple usually answers in minutes, but a new team's first submission or
  a service incident can take hours. `notarize` prints the submission ID, then waits
  up to 24 hours and survives lost connections; the ticket belongs to that exact
  build, so a rebuilt app is always a new submission.
- **Debug builds.** They keep the Apple Development certificate in
  `scripts/development-signing.json`, so permissions granted to Glyvox Debug last.

Migration review (0.28.1, 2026-12-19), from Apple Development to Developer ID in the
same team:

- The bundle ID and team stay; the certificate and designated requirement change.
  `validate_continuity` accepts this change only after the exact 0.28.0 release.
- macOS ties Microphone and Accessibility grants and saved Keychain items to the
  designated requirement. Someone who used 0.28.0 allows both permissions again and
  uses Allow Access or re-enters saved API keys. Glyvox had no users yet, so no
  transition build was made.
- Sparkle accepts the update because its Ed25519 key is unchanged:
  `verify-updater.py --development-source` installs a Developer ID update over an
  Apple Development app.
- The new requirement names the team, not one certificate, so later renewals keep
  permissions and Keychain access.

Migration review (0.29.0, 2026-12-19), from one Developer ID team to another:

- The bundle ID stays; the team, certificate and designated requirement change.
  `validate_continuity` accepts this only after the exact 0.28.1 release
  (`TEAM_MIGRATION`), which is withdrawn.
- The effects are those above: anyone who used 0.28.1 allows Microphone and
  Accessibility again and uses Allow Access or re-enters saved API keys. Glyvox still
  had no users.
- Debug builds keep their own certificate and team, so `verify-updater.py
  --development-source` also covers an update that crosses teams.

Public distribution has a separate read-only gate, which packaging also runs:

```sh
python3 scripts/verify-public-distribution.py /path/to/Glyvox.app
python3 scripts/verify-public-distribution.py /path/to/Glyvox.dmg
```

It requires the approved signing identity, Developer ID Application, valid stapled
notarization and Gatekeeper acceptance; DMGs also verify the enclosed app. Any
other signer is rejected. Complete an explicit permission/Keychain migration review
before changing `scripts/release-signing.json`; this check does not change the
policy or submit anything to Apple.

## Official distribution configuration

Glyvox is free. Source builds are community editions (`GlyvoxDistribution` =
`community`): every feature works, Sparkle is off and they update from source.
`scripts/release.py prepare` builds the release with `GLYVOX_DISTRIBUTION=official`
and refuses an app whose `GlyvoxDistribution` is not `official`; that flag turns
on Sparkle.
