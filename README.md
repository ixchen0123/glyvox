<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/banner-dark.webp">
  <img alt="Glyvox: speak into any app, transcribe anything, keep it on your Mac" src="apps/marketing/readme/banner-light.webp" width="880">
</picture>

<p>
  <a href="https://github.com/ixchen0123/glyvox/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/ixchen0123/glyvox?style=flat-square&amp;labelColor=1d1d1f&amp;color=48484a&amp;label=release"></a>
  <a href="https://github.com/ixchen0123/glyvox/actions/workflows/ci.yml"><img alt="macOS CI" src="https://img.shields.io/github/actions/workflow/status/ixchen0123/glyvox/ci.yml?branch=main&amp;style=flat-square&amp;labelColor=1d1d1f&amp;label=macOS%20CI&amp;logo=githubactions&amp;logoColor=white"></a>
  <a href="https://github.com/ixchen0123/glyvox/actions/workflows/ios.yml"><img alt="iOS CI" src="https://img.shields.io/github/actions/workflow/status/ixchen0123/glyvox/ios.yml?branch=main&amp;style=flat-square&amp;labelColor=1d1d1f&amp;label=iOS%20CI&amp;logo=githubactions&amp;logoColor=white"></a>
  <a href="LICENSE"><img alt="License: GPL-3.0-only" src="https://img.shields.io/github/license/ixchen0123/glyvox?style=flat-square&amp;labelColor=1d1d1f&amp;color=48484a"></a>
  <a href="#requirements"><img alt="macOS 15 or later on Apple Silicon" src="https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20Silicon-48484a?style=flat-square&amp;labelColor=1d1d1f&amp;logo=apple&amp;logoColor=white"></a>
  <a href="docs/development.md"><img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-48484a?style=flat-square&amp;labelColor=1d1d1f&amp;logo=swift&amp;logoColor=white"></a>
</p>

<p>
  <b>Hold a shortcut, speak and release.</b><br>
  Glyvox transcribes your speech, optionally cleans it up with a language model<br>
  and inserts the text at the cursor in the app you are using.
</p>

<p>
  <a href="https://github.com/ixchen0123/glyvox/releases/latest"><b>Download</b></a>
  &nbsp;·&nbsp;
  <a href="#features">Features</a>
  &nbsp;·&nbsp;
  <a href="#build-from-source">Build from source</a>
  &nbsp;·&nbsp;
  <a href="#documentation">Documentation</a>
  &nbsp;·&nbsp;
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/home-dark.webp">
  <img alt="Glyvox's Home page with words, speed and a waveform of recent dictations" src="apps/marketing/readme/home-light.webp" width="100%">
</picture>

</div>

<table>
<tr>
<td width="25%" valign="top"><b>Your choice of engine</b><br>Speech recognition and refinement are chosen independently. Each can run on your Mac or use a cloud service with your own API key.</td>
<td width="25%" valign="top"><b>Never loses a dictation</b><br>If refinement fails or times out, Glyvox inserts the raw transcript instead.</td>
<td width="25%" valign="top"><b>Private by default</b><br>Data stays on your Mac unless you choose a cloud provider. API keys are stored in the macOS Keychain.</td>
<td width="25%" valign="top"><b>Five interface languages</b><br>English, Spanish, Japanese, Simplified Chinese and Traditional Chinese (Taiwan).</td>
</tr>
</table>

The interface follows your macOS language unless you choose one in
Settings > Appearance > Language.

## Features

<table>
<tr>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/models-dark.webp">
  <img alt="The Models page with speech models recommended for your language" src="apps/marketing/readme/models-light.webp" width="100%">
</picture>

<h3>Local or cloud speech</h3>

Whisper (WhisperKit, Core ML), Parakeet (sherpa-onnx and Core ML), Qwen3-ASR and Cohere Transcribe (MLX), SenseVoice and FireRedASR2 (sherpa-onnx), GGUF models through transcribe.cpp, and Apple SpeechAnalyzer on macOS 26. **Models** opens with a short recommendation for your language and Mac, with every model one click away; models download only when you choose them.

In the cloud: Soniox, Groq, ElevenLabs, OpenAI, Deepgram, AssemblyAI, Cartesia, Speechmatics, xAI, Mistral, Google Gemini and OpenRouter, each through its own transcription API, plus any OpenAI-compatible server.

</td>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/profiles-dark.webp">
  <img alt="The Profiles page with the Clean profile's speech model and output" src="apps/marketing/readme/profiles-light.webp" width="100%">
</picture>

<h3>Refinement and profiles</h3>

Apple Intelligence (on-device, macOS 26), LM Studio, Ollama, llama-server or any OpenAI-compatible server, the Claude Code and Codex CLIs on your own subscription, and OpenAI, Anthropic, Google Gemini, OpenRouter, Groq and Cerebras with your own key.

Every refinement behavior is an editable profile that can be reset to its defaults. A profile can also choose its own speech model, and optional rules pick a profile by the app you dictate into.

</td>
</tr>
<tr>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/history-dark.webp">
  <img alt="The History page with a timeline beside dictation cards" src="apps/marketing/readme/history-light.webp" width="100%">
</picture>

<h3>History</h3>

Searchable local history, optional saved recordings with playback and retranscription, and recovery for failed dictations.

</td>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/configuration-dark.webp">
  <img alt="Settings with the theme, app icon and recording window styles" src="apps/marketing/readme/configuration-light.webp" width="100%">
</picture>

<h3>Dictation anywhere</h3>

Hold-to-talk or toggle shortcuts, an optional hold delay, a recording window with several visual styles, and verified insertion at the cursor. When an app does not accept the text, it stays on the clipboard with a recovery notice.

</td>
</tr>
<tr>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/meetings-dark.webp">
  <img alt="The Transcribe page with saved recordings" src="apps/marketing/readme/meetings-light.webp" width="100%">
</picture>

<h3>Transcribe</h3>

Record one app's audio or all apps' audio, with your microphone if you like (calls, interviews, lectures), or import audio and video files, then transcribe locally or in the cloud.

</td>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/media-editor-dark.webp">
  <img alt="A transcript with its summary and named speakers" src="apps/marketing/readme/media-editor-light.webp" width="100%">
</picture>

<h3>Speakers, versions and summaries</h3>

Speaker labels, remembered speaker names, transcript versions and summaries in several formats (brief summary, action items, decisions, minutes).

</td>
</tr>
</table>

**Vocabulary.** Custom terms and replacements applied to every dictation. Your
spellings can also guide on-device models that support it (Qwen3-ASR, Parakeet
and Orukeet).

**Live text.** Optionally see words while you speak, from Apple Speech or the
selected local model (Parakeet, SenseVoice or Orukeet). The final transcript is
unchanged.

**Automation.** Start, stop and cancel dictation from Apple Shortcuts, or send
the final text to your own script instead of the cursor.

## Editions

Glyvox is free software under the [GNU General Public License v3.0 only](LICENSE).

- **Built from source (free).** Every feature is unlocked and nothing expires.
  Self-built copies update from source; they do not install official builds.
- **Official builds.** The maintainer publishes signed builds on
  [GitHub Releases](https://github.com/ixchen0123/glyvox/releases) with
  automatic updates. Official builds offer a full-feature trial followed by a
  paid license. Licenses are not on sale yet.

Builds from source never send usage data or crash reports. Official builds ask
once whether to share anonymous usage counts and crash reports, send nothing
unless you agree and never include your words, audio or app content; change the
choice in Settings > Behavior. See [docs/telemetry.md](docs/telemetry.md) and the
[privacy page](https://glyvox.com/privacy/#app-telemetry).

Official builds are signed with the maintainer's Apple Development certificate
and are **not notarized**. On first launch macOS may ask you to approve the app in
System Settings > Privacy & Security.

## Requirements

- An Apple Silicon Mac with macOS 15 or later. Apple SpeechAnalyzer, Apple
  Intelligence refinement and Apple Speech live text require macOS 26.
- Microphone access, and Accessibility access to insert text at the cursor.
- For local refinement: LM Studio, Ollama or another OpenAI-compatible server,
  or Apple Intelligence on a supported Mac.

## Build from source

You need Xcode 27 or later with its Metal toolchain, Python 3.12 or later and
Git. Node.js and pnpm are optional (see below).

```sh
git clone https://github.com/ixchen0123/glyvox.git
cd glyvox

# Once: install the Metal toolchain if Xcode does not have it yet.
xcodebuild -showComponent MetalToolchain | grep -q 'Status: installed' \
  || xcodebuild -downloadComponent MetalToolchain

# Once: download and verify the pinned sherpa-onnx and ONNX Runtime libraries.
bash scripts/make-sherpa-xcframeworks.sh

# Generate the Xcode project. Without Homebrew's XcodeGen (brew install xcodegen),
# --install-xcodegen downloads the pinned, checksum-verified release into dist/tools.
python3 scripts/generate-project.py --install-xcodegen

# Build the Debug app.
xcodebuild -project glyvox.xcodeproj -scheme glyvox -configuration Debug \
  -skipPackagePluginValidation -skipMacroValidation \
  -packageAuthorizationProvider netrc -onlyUsePackageVersionsFromResolvedFile build
```

The first build resolves Swift packages and compiles MLX, so it takes a while.
Open the result with:

```sh
open "$(xcodebuild -project glyvox.xcodeproj -scheme glyvox -configuration Debug \
  -showBuildSettings | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')/Glyvox Debug.app"
```

The Debug app is named **Glyvox Debug** and uses its own bundle identifier, so
it does not replace an installed official build. You can also open
`glyvox.xcodeproj` in Xcode and run the `glyvox` scheme.

### Code signing

Builds from source are signed to run locally (ad-hoc) and need no Apple
developer account. macOS ties Microphone and Accessibility permissions to the
code signature, and an ad-hoc signature changes with every build, so you may need
to grant Accessibility again after rebuilding. To keep permissions, sign with
your own team (a free personal team works):

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then set DEVELOPMENT_TEAM
python3 scripts/generate-project.py
```

`Config/Local.xcconfig` is ignored by Git. Release builds never use it.
Ad-hoc builds are for development only: they run without Hardened Runtime,
because its library validation rejects frameworks that carry no Team ID.
Team-signed builds and releases keep Hardened Runtime.

### Tests

```sh
python3 scripts/test-local-e2e.py
```

This runs the credential-free regression suite: no API keys or cloud services
are used. See [CONTRIBUTING.md](CONTRIBUTING.md) for the other checks.

### Optional: moon and pnpm

The repository uses [moon](https://moonrepo.dev) as a small task runner around
the same commands. With Node.js 24 and pnpm 10 (or [proto](https://moonrepo.dev/proto)
and `proto install`), run `pnpm install` once, then:

```sh
pnpm build:app      # moon run glyvox:build: regenerates the project and builds
pnpm test:local     # moon run glyvox:test-local: the credential-free suite
```

## First run

1. Follow the setup guide, or open **Models** and download a speech model.
2. Grant Microphone access when asked, and Accessibility access in System
   Settings > Privacy & Security > Accessibility.
3. Hold Control and Option (the default shortcut), speak, and release. Change the
   shortcut in Settings > Keyboard shortcuts.
4. Optionally choose a refinement provider in **Models** > Refinement.

App data lives in `~/Library/Application Support/Transcribar/`. The folder keeps
the app's earlier name so existing models and history stay in place.

## Documentation

- [CONTRIBUTING.md](CONTRIBUTING.md): how to contribute, tests and pull requests
- [docs/development.md](docs/development.md): architecture rules, interface
  conventions and the localization workflow
- [SECURITY.md](SECURITY.md): reporting a vulnerability
- [docs/](docs/): design and implementation notes, for example
  [cloud transcription](docs/transcription-apis.md),
  [local speech models](docs/local-speech-models.md),
  [meeting recording](docs/meeting-recording.md),
  [automation](docs/automation.md) and [updates and releases](docs/updates.md)
- `apps/marketing`: the source of the website at glyvox.com, currently a
  private preview. The images in this README are native renders of the app with
  sample data, made by `apps/marketing/scripts/render-readme.sh` from a Debug build

## License

Unless a file states otherwise, Glyvox's code, documentation and assets are
licensed under [GPL-3.0-only](LICENSE): GPL version 3, without the "or later"
option. Third-party components keep their own licenses. The app lists them under
Settings > Updates > Acknowledgements; the bundled file,
`Sources/App/Resources/Acknowledgements.txt`, is generated by
`scripts/acknowledgements.py`. Speech and language models you download are not
part of Glyvox and keep their own licenses.
