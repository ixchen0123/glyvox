# Contributing to Glyvox

Thank you for helping. Bug reports, fixes and focused improvements are welcome.
For a larger feature or redesign, open an issue first so we can agree on the
approach before you spend time on it.

By contributing, you agree that your contribution is licensed under the
project's [GPL-3.0-only license](LICENSE). Everyone taking part follows the
[Code of Conduct](CODE_OF_CONDUCT.md). Report security problems privately as
described in [SECURITY.md](SECURITY.md), not in a public issue.

This guide covers the workflow. [docs/development.md](docs/development.md)
summarizes the architecture and interface rules you need for most changes.
[`CLAUDE.md`](CLAUDE.md) (identical to [`AGENTS.md`](AGENTS.md)) is the complete
engineering contract used by the maintainer and coding agents; read the parts
that cover your change and ignore its Maintainer environment section.

## Setup

You need:

- an Apple silicon Mac with macOS 26.6 or later, which Xcode 27 requires
- Xcode 27 or later, opened once so that it installs its components. When
  `xcode-select -p` names the Command Line Tools instead of Xcode, run
  `sudo xcode-select -s /Applications/Xcode.app`
- Python 3.12 or later, from python.org or Homebrew: the `python3` that comes with
  Xcode is 3.9
- about 10 GB of free disk space. The first build downloads more than 1 GB of
  Swift packages, besides the Metal toolchain

```sh
git clone https://github.com/ixchen0123/glyvox.git
cd glyvox

# Once: install the Metal toolchain if Xcode does not have it yet.
xcodebuild -showComponent MetalToolchain | grep -q 'Status: installed' \
  || xcodebuild -downloadComponent MetalToolchain

# Once: download and verify the pinned sherpa-onnx and ONNX Runtime libraries.
bash scripts/make-sherpa-xcframeworks.sh

# Generate the Xcode project. Without Homebrew's XcodeGen, --install-xcodegen
# downloads the pinned, checksum-verified release into dist/tools.
python3 scripts/generate-project.py --install-xcodegen

xcodebuild -project glyvox.xcodeproj -scheme glyvox -configuration Debug \
  -skipPackagePluginValidation -skipMacroValidation \
  -packageAuthorizationProvider netrc -onlyUsePackageVersionsFromResolvedFile build
```

The first build resolves Swift packages and compiles MLX, so it takes a while.
Before you open it, read [Your build and an installed Glyvox](#your-build-and-an-installed-glyvox).
Then use the command below, or run the `glyvox` scheme in Xcode. The first time, Xcode
asks whether to trust the `CudaBuild` plug-in of the mlx-swift package and does not
build without it; the command above skips that question.

```sh
open "$(xcodebuild -project glyvox.xcodeproj -scheme glyvox -configuration Debug \
  -showBuildSettings | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')/Glyvox Debug.app"
```

With Node.js 24 and pnpm 10 (or [proto](https://moonrepo.dev/proto) and
`proto install`), run `pnpm install` once; `pnpm build:app` and `pnpm test:local`
then run the same steps through the pinned [moon](https://moonrepo.dev) task runner.

- `project.yml` is the source of truth for the Xcode project. Regenerate with
  `python3 scripts/generate-project.py` after changing it; do not run bare
  `xcodegen`, which can drift the Swift package pins. `glyvox.xcodeproj` is
  generated and ignored by Git.
- The root `Package.resolved` is the reviewed Swift package graph. Builds use
  `-onlyUsePackageVersionsFromResolvedFile`; do not pass `-derivedDataPath`.
- Builds are signed ad-hoc and need no Apple developer account, but macOS takes every
  changed build for a different app. The Accessibility switch can stay on without any effect:
  remove the old Glyvox Debug entry with − and add the new build
  ([steps](docs/accessibility.md#add-the-running-copy)). To keep permissions, copy
  `Config/Local.xcconfig.example` to `Config/Local.xcconfig`, set
  `DEVELOPMENT_TEAM` (a free personal team works) and regenerate the project. The team
  needs an Apple Development certificate, which Xcode creates in Settings > Accounts >
  Manage Certificates. Ad-hoc builds are
  development-only and run without Hardened Runtime; team-signed builds keep it.
  `python3 scripts/verify-adhoc-launch.py` builds and launches a fresh ad-hoc clone.
- Debug builds run `scripts/check-checkout.py` as a build phase. It only warns, and on
  your own branch you can ignore its advice to switch back to `main`.

### Your build and an installed Glyvox

The Debug app is named **Glyvox Debug**. It has its own bundle identifier, settings and
permissions, and never replaces an installed official build. It does use the same data:
History, recordings, profiles, vocabulary and speech models in
`~/Library/Application Support/Glyvox`, and the same saved API keys.

- Quit the installed Glyvox first. Only one copy can open the data; the other one shows
  Data Unavailable.
- What you delete in one is gone in the other. Reset App also clears the settings and
  API keys of both.
- A build of `main` may update the History database, and older versions are not promised
  to work with newer data ([docs/upgrades.md](docs/upgrades.md)).

To leave your own data alone, give the build a folder of its own. It then reads no saved
API keys and refuses cloud providers:

```sh
APP="<path to Glyvox Debug.app>/Contents/MacOS/Glyvox Debug"
"$APP" --e2e-local /tmp/glyvox-dev
```

## Tests

Run the credential-free suite before opening a pull request:

```sh
python3 scripts/test-local-e2e.py      # or: pnpm test:local
```

It must finish with no failures, including the mandatory insertion regressions
it checks in the test results and the `GlyvoxAppTests` logic tests for App
code. It never uses API keys or cloud services. After a change to a provider, add
`python3 scripts/test-local-e2e.py --provider-keys`: made-up keys, no network. The
complete `GlyvoxCoreTests` suite (`xcodebuild ... test`) also contains
credential tests. Put core tests in
`Packages/GlyvoxCore/Tests`, tests of App-only code in `Tests/GlyvoxAppTests` and
command-line tests in `Packages/GlyvoxControl/Tests`. CI runs only the core test
classes named in `scripts/test-local-e2e.py`, so add a new one there. A class that
cannot run without credentials is listed there too, with the reason it is left out.

Run the script tests that match your change:

| Change | Command |
|---|---|
| Swift sources | `python3 -B scripts/verify-native-checks.py --typecheck --app <Glyvox Debug.app>` |
| Swift sources, tests, or release, signing and project scripts | `python3 -B scripts/test-release.py` |
| Insertion fixtures or their scripts | `python3 -B scripts/test-insertion-regressions.py` and `python3 -B scripts/test-live-insertion.py` |
| Swift package pins or third-party files | `python3 scripts/acknowledgements.py generate`, then `python3 -B scripts/test-acknowledgements.py` |
| Native library inputs | `python3 -B scripts/test-native-inputs.py` |
| User-facing text | `python3 scripts/localization.py check` (see below) |
| Prompts | score with `eval/run_correction_eval.py`; see [docs/development.md](docs/development.md#prompts) |
| iPhone app (`apps/ios`) or shared core code | `pnpm build:ios` and `pnpm test:ios`; Xcode needs its iOS platform (`xcodebuild -downloadPlatform iOS`) |
| Website (`apps/marketing`) | `pnpm check:marketing` and `pnpm build:marketing`, then look at desktop and mobile widths |

Interface changes need a look at the real result. Debug builds render pages
into PNG files with isolated, disposable data, and refuse to start without `--e2e-local`:

```sh
APP="<path to Glyvox Debug.app>/Contents/MacOS/Glyvox Debug"
"$APP" --e2e-local /tmp/glyvox-render --render-window all /tmp/glyvox-render/out
```

Check light and dark appearances. When copy changes, also check Larger text
(`GLYVOX_RENDER_TEXT_SIZE=larger`) and each language it changed in. For accessibility,
`--render-window a11y-audit <out>` walks the real accessibility tree of every
page. [docs/local-e2e.md](docs/local-e2e.md) describes the other local fixtures.
Never point them at your real app data, and do not use live insertion or
microphone fixtures unless you mean to test on your own Mac.

## Localization

The app ships in the languages listed in `Config/languages.json`: English,
Spanish, Japanese, Simplified Chinese (zh-Hans) and Traditional Chinese (Taiwan,
zh-Hant). New user-facing text must be localizable: a SwiftUI string
literal, `String(localized:)` in the app or `String(localized:, bundle: .module)`
in GlyvoxCore. After a Debug build:

```sh
python3 scripts/localization.py sync     # add new keys to the string catalogs
# translate the reported keys into every shipped language
python3 scripts/localization.py check    # must report every key translated
```

Translate zh-Hans directly with Mainland interface terms and zh-Hant with Taiwan
terms; never convert one into the other. Reuse the terms already in the
catalogs and in `Config/glossaries`. Do not localize prompts, identifiers, saved values, model or provider
names, or key names. To render a language, pass
`-AppleLanguages '(zh-Hans)' -AppleLocale zh_CN` (or `'(zh-Hant)'` and `zh_TW`)
before `--e2e-local`. [docs/development.md](docs/development.md#localization)
lists the remaining rules and [docs/localization.md](docs/localization.md) each
language's conventions.

## Dependencies and third-party notices

The app bundles `Sources/App/Resources/Acknowledgements.txt`, generated from the
resolved Swift packages, binary targets, the pinned native libraries and the
model brand assets. After changing `Package.resolved`, a package manifest, the
native inputs or the brand assets, build once so Swift Package Manager resolves
its checkouts, then run:

```sh
python3 scripts/acknowledgements.py generate
```

The generator fails on a new dependency, license file or unrecognized license
until you review it in `ThirdParty/acknowledgements.json`. Texts for components
without a Swift package checkout live in `ThirdParty/licenses/` with their pinned
source URL and SHA-256. When a native library moves to a new version, check which
components that version links and refetch every text from its tag. CI and release
preparation fail when the notices are stale.
Never hand-edit the generated files.

## Privacy

The app collects no usage data, and the website keeps only anonymous
totals. Pull requests that add analytics, tracking or
crash-reporting SDKs, usage events or a consent prompt to the app or the website
are not accepted. Local statistics stay on the Mac.

## Commits and pull requests

- Use [Conventional Commits](https://www.conventionalcommits.org/):
  `fix(history): keep the timeline in sync after deletion`,
  `feat(models): …`, `docs: …`, `test: …`.
- Keep each pull request to one change, with tests and any documentation it
  affects. Do not commit generated build output, models, API keys or personal
  configuration such as `Config/Local.xcconfig`.
- Fill in the pull request template: describe how you verified the change,
  including the macOS version, the commands you ran and whether you checked the
  running app. Say what you could not verify.
- When you change behavior described in `docs/PRODUCT.md`, `docs/*.md`,
  `CLAUDE.md` or `AGENTS.md`, update them in the same pull request. `CLAUDE.md` and
  `AGENTS.md` must stay byte-for-byte identical (`cmp CLAUDE.md AGENTS.md`).
- CI builds an ad-hoc signed app and runs the credential-free suite, the provider tests
  with made-up keys and the script tests
  on macOS with Xcode 27. A pull request is ready when CI passes.

## The `glyvox` command

`docs/cli.md` is the contract for the command, its skill and the transcription
queue. A new setting or user-facing feature adds its command or setting key in
`Packages/GlyvoxControl`, or a written reason to leave it out; tests fail
otherwise. After changing the catalogs:

```sh
python3 scripts/generate-cli-reference.py                # rewrites the skill's reference pages
python3 scripts/verify-cli.py --app <Debug build> --windows  # runs the commands against isolated data
```

Add `--model-root <a Models folder with SenseVoice>` to cover transcription.

## Headless harness

`glyvox-cli` runs the same engines without the app, for evaluation and
debugging. It builds a separate SwiftPM tree in `Packages/GlyvoxCore/.build`
(several gigabytes, ignored by Git):

```sh
cd Packages/GlyvoxCore && swift build --product glyvox-cli
.build/debug/glyvox-cli prompt --mode summary --family email   # print the exact prompt
.build/debug/glyvox-cli run clip.wav --parakeet --llm-model MODEL   # transcribe, then refine
```

Subcommands are `download`, `transcribe`, `refine`, `run` and `prompt`; the top of
`Packages/GlyvoxCore/Sources/glyvox-cli/main.swift` lists their options. Local
engines use the models installed in the app. `refine` and `run` need `--llm-model`
and use LM Studio's address on this Mac unless you pass `--llm-url`.

MLX models (Qwen3-ASR, Cohere) need Xcode-built products; `swift build` does not
compile the Metal library. Pass API keys through `GLYVOX_ASR_KEY` and
`GLYVOX_LLM_KEY` rather than command-line flags.
