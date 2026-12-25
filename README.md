<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/banner-dark.webp">
  <img alt="Glyvox · Dictation for you and your AI agents. Hold a key, speak in any app, and clean text lands at your cursor." src="apps/marketing/readme/banner-light.webp" width="880">
</picture>

<p>
  <a href="https://github.com/ixchen0123/glyvox/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/ixchen0123/glyvox?style=flat-square&amp;labelColor=1d1d1f&amp;color=48484a&amp;label=release"></a>
  <a href="https://github.com/ixchen0123/glyvox/actions/workflows/ci.yml"><img alt="macOS CI" src="https://img.shields.io/github/actions/workflow/status/ixchen0123/glyvox/ci.yml?branch=main&amp;style=flat-square&amp;labelColor=1d1d1f&amp;label=macOS%20CI&amp;logo=githubactions&amp;logoColor=white"></a>
  <a href="LICENSE"><img alt="License: GPL-3.0-only" src="https://img.shields.io/github/license/ixchen0123/glyvox?style=flat-square&amp;labelColor=1d1d1f&amp;color=48484a"></a>
  <a href="#requirements"><img alt="macOS 15 or later on Apple Silicon" src="https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20Silicon-48484a?style=flat-square&amp;labelColor=1d1d1f&amp;logo=apple&amp;logoColor=white"></a>
</p>

<p>
  <a href="https://glyvox.com/download/readme"><b>Download for Mac</b></a>
  &nbsp;·&nbsp; <a href="https://glyvox.com/#try">Try it in your browser</a>
  &nbsp;·&nbsp; <a href="https://glyvox.com/guides/">Guides</a>
</p>
<p><code>brew install --cask ixchen0123/tap/glyvox</code></p>

</div>

Hold a key, speak in any app, and clean text lands at your cursor. Glyvox runs on
your Mac or with the cloud services you choose. It is free and open source, with no
account and no telemetry.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/home-dark.webp">
  <img alt="Glyvox's Home page with words, speed and a waveform of recent dictations" src="apps/marketing/readme/home-light.webp" width="100%">
</picture>

</div>

## Features

- **Local or cloud:** more than 30 on-device speech models, or 12 cloud services with your own API key.
- **Cleanup that fits:** remove fillers and fix punctuation in 13 languages, with a different profile for each app.
- **Review before pasting:** optionally stop when a number, name or "not" may be wrong, and pick the right words.
- **Transcribe:** turn recordings, meetings and videos into transcripts with speakers, subtitles and summaries.
- **History:** search past dictations and recover failed ones.
- **Automation:** Apple Shortcuts, your own scripts and a command line.

<details>
<summary>More screenshots</summary>

<table>
<tr>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/models-dark.webp">
  <img alt="Speech models recommended for your language" src="apps/marketing/readme/models-light.webp" width="100%">
</picture>

</td>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/profiles-dark.webp">
  <img alt="A profile with its speech model and output" src="apps/marketing/readme/profiles-light.webp" width="100%">
</picture>

</td>
</tr>
<tr>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/history-dark.webp">
  <img alt="History with a timeline beside dictation cards" src="apps/marketing/readme/history-light.webp" width="100%">
</picture>

</td>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/configuration-dark.webp">
  <img alt="Settings with themes and recording window styles" src="apps/marketing/readme/configuration-light.webp" width="100%">
</picture>

</td>
</tr>
<tr>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/meetings-dark.webp">
  <img alt="The Transcribe page with saved recordings" src="apps/marketing/readme/meetings-light.webp" width="100%">
</picture>

</td>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/marketing/readme/media-editor-dark.webp">
  <img alt="A transcript with its summary and named speakers" src="apps/marketing/readme/media-editor-light.webp" width="100%">
</picture>

</td>
</tr>
</table>

</details>

## Get started

1. [Download Glyvox](https://glyvox.com/download/readme) and follow the setup guide.
2. Allow Microphone and Accessibility access.
3. Hold Control and Option, speak, and let go.

Requires an Apple silicon Mac with macOS 15 or later.

## Use it with AI agents

Dictate prompts to Claude Code, Codex or any AI chat. Agents can also run Glyvox
for you, for example to subtitle a folder of recordings:

```sh
glyvox transcribe ~/Interviews --recursive --format srt --output-dir ~/Subtitles
```

Turn it on in **Settings → Command line and AI agents**, then install the command
and the skill. See the [guide](https://glyvox.com/guides/let-ai-agents-use-glyvox/)
and the [command reference](docs/cli.md).

## Build from source

You need macOS 26.6, Xcode 27 with its Metal toolchain and Python 3.12, or later versions.

```sh
git clone https://github.com/ixchen0123/glyvox.git && cd glyvox
bash scripts/make-sherpa-xcframeworks.sh
python3 scripts/generate-project.py --install-xcodegen
open glyvox.xcodeproj   # trust the CudaBuild plug-in, run the glyvox scheme
```

[CONTRIBUTING.md](CONTRIBUTING.md) covers command-line builds, code signing, tests
and the data your build shares with an installed Glyvox.

## More

[Contributing](CONTRIBUTING.md) ·
[Development guide](docs/development.md) ·
[All docs](docs/) ·
[Security](SECURITY.md) ·
[Privacy](https://glyvox.com/privacy/)

Guides in [English](https://glyvox.com/guides/) ·
[繁體中文](https://glyvox.com/zh-tw/guides/) ·
[简体中文](https://glyvox.com/zh-cn/guides/) ·
[Español](https://glyvox.com/es/guides/) ·
[日本語](https://glyvox.com/ja/guides/)

Licensed under [GPL-3.0-only](LICENSE). Third-party components and downloaded
models keep their own licenses.
