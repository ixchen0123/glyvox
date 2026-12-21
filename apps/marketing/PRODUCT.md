# Glyvox marketing website

## Intent

Help an individual Mac user understand Glyvox, trust it, and get it. Glyvox
is free and open source under GPL-3.0 (owner decision, 2026-12-17, AD-172):
download the signed app, or build it from source with Xcode. The site must make
the download, the source and the license easy to find (vault:
`Strategy/Business Model`).
This is a marketing surface, separate from the native app's settings UI.
`glyvox.com` is public (owner decision, 2026-12-19). `dev.glyvox.com` stays
behind Cloudflare Access, restricted to the owner's Google identity.
The primary audience values a quiet Mac utility, control over their models and
their data, and less typing.
Lead with "Dictation for you and your AI agents." (the 2026-12-21
positioning): people dictate into any app, Claude Code and Codex included, and
agents drive Glyvox through the `glyvox` command. Then how it feels (hold a key,
speak, clean text lands at the cursor), then where it runs (the Mac or services
the visitor chooses) and that it is free and open source. Review before pasting
is one optional feature among the others, never the headline: its tile shows a
hypothetical missing negation marked in the sentence with the cleaned and original
wording to choose from, and its guide explains when review stops (only when something
is worth checking), how to pick the right words and what review can miss (a word
misheard with confidence that cleanup left unchanged is never marked).
Mixed-language recognition is a model choice covered by the guides.
Transcription has its own section.
Copy never gives Glyvox a
price, plan, trial or license key.

## Product truth

- The product name is "Glyvox", as in the app's bundle display name and window title.
- Glyvox is a menu-bar dictation app for Apple silicon, macOS 15 or later. Apple SpeechAnalyzer needs macOS 26.
- Hold the shortcut, speak, and release to insert text at the cursor. The default shortcut is Control-Option (⌃⌥); users can change it in Settings.
- Speech recognition and refinement choose providers independently; vocabulary corrections apply last.
  The pipeline lists on the homepage mirror `ASRProviderKind`, `LLMProviderKind` and the
  local engines kept in the root `CLAUDE.md`; update them together.
- Both steps can stay local with local engines. Cloud speech receives audio; cloud refinement and the Claude Code / Codex CLIs receive the transcript. API keys live in the macOS Keychain. Local models download only when chosen on the Models page.
- The local pipeline lists include Parakeet TDT v3 speech and Apple Intelligence
  refinement. Parakeet supports European languages, not Chinese; Apple Intelligence
  requires a supported Mac with macOS 26 or later and system availability.
- Built-in profiles are Clean, Concise, Summary and Verbatim; they are editable and resettable. The website's sample is authored text, not a live microphone or model benchmark.
- Glyvox is free and open source under GPL-3.0-only, with no paid edition,
  account, license key or trial (owner decision, 2026-12-17, AD-172). Both ways
  to get it are free and give the same app with every feature: the signed DMG
  of the latest release (`siteLinks.download`, `Glyvox.dmg` on GitHub
  Releases), which updates itself through Settings ▸ Updates, and a build from
  source with Xcode, which does not update itself. The desktop hero and download card link to the DMG.
  On phones the hero copies the public download page in the current language.
  The download card retains the direct link and adds a copy action. Without
  JavaScript both placements keep the direct download. Source actions lead to the
  repository and its build instructions.
- Releases from 0.29.0 are signed with a Developer ID and notarized by Apple.
  Every place that offers the download says Notarized by Apple in its language:
  the hero's requirements line, Get Glyvox, the guide to the download and the
  source build, the app comparison, Support's `#install` and `llms.txt`. Earlier
  releases and source builds are never described as notarized.
- Local models cost nothing to use; a cloud provider bills the user's own API
  key. The site states no other cost and asks for no donations. There is no
  pricing page: `/pricing/` in every language redirects to that language's
  homepage `#get-glyvox` (`public/_redirects`).
- `src/data/site.ts` holds the download, source, build, issue, release and GPL
  license links.
- Support troubleshooting comes from the root README's First run and Known issues sections.
- Feedback (`/feedback/`) is the private way to report a problem or suggest an
  idea without a GitHub account; only the developer reads it. GitHub Issues stay
  the one public tracker: the page offers searching and opening issues second, and
  the maintainer turns actionable messages into issues (or vault Work items)
  without the sender's personal details. Messages never become public issues
  automatically. The form asks only for what triage needs: problem or idea, the
  details, and optionally the Glyvox version, the Mac, an email for a reply
  and up to three screenshots. Screenshots stay private: a private bucket,
  metadata removed, signed links only the developer opens, deleted after 90 days.
- Transcribe (the app page formerly named Meetings; its record button is Record
  Audio) is general audio transcription, not a meeting feature: meetings are
  one use case among calls, lectures and other recordings. It records app
  audio from all apps or one app
  plus an optional microphone through ScreenCaptureKit, with no screen frames,
  or imports one audio or video file with a single audio track, up to two hours.
  Transcription uses a chosen local model or Soniox (upload only after Upload and
  Transcribe). Speaker labels are optional local estimates (Speaker 1, …),
  renameable, never guessed names; overlapping voices are not separated. Exports
  are TXT, JSON, SRT and VTT. Summarize offers Brief Summary, Action Items,
  Decisions & Follow-ups and Meeting Minutes through the selected refinement
  provider. There is no echo cancellation. Claims follow
  `docs/meeting-recording.md` and `docs/media-transcription.md`; no accuracy
  measurement is published.
- Chinese: Qwen3-ASR, SenseVoice and FireRedASR2 run locally. First-run setup
  recommends Qwen3-ASR 1.7B on a Mac set to Chinese (SenseVoice on 8 GB or
  less, with Qwen still offered); English gets Parakeet TDT v2 (Qwen3-ASR 1.7B
  as the multilingual alternative); Japanese and Korean get Qwen3-ASR 1.7B
  (Whisper Large v3 Turbo first on 8 GB or less); Spanish, French, Portuguese,
  Russian, Arabic, Hindi and Indonesian get Qwen3-ASR 1.7B (on 8 GB or less
  Parakeet TDT v3 for Spanish, French and Portuguese, GigaAM v3 for Russian and
  Whisper Large v3 Turbo for Arabic and Indonesian come first); other languages
  get Whisper Large v3 Turbo. The Models page labels Qwen3-ASR 1.7B "Best for mixed Chinese
  and English" and describes SenseVoice as "Small and fast. Weaker with English
  terms in Chinese speech." 0.11.0 and earlier recommended SenseVoice
  for English, Japanese and Korean, and 0.10.2 suggested it on a Mac set to
  Chinese too; name them only where the older recommendation matters.
  "SenseVoice" is the original multilingual SenseVoiceSmall (163 MB). 0.11.0 and
  earlier installed the WSYue Cantonese fine-tune under that name; the app now
  shows it as "SenseVoice Cantonese" (166 MB), keeps it working for existing
  installs and lists it only while it is in use. Measurements of the old
  artifact stay as dated history labelled SenseVoice Cantonese.
  Qwen3-ASR and Whisper downloads are pinned to verified revisions from 0.11.0.
  Chinese script converts characters to Traditional by default and can be
  Simplified or Auto; Taiwan vocabulary comes from refinement. Parakeet does
  not support Chinese.
- Mixed-language results come only from Glyvox's own measurement in
  `eval/mixed-asr` (2026-10-21, one M4 Pro, ASCEND plus Taiwan-style TTS;
  SenseVoice from its 2026-10-24 follow-up of the original model),
  held in `src/data/mixed-asr.ts`. Quote it as Glyvox's measurement with its
  date, method link and limits (five Hong Kong/Mainland speakers, synthetic
  Taiwan voice, one Mac, refinement off). Never generalize it into an accuracy
  claim or compare it with other apps.
- English, Japanese and Korean results come only from Glyvox's own
  measurement in `eval/eja-asr` (2026-10-24, one M4 Pro, Google FLEURS read
  speech, 60 clips per language; the original SenseVoice from the same-day
  follow-up), held in `src/data/eja-asr.ts` and shown in
  the offline setup guide. Quote model output with its date, method link and
  limits (read Wikipedia sentences, not dictation; wide intervals; one Mac;
  refinement off). Never generalize it into an accuracy claim, a ranking or a
  comparison with other apps.
- Coding agents and terminals: By default Glyvox pastes once and leaves Return to the user. Opt-in sends follow docs/automation.md. Optional review, turned on per profile, stops a cursor dictation before pasting only when it finds something worth checking and offers the cleaned or original wording in place. Reviewed text never auto-sends.
  Terminal and iTerm2 are confirmed by read-back. Warp, Zed, Ghostty, kitty,
  Alacritty and WezTerm draw their own text: from 0.11.0 History marks the
  paste "Pasted, unconfirmed" without an error (0.10.2 reported it as
  unconfirmed and kept the text on the clipboard). Claude Code / Codex
  refinement runs the signed-in CLI without tools in a temporary folder and
  sends the prompt to Anthropic or OpenAI; destination-specific prompt rules
  need Read app context, which is off by default.
- The app follows the macOS language setting. Traditional Chinese ships from
  0.11.0 and Simplified Chinese from 0.12.0; builds through 0.10.2 are English
  only, and the translated guides say so. Spanish and Japanese interfaces exist in the
  app's catalogs but not yet in a published release; their pages say the released app still shows English
  (`interfaceReleased` in `src/i18n/index.ts`; turn a language on when its
  release is published). Translated pages quote app labels (buttons,
  settings, HUD states, Refined/Original, profile names, Transcribe controls)
  with the app's values for that language from its string catalogs
  (`src/data/app.ts` for shared labels); a label without a catalog entry stays
  as the app shows it. The English and Traditional Chinese pages keep the
  built-in profile names Clean, Concise, Summary and Verbatim in English; the
  app now localizes them, and the other languages use the catalog names. The
  homepage screenshots are rendered from a Debug build of the current release:
  English for English pages, zh-Hant for `/zh-tw/`; the other languages show
  the English render and say so until theirs are rendered.
- History is local, searchable, grouped by day, and flips between refined and original text.
  If refinement fails or times out, the raw transcript is inserted.
- Changelog entries distinguish unreleased development, dated source history and
  personal-use releases from supported public distribution. Never invent a release
  version or publication date, or imply that a version number proves notarization.
  Keep one entry per published product version, grouping rebuilds, with dates as
  UTC days and links to the published release or original source. Review the
  commits between tags when release notes omit the user-facing changes.
  The page title and release titles have no summary paragraphs: each release
  goes straight into change items with their own descriptions. One
  timeline lists the versions; a closed version menu in the title row jumps to a
  release family and marks the one being read. Scroll motion respects Reduce Motion.
- Do not invent prices, discounts, dates, performance measurements, testimonials,
  usage counts, licensing terms or download URLs; the one download is
  `siteLinks.download`.
- Do not publish app renders that contain personal profiles, device names, history or usage counts.
  The homepage's interface section uses the Settings page rendered by
  `scripts/render-app-window.sh` from an isolated empty data directory, in
  English and Traditional Chinese.

## Design brief

The app window's own neumorphism, translated value for value from the native
views: neutral gray chrome around a rounded mid-tone island, raised cards and
capsule keys, pressed wells, light from the top left in light and dark mode. No
hue anywhere except the app's status dots; one graphite key marks the primary
action. Raised keys and recessed wells explain the interaction. Keep readable
contrast, a 13px text floor, visible keyboard focus, reduced-motion behavior,
and useful content without JavaScript. Mac visitors read SF Pro, the app's face.
The first viewport is the hero alone, at every window size, and it holds four
layers so the visitor always knows what matters first (AD-156, after a study of
startup heroes in the vault): one promise (dictation for you and your AI agents), a short explanation of the shortcut, where it runs and that it is free, a free download or copy key with a quiet source link and legible
requirements (macOS 15+ on Apple silicon). Then Home's waveform card from the
app (decorative bars, no metrics, the app's first-run caption for assistive
technology), drawn in 3D as one folded metal ribbon, pointed at both ends,
where WebGL allows (the HTML card otherwise). It shows the product working
without being asked: the first time it is on screen it plays one pretend
dictation, with no text line under it. Holding ⌃⌥ or pressing
the waveform plays another, without recording anything.
Nothing else shows until the visitor scrolls.
The shortcut is shown in the hero caption and the bento. The close (Get
Glyvox) offers both free paths as two cards: the signed download, featured,
with how to open it the first time, and the source build. No prices, plans or
trial.
Every line of copy must inform a decision or explain the product; no taglines,
no narration, no restating a heading. Build pages from `src/components/ui/`.
The logo is the app sidebar's neumorphic mark (`SidebarBrandMark`): a raised
capsule with carved waveform grooves and a caret, without lettering. The hero's
waveform responds to the visitor. Guides, Support and Changelog open with the
same page title block: one size, one top inset and the full content width.
The first example compares scripted speech to a finished message. Visitors
choose a profile or play it on demand. Clarify that actual first practice shows
the transcript before optional refinement. Follow with a hands-on recording
window preview and a link to the real light/dark Settings comparison. Motion stays physical: objects rise from and
sink into the surface and selections slide; nothing tilts or flies through
perspective, except the hero ribbon's folds. Nothing in the hero drifts with the
pointer; the ribbon only answers it where it is (it opens, ripples and catches a
small light). As the hero leaves, the ribbon comes apart into a sound wave of
grains, and a thin silver thread carries on from it beside the content,
crossing sides only in the space between sections and ending over Get
Glyvox's title, drawn by the scroll. Held story titles stay while their
content plays and leave as the visitor moves on to the next section.
The feature grid moves at regular speed. Open with one full-width tile for the
glyvox command and AI agents, linked to its guide, then mixed languages,
vocabulary and local processing. The hero's sentence and one question name the
same feature. Keep seven other features in a disclosure, led by a full-width review tile.
Each has one graphic and one line.

## Search and product guides

The homepage links to a guide hub and nine distinct guides through a picker
of tiles, each one app-part graphic and one short label in the page's
language, with no intro paragraph or Read Guide keys; the hub keeps one
summary line per guide. The guides: offline setup
(choosing a model for your language), mixed Chinese and English dictation
(with the measurement above), dictating prompts into Claude Code, Codex and
terminals, letting an AI agent run Glyvox through the glyvox command, checking
changed numbers, negations and names before pasting, local/cloud data flow, downloading
the app versus building it from source, private meeting transcription, and a dated
comparison with VoiceInk, Handy, Typeless and Apple Dictation on macOS 27. The comparison cites each product's own pages
or source with check dates, says where competitors are better, marks unknown
cells "Not checked", includes whether each can be downloaded and tried today,
and lists Glyvox's current gaps. Where its table does not fit, each product
becomes a block of labelled rows instead of scrolling sideways. Recheck every row before changing
its date; never add rankings, reviews or benchmark numbers. Keep their
answers in static HTML, with descriptive internal links, visible breadcrumbs and
semantic comparison tables. The first viewport remains the hero alone.
Cloud refinement can receive enabled app context as well as transcript and
instructions; some speech providers receive language and vocabulary hints.
The agent guide and Support's command-line answers follow `docs/cli.md`: command-line
control is off by default, an agent may send text it reads to the service behind it, and
no page claims batch transcription, subtitle export or profiles created by an agent as
unique to Glyvox (Superwhisper and MacWhisper document overlapping features).
Local processing claims apply to the selected models, not downloads or updates. Guides must retain these boundaries and active-profile overrides.

`SEARCH.md` owns the search implementation contract and console/submission commands.
The shared layout emits canonical URLs, site/application/page entities and a
1200×630 sharing image, plus breadcrumbs where visible. Do not invent reviews,
ratings or purchasable offers. Preserve current crawler access, sitemap exclusions
and snippet eligibility. `llms.txt` is an optional navigation directory, not a
Google ranking signal. The changelog feed uses the existing release data.

Builds run `scripts/check-search.py` with Python 3 (standard library only).
The check enforces sitemap/canonical parity, internal links, crawler permissions,
metadata, structured data, feed targets and social-image dimensions. HTTP preview
checks also verify response headers, canonical redirects, assets and real 404s.
IndexNow submission is explicit, defaults to a no-network dry run, and checks the
published key and HTML before sending. It does not run during build or deployment.

## Languages

The site's languages follow the app's interface languages. English pages live
at the root; each translation lives under `/<code>/` with the English slug:
`zh-tw` (Traditional Chinese, Taiwan), `zh-cn` (Simplified Chinese), `es`,
and `ja`.
`src/i18n/locales.json` lists each language's code, BCP 47 tag, Open Graph
locale, own name, direction and translated paths; the search check, sitemap
and i18n helpers all read it. Every language translates
every page: the homepage, the guide hub, Support, Feedback, Privacy, the changelog (with its
own feed) and every guide. Homepage copy lives in
`src/i18n/messages`; the other pages in `src/locales/<code>/`.
Translations use natural wording for their audience (Taiwan wording for
zh-tw, Mainland interface terms for zh-cn: 设置, 快捷键, 润色, 模式) and keep
Glyvox, provider and model names in English; app labels follow the app's
interface in that language. Competitor prices in the comparison guide stay in
US dollars, as their own pages state them.
No page links to an English-only version or carries an "(English)" mark.
The header's globe key (and the phone menu's Language row) opens a language
menu, as wide as its names, listing every language in its own name and
leading to this page in that language. The footer has no language list.

## Delivery

An independent Moon project at `apps/marketing`, using Astro and Cloudflare Workers static assets.
Use a shared pnpm workspace and lockfile. Avoid changing the native app's build layout.
Deploy to the project's Cloudflare account. `glyvox.com` is public; `dev.glyvox.com`
must stay behind Cloudflare Access. Keep Worker development and preview URLs disabled.

## App privacy and website statistics

The Mac app collects no usage data, analytics or crash reports. The website
counts daily page views, selected interactions and download requests in
separate aggregate buckets only, plus hourly totals per action without any
breakdown, kept 90 days (AD-212, AD-217, see GROWTH.md). No visitor identifiers,
cross-site matching or session replay. Cloudflare may separately measure page
views and loading times. The privacy page explains both in every language.
The feedback form (`FEEDBACK.md`) is a message the visitor chooses to send, not
analytics; the privacy page's `#feedback` section describes it.
