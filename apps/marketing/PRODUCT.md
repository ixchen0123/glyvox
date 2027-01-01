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
is one optional feature among the others, never the headline: the homepage links
to its guide, which explains when review stops (only when something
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
- Both steps can stay local with local engines. Cloud speech receives audio; cloud refinement and the Claude Code / Codex CLIs receive the transcript. API keys live in the macOS Keychain. Local models download only when chosen on the Models page.
- Parakeet supports European languages, not Chinese; Apple Intelligence
  requires a supported Mac with macOS 26 or later and system availability.
- Built-in profiles are Clean, Concise, Summary and Verbatim; they are editable and resettable. The website's examples are authored text, not a live microphone or a model benchmark.
- Glyvox is free and open source under GPL-3.0-only, with no paid edition,
  account, license key or trial (owner decision, 2026-12-17, AD-172). Both ways
  to get it are free and give the same app with every feature: the signed DMG
  of the latest release (`siteLinks.download`, `Glyvox.dmg` on GitHub
  Releases), which updates itself through Settings ▸ Updates, and a build from
  source with Xcode, which does not update itself. The desktop hero and download card link to the DMG.
  On phones the hero hands over the public download page in the current language:
  the system share sheet opens where the phone has one, otherwise the link is
  copied, and a few words beside it say that Glyvox installs on a Mac. The
  download card retains the direct link and adds the same action. Without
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
- Support owns its troubleshooting answers; the root README only covers getting started.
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
  "SenseVoice" is the original multilingual SenseVoiceSmall (239.5 MB). 0.11.0 and
  earlier installed the WSYue Cantonese fine-tune under that name; the app now
  shows it as "SenseVoice Cantonese" (237.4 MB), keeps it working for existing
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
  Terminal and iTerm2 are confirmed by read-back; from 0.38.4 a paste that cannot
  be read back there is marked like the next group's, and so is every paste into
  the terminal inside VS Code and Cursor, while their editors are still read back.
  JetBrains terminals may still show "Dictation copied". Warp, Zed, Ghostty, kitty,
  Alacritty and WezTerm draw their own text: from 0.11.0 History marks the
  paste "Pasted, unconfirmed" without an error (0.10.2 reported it as
  unconfirmed and kept the text on the clipboard). From 0.38.5 Google Docs, and a
  selected cell in Google Sheets, are marked the same way, and the body of an email
  in Mail is read back up to 50,000 characters. Never name Google Slides, and never
  present either as tested without a recorded paste. Claude Code / Codex
  refinement runs the signed-in CLI without tools in a temporary folder and
  sends the prompt to Anthropic or OpenAI; destination-specific prompt rules
  need Read app context, which is off by default.
- The app follows the macOS language setting and ships in the site's five
  languages. Translated pages quote app labels (buttons, settings, profile
  names, Transcribe controls) with the app's values for that language from its
  string catalogs (`src/data/app.ts` for shared labels); a label without a
  catalog entry stays as the app shows it. The homepage's Settings window is
  rendered in every language from a Debug build of the current release.
- History is local, searchable, grouped by day, and flips between refined and original text.
  If refinement fails or times out, the raw transcript is inserted.
- Changelog entries distinguish unreleased development, dated source history and
  personal-use releases from supported public distribution. Never invent a release
  version or publication date, or imply that a version number proves notarization.
  Keep one entry per published product version, grouping rebuilds, with dates as
  UTC days and links to the published release or original source. Review the
  commits between tags when release notes omit the user-facing changes.
  The page title and release titles have no summary paragraphs: each release
  goes straight into change items with their own descriptions. One list holds
  the versions; a closed version menu in the title row jumps to a release family
  and marks the one being read.
- Do not invent prices, discounts, dates, performance measurements, testimonials,
  usage counts, licensing terms or download URLs; the one download is
  `siteLinks.download`.
- Do not publish app renders that contain personal profiles, device names, history or usage counts.
  The homepage's Settings window comes from `scripts/render-app-window.sh`, which
  uses an isolated empty data directory.

## Design brief

A manuscript (AD-230, 2026-12-22): ink on clean paper and one blue caret, the
same calm as the app's Flat style. The site shows what Glyvox does with its own
words: hold ⌃⌥, or the key on the page, and every line turns into how it was
spoken, filler words and all; let go, and it is written again. The motion is
soft and round, like ink, and that roundness is a product decision, not a
detail to trade away.

The first screen holds the promise, one paragraph (the shortcut, where it runs,
that it is free and open source), the download, the source link and the
requirements. Then one thought written for three apps, mixed languages and
names, where each step runs, AI agents, recordings, Get Glyvox beside the real
Settings window, and questions. Review before pasting stays one link among the
others. Every example is written text; nothing records the visitor.

Every line of copy must inform a decision or explain the product: no taglines,
no narration, no restating a title. Keep readable contrast, visible keyboard
focus, reduced motion, and the full content without JavaScript. `DESIGN.md`
holds the rules and the parts.

## Search and product guides

Each homepage section links to the guides that answer its next question, eight in
all, and the footer lists all ten on every page; the hub groups them by what the reader
wants to do and gives each a picture, a title and one line. In a guide, a step shows the
place it happens in and a choice shows where audio and text go; the text keeps every fact,
source, date and limit the picture leaves out (AD-436). The guides: offline setup
(choosing a model for your language), mixed Chinese and English dictation
(with the measurement above), dictating prompts into Claude Code, Codex and
terminals, letting an AI agent run Glyvox through the glyvox command, checking
changed numbers, negations and names before pasting, local/cloud data flow, downloading
the app versus building it from source, private meeting transcription, what to check
when the Mac's own Dictation stops working, and a dated
comparison with VoiceInk, Handy, Typeless and Apple Dictation on macOS 27. The comparison cites each product's own pages
or source with check dates, says where competitors are better, marks unknown
cells "Not checked", includes whether each can be downloaded and tried today,
and lists Glyvox's current gaps. It opens with the yes-or-no facts as marks,
which repeat cells of the sourced tables below and change with them. Where a table does not
fit, each product becomes a block of labelled rows instead of scrolling sideways. Recheck every row before changing
its date; never add rankings, reviews or benchmark numbers. Keep their
answers in static HTML, with descriptive internal links, visible breadcrumbs and
semantic comparison tables.
The Dictation help guide fixes Apple's feature first, for readers who never install
Glyvox; Glyvox gets one short section near the end, with its limits. Each step links the
Apple, Google or terminal page it comes from (`src/data/mac-dictation.ts`) and uses that
vendor's own setting names in each language, with the macOS version and check date on the
page. A cause no official page states stays out. Recheck the links before changing the
date, Warp's open issue included.
Support's answer about call recordings says what other apps' reports show, since Glyvox
has not tested a call itself, and links Apple's steps from `src/data/call-recording.ts`.
Recheck both pages in every language and the reports in AD-379 before changing its date.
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
