<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/banner-dark.webp">
  <img alt="Glyvox · Dictation for you and your AI agents. Hold a key, speak in any app, and clean text lands at your cursor." src="apps/marketing/readme/banner-light.webp" width="880">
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
  <b>Dictation for you and your AI agents.</b><br>
  Hold a key, speak in any app, and clean text lands at your cursor.<br>
  Runs on your Mac or the services you choose. Free and open source.<br>
  For Apple silicon Macs.
</p>

<p>
  <a href="https://glyvox.com/download/readme"><b>Download for Mac</b></a>
  &nbsp;·&nbsp; <a href="https://glyvox.com/#try">Try the interactive example</a>
  &nbsp;·&nbsp; <a href="#first-run">Quick start</a>
  &nbsp;·&nbsp; <a href="#for-your-ai-agents-too">Use it with AI agents</a>
  &nbsp;·&nbsp; <a href="#build-from-source">Build from source</a>
  &nbsp;·&nbsp; <a href="CONTRIBUTING.md">Contribute</a>
</p>
<p>Or with Homebrew: <code>brew install --cask ixchen0123/tap/glyvox</code></p>
<p>macOS 15+ · Notarized by Apple · No Glyvox account · No telemetry</p>
<p>
  <a href="https://glyvox.com/guides/">Setup guides</a> ·
  <a href="https://glyvox.com/zh-tw/guides/">繁體中文</a> ·
  <a href="https://glyvox.com/zh-cn/guides/">简体中文</a> ·
  <a href="https://glyvox.com/es/guides/">Español</a> ·
  <a href="https://glyvox.com/ja/guides/">日本語</a>
</p>

</div>

## For your AI agents too

Talk to Claude Code, Codex or any AI chat instead of typing the prompt. Assign the
Verbatim profile to your terminal to keep your exact words. Glyvox pastes once and
leaves Return to you unless you turn on automatic sending.

Agents can also drive Glyvox. Give Claude Code or Codex a folder of recordings and say what you want back:

> Make a Glyvox profile for interviews that keeps every answer and drops the filler
> words. Then transcribe my Interviews folder and give me transcripts and subtitles.

The agent creates the profile and runs the `glyvox` command (0.33.0 or later):

```sh
glyvox transcribe ~/Interviews --recursive --profile Interviews \
  --format txt --output-dir ~/Transcripts
glyvox transcribe ~/Interviews --recursive --profile Interviews \
  --format srt --output-dir ~/Subtitles
```

1. In **Settings → Command line and AI agents**, turn on **Allow command-line control**. It is off by default.
2. Choose **Install Command**, then **Install Skill** for Claude Code or Codex. The [skill](skills/glyvox/SKILL.md) teaches the agent the commands.

Choose a refinement provider in **Models** first: the text follows the profile's
instructions, and without a provider the command stops and says so. Subtitles keep
the words as spoken, so they match the timing. The same command works in your own
scripts. Text an agent reads may be sent to the AI service behind it.

[Let AI agents use Glyvox](https://glyvox.com/guides/let-ai-agents-use-glyvox/) ·
[Command reference](docs/cli.md)

## Hold a key, speak, and it lands at your cursor

Hold the shortcut (Control and Option by default), speak, and let go. Glyvox
transcribes, tidies the text and pastes it where your cursor is, in any app. If the
paste can't be confirmed, the text stays on your clipboard.

Each app can get its own profile:

| Where you work | What to set up |
| --- | --- |
| Mail | Enable **Profile by app** in Profiles and assign Clean to tidy a draft. |
| Terminal, Claude Code or Codex | Assign Verbatim to the terminal app to skip cleanup. Leave automatic sending off and read the prompt before submitting. |
| Obsidian | Give a profile its own shortcut, choose Add to File and point it at a daily Markdown file. |

[Terminal setup](https://glyvox.com/guides/dictate-to-claude-code-and-terminals/) ·
[Local setup](https://glyvox.com/guides/offline-dictation-on-mac/) ·
[Automation examples](docs/automation.md) ·
[Local model measurements](eval/eja-asr/) ·
[Mixed-language measurements](eval/mixed-asr/)

If these workflows help, star this repository to find them again.

## At a glance

- **A style per app.** Profiles decide how cleanup treats your words, chosen by app or by shortcut.
- **On your Mac or in the cloud.** Speech recognition and cleanup are chosen separately; each can run locally or use a service with your own API key.
- **More than 30 local speech models**, from Whisper and Parakeet to Qwen3-ASR and SenseVoice, downloaded only when you choose one.
- **Cleanup rules for 13 languages**, including mixed Chinese and English.
- **Optional review before pasting**: stops only when a number, negation or name changed, so you can pick the right words.
- **Transcribe** recordings, meetings and video files, with speaker labels, subtitles and summaries.
- **Free, open source, no tracking.** GPL-3.0, no Glyvox account, no usage data.

## Stop before a changed “not” pastes

Imagine dictating **“Update staging. Do not deploy.”** and getting **“Update staging. Deploy.”**
Turn on **Review before pasting** for a profile, and Glyvox stops before pasting when it finds something worth checking:
a number, negation, name or code word that cleanup changed, or a word the speech model was unsure of when the model reports that.
Chinese text is checked too. The spot is marked in the sentence with the cleaned and the original wording;
pick one with a click, then press Return to paste. When nothing needs checking, the text pastes straight away.
Pasting a reviewed draft never presses Return in the destination, and Esc keeps the draft in History instead.

Review is off by default; turn it on per profile in **Profiles**. Some playback positions are estimates.
It cannot mark a word the speech model misheard with confidence when cleanup left it unchanged, so a dictation that pastes without stopping can still be wrong.
[Set up review](https://glyvox.com/guides/review-dictation-before-pasting/) · [See the review and delivery rules](docs/automation.md#sending-after-the-paste-ad-104).

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/home-dark.webp">
  <img alt="Glyvox's Home page with words, speed and a waveform of recent dictations" src="apps/marketing/readme/home-light.webp" width="100%">
</picture>

</div>

<table>
<tr>
<td width="25%" valign="top"><b>Your choice of engine</b><br>Speech recognition and refinement are chosen independently. Each can run on your Mac or use a cloud service with your own API key.</td>
<td width="25%" valign="top"><b>Recover your words</b><br>If cleanup fails, Glyvox can fall back to the transcript. Copy your last dictation from the menu bar before recording again.</td>
<td width="25%" valign="top"><b>Private by default</b><br>Use local models for both stages to process speech and text on your Mac. Hosted services and external destinations have their own data policies. API keys are stored in the macOS Keychain.</td>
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

Glyvox is free and open source under the
[GNU General Public License v3.0 only](LICENSE). Every copy has every feature,
with no trial, license key or account.

- **Official builds.** The maintainer publishes signed builds on
  [GitHub Releases](https://github.com/ixchen0123/glyvox/releases) that
  update themselves. The [Homebrew tap](https://github.com/ixchen0123/homebrew-tap)
  installs the same builds.
- **Built from source.** Change it and build it yourself. Self-built copies
  update from source; they do not install official builds.

No Mac build collects usage data, analytics or crash reports. The website supports
aggregate counts of page views, selected actions and download requests without
visitor identifiers. Cloudflare hosts
the website and may measure page views and loading times. See the
[privacy page](https://glyvox.com/privacy/#no-analytics).

Official builds are signed with a Developer ID and **notarized by Apple**, so they
open without a manual exception in Privacy & Security.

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

App data lives in `~/Library/Application Support/Glyvox/`.

## Documentation

- [CONTRIBUTING.md](CONTRIBUTING.md): how to contribute, tests and pull requests
- [docs/development.md](docs/development.md): architecture rules, interface
  conventions and the localization workflow
- [docs/cli.md](docs/cli.md): the `glyvox` command and its skill for AI agents
- [SECURITY.md](SECURITY.md): reporting a vulnerability
- [docs/](docs/): design and implementation notes, for example
  [cloud transcription](docs/transcription-apis.md),
  [local speech models](docs/local-speech-models.md),
  [meeting recording](docs/meeting-recording.md),
  [automation](docs/automation.md) and [updates and releases](docs/updates.md)
- `apps/marketing`: the source of the website at [glyvox.com](https://glyvox.com/).
  The images in this README are native renders of the app with
  sample data, made by `apps/marketing/scripts/render-readme.sh` from a Debug build

## License

Unless a file states otherwise, Glyvox's code, documentation and assets are
licensed under [GPL-3.0-only](LICENSE): GPL version 3, without the "or later"
option. Third-party components keep their own licenses. The app lists them under
Settings > Updates > Acknowledgements; the bundled file,
`Sources/App/Resources/Acknowledgements.txt`, is generated by
`scripts/acknowledgements.py`. Speech and language models you download are not
part of Glyvox and keep their own licenses.
