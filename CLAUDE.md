# Glyvox

Personal macOS menu-bar dictation app: speech ▸ LLM refinement ▸ insert at cursor.
Not a Printage company repository; the workspace `dev-guidelines` skill does not apply here.

External contributors: start with `CONTRIBUTING.md` and `docs/development.md`.
This file is the complete engineering contract for the maintainer and coding
agents; its Maintainer environment section applies only to the maintainer's Mac.

## Product goals

`docs/PRODUCT.md` lists the goals the mature app must meet (quality UI, independent
local/remote engines, preset-driven setup, editable and resettable refinement
profiles). Read it before touching UI, settings, or prompt handling, and keep its
status table current. That table records implemented behavior only; release and
verification status belong in the vault (see Maintainer environment).

## Maintainer environment

This section describes the maintainer's Mac, knowledge base and checkout
workflow. Coding agents working for the maintainer follow it; external
contributors can skip it (see `CONTRIBUTING.md`).

### Knowledge vault and project files

- The canonical market research and product knowledge base is the iCloud Obsidian
  vault at `~/Library/Mobile Documents/iCloud~md~obsidian/Documents/Glyvox/`.
  Start at `Home.md`. The vault's `Knowledge Architecture.md` is the complete
  specification for its folders, frontmatter, file names, language and write method.
  `Research/` owns external evidence, `Strategy/` positioning and business decisions,
  and `Product/` readable product knowledge; these describe the current state and are
  rewritten in place, never extended with dated update paragraphs. `Work/` tracks
  issues and tasks. `Records/` only gains dated releases, decisions, studies,
  verification and evidence. Put new research and product analysis there, not in
  Project Files or new repository reports. Record source dates and commits,
  distinguish implemented/tested/released/verified, and retain explicit corrections.
- The repository is authoritative for implementation contracts: code, tests, build
  and release commands, this file and `docs/*.md`. When a vault topic disagrees,
  fix the vault. The vault is authoritative for work status, release and verification
  history, research and strategy; repository docs do not track release or acceptance
  status.
- Update the vault in the same task that causes the change:
  - User-visible behavior, UI rules, limits or build/release contracts change:
    rewrite the affected `Product/` topic and its `verified_on`/`source_commit`.
    Refactors, tests and tooling without a behavior change need no vault update.
  - A user-reported problem, work spanning commits or sessions, a release with
    verification gaps, or committed but unstarted work: create or update a `Work/`
    item. `type: issue` means behavior differs from the specification,
    documentation or clear intent, such as bugs and regressions; `type: task` covers
    features, adjustments, verification and migrations. Items share one `AD-###`
    sequence (next number = highest existing + 1).
  - Commits that advance an item end with a `Refs: AD-###` trailer; append a row to
    the item's log instead of editing earlier rows.
  - A release adds its `Records/Releases/` note and marks included items `released`;
    the push-and-release skill does this.
  - A user decision rewrites the `Strategy/` or `Product/` topic and adds a
    `Records/Decisions/` note. Research rewrites `Research/` and adds a
    `Records/Studies/` snapshot. A wrong vault claim is fixed in its topic with a
    correction record.
- Re-read a vault note immediately before editing it: other sessions and iCloud write
  concurrently. Never move or rename vault files with a bare `mv`; update every link
  in the same change (`obsidian move` waits on a dialog while automatic link updates
  are off). After any vault write, `python3 scripts/check-vault.py` must report 0
  errors. Changing the vault rules updates `Knowledge Architecture.md`, both guidance
  files and `scripts/vault_check.py` together.
- `~/Desktop/Project Files/Production Projects/Glyvox/` stores
  miscellaneous files and resources related to Glyvox.
- `~/Desktop/Project Files/Production Projects/Glyvox/competitor_analysis/repos/`
  stores cloned repositories of competing products for reference and analysis.
  Handy lives in `Handy/` from `https://github.com/cjpais/Handy`; VoiceInk lives in
  `VoiceInk/` from `https://github.com/Beingpax/VoiceInk`.

### Checkouts and branches

The main folder (this repository root) is where the user builds in Xcode and
where releases are made. Keep it on `main`; it is the only checkout of `main`.

- Start every session with `python3 scripts/check-checkout.py`. When it warns,
  stop and tell the user; never build, render or verify from a stale checkout.
  Debug builds run the same check as an Xcode build phase.
- Several sessions, worktrees and subagents work in parallel. Every
  implementation, fix, refactor, documentation or website change, every merge
  of another branch, every spawn of file-editing agents or sessions, and every
  push, release or deploy follows `.agents/skills/parallel-work/SKILL.md`: before
  starting, run `python3 scripts/parallel_work.py status --fetch --paths <paths>`
  and read the area's open Work items and recent Decisions; integrate finished
  but unmerged work that touches your paths first, never edit the same section
  another worktree has uncommitted, and land structural moves as a small commit
  merged first. Claim your task's branch and paths with `parallel_work.py claim`.
  Finished means merged: validated work is merged to main in the same task (or
  reported first as unmerged with the decision asked for). Before a push,
  release or website deploy, `parallel_work.py status --fetch --release` must
  show no unmerged, unparked branch; park long-lived `wip/` branches explicitly.
  Workspace cleanup is routine: run `parallel_work.py cleanup --fetch --apply`
  at the start of every task and `cleanup --fetch --apply --remote` after each
  push. It removes only worktrees and branches already merged into main with
  nothing uncommitted, no claim and no activity for two hours (moving their
  `dist/` evidence to the main folder first), drops dead claims, deletes merged
  origin branches, lists everything it keeps, then prunes `dist/` (see Disk
  hygiene).
- Do features and fixes in a separate worktree on a branch (`claude/<topic>`,
  `codex/<topic>`) created from the latest `origin/main`. Only a single small
  commit may go directly on `main` in the main folder, with no other session active.
- On the maintainer's Mac, create new worktrees in the configured external work
  folder, so their builds and tests write to that drive. While it is not mounted,
  `parallel_work.py` keeps their records, branches and claims and `status` says so;
  never run `git worktree prune`, which would drop them.
  Never start an app built there with `open`: macOS may ask for access to the drive,
  even for a copy of it. Run the executable inside the app directly.
- In a new worktree, copy the main folder's `Packages/SherpaOnnxKit/Vendor` with
  `cp -cR` (`cp -R` to another volume) and run `python3 scripts/generate-project.py` (see Structure).
- When validated, rebase onto `origin/main`, fast-forward `main` in the main
  folder, then remove the worktree and its branch.
- Never leave unfinished work in the main folder. Commit it to a `wip/<topic>`
  branch in a worktree and keep the main folder on `main`.
- `dist/` is ignored and is deleted with its worktree. Before removing one, move
  its `dist/validation/` and `dist/releases/` evidence into the main folder's
  `dist/` without overwriting, and update vault notes that cite the old path.

### Disk hygiene

`dist/` (ignored) holds evidence, not inputs.

- Evidence (reports, JSON, logs, renders, notes, small audio fixtures) stays
  where it was written: vault records cite it by path, so never rename, move,
  compress or rewrite it. Reproducible bulk (model files, `.app`, frameworks,
  DerivedData, SourcePackages, `node_modules`, DMGs on GitHub, `.xcresult`
  once its JSON summary exists) is disposable.
- `scripts/prune_artifacts.py` removes that bulk from runs (children of
  `dist/validation`, `dist/releases` and `dist/`; `dist/tools` is exempt)
  with no file changed for 3 days: model weights, built products and
  dependency trees at once, DMGs outside the newest 3 release folders,
  `.xcresult` bundles after 14 days except in those 3, and `.impeccable/review`
  and `.impeccable/build` entries after 30 days. It lists each run's removals
  in that run's `PRUNED.txt`. `parallel_work.py cleanup --apply` runs it, so
  the routine cleanup at the start of every task and after each push keeps
  `dist/` bounded; `--no-prune` skips it. Run it alone with `--apply`, or
  without to preview.
- Keep the bulk out in the first place. `--e2e-local` data directories,
  `GLYVOX_E2E_MODEL_ROOT`, exported sources, scratch builds and fixture
  apps go in a temporary directory removed when the run ends, not under
  `dist/`; fill a model root with `cp -c` clones from installed models, which
  cost no space, and download only when the download itself is under test.
  Copy only the report, JSON and screenshots a record will cite into
  `dist/validation/<date>-<topic>/`. Reuse one run folder per task and render
  only the pages, states and languages the change touches; a re-render
  overwrites its earlier frames instead of adding numbered copies.
- `dist/` should stay under 5 GB. The prune prints its size and, above that
  budget, the largest runs. Then decide, without asking: delete superseded
  render runs older than 60 days that no vault note cites (read vault notes
  one file at a time, skipping any that do not open: an iCloud file can block
  `grep -r` indefinitely), keep their JSON and notes, and add a line to the
  run's `PRUNED.txt`.
- macOS rebuilds its Shortcuts index (about 0.5 GB of writes) when an app with a new
  bundle identifier is registered and after an app is unregistered; App Intents
  metadata makes no difference. Rebuilding in the same build tree costs nothing, so
  keep build trees, never run `lsregister -u` on a Debug app, and give fixture apps
  one fixed identifier.
- macOS compiles a Core ML speech model the first time each newly built app loads it and
  keeps the result under `~/Library/Caches/<bundle ID>` (measured on 2026-12-24: 1.75 GB for
  Whisper Large v3 Turbo, 465 MB for Parakeet v3, nothing on the second load). Finish the
  code first, then measure Core ML models in one build; use GGUF or MLX models while iterating.
- A new kind of bulky output (a new model format, build product or cache
  directory) is added to `prune_artifacts.py`'s lists and to
  `scripts/test-prune-artifacts.py` in the same change.

### Release Mac

Run `moon run glyvox:release-setup` once per release Mac. The installed pre-push
hook builds committed sources locally for every origin/main push that can change
the app. A push whose changes since the latest published release are only the
website (`apps/marketing/`), Markdown guidance (root `*.md`, `docs/`) and
`pnpm-lock.yaml` changes that leave its root importer (moon) unchanged skips the
app release, and the publish workflow skips with it; deploy the website on its own.
`GLYVOX_RELEASE_FORCE=1` releases anyway. The GitHub workflow publishes the
verified draft after the push succeeds. See `docs/updates.md`
and Local releases below.

## Structure

- Moon is a small task runner around the existing Xcode layout. `.prototools` pins
  moon; `.moon/workspace.yml` maps one `glyvox` project; `moon.yml` defines
  `prepare` (once after clone), `generate`, `build`, and `test`. Use
  `moon run glyvox:build` / `moon run glyvox:test` for routine validation.
  Keep Xcode tasks uncached in moon and serialized by the shared mutex.
  `pnpm build:app` resolves the pinned local Moon binary; `pnpm test:local` runs
  the credential-free regression allowlist through the same Xcode mutex. Project
  generation uses installed XcodeGen or an existing `dist/tools/xcodegen` binary,
  and fails with an installation hint when neither exists. The root `Package.resolved`
  is the canonical reviewed SwiftPM graph; every generation route restores it into
  the generated project. Xcode builds use `-onlyUsePackageVersionsFromResolvedFile`;
  release builds compare the final pins with that committed graph.
- Third-party notices are generated: `scripts/acknowledgements.py generate` writes
  `Sources/App/Resources/Acknowledgements.txt` and `Sparkle-LICENSE.txt` from
  resolved SwiftPM checkouts, binary targets, native inputs and brand assets, using
  the reviewed `ThirdParty/acknowledgements.json` and the pinned texts in
  `ThirdParty/licenses/`. Never hand-edit the output. After changing
  `Package.resolved`, a package manifest, native inputs or a `ModelBrand` image set,
  build once, regenerate, and run `python3 -B scripts/test-acknowledgements.py`.
  Unreviewed dependencies, license files or texts fail; CI and release preparation
  reject stale notices. A native library's components are the ones its pinned version
  actually links, with the versions in that tag's build files; every native license
  text must come from the recorded version's URL. Package parts left out by SwiftPM
  traits are listed under `notBuilt`, and `acknowledgements.py check-app --app <app>`
  (CI and release preparation) refuses an app that contains them. Settings > Updates >
  Acknowledgements opens the bundled file.
  `python3 scripts/generate-project.py --install-xcodegen` is the explicit,
  checksum-verified XcodeGen download for fresh clones; normal generation never
  downloads.
- `project.yml` is the source of truth for the Xcode project. After changing it run
  `python3 scripts/generate-project.py` (bare `xcodegen` drifts the SwiftPM pins).
  `glyvox.xcodeproj` is generated and git-ignored. Release preparation and CI
  accept only the pinned XcodeGen 2.46.0: a copy on PATH counts only when its
  extracted tree and version match the pin, otherwise the checksum-verified archive
  is downloaded into `dist/tools`, and a non-pinned `dist/tools/xcodegen` is
  refused. Normal generation still accepts any installed copy.
- `Packages/GlyvoxCore` holds all engine-agnostic logic and most tests. It
  builds for macOS and iOS (AD-141): Mac-only code (cursor insertion, app
  context, shortcuts, Core Audio devices, subprocess CLIs and scripts, sherpa-onnx,
  ScreenCaptureKit capture and the whole `DictationPipeline`) sits in
  `#if os(macOS)`, and iOS gets its own `AudioRecorder` and the portable
  `MobileDictation` flow. Types portable code names keep their names on iOS as
  small namespaces (`SherpaTranscriber.Model`, `CLIRefiner.Tool`,
  `HotkeyTriggerState.clampedDelay`). Never import AppKit, ApplicationServices,
  Carbon or IOKit outside `#if os(macOS)`; check a Core change with an iOS
  Simulator build (`moon run ios:build`) as well as the Mac tests.
  `Tests/GlyvoxAppTests` holds logic tests for App-only code: the bundle compiles
  `Sources/App` itself instead of using the app as a test host, so tests never launch
  Glyvox. Build containers through `IsolatedContainer` (temporary settings file and
  data directory, injected permissions, a dictation boundary that refuses to record);
  never read real preferences, history, Keychain or the microphone. Run the tests
  (see Validation) before finishing a change in either place.
- `Sources/App` is the SwiftUI shell: `App/` (entry point, `AppContainer`, `ModelLifecycle`),
  `Hotkeys/`, `HUD/`, `Views/` (one file per page, shared components in `Theme.swift`),
  `Debug/` (offscreen renders, self-tests).
- `apps/ios` is the iPhone app (AD-141): its own XcodeGen project, moon project
  `ios`, nested `CLAUDE.md`/`AGENTS.md`, `PRODUCT.md` and `DESIGN.md`. Its rules
  live there; the root sections that apply to it are named at its top. It ships
  through App Store Connect and never creates a GitHub Release (Sparkle's feed
  reads `releases/latest`), and `release.py` treats `apps/ios/` like the website.
- `apps/marketing` is the Astro marketing website, initialized from Cloudflare's
  official Astro Framework Starter and deployed with Workers static assets. Its
  Worker (`worker/index.ts`) runs only for requests that match no asset and serves
  their 404 as `no-store`, so a hashed file requested before a deploy reached it is
  never cached as missing under the immutable `/_astro/*` rule.
  Read its `PRODUCT.md` and `DESIGN.md` before changing content or design, and
  build pages from its reusable components in `src/components/ui/`. The site ships
  the app's interface languages: English at the root, translations under
  `/<code>/` with the English slug (zh-tw, zh-cn, es, ja). `src/i18n/locales.json` (code, BCP 47 tag, Open Graph locale, own name,
  direction, translated paths) drives hreflang, sitemap alternates, the language
  menu and `check-search.py`; add a translated page
  there together with its page file, `_redirects` aliases and `llms.txt`. Every page
  exists in every language: homepage copy lives in `src/i18n/messages`,
  every other page in `src/locales/<code>/` (page copy in `pages.ts`, Support,
  Privacy and guide bodies as Astro files, release notes in `changelog.ts`, each
  language with its own changelog feed). Translated pages quote the app's catalog
  labels for that language. `href()` refuses a missing translation, so nothing
  links to English or carries an "(English)" mark. The language menu (header globe
  key) is as wide as its names; the footer has no language row. No right-to-left language ships yet; styles use logical properties so one can.
  The site is a flat manuscript with line drawings (AD-230, AD-434; `DESIGN.md`). A homepage
  section is a title, one picture and at most one sentence: draw a step, place or result with the
  parts in `src/components/pictures/`, never a picture that only fills space. Never add a shadow, gradient, raised or
  carved surface, or a box around prose. The one hue is the blue caret (`--accent`):
  it marks where text lands and what is current, never text, fills or focus rings.
  Use the tokens in `src/styles/global.css` and its two breakpoints (1000 and 700 px);
  colours carry both appearances, so `prefers-color-scheme` only ever swaps a
  picture. The visitor's own light or dark choice stays in
  `localStorage` and is never sent. Guides, Support and Privacy
  share `GuideSection`. Only the homepage has the hold gesture and ink motion; other pages
  have no entrance or scroll motion. Guide bodies in `src/locales/<code>/guides/`
  date their structured data from Git, so restyle them through CSS, not by editing
  their markup.
  Other pages follow the same idea (AD-436): a step shows the place it happens in, a choice
  shows where audio and text go, and the words add only what the picture can't say. Draw with
  `src/components/figures/`, whose settings are named in `src/data/figures.ts` with the labels of
  the string catalogs and of macOS: a changed label changes there too. `src/styles/pictures.css`
  holds the drawings every page shares, `figures.css` those of the other pages. The comparison
  guide's marks (`src/data/comparison-marks.ts`) repeat cells of its sourced tables and change
  with them; bars stay beside their full table and method. The guide hub's groups are in
  `src/data/guide-groups.ts`, Support's opening picture in `src/data/support-map.ts`, and the
  pictures of feature releases in `figures/ReleasePicture.astro`. `Places` draws /voice beside
  Glyvox, `Strength` what other apps do better and `Clips` the mixed-language test clips; /voice
  has no Chinese, so its window shows an English prompt on the Chinese pages.
  Support quotes the app's catalog labels; add answers rather than squeezing it to
  one screen. Feedback (`/feedback/`,
  AD-154, `apps/marketing/FEEDBACK.md`) is the private intake beside GitHub Issues: a form that
  posts to the site's own Worker, which sends one event to a headless PostHog survey
  (production only from the deployed production Worker). Images lose their metadata, stay in a
  private bucket, are deleted after 90 days and reach the survey only as signed links. It never loads any analytics or
  tracking code, never forwards the IP and never creates a GitHub issue:
  the maintainer turns actionable messages into issues. Support's reporting
  section leads to it first and GitHub second; works without JavaScript. The
  homepage has one gesture: while the visitor holds ⌃⌥ or the key under the promise,
  every line shows how it was spoken; let go, and it is written again (`DESIGN.md`, The
  homepage and Motion). The written line is always the page's real text and keeps its box.
  VoiceOver's ⌃⌥ commands never set it off. Every language writes its own spoken
  lines in `src/i18n/messages`. `src/scripts/hero-motion.ts` stays a chunk of its own
  under 15 KB, in CSS and plain DOM: no 3D or animation library. The footer lists every guide.
  Keep the dictation promise ("Dictation for you and your AI agents.", AD-226), a
  short explanation of the shortcut and local processing, one primary key and a
  legible system requirements line in the hero. Samples are scripted and use no
  microphone. Review before pasting is one feature, never the headline. MacDownload links to
  the latest free Glyvox.dmg. At 700px or less with JavaScript, the hero
  hands over the localized public #get-glyvox URL instead, even on dev: touch
  screens with a share sheet open it, others copy the link, and a few words
  beside it say Glyvox installs on a Mac. Sharing is not counted. On a Mac, pressing
  the hero's download shows the next step in the requirements' place (`data-after-download`),
  one line in every language so nothing moves; it is not counted. Get Glyvox lists what setup
  asks for: the speech model, both permissions by the name macOS gives them, and refinement,
  which is optional and off at first. Always
  keep a direct download in Get Glyvox. Glyvox is free (AD-172): the site never shows a price, plan,
  trial or checkout, and `/pricing/` in every language redirects to that
  language's `#get-glyvox`. Get Glyvox offers the signed download,
  which holds the section's one primary key and says it is notarized by Apple, and
  the source build. Every place that offers the download says Notarized by Apple in
  its language (AD-004); on the hero it joins the `home.requirements` line. Keep `cssMinify: "esbuild"`
  (`astro.config.mjs`). JavaScript packages
  use the root pnpm workspace and lockfile; do not add nested repositories or lockfiles.
  `pnpm dev:marketing`, `pnpm check:marketing`, `pnpm build:marketing`, and
  `pnpm preview:marketing` run its independent Moon tasks. Website-only changes
  require those checks and desktop/mobile browser verification, not Xcode tests.
  Get Glyvox shows the real Settings window, light or dark with the page; regenerate
  `public/app/` with `apps/marketing/scripts/render-app-window.sh` from a Debug
  build of the current release (isolated empty data, grayscale) when that page,
  the sidebar or materials change; it renders every site language.
  Keep the generated WebP origin sidecars with those screenshots.
  The repository README stays short enough to read in a minute: what Glyvox is, a
  feature list of one line each, getting started, AI agents and the shortest source
  build. Put details in `CONTRIBUTING.md`, `docs/` or the website guides and link them.
  The repository README's banner and framed windows live in
  `apps/marketing/readme/` (outside `docs/`, so they never count as an app change
  for a release); regenerate them with `apps/marketing/scripts/render-readme.sh`
  from a Debug build when the pages they show change. They use isolated sample
  data and one fixture microphone, grayscale, light and dark.
  Keep the changelog current with published app releases: one entry per product
  version, dated by the UTC day of GitHub publication, with a release/source link.
  Releases up to 0.28.0 are no longer on GitHub; their entries link to the tagged source.
  Group rebuilds under their version and verify changes against the tagged sources.
  Feature releases have a title and no summary; patch releases show no visible title
  (`DESIGN.md`, Changelog). Keep the version menu, and content readable without JavaScript.
  Search contracts live in `apps/marketing/SEARCH.md`. Mixed-language accuracy
  statements come only from `eval/mixed-asr` through
  `apps/marketing/src/data/mixed-asr.ts`, quoted as Glyvox's dated own measurement
  with its method link and limits; update both when the measurement is re-run.
  English, Japanese and Korean accuracy statements come only from `eval/eja-asr`
  through `apps/marketing/src/data/eja-asr.ts` (model output, shown in the offline
  setup guide), quoted the same way; update both when the measurement is re-run.
  Website guides that describe insertion or model recommendations describe the
  current release and name a version only where older behaviour differed; when
  `selfDrawingEditorBundlePrefixes` or the onboarding recommendation changes, update
  the coding-agent and mixed-language guides in the same release. Keep factual guide content,
  metadata and structured data aligned; never invent sale availability, reviews or
  ranking claims. The app comparison guide cites each product's own pages with
  check dates, states where competitors are better and marks unknown cells Not
  checked; recheck rows before changing their dates. The Mac dictation help guide
  (`mac-dictation-not-working`) fixes Apple's own feature first and mentions Glyvox only near
  the end, with its limits. Every step links the official page it
  relies on, from `src/data/mac-dictation.ts`; recheck every link there, including the open Warp
  issue, before changing its check date. Marketing builds validate generated crawlability, canonical URLs,
  sitemap membership, links, feeds and social previews, and title (60) and
  description (160) widths, CJK counting double. Keep `_redirects` aligned
  with canonical HTML routes. The build also fails when a page, anchor, redirect or
  control counted by the anonymous totals listed in `site-contract.json` is missing
  (retire one there with its destination), or a homepage outgrows `size-budget.json`;
  see the website README, Site contract and size budget. Chinese pages carry
  `hreflang` by region and by script alone. IndexNow defaults to a dry run; submission is a
  separate explicit command after publication, never a build side effect.
  `https://dev.glyvox.com` is the development site (`pnpm --filter
  @glyvox/marketing deploy:dev`, Worker environment `dev`, behind Cloudflare
  Access; `glyvox.com` itself is public): `PUBLIC_SITE_ENV=dev` makes every page noindex. The guides say release builds are notarized by Apple.
  The production site counts page views, listed actions and download requests as
  separate daily totals in a private D1 database (AD-212, `GROWTH.md`); the private
  dashboard also keeps hourly totals per action, never by page, language or country,
  for 90 days (AD-217): no cookies,
  identifiers, IP addresses or analytics SDK, and nothing from visitors sending
  DNT or GPC. Page views and downloads also count country, device, operating system
  and browser, and page views their traffic source and browser language, each
  reduced on the request to a fixed label in `worker/growth-classify.ts` (AD-224);
  the referrer host, user agent and language header are never stored. Never add an
  identifier, a joined dimension or a third-party tracker, and never bind the dev site. `/download/` redirects must work without the
  database. Keep the privacy page in every language matching what is counted; it
  also discloses that the host Cloudflare may measure traffic and page performance
  separately (AD-205). Keep the hosting settings unchanged.

- The app icon is code: edit `scripts/render-app-icon.swift` and run it from the
  repo root. It generates waveform-only Pure Wave, Carved Wave and Night Wave
  images, the bundled Carved Wave `AppIcon.appiconset`, the website PNG/favicon,
  and the iOS app icon (full bleed and opaque: Carved Wave light, Night Wave dark).
  Do not hand-edit generated PNGs. Keep the outer rounded-square tile, five-bar
  rhythm and neutral grays; the app icons have no inner capsule or caret.
  Share Carved Wave's geometry across all three: 84-point bars, 30-point gaps,
  480-point maximum height, the same five height ratios and a -3-point horizontal
  offset on the 1024-point canvas. Only materials differ: darker raised Pure Wave
  bars, darker Carved Wave grooves, and bright Night Wave bars on a darker tile.
  Settings > Appearance stores independent light/dark icon choices, defaulting
  to Carved Wave and Night Wave. All three artworks are available for either theme.
  Follow the app's effective appearance, including system changes in Auto, and apply
  saved choices at launch through `NSApplication.applicationIconImage`. This changes
  the running Dock icon; never modify the signed bundle or Finder metadata at runtime.
  Finder uses the bundled Carved Wave icon. Generate exploratory variants only in
  scratch directories. After icon changes, run
  `uv run apps/marketing/scripts/render-brand.py` for the separate capsule wordmarks.
  The sidebar and Home waveform keep their capsule and caret. The website has its own
  flat design and does not follow the app's materials.

- Native sidebar branding is `SidebarBrandMark` in `MainWindow.swift`: a compact
  28-point-high raised neumorphic capsule with five waveform bars and a separate
  caret carved into it, without visible lettering. Keep the waveform height
  pattern. The capsule face is the sidebar itself, unfilled, lifted only by soft,
  wide `SurfaceShadows` (highlight up-left, shade down-right, excluded from the
  face). Never give it an edge stroke or a tight highlight that reads as an
  outline. The bars and caret are opaque grooves with a darker floor, inner shade
  at the top-left edge and inner light at the bottom-right; never raise them.
  Increase Contrast adds explicit edges.
  Scale the original compact mark uniformly by 1.4: about 57 by 28 points
  in a 30-point row. Retain its leading alignment, outer spacing and the
  accessible name Glyvox.
  It is a static image, not a button or a live meter.
  The expanded sidebar is 180 points wide.
  Collapsing the sidebar keeps an icon rail. Derive its width from the unchanged
  brand width plus equal 20-point side insets. Center destination and microphone
  icons horizontally while preserving their expanded
  vertical positions and row heights. Hide text, retain tooltips and accessible
  names, and keep the sidebar toggle available to expand it again. In both sidebar
  states, place the toggle outside the sidebar in the page island's heading row, with
  its symbol aligned to the page leading inset and its center on the heading row;
  it never moves into the titlebar. Always inset the page heading beside the toggle
  so their hit areas stay separate.
  The website's wordmark, `apps/marketing/src/assets/wordmark.svg`, is the drawing of the name: one
  stroke width, the g's bowl the same circle as the o, and y and v sharing their top. The outlined
  `SidebarWordmark.imageset` SVG remains the installer wordmark: the capsule with that same lettering.
  Never typeset the name again; a changed drawing goes into both files, the social cards and the README banner.

## Rules

- The window chrome uses `SidebarBackground` across the whole window, behind the
  sidebar and around the page island: one fully opaque color,
  `Theme.chromeBackground`, white level 0.95 in light mode and 0.21 in dark mode.
  The sidebar has no translucency or desktop blur: `WindowChromeView` keeps the
  window opaque with the same background color. Do not reintroduce
  `NSVisualEffectView` behind the sidebar.
- Pages render on one rounded content island through `.contentIsland()`,
  including onboarding. It is inset by `Theme.islandInset` (the sidebar's 10-point
  content inset) from the top, trailing and bottom window edges; the sidebar's
  own inset is its leading gutter. Setup has no sidebar and adds the same leading inset. Use `Theme.islandRadius` (12-point continuous
  corners). Flat fills it with `FlatPalette`'s page tone (0.965 light, 0.125 dark);
  Neumorphism uses `Theme.islandBackground`: 0.90 white in light mode and 0.15 in
  dark mode. There, in both appearances, the island must stay darker than the chrome and
  at the Home hero's surface gray (light hero 0.90, the same gray; dark hero
  0.18 just above it) so neumorphic elements rise from it. Keep it a mid-tone
  with room for both the white highlight and the shade; never brighten it toward
  white or darken it toward black. Separate it with a hairline edge only, no shadow or sidebar divider.
  The island clips its page,
  including the sticky header blur; the chrome must not bleed into that blur.
  The recording HUD is not part of this shell.
- Keep every project-owned `AGENTS.md` and its same-directory `CLAUDE.md` as
  byte-for-byte replicas. Whenever documentation, Markdown, project behavior or
  workflows change, update affected guidance in both files in the same change;
  never update only one. Create, rename, move or remove both files together.
  Verify that every pair matches before finishing or committing the change.
- After completing and validating a requested fix or feature, make a local
  conventional commit for that task on its branch (see Checkouts and branches)
  unless the user asks to leave it uncommitted.
  Stage only task-related files or hunks; preserve unrelated worktree changes.
  If the task cannot be committed cleanly, explain why.
- Publish what is finished (the 2027-01-02 decision): once a version holds a milestone and
  its automated checks pass, the coordinating session merges, pushes and releases it and
  updates the website without asking. Never leave a finished version waiting for an answer;
  unverified checks are recorded and reported, not a reason to wait. Spawned agents and
  other sessions never push, release or deploy.
- Interface consistency is a product requirement. Native section cards must have
  equal top, bottom, leading and trailing insets: `Theme.cardPadding` (16 pt).
  All page content cards use `Theme.cardRadius` (18 pt) for continuous corners.
  Use `PageSection` and `SettingsCard` for settings sections, including Settings
  and Models. The card owns the outer padding; rows inside it must not add another
  vertical inset. Use shared spacing tokens instead of page-specific values.
  Text uses the `TextStyle` tokens in `Typography.swift` through `.appFont(_:)`,
  never a fixed `.system(size:)`; symbols, brand marks, the HUD and the native
  menu keep fixed sizes. Settings > Appearance > Text size (Default, Large,
  Larger: 1.0/1.12/1.24) scales the tokens because macOS applies no Dynamic Type
  to SwiftUI text; Default keeps the design sizes. At Larger, copy wraps rather
  than truncates in the 784-point window, and fixed text columns grow with the
  scale. AppKit draws native menu-picker titles at 13 points, so above Default
  `SoftPicker` draws the selected choice's label at the scaled body size and widens only
  as far as that title needs, at most with the scale; the native picker stays underneath at 0.001 opacity (never 0, which
  drops it from the accessibility tree) for VoiceOver and the keyboard. Every control has a VoiceOver name (not just a placeholder) and state;
  never emit `accessibilityHidden(false)` (use `accessibilityHidden(true,
  isEnabled:)`), never let an SF Symbol name a menu, and give labelled composites
  a role. Section titles are headings. Spatial animation has a Reduce Motion
  branch; see `docs/accessibility.md`.
  Descriptions use the shared `.supportingText()` style: 11-point regular,
  secondary text below 13-point setting titles. Keep each description to one short
  phrase when possible; retain essential privacy, cost and recovery information.
  Remove redundant descriptions and place longer explanations in existing details
  disclosures. Error notices keep the message and action in one horizontal row;
  long diagnostics may wrap beside the action. Reuse `NoticeRow` inside an existing
  card and `InlineNotice` for a standalone card; never nest cards or repeat their
  outer padding.
  A failure says what happened, whether the words or audio are safe, and the next
  step or the button beside it; status codes, provider text and framework errors come
  last in parentheses. Show errors through Core's `FailureText.reason` (or `.speech`
  for speech models), never a bare `localizedDescription`, and join sentences with
  `FailureText.sentences`. Name the action that failed with `FailureText.because`;
  recording errors go through `MeetingError`'s `notStarted`, `ended`, `notProcessed`,
  `notSaved` and `notListed`, since only the step knows whether audio exists.
  Copy names buttons, pages and fields as the interface does.
  Read errors offer reload/retry-read, not Retry Saving. While History is not open there is one
  notice, and its button opens it (`HistoryProblem`); `historyStorageError` is set whenever the
  store is closed, except after Reset. Whatever shows saved dictations follows
  `DictationPipeline.historyRevision`, never `isSavingHistory` (AD-354). Never ask to restart, reopen or quit while words or audio
  wait in memory (AD-345). Setup buttons are Open Models, Get Model or Add API Key; a permission
  that is on reads Allowed. "Saved on this Mac" says where something is kept, never that it is not
  uploaded. Claude Code and Codex get at least 60 seconds: show `LLMConfig.shownTimeout`, never the
  saved number. A lone sentence under a setting title has no full stop; Core sentences that are also
  joined drop theirs through `withoutLoneStop`. Separate every Home readiness row
  with `RowDivider`, including rows without a trailing action. `RowDivider` is the
  only separator inside cards: a single hairline in Flat; in Neumorphism an engraved
  groove, a shade line with a highlight line just below it from the same top-left
  light, never a flat hairline.
  Section headings use a shared 32-point minimum row height, a 12-point gap to
  their content and 28-point section spacing. Center titles and trailing controls
  vertically within the row, including provider pickers. Inset only the heading
  text by `Theme.sectionTitleLeadingInset` (4 pt) for optical alignment.
  Page content must fill its available width after `Theme.pagePadding`; do not add
  a left-aligned maximum width that strands section controls far from the window's
  right edge. Section headings, their trailing controls and cards share one right
  edge. Use `SoftPicker(title, selection:, width:)` for menu pickers in settings rows or
  section headings so the visible control aligns with that edge. Numeric settings with a
  stepper must also support direct keyboard entry through `SettingsNumberStepper`.
  Settings keeps a recessed Search settings field at the right of its page
  heading. Index the actual section titles, setting names and descriptions through
  `PageSection` and `SettingRow`; do not maintain a duplicate catalogue. Match all
  query terms case/diacritic-insensitively, prioritize exact setting names, and
  retain page order otherwise. Debounce typing, rebuild the index only when copy
  changes, and never search during scrolling. Keep results in place with recessed
  highlights 4 pt inside the card edge with concentric 14 pt corners, scroll
  the active result clear of the sticky header, and support
  keyboard focus, previous/next, clear and no-match states. Search reveals conditional
  controls with their prerequisites without changing settings. Result jumps are
  never animated: an animated `scrollTo` leaves SwiftUI's stored offset behind and
  the next focus or accessibility update pulls the result out of view, so Reduce
  Motion needs no separate branch. The settings-search fixture asserts that walking
  the accessibility tree leaves a settled result in place; other pages remain unaffected.
  Keep settings copy purposeful: do not add descriptions that merely restate the
  selected provider, that a list is showing models, or other facts already obvious
  from the control. Keep concise text when it changes a decision or explains an
  actionable error, unavailable state, permission, or cost. Put related heading
  actions immediately beside their selector rather than separating them with a
  fixed-width invisible frame. A scrolling model table opens at the model in use
  (`ModelTableOpening`): by row ID, never animated, and never again once the person scrolls or
  chooses another model. Cloud speech prices are per hour everywhere. Provider selection uses one compact picker, not
  a grid of decorative provider cards. Models lists speech in one Speech models
  section (AD-108): its heading holds a location picker (On this Mac or Cloud,
  opening on this Mac, with no page-level filter) and, right of it, that location's
  provider picker defaulting to All. Both filter browsing without changing the
  active speech config; only choosing a model selects its provider. The local view opens with a
  compact set from `LocalModelShortlist`: the recommendation plus at most two
  curated Verified alternatives (never Qwen3-ASR 0.6B), deterministic per language
  and memory, then Your models (app default, active profile binding, installed and
  downloading models it does not already show). Show All Models (N) reveals the
  full table; choosing a local provider lists all of that provider's models and
  hides the button. The choice persists
  in `AppSettings.showsAllLocalModels` without counting as an existing setup, and the
  button hides while searching. Search always covers the whole catalogue, including
  language names. Each row shows one strength label, never an accuracy claim
  Glyvox has not measured, and its languages as one compact tag
  (`ModelLanguageTag`, AD-122): "30 languages", "English only", or for lists Glyvox
  does not have "Languages set in macOS", "Detects languages" or "Languages
  unverified", never an invented list; a long tag wraps rather than widening the
  row past the window. Local and cloud rows read the tag from
  `SpeechLanguagePolicy.capabilities` through `ModelLanguageInfo`. Its tooltip names
  every language (the user's language first); the tag is a label, never a control.
  Every local and cloud row has an info button (`ModelInfoButton`, AD-145) before its
  pin: hovering shows the model's details (`ModelInfo`: developer or provider,
  runtime, size or price, testing tier, ratings, languages) as a tooltip, and
  clicking opens `ModelInfoSheet` from the page (Details, then Languages: Your
  languages and all A to Z with search past 12, or the tag's explanation when there
  is no list). Clicking anywhere else in a row chooses its model (an installed one
  for local rows); the info button, the pin and the download, cancel and delete
  buttons keep their own clicks. Every local and cloud row has a pin button (`ModelPinButton`,
  AD-124) with a name, Pinned/Not pinned value and tooltip. Pins are
  `AppSettings.pinnedSpeechModels`, keyed by `ModelEntry.id` or
  "<preset id>/<model id>", a view preference outside the `settings.` keys that
  Reset All clears; unknown IDs are ignored. Outside search, pinned local models
  lead under a Pinned heading (`ModelCatalogue.localItems`, catalogue order) and
  pinned cloud models come first (`ModelCatalogue.pinnedFirst`), in the compact
  set, the full table and a provider filter; each row is listed once (a pinned
  shortlist row keeps its label) and pinned retired or Experimental models stay
  listed. Search keeps the normal order. Language summaries state the model's own
  coverage, never support relative to Chinese; Chinese-only strengths (Qwen3-ASR
  1.7B's mixed Chinese and English) show only to users with a Chinese language
  (`ModelCatalogue.speaksChinese`). Local rows whose model shows live text with the
  Selected speech model source (`ModelSpeechPreview.showsLiveText`) carry an accent
  Live text badge below their tags. Keep table headers fixed and cap the
  scrolling rows of the full and cloud lists, and of any compact list over six
  rows, at `Theme.modelTableMaxHeight` (300 pt); shorter lists show every row
  without an inner scroll. The full local table opens with Recommended for your
  language, then Verified and built-in models, then a collapsed Experimental
  disclosure that search opens.
  Collapsed, it still lists Experimental models in use: the app default, the active
  profile's binding, installed files (checked on a worker) and running downloads;
  `models-performance` asserts this. Tiers
  are data in `ModelCatalogue.verificationEvidence` with a source per ID (GigaAM v3
  E2E RNN-T cites `eval/intl-asr`); promote a
  model only after an actual download, load and transcription.
  Long model tables use native List virtualization; group each row with its
  separator as one cell. Short lists measure an eager stack and clamp geometry
  observations to the viewport cap. Preserve native accessibility scrolling;
  do not expose SwiftUI lazy-stack identity traversal for end-of-list actions. Check installation on a worker,
  cancel stale UI updates on row eviction, and refresh after download completion.
  Use the model's official brand icon, falling back to its creator's company logo,
  never a color-coded waveform. Show the hosting provider beneath cloud models so
  the same model on different services stays distinguishable. Bundle brand assets
  locally and document their sources in `docs/model-brand-assets.md`. Render brand
  icons in 24-point white tiles clipped to 6-point continuous rounded corners,
  keeping transparent artwork on white in both appearances. Keep compact
  13-point model names and 11-point secondary text, with equal 16-point row insets.
  The selection mark, brand tile and name are 16 points apart
  (`ModelRowLayout`); rating meters are five 6-point segments; the local table's
  Storage column fits local sizes while the cloud table sizes Pricing to prices.
  The model dictation uses sits in a recessed well 4 points inside the card
  (`modelRowWell`), and a loaded model reads In use. Rows show the Experimental
  tag but no Verified tag.
  User-facing summaries (Home readiness, the Profiles speech row) name models
  through `ASRConfig.displayName` / `LLMConfig.displayName`: catalogue titles with
  local runtime/quantization or cloud host, and the refinement provider with a
  readable model name. Unknown or custom models fall back to their raw ID.
  `engineLabel` and `engineID` are diagnostic: help text and logs only.
  Profiles uses the selected name as a leading menu heading (16 pt semibold,
  down chevron, raised only on hover). Show In Use next to the active name or
  Use Profile at the trailing edge for an inactive choice. Keep the rename pencil
  at the end. Choosing a profile to edit never activates it. New Profile, the
  pencil and Rename Profile focus the inline field in place of the heading.
  Each profile may bind a speech model; nil means Use App Default. Store only the
  provider/model selection and custom-server endpoint/key reference, never key values
  or copies of shared language/script settings. Resolve the active profile for
  preflight, loading, recording limits, transcription and Home/menu status without
  overwriting `AppSettings.asr`. Capture the profile and resolved speech config at
  recording start together with refinement and output settings; use that same snapshot
  for preflight, prewarming and processing. Changes apply to the next recording;
  explicit retry resolves current processing settings while keeping the original
  delivery target and policy. Keep Speech model visible with refinement off, preserve
  bindings on duplication, and clear them on reset. Models edits the app default
  and shows when the active profile overrides it. Missing models or credentials
  require setup; never silently fall back to another speech model.
  Keep Apple Speech locale available for an active Apple binding. Protect the app
  default, the active profile's model and, with Choose profile by app on, every
  model an app rule's profile binds from deletion; re-measure SetupFacts after
  deleting files. Downloads must not
  change the app default while a profile override is active.
  Choose profile by app (`ProfileStore.choosesProfileByApp`, off by default) applies
  `AppProfileRule`s stored in profiles.json: one app by bundle ID, or an
  `AppProfileRule.selectableFamilies` family (code editors, terminals, email, work
  chat, personal messages, documents) classified from the bundle ID alone, never
  from window content and independent of Read app context. Browsers have no family:
  classifying them would need their URL. Rules point at existing profiles; never
  ship preset rules or invent profiles for them. An app's own rule beats its
  family's, which beats the chosen profile. Recording start resolves the frontmost
  app before preflight and snapshots that profile, including its speech binding and
  refinement opt-out; a rule change during startup is rejected as changed setup. It
  follows a different captured destination only when that needs the same speech
  model and no unchecked refinement. Retries resolve current rules for the
  recording's original app; practice ignores rules. Deleting a profile removes its
  rules; Reset All clears them and turns the switch off; resetting a built-in keeps
  them. Unreadable rules are skipped without setting the file aside and written back
  unchanged on save (deleting their profile or Reset All removes them); rules for
  missing profiles and duplicates are dropped on load. The menu titles an automatic
  profile `Profile: <name> (auto: <app>)` through `MenuTitle.profile`, from a
  frontmost-app tracker that ignores Glyvox, shortening the app name before the
  profile name. `AppContainer.speechConfig`, Models and Profiles labels and
  preloading still follow the chosen profile.
  The sidebar microphone overlay contains device choices with a live ten-cell
  meter at each row's trailing edge. Omit decorative descriptions and a separate
  meter card; retain actionable permission and device errors. Keep it compact:
  336 points wide with an 8-point inset, a 28-point title row and 32-point rows on
  the sidebar's scale, aligned with the microphone capsule and 8 points above it.
  Monitor each eligible device once and share its level with System Default.
  Identify wired/wireless Continuity microphones by Core Audio transport type;
  preview them only when selected, including when System Default resolves to them.
  Opening the picker must not connect unselected iPhones. Stop their previews on
  deselection, and stop all previews when closed or the aggregate pipeline is busy,
  including pending startup, media work, meeting capture and maintenance. Guard
  device/channel setters with the same aggregate state.
  Sidebar destination selection is an opaque recessed well: 2.5-point depth,
  top-left inner shade and bottom-right inner light. The microphone button is its
  deliberate inverse, so a control never reads as a selected page: a raised
  38-point button (`NavigationStyle.microphoneHeight`) in the sidebar's tone with
  top-left light and down-right shade, its symbol in a recessed 32-point socket
  (`MicrophoneIconSocket`), plain rather than carved, with a trailing chevron;
  pressing sinks it into a well. Both use `NavigationStyle.wellShape`, 12-point
  continuous corners, and the same 4-point inset from the sidebar content edges
  (`NavigationStyle.destinationInset`), so the same width. Destinations are
  34 points high (`NavigationStyle.destinationHeight`) with a 28-point icon island.
  Destination and microphone labels share a 44-point start
  (`NavigationStyle.labelStart`). Destinations have no chevron, so their trailing
  padding is 6 points and titles stay on one line. Hover and press fills on
  destination rows use the same radius. One well serves both destination groups: rows publish their
  bounds with `.sidebarSelectionAnchor`, and `.sidebarSelectionWell` slides it to
  the selected row on a 0.36-second ease-in-out curve (`SelectionMotion.curve`,
  cubic-bezier 0.65, 0, 0.35, 1), whatever changed the
  page. Rows never draw their own selected well; Reduce Motion moves it instantly.
  Inside the well, the selected icon rests on a flat raised island built like a
  switch knob on its track (`SoftWellIsland`): a solid square face whose corners
  follow the well's, concentric at 9 points (`NavigationStyle.iconIslandShape`), and
  that touches the well's top, bottom and leading edges 3 points in
  (`NavigationStyle.iconIslandInset`). Its highlight and shade stay clipped inside
  the well, never leaking out. Rows publish their icon bounds with
  `.sidebarSelectionIconAnchor`; the icon frame equals the island's side. The well and island animate independently: the well
  moves first and the island follows on the same curve 300 ms later
  (`SelectionMotion.islandCurve`), visible only inside the moving well. The selected
  symbol is carved deep into the island (`SidebarIcon`): a dark glyph with a shade rim
  up-left and a highlight rim down-right, appearing as the island arrives.
  Home summary fills use one solid neutral gray, raised inside their inset track
  with a top-left highlight and down-right shade; never a brand hue.
  Sidebar destination and microphone symbols use
  `Theme.sidebarIconSize` (13 points).
  Keep the main window 784 points wide with resizable height (minimum 600 points).
  Hide its green zoom/full-screen button; preserve Close and Minimize.
  Inset the native window buttons 16 points from the top and leading edges
  in the 46-point titlebar. Page
  titles use 18-point semibold type. Headings and actions use a separate
  32-point row with equal 16-point insets above and below it inside the island.
  The backdrop blur ends at the bottom of this 64-point sticky header. The bottom 5 points feather into a visible 1 pt
  blur; increase quadratically to 32 pt at the top. Do not leave a
  nearly sharp lower region or obscure entering text immediately.
  Use `ProgressiveHeaderBlur`; never simulate this with material opacity, a tint
  gradient or a short edge fade. Keep header labels and controls sharp. The
  undocumented compositor filter is isolated and capability-checked, with a
  standard material fallback on unsupported systems. Suppress native hard
  scroll-edge separators; only Reduce Transparency gets an opaque header. Keep
  the 24-point content inset inside scrolling content except on History. Its
  fixed filter row has 12 points above and below, with the other 12 points
  inside each scroll view. Preserve vertical positions on collapse.
  History has a compact 52-point timeline (widened by the Text size scale)
  beside its independently scrolling cards. Timeline day headings always show calendar dates such as Sep 25;
  reserve Today and Yesterday for the main card column. Every time of day in the app
  comes from `ClockTime`: the 24-hour clock in every language and region (13:32,
  never 下午1:32 or 1:32 PM), since day periods overflow the timeline; dates keep
  the region's format. `ClockTimeTests` checks each shipped language against the
  column. One time-and-tick button
  jumps to each entry; the current entry stays
  highlighted as the cards scroll. Returning the cards to the top also restores
  the timeline's first day heading, even when its first entry is already active.
  History prepares grouping, formatted labels, text previews and audio availability
  once per database page off the main actor. Keep timeline scroll state separate
  from page data, and find the first visible record through the snapshot ID index.
  Scroll the timeline only when the highlighted row reaches its visible edge,
  leaving room ahead; selection updates per-row marks. Never scroll it or
  re-evaluate its body for every current-record change; the fixture checks this.
  Never scan or regroup all loaded records during scrolling or check files from
  row bodies. Keep accessibility scrolling independent of SwiftUI lazy-row identity
  traversal; its lightweight representation exposes visible rows, shares row actions
  and provides first/last, page and record navigation. Track timeline visibility
  per rendered row so programmatic jumps expose the visible timestamps to
  accessibility. Remove visibility when lazy rows disappear as well as when their
  visibility callbacks change; returning to the top must not retain offscreen
  timestamps. The navigation fixture asserts this cleanup. Exclude zero-visibility
  prefetched rows from active-entry tracking, and reveal the real row before
  presenting Details or Delete. Collapsed text uses bounded native layout with sizing
  cached across lazy-row recreation and Show More created only when needed, not
  hidden full transcripts or geometry-to-state height feedback. Preserve full text
  for Copy and expansion, and keep expansion/version state outside lazy rows.
  Explicitly clip the native transcript field to its measured bounds so long text
  and selection cannot draw over Show More, the version picker or card actions.
  Verify the drawing boundary as well as the six-line measurement.
  Keep day groups, search, lazy card loading
  and native card actions. Home Recent and History show durations through
  `DurationLabel`: seconds, with one decimal below 10 s. A failed History read
  shows only its Reload History notice, never the empty state;
  `GLYVOX_RENDER_HISTORY_ERROR` applies to Home, History and Transcribe. The timeline follows the same filtered records. Refresh sidebar word totals after single/all history
  deletion and every completed save retry; reject stale asynchronous count results.
  Home's waveform well is 60 points tall with 24-point minimum horizontal inner insets.
  The hero card itself is raised: `SurfaceShadows` casts a soft highlight up-left
  and a shade down-right from the top-left light (radius 10, offset 5 on both axes).
  Never leave it unlit. Its
  surface is one flat tone (0.90 light, 0.18 dark) with no ramp or sheen; the
  cast shadows carry the depth, with a clearly darker light-mode shade.
  Keep light-mode bars visibly darker than the well, with raised highlights and
  down-right shadows. Preserve bar heights and hover behavior. The caret and the
  hovered bar are neutral gray, a step darker in light mode and brighter in dark
  mode than the bars, raised with the same lighting; never violet, cyan or a glow.
  The hero card's edge highlight stays faint; its cast shadows carry the depth.
  Home waveform entrance waits for initial history, then animates rendered scale
  once; never animate placeholder replacement or per-frame bar layout height.
  Each real waveform bar is a keyboard-accessible button keyed by its saved
  record ID. Clicking toggles that dictation's delivered text inside the hero;
  another bar switches it, and Close or Escape dismisses it. Keep the selected
  bar highlighted with a small dot while retaining hover magnification. Reuse
  History's selectable six-line transcript with Show More and full-text Copy.
  Clear selection when the period changes or the record leaves the overview.
  Empty-state strokes are decorative. The four headline values use 23-point type.
  Before the first saved dictation, the hero replaces its zero metrics with a
  same-height first-dictation headline; the metric row stays hidden until history
  loads. Only a loaded, empty History is a first run (`HomeHistoryContent`): a failed
  read or missing store shows History Unavailable and an error-aware Recent card.
  Home's readiness card, hero and the sidebar footer share `SetupReadiness`, which
  also reports the pipeline's blocker (`DictationBlocker`): full kept-recording
  bounds (retry or discard). The footer opens Home (Finish Setup, or Recordings to
  Retry when that is the only issue), or Models after a failed download of a model
  dictation does not use (Model Not Downloaded). File and system
  checks behind readiness come from `SetupFacts`, measured off the main actor,
  never in view bodies; readiness reads only stored results (up to eight recent
  ones per input combination), and a fact not yet measured shows as Checking
  (busy, not a setup step) until the background refresh lands. Debug renders may
  measure directly; the architecture fixture asserts this.
  With Choose profile by app on, readiness also checks profiles that app rules
  choose whose speech setup, model binding or refinement differs from the chosen
  profile's (`AppRuleReadiness`, the same checks as the recording prerequisites),
  measuring their model files through `SetupFacts` and checking rule keys for
  presence only. An App rules row names the first blocked app and profile with the
  existing setup action and counts toward the summary and sidebar footer.
  Home's pipeline summary wraps at every text size instead of truncating, keeping
  its ` · ` and ` → ` separators at the end of the line they follow. Home's
  overview totals, longest dictation and per-app shares are aggregated in SQL from
  stored word counts; only the latest waveform bars and uncounted rows read text.
  The time saved is an estimate (AD-293): typing 40 words, 60 Chinese or 90 Japanese
  characters a minute, from the stored `chineseCharacters` and `japaneseCharacters`
  counts, decided sentence by sentence. Store counts, never seconds. Older rows are
  counted in the background after launch; until a period is counted, `minutesSaved` is
  nil and Home leaves that column blank. Keep the first-run headline as tall as the
  metric row (`HomeHero.metricsHeight`).
  Home's Dictation timing card (AD-142, `HomeStages.swift`) sits between Summary
  and Recent for the selected period: one inset bar of raised segments splits an
  average dictation into speaking, transcription and refinement, told apart by
  gray and texture (solid, hatched, dotted), never a hue; each stage shows its
  share, average and seconds per 100 delivered words. Show Advanced Statistics
  lists every speech and refinement model used, on this Mac or cloud. History
  rows store `speechModel`/`refinementModel` names and where they ran
  (`runsOnThisMac`, a custom server only at a loopback address; subscription CLIs
  count as cloud); `HistoryStore.stageStatistics` aggregates `asrMs`/`llmMs` in
  SQL, grouped by engine ID, counting refinement only where it produced the text.
  Reuse the shared components in `Theme.swift` (`StatusDot`, `RefreshButton`,
  `EmptyNote`, `OverlayPanel`, `.settingsDisclosure()`) and the `APIKeyField` row
  for every provider key instead of page-specific variants. English buttons and menu
  items use title case; section headings use sentence case. Other languages follow
  their own capitalization.
  Read the interface consistency rules in `docs/PRODUCT.md` and inspect light/dark
  renders of the pages a change touches at the fixed 784-point width, adding the
  minimum height or lower sections only when the change reaches them. For a released
  UI fix, verify the app built from the committed release sources, not only the dirty
  workspace.
- Settings > Appearance > Interface style offers Flat, the default
  (`InterfaceStyle.standard`, AD-231), then Neumorphism. An unsaved or unreadable
  choice is Flat; never rewrite a saved one. New users see Flat first, so design and
  check a page in Flat, light and dark, then confirm it in Neumorphism. Both styles
  share layout, spacing, type, hit targets and keyboard behavior; only materials
  differ. `.windowAppearance(from:)` at every window root and panel sets
  `\.usesFlatSurfaces`; without it Mac views resolve to Flat and the iPhone app, which
  shares three of these files, to its own neumorphism. Flat takes its tones from
  `FlatPalette` and draws surfaces with `FlatSurface`: solid neutral fills, one fine
  even edge (`EdgeBand`, never a solid `strokeBorder` on a wide capsule, which leaves a
  stray line beside each end), hairline dividers, a solid selection and solid
  waveform bars. `SurfaceShadows` draws nothing in Flat and floating panels have no
  window shadow, so anything that floats (microphone picker, review panel, permission
  guide, recording window) needs its own tone or edge there. Build from the shared soft
  components, which carry both styles; a sheet's buttons use `SoftButtonStyle` too, never
  the native bezel. Rules in this file about light, shade, relief, wells and raised or
  carved parts describe Neumorphism, an option the user can choose; keep them working.
- In Neumorphism, the material covers the whole window. Page cards and controls use
  `SoftRaisedSurface` from `SoftControls.swift`: the Home hero's light and shade at
  full strength (white highlight up-left, shade down-right), with a shorter reach:
  `Card` sections take the sidebar microphone button's (radius 4, offset 2) and
  controls radius 3, offset 1.5 (`SoftElevation`). The light falls at 45 degrees on
  every raised surface, so the highlight and the shade are offset by the same
  distance on both axes in opposite directions. Render each face and its edges
  in one `drawingGroup`, cast shadows outside it. Faces are one flat tone, like the
  microphone button: never a gradient across the face, including the tinted
  prominent fill. This holds for every fill in the app, large
  or subtle: cards, controls, keycaps, tags, the microphone button, Home's hero
  surface, bars and caret, meter cells, appearance previews, `IconBadge` and the
  recording HUD's capsule and live-text glass. Light and shade (cast and inner
  shadows, the faint lit rims, grooves) carry all the depth and stay; masks that
  fade content and the HUD styles' own artwork are not fills. Edge rims and hairlines stay barely visible (half their former
  strength: white rim 0.024 dark, 0.135 light; hairline 0.0175, inset tracks 0.02) so light and shade, not an outline, shape them; Increase
  Contrast keeps its explicit edges. Never lower their contrast to
  make them subtle; shrink the spread instead. Controls are raised: `SoftButtonStyle`
  and `SoftIconButtonStyle` sink into an inset well while pressed; text fields use
  `.softField()` with an accent ring while editing; menu pickers use `SoftPicker`;
  segmented choices use `SoftSegmentedPicker` (a raised thumb sliding on an inset
  track with `SelectionMotion.curve`); switches use `.toggleStyle(.softSwitch)`, whose
  on state fills the inset track with the system accent. Objects inside a track or
  well (thumbs, knobs, icon islands) keep their light and shade clipped inside it.
  Sliders use `SoftSlider` with shared focus, arrow-key and accessibility adjustment.
  Set its keyboard step independently where seeking needs coarser steps; do not
  add a second per-consumer move handler. Steppers use raised minus and plus buttons beside the typed value.
  Every page, sheet and panel names its backdrop with `PageSurface()`, never a system window color.
  In dark Neumorphism switch and slider knobs (`SoftThumb`) are white level 0.8, 3:1 against the
  blue track. Search fields are recessed and share `SearchFieldFrame`. Bitmap renders draw a
  field's text twice, so judge the color of prompts and typed text from a window capture.
  Buttons, menu buttons, pickers, segmented tracks, search fields and text inputs
  share one shape, `SoftControl.shape` (8-point continuous corners); never
  capsules or circles. Segmented thumbs stay concentric inside their track; only
  switch and slider tracks stay round.
  The main window root applies `.focusEffectDisabled()`, which its sheets and
  popovers inherit: keyboard navigation never draws the system's blue focus ring
  around soft controls. It must sit on an ancestor; inside a `ButtonStyle` it has
  no effect, and `\.isFocused` does not reach a style either.
  Every primary action, including onboarding, Settings and Transcribe's
  Record Audio, Start Recording, Stop and Save, Transcribe and Save Changes, and
  Profiles' New Profile and Use Profile, uses
  `.primaryButtonStyle()`, which applies `SoftButtonStyle(prominent: true)`: blue
  fill, white type and the same raised, pressed and disabled geometry as secondary
  buttons, keeping its color when the window is not key. Header actions share the
  28-point control height. Native link buttons and the menu-bar menu stay native. Reuse `NeumorphicSurface` for the sidebar wells,
  keycaps, meters, preview frames and Home tracks. Light comes from the top left in both appearances: raised surfaces
  highlight their top-left edge and cast shadows down-right; recessed surfaces
  shade the inner top-left edge and light the inner bottom-right edge.
  Use `SurfaceShadows` for outer shadows: AppKit bitmap capture can invert the
  vertical offset of SwiftUI's direct shadow modifiers. Check the live window
  as well as saved renders. Keep selection/focus cues, card insets and live waveform
  contrast. Model table rows and text lists stay inside their raised cards without
  extra per-row depth. Scroll views must not clip raised cards' light and shade:
  History's card column extends into the timeline gap and the page's trailing and
  bottom margins, with matching content margins that keep the cards in place.
- Recording window offers Classic, Cube, Sonic, Orbit, Silk and None; Classic is
  the default. Migrate saved Mini selections to Classic and retain older Classic
  selections without changing timer preferences. Every visible preset uses the
  same 82-by-22-point well, 34-point capsule and six-point outer insets. The timer is an independent
  module, off by default for every preset, with a persisted Left/Right position.
  Settings shows Show timer and, when enabled, Timer position; previews
  reflect both settings. Hide these controls for None without resetting them.
  None hides recordings and ordinary results only: `HUDStyle.shown(for:required:)`
  shows failures, notices that require attention and the reason a text was copied instead
  of pasted in Classic for their five seconds, and what the window says about Esc (AD-384).
  Copy Only, Copy Last Dictation and practice results stay quiet (AD-297).
  Timer-free recording reserves no label space before the limit countdown; processing labels remain visible
  in all five visible presets. Cube uses shaded rotating face plates; Sonic shows only
  braided ribbons, with no cube. Orbit uses interlocking silver gyroscope rings;
  Silk is one folded metallic ribbon. Settings > Appearance offers Disco, an
  independent persisted switch,
  off by default and shared by all five visible styles. Hide it for None without
  resetting it; search reveals it disabled with prerequisite guidance. Color only
  the animated artwork, retaining neutral capsule, well, timer and status text.
  Use the shared HUDDiscoMotion/HUDDiscoFrame palette: voice energy controls
  saturation, smoothed syllable attacks add an accent, and gated accumulated
  energy advances continuous ice/sapphire/amethyst/coral/amber/mint color bands.
  Silence settles and holds color; do not use random jumps or a wall-clock hue loop.
  Preserve each style's directional shading. Reduce Motion stops color travel
  while retaining static level-driven color, and delivery freezes the palette
  together with geometry. Previews use the same palette and synthetic levels.
  Disco intensity (`AppSettings.hudDiscoIntensity`, 0–1, default 0.5, the original
  palette exactly) sits under Disco as a Gentle–Vivid `SoftSlider`, shown while Disco
  is on and revealed disabled by search. `HUDDiscoFrame` carries it: low stays pastel
  (a lower saturation cap and gain), samples a narrower band of the ring and travels
  slower; high saturates sooner, purifies the pigments, spreads more of the ring
  across the artwork and travels faster. Silence still holds color, Reduce Motion
  keeps static level color at the chosen intensity, and the lit palette keeps its
  contrast in the dark well at every intensity.
  Drive spatial motion from those same recent microphone
  levels, with bounded fast attack and slower release; never open another audio
  input or call it a frequency spectrum. Keep motion in the visualization well and
  freeze its phase and energy during delivery fade.
  Build each frame once (AD-309): advance `SpatialHUDAnimation` before reading it and never
  make it observable, and keep the Classic bars one drawing, not a view per bar. After a
  drawing change run `scripts/measure-hud.py` and its `--compare <commit>`; compare
  instructions, not processor percentage. Reduce Motion stops rotation and travelling
  waves while retaining a static level response. Settings previews use
  synthetic input for every visible style, including the Classic waveform, and
  pause in renders, inactive scenes and Reduce Motion. Decide
  "inactive" with `appearsActive`, not `scenePhase` alone: macOS keeps the scene of every
  open window active, even behind other apps (AD-304; `scripts/measure-idle.py` measures
  what idle windows cost). Keep specimens at the same
  0.78 scale (1.2 times the former spatial specimen), in 115.2-by-72-point preview
  faces, with three columns below the setting title. Theme previews retain their size.
  Recording window, Live text style and Text animation share `ChoiceGrid` (AD-180):
  each opens with one row of three and a Show All (N) button under it at the trailing
  edge; Show Less returns to the row. The row always holds the selected choice (a later
  one takes the third place) and its tiles stay put while the user chooses among
  them. The expanded state is not saved. `GLYVOX_RENDER_ALL_CHOICES=1` renders it.
- After successful text delivery, freeze the recording HUD's final processing
  display and fade the capsule out over 0.5 seconds. Start at delivery, before
  clipboard restoration and history saving; never return to the recording timer
  or reopen it for a later success notice. New recording cancels the old fade.
  Exceptions (`DictationPipeline.keepsRecordingWindow`): a dictation that asked to send, or
  whose flags will be listed, keeps the window through its send window and shows the outcome
  as a notice (AD-104). A shortcut press it ignored keeps the window until that is explained
  (AD-378).
  Failures and recovery notices expand the native panel over 0.28 seconds to show
  complete wrapping text centered vertically in the panel. Only errors show
  Copy Message at the far right, centered beside the text. Notices and informative
  confirmations have no copy action or reserved button space, preserving the
  delivered transcript on the clipboard. Bound the
  panel to the current screen and scroll oversized diagnostics without truncation.
  All error, recovery and informational messages show for five seconds from
  presentation, then fade over 0.5 seconds. Keep their snapshot through the
  pipeline's earlier idle reset without restarting the deadline. A new operation
  cancels the old timer; expired messages must not reopen on idle or style changes.
  Keep recovery details on Home and in History where applicable. Copy must preserve all text without activating the panel;
  recording remains click-through. Reduce Motion disables spatial expansion.
  VoiceOver reads what `PipelineState.attentionMessage` returns, the same messages None shows (AD-422):
  each line once per `messageSubject`, never while a microphone is open, and for someone who is away only
  on their return. Messages of a dictation go through `IndicatorPanelController.speak`, never a direct
  `announce`.
  Size the capsule to its enabled timer or current status label, with six-point outer
  insets on every side of the waveform well. Timer and status text have a fixed
  12-point inset at the exposed capsule edge: leading for a left timer, trailing
  for a right timer or status label. Do not reserve a fixed label width;
  grow the native panel when the timer gains a digit and keep it centered.
  Before a recording stops by itself the capsule counts down (AD-265,
  `RecordingLimitCountdown`): from 30 seconds or a quarter of the effective limit, whichever
  is shorter, and not at all under five seconds. It takes the timer's place, also with the
  timer off, keeps one width, and is dark text on a white capsule for the last ten seconds.
  Never add a color, a sound or a spoken countdown: the microphone would record it. After
  that stop a notice gives the reason (`RecordingLimitStop`), and VoiceOver speaks it once
  with the microphone off. Both reach the window only through `DictationPipeline.hudLimit`.
  A press ignored during processing shows Not recording in the same white capsule beside the
  status until that dictation ends, so the window widens once (AD-378).
  A press of Esc while recording shows how to cancel until three seconds after the key comes up
  (AD-384), in the place and style of Send ↩ or Edit, never the white capsule; changing the send
  lock takes that place back. After a full hold the picture freezes and says Recording discarded for
  a second before it fades, but not when recognized words went to History. VoiceOver says either
  only with the microphone off, the hint once per launch.
- Native menu items never wrap, so the widest title sets the menu-bar menu's
  width. Keep that menu about 270 points wide: pass every dynamic title (status,
  issues, notices, device, profile and provider names) through `MenuTitle.fit`,
  which measures the menu font against a 190-point limit. Never show full
  diagnostics in a menu item; keep them in tooltips and Home's recovery notice.
  Keep three groups: recording (Start Dictation, Record Audio)/History/Settings, current microphone/profile/refinement
  choices plus Models, then app commands. Show current choices in submenu titles.
  Do not add a permanent status header; display the shortcut as a native badge on
  the recording action without registering another shortcut. Processing replaces
  that action with a disabled stage label and keeps Cancel available. Put model
  status and maintenance inside Models, label Speech and Refinement explicitly,
  and use the active profile's speech binding and refinement opt-out. Only current
  provider health marks Refinement unavailable; keep prior issues in Review Last
  Dictation and retained audio in Recover Last Dictation with retry/discard.
  Copy Last Dictation is available for the current completed dictation only.
  It copies the final text without repeating delivery or showing it in the menu.
- Speech language compatibility is owned by `SpeechLanguagePolicy`, keyed by the
  exact model and provider/runtime. Models shows choices for the active profile's
  effective speech model; model/profile changes never rewrite the shared language.
  Preflight, file/history transcription, retry and the factory validate the same
  snapshot before credentials, model loading or capture. Known unsupported choices
  fail with a Models recovery action; unknown custom models stay explicitly unverified.
  Cohere's pinned runtime requires an explicit supported language; never let Auto
  or an unknown code become English. Experimental unknown-language prompts are not
  a production Auto contract. SenseVoice rebuilds its recognizer when its effective
  language changes; preparation builds it for the recording's anticipated language.
  Two SenseVoice artifacts exist: the original multilingual SenseVoiceSmall
  (`senseVoiceMultilingual`, shown as SenseVoice) and the 2025-09-09 WSYue Cantonese
  fine-tune, which keeps the `senseVoice` IDs, is shown as SenseVoice Cantonese, is
  listed only while in use and offers no Japanese or Korean. Qwen uses upstream language names in decoder options. Apple
  exposes its effective fixed locale and asks the OS for supported equivalents;
  Apple Speech Mandarin follows the Chinese script (zh-CN for Simplified, zh-TW for
  Traditional). A bare speech language takes the Mac's region where the language
  has a locale there; English only in its own regions (`englishRegions`), otherwise
  en-US. Joint-language models validate the user's intent without sending an
  ignored forced-language parameter. Mandarin, Cantonese and Chinese script stay distinct.
- Local speech output passes `LocalASROutputGuard` inside the engine lease before
  refinement. A window whose decoder reached its output cap lost the speech after it
  (AD-263; caps in `docs/local-speech-models.md`). `LocalASRRecovery`, shared by every local
  engine, halves only that window at a quiet point, with the same model and language, for at
  most 30 extra seconds, or twice what the stopped windows took on slower engines (once in
  Transcribe). A part too short to halve fails and keeps the recording. The engine's own stop
  decides, never repeated text; check each cap when its pin moves. A long
  repeat in a window that ended normally (one token 8 times, two tokens 6 times, longer
  blocks 4 times) may be real speech or invented (AD-271), so engines that write word after
  word hear that window once more in two halves, only to count. The text stays when at least
  half of the repeats return at a speakable rate; otherwise it keeps the copies heard, at
  least one. Listening again uses at most half of the extra seconds, so a later window that
  stops early can still be recovered. SenseVoice, sherpa-onnx and Core ML transducers and
  Apple Speech follow the audio frame by frame and keep repeats as written, cutting only one
  above 20 characters or words a second; Whisper in Transcribe keeps every repeat. Never cut
  a repeat a person could say from the text alone. Retries reuse the same model and lease, never switch
  models, run only when the first decode was fast enough, keep the first result on
  failure and propagate cancellation: an empty result on audible audio gets one
  relaxed retry (Whisper without its no-speech gate or prompt, rejecting filler-only
  output), and only under Auto a result mostly in a script none of the system
  languages plus English use, or a Latin-only Whisper result whose own probability
  for a system language written in another script (not Serbian) reaches that
  language's threshold (0.1 unless `measuredTranslationProbabilities` sets one), is
  decoded once more with the best explicit language the model supports, kept only
  when it fits better. With Whisper's probe the retry language is the most probable
  system language, a non-English one first when it reaches its threshold; without a
  probe, the first non-English system language. Record each correction on the transcript
  and log it without text. SenseVoice and FireRedASR2 output gets natural-case
  English (keeping dictionary spellings, known acronyms and spelled letters) and one
  sentence-final mark for three or more tokens inside `SherpaTranscriber`, before
  refinement, the Chinese script converter and the dictionary. Re-measure guard
  changes with `eval/mixed-asr/run_guards.py` and `score_guards.py`, including the
  English control set.
- Pieces of one recording are joined only by `TranscriptJoin` (AD-307): decode windows,
  halves, live segments, cloud messages and Transcribe segments. It decides only the space
  at the seam and never changes a word or mark; next to Latin letters or digits, Chinese and
  Japanese follow the spacing the same recording already shows. Casing and final marks an
  engine needs are added once, after joining. Windows are cut only through
  `AudioChunker.quietestPoint`, which weighs 0.1 s on each side: the quietest 20 ms alone can
  be the silence inside a word. Re-measure changes with `eval/chunk-joins`. On real speech
  most errors in a cut recording are there without the cut, and longer searches, longer windows
  and overlap did no better (AD-311): judge a new rule on whole recordings against the
  reference, not on the words beside the seam. `MediaSegmentPlan` holds whole speaker turns;
  `MediaJobRunner` alone cuts them into windows, and marks overlap only on a window that holds it (AD-392).
- On-device vocabulary biasing goes only through `TranscriptionHints.onDeviceVocabulary`,
  controlled by Settings > Behavior > Vocabulary in speech recognition (default on)
  and captured at recording start. It sends preferred spellings only, never misheard
  aliases, capped at 50 terms of at most 40 characters and four words, 600 characters
  in total, without markup and limited to the scripts the speech language uses, each script separately
  (`WritingScript.nativeScripts`). A term that does not fit is passed over, and shorter ones after it still count (AD-471). Only
  Qwen3-ASR context and sherpa-onnx transducer hotwords (Parakeet, Orukeet) receive
  it. Qwen drops the terms on near-silent chunks (about -50 dBFS) and decodes again
  without them when the output is only the term list. Parakeet switches to its
  hotword search mode only when terms apply, writes the spelling list to a temporary
  file outside the model folder, and skips terms the model cannot spell. Whisper,
  including GGUF Whisper, stays term-free: a guarded glossary prompt dropped and
  translated utterances and slowed decoding (measurements in
  `eval/vocab-bias/results/summary.json`). Apple Speech, SenseVoice, FireRedASR2, Cohere and FluidAudio
  get no biasing. Cloud keyword fields and dictionary post-processing are unchanged.
- Both stages are provider-agnostic. New engines implement `Transcriber` or `Refiner`,
  get a `*ProviderKind` case, and are wired in `EngineFactory`. Never hard-code a provider
  in the pipeline or views.
- `ASRConfig.engineID` must equal the `id` of the transcriber `EngineFactory` builds for it
  (`EngineFactoryTests` checks this); the UI looks up load state by it.
- Local engines load only from `LocalModels` folders and never download on their own.
  Starting dictation automatically loads an installed but unloaded speech model,
  showing Loading in all visible HUD styles before opening the microphone.
  Join an existing load through `EngineFactory`; cancellation or changed setup
  must not start stale recording. Missing model files still require installation.
  Home treats an installed but unloaded local model as ready ("Loads when you
  dictate", optional Load Model); only missing files, keys, bindings, language
  issues or a failed load count as setup steps.
  `ModelSequenceTests` runs random orders of downloads, loads, switches, deletions, unloads,
  resets and relaunches (AD-323): a change to `EngineFactory`, `ModelLifecycle`,
  `ModelDownloader` or `ModelDownloadStore` runs it with `GLYVOX_LONG_TESTS=1`; keep the shortest
  sequence of each fault as a fixed test. Delete a speech model only through
  `AppContainer.deleteSpeechModel`. Every engine checks the unfinished-download marker, never the
  files alone. A sequence generator starts from the seed itself, never from a multiple of its step.
  Bound speech-model preparation to 120 seconds. Cancellation and timeout release
  the selection lease even when a native loader ignores cancellation. Retire that
  engine instance until its preparation returns, then unload it without publishing
  late readiness. Choosing that model again waits outside the lease for the retired load,
  at most the load timeout, then loads it (AD-323); other models remain selectable. Keep its files protected through
  `EngineStatus.hasPendingLoad`, and let reset/quit wait for retirement within their
  existing deadlines. Both end with `EngineFactory.stop()`, after which nothing loads again (AD-480);
  `unloadAll()` only frees memory and never ends a request. `EngineStatus` gives each stopped load a mark of its own, since its end can
  arrive after the next load of that model began: only that end, or `startLoading`, with which every
  load begins, clears it (AD-383). Active inference and its unload still share the factory lease.
  Every wait for Apple Speech goes through `OperationDeadline` with a limit from `AppleSpeechDeadline`
  (AD-407): the system may never answer and may ignore cancellation. Live text without an answer returns
  nil and the whole recording is transcribed; a transcription without one fails and keeps the audio. Keep
  these limits below those of `MediaJobRunner`. On a Mac only `installsLanguage: true` and an explicit
  download install an Apple language: when a person chooses or loads the model, before a dictation opens
  the microphone, and on Retry. Speech that was just recorded never waits for a download, and Transcribe
  installs only in its setup. On iPhone a dictation or transcript that needs a missing language installs it
  (AD-419). An engine whose `holdsModel` is false is never asked when another one loads.
  Limits on work on this Mac use `OperationDeadline.sleep`, which does not count time asleep; requests to
  a provider use `HTTPDeadline`, which does (AD-410). `OperationDeadline.sleep` waits in steps of at most
  five seconds, so an iPhone app that iOS stopped loses at most one: never make it one long wait (AD-419).
  Resolve one request-scoped transcriber for preparation and inference; cloud
  credentials are read once for that operation and remain fresh on later calls.
  ASR timings include lease wait, model preparation and inference. Refinement
  timings include discovery, loading, retries and failed attempts; timing logs
  contain durations and engine identifiers, never audio, text or credentials.
  LM Studio readiness and UI status use one fresh model inventory snapshot per
  check, preserving exact instance IDs and external unload visibility.
  Refinement preparation starts during recording (or before ASR for file/retry
  work). Keep one refiner per captured session and join in-flight LM Studio
  discovery/loading for the same endpoint/model. Preparation may continue for
  the native 300-second load lifetime while recording; the configured final
  deadline still bounds its remaining wait plus inference. A cancelled waiter
  cannot cancel another session's shared load or publish late results. Reset and
  quit drain pending loads within their deadlines while independently stopping
  speech engines and CLI children. Do not cache completed model readiness.
  The same discovery result identifies LM Studio for best-effort prompt-prefix
  warmup during recording: use the captured empty-transcript request with the
  same model/options and a one-token output cap. Keep the formal request intact;
  warm output never reaches fidelity, delivery or history. Skip this request on
  cloud/unmanaged servers. Ordinary warmup failure cannot fail final refinement;
  ASR completion cancels unfinished prefix work without awaiting it or consuming
  the final request's deadline. Cancellation still discards the session, except the
  transcript of a new dictation (`keepCancelledText`). Do not introduce a second discovery.
  Capture base rules, vocabulary and app-context consent with the recording's
  configuration. CLI warm sessions belong to one recording generation; discard
  them on cancellation, skipped refinement, ASR failure and short/empty capture.
  Expose separate model/prompt-prefix preparation, remaining wait, request, postprocess,
  delivery and history durations. Stop-to-delivery ends at confirmed delivery or a sent caretless paste,
  excluding clipboard restoration and history; file/review fixtures leave it nil. Judge the wait for a paste
  by `stopToPasteMs`, which ends when ⌘V is posted: stop-to-delivery adds the destination's own time (AD-417).
  Idle speech unload defaults to 30 minutes. Models > Memory keeps user-selectable
  5, 10, 30 minutes and Never; preserve explicitly saved choices. An active
  dictation pins its local speech engine (`EngineFactory.pinForSession`) from
  recording start until processing ends, bounded by the model-load timeout, the
  effective recording limit and 300 processing seconds; releasing it restarts the
  idle countdown. Pins block only idle unloading, never explicit switch, reset or
  quit unloads. Warm CLI sessions owned by a recording live for the 600-second cap
  plus 300 seconds; unowned sessions expire after 180 seconds.
  System memory pressure (`MemoryPressure`: warning or critical, repeated events at
  the same or a lower level within 60 seconds dropped, a critical event during a
  warning pass run once afterwards) unloads ready, unpinned local speech models
  idle for at least 120 seconds (15 seconds when critical) and LM Studio instances
  the app itself loaded, never ones the user loaded. A pass never waits behind the
  factory lease: any running or queued load or inference skips it. During a
  transcription it frees only idle speech models (AD-423). It also skips
  while dictation, meeting or cleanup work is busy and during quit or reset
  (quit stops listening), never reloads, and logs only engine IDs, counts and
  durations. A skipped pass is not debounced: its highest level runs again when that
  work ends or a lifecycle model load finishes, with the grace periods measured then. The next dictation loads the model again as usual.
  Downloads go through `ModelDownloader` (Models page). Qwen3-ASR and WhisperKit
  files come from `local-pinned-models.json` (immutable revision, bytes, SHA-256),
  regenerated only with `scripts/pin-hub-models.py`; unpinned IDs are refused. A
  missing, malformed, empty or duplicate-ID pinned manifest never crashes: those
  downloads fail with a localized reinstall message while installed models keep
  working. The Models table is data in
  `ModelCatalogue`; installed, loaded, download and delete all derive from each entry's `select`.
  Interrupted downloads continue (AD-243, `docs/local-speech-models.md`): an unfinished file
  stays in `Models/.downloads/<SHA-256>.partial`, named after the finished file's digest so
  bytes from two sources are never joined, and enters a model folder only after its size and
  digest match. An answer that is not the pinned file is refused unread and keeps the partial.
  People delete one through `ModelDownloadStore.discard`; launch deletes those idle for seven
  days. Nothing resumes by itself after a relaunch. Tests inject the pauses, limits, free space
  and clock (`ModelDownloadTransfer.Context`, `FakeDownloadSource`).
  Newer files for an installed model (AD-402) are only offered in Models, never downloaded without a
  press and never mentioned on Home or by `glyvox doctor`. `SherpaTranscriber.Model.olderFile` names
  the older file by its exact size, only where Glyvox measured fewer mistakes with the new ones; an
  unknown size offers nothing. The installed folder is never marked unfinished, and the files change
  places only through `EngineFactory.exchangeFiles`, in one step.
  Model downloads report received bytes during each file, and Whisper includes tokenizer
  files in its byte total. Preparing, verification and unpacking use an indeterminate
  indicator; never assign made-up percentages to these stages. Models and onboarding
  share the progress view. Before data arrives, show activity without zero percent;
  positive progress below 0.1% reads <0.1%. Interpolate the measured percentage
  and bar together over 0.2 seconds, without extrapolating during network pauses;
  Reduce Motion updates directly. Keep callbacks ordered and bound pending UI updates.
- Refinement providers are native, not shims: `LLMProviderKind` carries the endpoint, Keychain
  key ref and `wire` (OpenAI chat, Anthropic messages, Gemini generateContent),
  and `EngineFactory.refiner` switches on the wire. A new provider is a new case plus, for a new
  wire, a `Refiner` and a request-shape test in `RefinerWireTests` (a wrong field name otherwise
  only shows up as a 400 mid-dictation). Cloud keys live under `llm.<provider>` in the Keychain.
- Glyvox recommends no refinement model (AD-284). `LLMConfig()` is off; a provider or
  server used for the first time has no model, and `needsModel` blocks it everywhere a
  missing key does. Never add a default, preselect the first listed model or replace a
  saved one. `LLMConfig.beforeModelChoice` only interprets settings saved before 0.35.2.
  Claude Code may run without a model. Codex always gets `--model` and
  `model_catalog_json`; when `model/list` reports no default, never start `codex exec`.
  `MissingModelReply` names a model the provider does not offer.
- Glyvox recommends no cloud speech model either (AD-289). A provider or custom server
  used for the first time has no model, except a provider that offers exactly one;
  `ASRConfig.needsModel` blocks it everywhere a missing key does, before the key is read.
  Setup preselects no provider. A saved model that is not listed, in settings or a profile,
  is sent exactly as saved and marked as not in the model list; never add a default,
  preselect the first model or replace a saved one. `ASRConfig.keepModelsBeforeChoice`
  reads setups saved before this once (`speech.modelsKept`): never add a newer model to
  it. A provider that gains a second model first names the older one in blank setups, once
  (`ASRConfig.modelsBeforeChoice`, `speech.soleModelsNamed`); never put the newer one there.
  Transcribe saves its Soniox model, and a transcript or queued file without one is v5 (AD-344).
  Local recommendations stay measured and unchanged.
- A provider's key goes only to that provider's address (AD-455): choose or change the person's own
  speech server only through `ASRConfig.select` and `changeServer(to:)`. Another scheme, host or
  port is another server and never gets a provider's key. One set up earlier that still uses a
  provider's key is named in Models and `glyvox doctor` (`SharedServerKey`) and changes only when
  the person presses Use a Separate Key; until then it has no key field. Every other place in
  `SpeechServerKey.all` has one in Models.
- The address of a server and a model ID typed by a person stay in `Navigation.drafts` until typing
  ends (AD-467): use `ServerAddressRow` and `ServerTextField`, never a field bound to the settings,
  since much of the app contacts the server in the settings as soon as they change. Another app
  coming forward uses a typed model, never an unfinished address; do not judge that by the focus.
- Cloud speech jobs read status and results only through `CloudSpeechReader` (AD-290): it
  repeats 408, 429, 5xx and lost connections within the operation's deadline, honours
  `Retry-After` and keeps checks under 60 a minute. Never repeat an upload or job creation.
  When a read fails after the deadline and nothing answered for more than 10 seconds, as after sleep, it
  asks once more, and only reads (AD-410). The time a cloud service gets follows the recording through
  `CloudSpeechTime` alone, with each provider's own limit as the least (AD-415). A request that carries
  the recording goes through `TranscriptionHTTP.upload`, so a timeout says that the provider may have
  charged only when all of it was sent.
- A provider that returns an ID for uploaded speech gets a `CloudCopy.Kind` (AD-324): list the copy in
  `CloudCopies` as soon as its ID is known and end every path through `CloudSpeechResources.release`
  (AD-325), which hands it to the list instead of waiting; only without a list on disk does the
  deletion come first. A crash, a lost connection or a running job only delays the deletion. The list
  holds no text, audio, address or key. Check a provider's retention in its documentation before
  changing `daysKept`.
- Apple Intelligence refinement uses Foundation Models on macOS 26+ with a fresh
  on-device session per dictation. Check system availability before recording;
  never read a key or contact an endpoint for it. Keep the shared prompts and
  raw-transcript fallback for unavailable, refused, oversized or timed-out requests.
  Its instructions open with a LANGUAGE line naming the transcript's language
  (`AppleIntelligenceRefiner.languageDirective`, none for English, a TASK or
  selected text): without it the system model translated short dictation into
  English despite the shared OUTPUT LANGUAGE rule (AD-228). Its history rows
  record the prompt version with `+ai1`. A transcript of Han characters alone follows
  the speech language, or the first three preferred languages under Auto: Chinese, Cantonese,
  Japanese, then Korean, and Chinese when none of them is there (`spokenLanguage`, AD-425).
  `RefinementFidelity.languageOfHan` is the one place that decides it, also for how numbers in such
  text are read (AD-428). A text its default guardrail declines is asked for once more with
  `permissiveContentTransformations` (AD-449). There the model declines in words of its own, so that
  answer counts only when `isMostlySaid`; never use that guardrail for the first request.
- Every provider speaks a different contract; the differences that have bitten us are:
  OpenAI-compatible (`Authorization: Bearer`, system as `messages[0]`, `reasoning_effort`),
  Anthropic (`x-api-key` + `anthropic-version`, top-level `system`, required `max_tokens`,
  `output_config.effort`, and **no `temperature`**: Claude 4.7+ reject it with a 400),
  Gemini (`x-goog-api-key`, `systemInstruction`, `generationConfig.thinkingConfig`).
  Every refiner retries a 400 once with a minimal, spec-core body, so a provider that rejects
  an optional field costs a little latency instead of the user's dictation. Keep that fallback.
  A complete successful minimal response after a full-body 400 may remember that
  negotiation for five minutes, scoped to endpoint, wire, model, credential and
  inference options. Store only an opaque digest, never keys or prompt/response contents.
  Failed/incomplete negotiations are not remembered; expiry or a rejected cached
  request restores the full contract. Keep the cache bounded.
- `ThinkingEffort` is one setting, offered and sent per model (AD-167). `ReasoningSupport.efforts`
  lists the levels the selected model accepts from the tables the requests use: `AnthropicThinking`
  (budget, effort or adaptive thinking by Claude generation; `between_tools` turns Sonnet 5.5 off;
  thinking raises `max_tokens` so the answer keeps its room), `OpenAIReasoning` (`reasoning_effort`
  only for reasoning models; temperature only with `none` or on non-reasoning models;
  `max` only where Chat Completions takes it, which GPT-6.3 Astra does not), `OpenRouterReasoning`
  (`reasoning`, following the upstream family), `GeminiThinking` (`thinkingBudget` on 2.5 Flash-Lite,
  `thinkingLevel` on every other current model, temperature omitted there; an ID Google answers with a
  newer model takes that model's levels, `GeminiModelID.routed`, but not through OpenRouter), `HostedReasoning` (Cerebras and Groq per
  model, reasoning hidden) and the CLIs' `--effort`/`model_reasoning_effort`. Settings shows
  Thinking effort beside the model for every provider, or Not supported; a saved level maps to the
  nearest one the model takes, and a model that always reasons gets its lowest for `off`. Never
  send a level a model rejects. Cleanup needs none; `off` is the default.
- Fast mode (AD-168) is one switch per refinement provider (`LLMConfig.fastMode`, saved per
  provider like its model), off by default, shown under Thinking effort with its cost, or Not
  supported for a model without a fast tier; custom servers have no row. `FastMode.field` is the
  only table and lists model IDs, never a version range: Anthropic `speed: "fast"` (the models its
  Claude API table lists: Opus 5.5, Fable 5.2 and Mythos 5.2; never Opus 5's beta preview), OpenAI and Gemini `service_tier: "priority"` on the models their fast or
  priority pages list, OpenRouter `service_tier: "priority"` on every model (it falls back to a
  standard endpoint itself). Groq and Cerebras tiers need enterprise or preview access and are not
  offered. The field rides only on the full request, never the minimal 400 retry. A 400, 403, 429
  or 529 on the fast request resends the same standard request once; 400 and 403 are remembered in
  `RefinerCompatibility` per endpoint, model and credential for its five minutes, a 429 or 529 is not.
  Claude Code gets `--settings {"fastMode":true}` only where its catalogue reports
  `supportsFastMode` (billed to usage credits, not the plan), and never for its "default" entry or a name
  that means Opus 5.6, which would run at standard speed or be billed as Opus 5.5 in fast mode (AD-465), Codex `-c service_tier="fast"` where
  `model/list` offers the fast tier; the warm-session key includes the speed.
- Subscription CLIs (Claude Code, Codex) are refinement providers too: `CLIRefiner` runs them
  non-interactively in a temp directory. Only Glyvox's own system and user text may reach the
  model (AD-227, `docs/cli-refinement-context.md`): keep Claude Code's `--tools "" --restricted
  --strict-mcp-config --disable-slash-commands --no-session-persistence --safe-mode` and
  `CLAUDE_CODE_ATTRIBUTION_HEADER=0`, `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1`, `CLAUDE_CODE_DISABLE_ARTIFACT=1` (without them
  it ships tool schemas, skills, settings and a cache write: 15k tokens instead of about 690),
  and Codex's `--ephemeral --ignore-user-config --ignore-rules` with the `-c` overrides,
  including `analytics.enabled=false`. Codex runs in a home of Glyvox's own
  (`CodexPrivateHome`: `$TMPDIR/glyvox-codex-home-<hash>`, 0700) holding only symbolic links to
  the user's `auth.json` and `auth.lock`, so their global `AGENTS.md`, `config.toml`, skills and
  memories stay out while token refreshes land in their own file; it falls back to their home
  only when `auth.json` is not a readable file. Claude Code's identity sentence, account email
  and environment message cannot be removed: Glyvox's rules end with
  `CLIRefiner.hostTextGuard`, which tells the model to ignore them (and Codex's global file in
  that fallback). `scripts/cli-refiner-isolation.json` lists all of this;
  `CLIRefinerIsolationTests` keeps Swift equal to it, and `scripts/verify-cli-refiner-context.py`
  checks the real requests through a local proxy after either CLI updates, with fast mode and
  `--models` too. Every Claude Code start sets `DISABLE_TELEMETRY=1` and
  `DISABLE_ERROR_REPORTING=1`, also for help and the model list (`Tool.launchEnvironment`). `CLIFlagSupport`
  leaves out options and `-c` keys an installed version does not accept. Claude Code never
  inherits `CLAUDE*` variables (a Glyvox started from a Claude session would describe that
  session's folders and scratchpad to the model) except the login, certificate and provider ones
  the spec keeps. `--bare` and `CLAUDE_CODE_SIMPLE` disable OAuth, which is the whole point; never
  move `HOME` or `CLAUDE_CONFIG_DIR`, move `CODEX_HOME` other than through `CodexPrivateHome`, or
  copy a login file (a copied Codex login rotates the real refresh token away). A request refused
  for a rate or usage limit ends the run at once (`CLIRefiner.limitFailure`: Claude Code's
  `api_retry` event for HTTP 429, Codex's `ERROR` or `Reconnecting...` line naming 429 or a
  limit) instead of waiting out the CLI's own retries, and the raw transcript is delivered. The same
  happens without a network: no tool starts, and a loss of one second stops it (`NetworkPath`,
  `RefinerError.offline`, AD-264). A shorter loss or an unknown state waits as before; never
  judge the network from a tool's output. Only the final answer is read:
  Claude Code's `result` event (cold and warm runs both stream JSON), Codex's `-o` file, never
  thinking blocks or event streams (`CLIRefinerOutputTests`).
  Claude Code is started while the user is still speaking (`CLIWarmPool`, streaming stdin), which
  hides its ~1.3 s session setup behind recording and ASR. Codex `exec` has no streaming input and
  always runs cold. Launch and read CLI processes only through `CLIProcess` / `PipeLineReader`
  (output drained while running, wall-clock deadline, cancellation, SIGKILL fallback).
  Start and stop these tools through `CLIToolProcesses`, which ends each tool's whole process
  group after every request, reset and quit, and never a tool the user started (AD-279).
- Each dictation owns a generation and cancellable release timer. Stale asynchronous
  work must never change a newer session or insert text. Capture the local insertion
  target independently of optional LLM context. When the editor exposes a caret,
  require the same focused field and selection before inserting, then post exactly
  one paste. Editors that draw their own text (Zed, Warp, GPU terminals) usually
  expose no caret: verify the same process, its focused window and no foreign system
  focus instead; a missing caret alone must not block paste. One that does publish
  a field and caret (Ghostty 1.3) keeps the normal field and caret validation; an
  echoed paste is confirmed, and one its field never shows is sent unverified, not
  failed (`testSelfDrawingEditorWithCaretIsSentUnverifiedWhenReadBackFails`). Only the bundle prefixes in
  `TextInserter.selfDrawingEditorBundlePrefixes` (Warp, Zed, Ghostty, kitty,
  Alacritty, WezTerm; keep the list there alone) count as such editors. Every
  other caretless target (Finder, Preview, System Settings, a page without a
  focused field, an Electron app that never exposed its caret) still gets its one
  paste but keeps the transcript on the clipboard with the recovery notice.
  Terminal, iTerm2 and xterm.js terminals publish a caret: never add them to that list, and
  keep every check of an ordinary editor before the paste. Terminal and iTerm2
  (`caretTerminalBundlePrefixes`) are read back, and only a paste they never show is sent
  unverified, since the program inside may fold, wrap or redraw it (AD-369). An xterm.js
  terminal, as in VS Code and Cursor, empties its field on every paste, so its paste is
  sent unverified at once, without read-back (AD-372).
  Capture reads that field's web classes once, and only the exact class
  `xterm-helper-textarea` counts (`InsertionTarget.isXtermInput`), never the app, whose
  editor is still read back. An edit in any of them still reports the missing confirmation.
  JetBrains terminals have no such sign and keep the notice.
  Google Docs, Slides and Sheets keep the focus in a hidden input that never shows a paste, with
  or without a caret, so that paste is sent unverified; a Sheets cell being edited is read back
  (`InsertionTarget.googleInput`). Only Google's two exact IDs count, never the browser, address
  or a label. In Docs and Slides the ID is usually on an element beside the input: look only in a
  parent `AXWebArea` of at most four children, within 200 ms. Never name Google Slides on the
  website or in release notes before a real paste there. A caretless `AXWebArea`, such as a message body in Mail, is read
  through text markers (`bodyReadBack`, at most 50,000 characters and 200 ms), never logged or
  saved. Only words gained in one place of the same focused body confirm the paste: a page without
  a focused field looks the same and ignores it (AD-373). Never probe editor
  compatibility with an AX text write; both saved insertion methods use paste.
  The key of a synthetic ⌘V comes only from `PasteKey`, which reads the keyboard layout in use
  (AD-443); never post a fixed key code for a letter. Read what another app copied only through
  `ClipboardReader` (AD-447), never on the main thread: an app that hangs would stop Glyvox as well.
  After five seconds the words are pasted anyway, and the recording window says so only when nothing
  of an item arrived. Since that reading may take seconds, the destination is checked again after
  it, as the last step before the clipboard is written (AD-444). A reviewed paste waits up to a
  second for its field to have the keyboard back from the panel (AD-445). Tests get their clipboard
  from `TestScratch.clipboard()`.
  Read application and system-wide focus with matching process ownership. When
  Electron has not exposed its editor, request `AXManualAccessibility` and await
  its field and caret before recording. Wait for native focus too, even when the
  web attribute is unsupported, but accept the app-level target once such an app
  keeps the same caretless focus for 250 ms. Accept one valid `AXSelectedTextRanges`
  entry when the singular attribute is unsupported; unknown selections never match
  a captured caret.
  A destination captured without a field and caret (the user had not clicked one yet) is captured again just before delivery (`TextInserter.refreshedTarget`, at most 0.4 s, never for self-drawing editors, retries or practice); a field and caret found then receive the paste, unless text is selected there. It was never meant to be
  replaced, so the dictation is copied without asking for ⌘V (`InsertionFailure.selectedText`, AD-261). Wait briefly for the original field and selection to settle before delivery,
  including when the same app is already frontmost. Before recording begins,
  follow an in-flight app switch within one 1.5-second capture deadline and require
  the field and caret to remain stable across run-loop turns. Prefer the system
  editor over stale application AX focus; a foreign system focus cannot authorize
  paste. After capture, keep the original destination fixed. Allow asynchronous
  activation to settle and retry transient final validation reads before posting.
  Keep `TextDeliveryRegressionTests` exercising production capture and insert
  entry points through an injected OS boundary and disposable pasteboard. Cover
  both persisted insertion settings, unavailable AX values, caretless editors, terminals,
  web/native focus, changed destinations, cancellation and context-off pipeline
  delivery through History.
  Local and release core runs must pass `verify-insertion-regressions.py` against
  their actual xcresult; its mandatory insertion cases cannot be missing or skipped.
  A posted paste is not delivery confirmation. Read back the expected text from
  the original field before reporting success or restoring the old clipboard;
  compare the full value or the inserted UTF-16 range with the resulting caret.
  These reads stay local, independent of optional refinement context. When a
  receiver with a caret, other than the editors and terminals above, is slow, ignores
  paste or exposes no readable text, keep
  the transcript on the clipboard and show a recovery notice instead of silently
  dismissing the HUD. Record the reason with undelivered History status. When no
  paste was posted and the text is on the clipboard (destination changed, unknown
  or not allowed, a copy-only retry), the HUD shows only `TextInserter.copiedNotice`
  ("Dictation copied. Press ⌘V to paste."). When a paste was posted but not
  confirmed, it shows only `unconfirmedNotice` ("Dictation copied"), since pasting
  again could insert the text twice. The reason (`InsertionResult.detail`) goes to
  History and the log, never the HUD. A paste sent
  unverified is never reported as failed: the HUD finishes as after delivery with no notice
  or error (a refinement fallback says the raw text was pasted, not inserted); History stores `inserted` false with cursor `outputSucceeded` true
  (`deliveryStatus` `.sentUnverified`, shown as Pasted, unconfirmed), and the
  displaced clipboard returns after `unverifiedRestoreDelay` (2 s) unless newer
  content replaced it. Each item keeps its types in their order. A type macOS does not know, such as an app's
  marker, returns empty when it had no content; a known format whose content did not arrive is left out
  (AD-416). Read-back accepts only editor-normalized line endings
  (runs of line breaks read as one: ProseMirror drops blank lines), curly
  quotes and non-breaking spaces, and waits `confirmationTimeout` (2 s).
  Every undelivered `InsertionResult` carries an `InsertionFailure` code for
  the log and the local counters. Statistics count every dictation
  regardless of delivery status. Never
  repeat a posted paste. Once posted, confirmation and the restoration delay
  survive cancellation; preserve newer clipboard ownership and report copy
  failures accurately. Confirmed delivery releases the pipeline immediately: the
  inserter owns the delayed clipboard restore, and a newer paste takes over the
  clipboard the old one displaced, so an earlier restore never overwrites a newer
  dictation; after an unverified paste, the next insertion, including a copy-only
  retry, waits out that paste's receiver window before writing the clipboard.
  Cancel and the automation cancel are accepted during that wait: nothing is then
  pasted or copied, and the earlier paste keeps the clipboard and its delayed
  restore. A fresh dictation cancelled then, during refinement (AD-264) or while its texts are compared
  (AD-403) is saved to History
  as not delivered (Cancelled before delivery), with audio when retention allows. Cancelling
  before the transcript exists saves nothing; a cancelled retry keeps its recording. Once writing starts, cancellation waits as before. History saving and the outcome run in an ordered delivery tail
  (`isFinishingDelivery`); quit waits for it (bounded) and restores a confirmed
  paste's clipboard at once, but waits out an unverified paste's remaining 2 s
  delay so a busy receiver never reads the old clipboard; data cleanup and meeting start wait for it too. A shortcut rejected
  by media, meeting or maintenance work shows its reason in the HUD; a copy blocked
  by another copy's data lease names that cause. Every quit request waits for
  pending delivery again; no flag may persist across a cancelled quit. From 0.4.2, release preparation checks actual TextEdit
  and Chrome delivery for both saved insertion preferences, with fixture binary
  hashes matching the committed Debug build. Follow the Local releases policy
  when acceptance is unavailable: publish with a commit-bound unverified reason
  and report it afterward. See `docs/local-e2e.md`.
  Reject incomplete refinement responses and bound discovery, model loading and
  compatibility retries by one end-to-end refinement deadline.
- The LLM is best-effort. Any change to `DictationPipeline` must keep the fallback:
  LLM error or timeout still inserts the raw transcript. Selected text is the exception
  (AD-261). An edit without a refined result pastes and copies nothing, says why in one
  sentence and is saved as not delivered. A dictation whose context holds a selection is
  copied instead of pasted when refinement fails or the selection is over
  `AppContext.maximumSelectionCharacters` (4,000). With refinement off, words still replace
  the selection, as typing would.
- Read app context defaults to off when no choice is saved; preserve saved on/off
  choices. Reading context can turn dictation into selected-text editing, so it
  requires opt-in. Browser URL metadata is captured as HTTP(S) origin only: scheme,
  host and explicit port, with no userinfo, path, query or fragment. New prompts
  and history receive that minimized value; do not rewrite existing history.
  The setting's description names everything the prompt receives with it on (AD-361): a change
  to what `PromptBuilder.userMessage` sends updates that text and the website's privacy page in
  every language.
  Cursor insertion remains independent of this setting. The Edit shortcut is the
  one explicit exception: pressing it reads only the focused selection, once,
  through `AppContextReader.readSelection` (no title, URL or nearby text). With Read app
  context off, refinement gets the selection and the instruction, never the app's name or kind.
  History names the destination app either way (AD-159): without the opt-in,
  `DictationPipeline.historyApp` takes the captured insertion target's bundle ID,
  else the app frontmost at recording start, named locally
  (`DictationPipeline.applicationName`). It never enters the prompt context, so
  refinement still receives no app, title, URL or text unless opted in.
- Sensitive provider requests use `ProviderTransport`: no persistent cache, cookies
  or credential storage, and redirects stay on the original scheme, normalized
  host and effective port. Injected test sessions remain supported. Anonymous model
  downloads keep their separate CDN-capable transport.
- `DictionaryPostProcessor.apply` runs last, after the LLM. Do not move it. The prompt
  lists only Vocabulary's preferred spellings (DICTIONARY); misheard aliases never enter
  it (p20, AD-166), since `apply` replaces them after refinement. It matches every entry in one
  pass (AD-393): the longest spelling first, a preferred spelling holds its place, and replaced
  text is never matched again. Scripts written with spaces match whole words, in any case unless the
  entry is case-sensitive; Korean checks only the start of a word; Chinese, Japanese, Thai, Lao,
  Khmer and Burmese match literally, and a single character of these or Korean is ignored. A name in
  another script needs no space beside them. A word outside Vocabulary has no protection, so never
  promise that a correct name stays. Any change to the file needs a new prompt evaluation, since its
  digest is part of the evidence.
- A refinement request names at most 50 words of Vocabulary for Apple Intelligence and 300 for every
  other provider (AD-466). `PromptVocabulary` chooses them by sound inside each refiner, just before
  the request; up to the limit the request is unchanged. A new refiner goes through it too.
  Replacements, `RefinementFidelity`, flags and review use the whole list. The 50 and the closeness
  limit are measured: measure again before changing them.
- A dictation that Apple Intelligence would clearly not refine within the timeout is not sent, and its
  recognized words are delivered at once (AD-470). Only `RefinementPace` judges it, from what this device
  refined before, never from a number measured elsewhere; in doubt it is sent. An edit of selected text is
  always sent.
- `VocabularyList` alone reads lists of words from other apps, for Import on the Vocabulary page and
  `glyvox dictionary import` (AD-458, `docs/cli.md`). It adds a replacement only where it would take
  effect, and two columns become replacements only when they can mean nothing else. All words are saved
  at once or none is. A word a list created keeps `imported` until a person changes it (AD-471); no other
  word ever gets it. The page names what it leaves out before anything is added. A change to it runs
  `VocabularyImportTests` and `ProfileSequenceTests` with `GLYVOX_LONG_TESTS=1`.
- A misheard word picked in History goes into Vocabulary through `EditingDrafts.correction` (AD-461):
  by the rules of `VocabularyImport`, saved with `DictionaryStore.replaceAll` and never marked
  imported. Pressing a button ends the selection, so `HistoryCardState` keeps the word while the
  pointer is on the button; a card never observes each change of the selection.
- Chinese that a person receives goes through `ChineseScriptConverter.written`, never `convert`,
  which is only for comparing two texts (AD-404; `test-release.py` checks). It judges each sentence
  alone: one already in the chosen script keeps the characters both scripts write (范, 于, 干), one
  with a character only the other script writes is converted as before. Vocabulary's preferred
  spellings written in the chosen script are kept wherever they occur. Never judge a whole text at
  once. A changed character list is measured again on text the list was not made from.
- Refinement output passes `RefinementFidelity` before delivery. A result that
  repeats an earlier same-app dictation the new speech does not resemble, or that
  changes the transcript's language without a profile TASK or selected text (losing
  every kana or Hangul character, or gaining them from Chinese speech, losing or
  gaining another non-Latin script such as Cyrillic, Arabic or Devanagari, or a
  confident `NLLanguageRecognizer` change between Latin-script languages on 30 or
  more letters, closely related pairs exempt, counts; shorter Latin-script text
  counts when the output keeps under a third of the spoken words and the
  recognizer's best guesses differ, AD-228), is discarded for the raw transcript and recorded as a refinement error.
  So is a cleanup that lost most of the speech (`omitsMost`, AD-385), but only with unedited Clean
  instructions, base rules and language notes, and without a TASK or selected text
  (`RefineRequest.keepsLength`). Let a loss through rather than reject a right answer: words taken
  back (so whatever keeps the end of the speech passes), fillers, repetition, spoken numbers and
  spelled letters all make a right answer short. A changed default for Clean's instructions keeps the
  outgoing text in `RefineRequest.cleanInstructions`. An answer that acts on the speech
  (`actsOnSpeech`, AD-430) is rejected under the same condition; let one through rather than reject a
  right answer.
  So is one that surely undid a correction (`undoesCorrection`, AD-476). `SpokenCorrections.isUndone` decides, never for a
  speaker who may have come back to the first, gone on to a third or said something else about the second; those answers
  only hold a send.
  So is one that writes much of the speech again as a list under it (`repeatsSpeech`, AD-448): both
  signs must hold, since what was said twice adds no words and a list may open every line alike. So
  is one that holds nothing that was said, such as a model's sentence that it cannot work on the
  text (`holdsNothingSaid`, AD-468): under a fifth of its words and of its sounds were said. Never
  keep a list of refusals, and never raise `heardShare` for one that repeats half of the speech: a
  correct sentence put in other words shares as little as a quarter. An answer that copies the
  language notes is rejected whatever the instructions, except with a TASK or selected text
  (`copiesNotes`, AD-433). Small models wrote the notes' own examples: "half past three" came back
  as "at four". It reads the examples and lines from the notes that were sent, edited ones included:
  never keep a second list of them. A new example is written `"A" -> B`, and
  `testEveryExampleOfTheDefaultNotesIsRead` must find it. Names, numbers, units and weekdays count
  as said in any way of writing them, when they sound alike, or when Vocabulary, earlier dictations
  or nearby text hold them; in doubt let the answer through. A number, whole hour or
  weekday of an example that stands where the speech has another one, now gone, is judged by that place
  alone (`holdsSwap`): a "for" or 네 elsewhere, earlier dictations and nearby text do not explain it, only
  what sounds like it in the same place. Keep real corrections, sums and other ways of writing the same
  time; compare numbers with numbers and weekdays with weekdays.
  Words that read as a number and still stand in the same place, where they are none (네 알겠습니다),
  explain none elsewhere.
  Every answer but a transcript summary, which is meant to be short, is judged through `check(output:for:)`, never with conditions of its own.
  Numbers written as digits, spoken signs and dropped fillers are neither another language nor a loss
  (`withoutSpokenForms`, AD-387): both checks read the transcript without them, only while the output
  adds no words, and never to reject what the whole transcript allows. An answer that passes
  the language check only that way must also hold the same numbers in the same order (`hasSameNumbers`,
  through `SpokenNumbers.match`); one that cannot be read only equals itself. A translated unit or
  month is a translation, and only a 24-hour time may replace 下午. In doubt about a translation or a
  number keep rejecting: the raw transcript loses nothing. Prompts get
  recent dictations only as `<recent_terms>` (names and technical terms), never
  sentences: small models returned them instead of the new speech, and each copy
  fed the next prompt. Recent dictations include delivered ones the delivery tail
  has not saved yet; read saved rows off the main actor. The OUTPUT LANGUAGE rule is assembled in `PromptBuilder`
  code so edited base rules keep it. Base rules are English instructions with no
  language's fillers or examples (AD-147); each language's fillers,
  self-corrections, enumerations and punctuation live in its writing note
  (`PromptBuilder.languageNotes`: English, Chinese, Japanese, Korean, Spanish,
  French, German, Italian, Portuguese, Russian, Arabic, Hindi, Indonesian), written
  with that language's own words and covered by `multilingual_cases.json`; a new
  note needs its cases. Notes are assembled in code from
  `ASRConfig.refinementLanguages` (the selected speech language, or the first three
  preferred languages under Auto), computed the same way for the warm-up prefix and
  the final request. Users edit or empty each note in Profiles > Base system prompt >
  Language notes (AD-164): `ProfileStore.languageNotes` stores, in profiles.json and
  keyed by `PromptBuilder.languageNoteIDs`, only notes that differ from
  `PromptBuilder.defaultLanguageNote`; an empty note sends none, the recording
  snapshot captures them with the base rules, and Reset All clears them. The default
  base rules stay under 600 tokens (p19 and p20: 554 with the Qwen3 tokenizer); measure a
  changed default before shipping it. The Chinese note keeps its rule that a name said
  several times is one thing written one way: without it p20 lost a held-out case. An unedited copy of an older default loads as the current
  default (`PromptBuilder.retiredDefaultBaseRulesDigests`); add the outgoing default's
  digest whenever the default changes. Whisper prompts carry only the script
  sentence; Whisper repeats bare dictionary terms on silence, so terms go only to
  dedicated keyword or context fields. Send that sentence only when Chinese is the
  selected speech language: under auto-detect it pulled English speech into a
  Chinese translation. `ChineseScriptConverter` still normalises the script; text
  containing kana is Japanese and is never converted.
- Secrets go in `Keychain` (service `com.ixchen.glyvox`), never in UserDefaults,
  files, or logs.
- Each speech or refinement server of one's own has its own key (AD-469): scheme, host and port make the
  server, never the path. Change a saved address only through `OwnServerSetup.changeServer` or `select`,
  on every page, in commands and on iPhone; never assign `baseURL` or `apiKeyRef`. Account names hold
  nothing else of the address. Setups from before keep the account they had, and nothing is moved in the
  Keychain. Speech passes `SpeechServerKey.known`, so a server that a profile uses has one key.
- Passive credential access must never prompt. Badges use `Keychain.presence`;
  reads distinguish missing from denied/locked. Only a selected-key Allow access
  action may authorize reading. Use `CredentialEditor` for key fields; never report
  Saved after a failed write or migrate over an inaccessible current item.
  Non-interactive searches, updates and deletes carry an `LAContext` with
  `interactionNotAllowed`; adds carry none. Saved keys are file-based Keychain
  items, which ignore that context (FB16959400), so the scoped
  `SecKeychainSetUserInteractionAllowed` switch stays, called only from
  `CredentialStore.withInteraction`, where `@diagnose(DeprecatedDeclaration, as:
  ignored)` silences its warning; new deprecated calls elsewhere still warn. Leave
  `kSecUseDataProtectionKeychain` unset: moving would hide every saved key until a
  separate migration. Keep the real signed-identity fixture test in
  `scripts/verify-keychain.py` in the release gate, including its silent add/update
  step and no deprecation warning in `Keychain.swift`. See `docs/keychain-access.md`.
- The bundle ID and Keychain service are `com.ixchen.glyvox`. Import legacy
  `com.lightiichen.transcribar` preferences and credentials without overwriting current
  values. Models and history live in `Application Support/Glyvox`.
- `Packages/GlyvoxCore` (library, CLI and tests), the app target and
  `GlyvoxAppTests` build in Swift 6 language mode, so data races are compile
  errors; keep App sources at zero warnings in Debug and Release. AppKit, Carbon and
  CoreGraphics callbacks delivered on the main thread enter the main actor with
  `MainActor.assumeIsolated`; main-actor classes whose deinit touches non-Sendable
  observer or listener state use `isolated deinit`. Debug fixtures reach AppKit's
  informal accessibility attribute API only through `LegacyAccessibility`. Keep `@MainActor` on UI-facing classes and `Sendable` on
  protocol types. Prefer actors, `Mutex` and `sending` to locks. Every
  `@unchecked Sendable` or `nonisolated(unsafe)` names the lock or queue that
  confines its state. Engine actors publish non-Sendable SDK models into their own
  state instead of returning them from a `Task`; do not silence SDKs with
  `@preconcurrency`. Test fixtures share mutable state through `Locked`.
  Never wait on a shared Swift thread for work that needs another one: AVFoundation and
  `DispatchQueue.global()` use the same few threads, so a small Mac stops for good (AD-332). Give
  blocking work a thread through `BlockingWorkQueue`; tests leave one shared thread with
  `FewThreads`, always with a limit.
- Prompt changes bump `PromptBuilder.version` so history records stay comparable, and must be
  scored with `eval/run_correction_eval.py` on `correction_cases.json`, the held-out
  `holdout_cases.json` and `multilingual_cases.json` (every language with a writing note)
  (LM Studio running). Do not ship a prompt that loses a held-out or multilingual case.
  Clean profiles and coding destinations must still correct recognition errors,
  including technical-name spelling and word boundaries. Preserve valid words and
  literal identifiers, commands and paths. Also run `context_correction_cases.json`
  when changing correction rules to check both corrections and literal preservation.
- Quitting must go through `ModelLifecycle.shutdown()` (unloads speech engines and the LM Studio
  instances the app used). Never return `.terminateLater` from the app delegate: it deadlocks.
- LLM behaviours are `RefinementProfile`s in `ProfileStore`, never hard-coded modes.
  Built-ins have stable ids and must stay resettable to `RefinementProfile.defaults`.
- Profiles shows the selected name menu above a Refine transcript card,
  then its speech model, Output (Send to, file and Send automatically) and
  instructions, then Profile by app (the switch, rule rows
  with a profile picker and remove button, and a Rule priority row holding the Add
  Rule menu of families, open apps and Choose App…; rules stay saved but hidden while
  the switch is off), with the shared base system prompt and the language notes in a
  separate last section. Show a warning before opening either editor; keep edits in a
  draft until Save, with Cancel and Restore defaults (per language for notes). Use the existing `ProfileStore.baseRules` pipeline.
- Setup stays preset-driven: providers come from `EndpointPreset`, models from
  `ModelCatalog`. Do not add UI that requires typing a prompt to get a good result.

## Localization

The app ships the interface languages listed in `Config/languages.json`: English
(source), Spanish (es), Japanese (ja), Simplified Chinese (zh-Hans) and
Traditional Chinese (Taiwan, zh-Hant), following the macOS language (the
2026-10-25 interface-language decision; another language needs a new decision). `scripts/localization.py`, `LocalizationCatalogTests`, the
menu fixture and project.yml's `CFBundleLocalizations` follow that one list; add a
language there first, and to `InterfaceLanguage.shipped` (English first, then the
list's order and own names; `LocalizationCatalogTests` compares them).
Settings > Appearance > Language (AD-137) offers System Default plus each shipped
language by its own name, never translated. It stores the choice where macOS keeps
a per-app language, `AppleLanguages` in Glyvox's own preferences domain
(`InterfaceLanguageStore.Storage.appDomain`; System Settings' per-app choice writes
the same value, System Default removes it), never the global domain. The running
interface keeps its launch language: when the next launch would differ, the row
says so and offers Relaunch (`AppRelaunch`), which quits through the normal path
and opens the bundle again from `applicationWillTerminate` once the process is
gone, so the new copy never meets the old data lease; a cancelled quit relaunches
nothing. Isolated containers keep the choice in memory. The interface language
never changes speech: speech defaults, recommendations, refinement languages and
guards read the Mac's languages through `SystemLanguages.preferred`, never
`Locale.preferredLanguages`, which a per-app language narrows to that one language
(a `-AppleLanguages` launch argument still stands in for the Mac's languages). Strings live in String Catalogs: `Sources/App/Localizable.xcstrings`, `Sources/App/InfoPlist.xcstrings`
and GlyvoxCore's `Resources/Localizable.xcstrings`. Write user-facing copy as
localizable literals: SwiftUI `Text`/`Button` literals, the shared components'
resource parameters, `String(localized:)` in the app and
`String(localized:, bundle: .module)` in GlyvoxCore. Pass runtime text through
`detail:`, `.verbatim(_:)` or the `String` overloads. Wrap every branch of a
ternary explicitly: the compiler extracts only the first branch of a
`LocalizedStringResource` ternary. Never localize prompts, identifiers, persisted
values, model or provider names, or keycap names, and never compare against
displayed text. The one exception is Apple Intelligence, which Simplified Chinese writes as macOS
does, Apple 智能: show a provider through its title or `displayName`, and save or print it through
`fixedName` (AD-463). A Core sentence that names a page, button or setting only the Mac has carries
an `iphone` device variation beside `other` in every language (`docs/localization.md`,
Sentences both apps show); it names the iPhone's pages as Glyvox Settings → …, since the
keyboard shows it over other apps. Native menus (`MenuBarExtra`, `NSHostingMenu`, app commands)
resolve SwiftUI keys with an empty environment locale, so their titles, items and
tooltips must be `String(localized:)` values; the menu fixture checks every
shipped language, including the Quit title, and fails when a requested language
falls back to another. `.verbatim(_:)` resolves in a table that never exists. Fixtures and accessibility identifiers stay English. Built-in profiles keep
their stored English names; the interface shows `RefinementProfile.displayName`
(History: `displayName(forSavedName:)`), localized until renamed. Renaming goes
through `ProfileStore.rename`, which sets `nameIsCustom` so a typed name (even
"Clean" in zh-Hant) shows as typed, and refuses a name another profile already
shows or stores. Modifier-only
shortcut labels localize only their side word through
`Hotkey.displayCaps`/`localizedDisplayString`; `keyCaps`/`displayString` stay
English for logs and matching. `Sources/App/AppShortcuts.xcstrings` holds App
Shortcut phrases, and every translation keeps `${applicationName}`. After a Debug
build, run `python3 scripts/localization.py sync`, translate new keys into every
shipped language and run `check`, which reports counts per language; `audit`
lists literals that bypass localization. `export <lang> <file>` writes a
language's untranslated keys with English, comments and es/ja/zh-Hant references;
`import <lang> <file> [--dry-run]` merges a translator's file after checking
placeholders, plural categories and `${applicationName}`. Keys whose only number
is a count may use CLDR plural variations; a plural form may spell out its number,
`other` keeps every argument. Spanish and Japanese glossaries are `Config/glossaries/<code>.json`
(`docs/localization.md` summarizes conventions); reuse their terms. Translate
zh-Hans directly with Mainland interface terms (设置, 默认, 菜单, 剪贴板, 快捷键,
复制, 润色 for refinement, 模式 for profile), never by converting zh-Hant; zh-Hant
uses Taiwan terms. Japanese uses モード for profile, matching 模式. Follow Apple's
macOS terminology in each language; Spanish uses tú and sentence case, Japanese
です／ます and 「」 quotes. The es and ja catalogs are machine-drafted and
render-reviewed and need native review. When one English word needs different translations in different places,
use a keyed entry with `defaultValue` (`TextSizeDefault`, `HomeSummaryHeading`,
`OnboardingStepShortcut`, `ModelTierVerified`/`ModelGroupVerified`,
`OnboardingStep*`). Layouts stretch to their translations: `SoftSegmentedPicker`'s
`width` is a minimum and segments share the widest label, `SoftPickerWidth.fitting`
sizes menus with a bounded set of choices, text fields beside a title use
`.fieldWidth()`, which yields room at Larger, a number and its unit never split
(`.nonbreaking`, or `.unbroken` for a phrase that wraps as one piece), model table columns measure their
localized headers and values, soft buttons stay on one line and grow, and the
sidebar footer may take two lines; native menu titles still fit 190 points.
Shortcut instructions come only from `ShortcutCopy`, one complete sentence per
gesture (Hold, Press, and Hold with a trigger delay), with key caps as a `%@`
marker rendered by `KeyCapsSentenceView`; never compose a verb with fragments or
call `lowercased()`/`capitalized` on translated text. Numbers in user-facing copy
are arguments (`%lld`, plural variations where needed; memory through
`MemoryAmount`), never digits inside a string. Decimals, percentages and prices go through
Core's `NumberText`, which follows the region (0,27 US$ in Spain); never use
`String(format:)` for them or type a price or percentage into a string. Command
output, subtitles, logs, requests and saved values keep their fixed format.
Language names use `languageName` inside sentences and `languageLabel` as standalone labels. `LocalizationCatalogTests` fails on missing,
stale or placeholder-mismatched entries in any shipped language and when the
bundle localizations differ from the list. Verify UI changes with the
`-AppleLanguages '(<code>)' -AppleLocale <locale>` renders of every shipped
language at Default and Larger text size (es_ES, ja_JP, zh_CN, zh_TW), including
Spanish at Larger. Letter-spacing applies only through
`scriptAwareTracking`, which tracks Latin, Greek and Cyrillic interface scripts only.
Right to left: no right-to-left language ships, but the interface stays ready for
one. When the bundle resolves a right-to-left language,
`GlyvoxApp.registerInterfaceDirection` adds `AppleTextDirection` to the volatile
argument domain so AppKit mirrors even when only the app is set to that language.
Page structure mirrors (sidebar on the right; leading and trailing follow the
language). Light stays at the physical top left: draw lit gradient rims through
`physicalLight()` and physical offsets through `physicalOffset`, since SwiftUI
mirrors `.topLeading` gradients, `.offset(x:)` and custom paths while Canvas and
`SurfaceShadows` stay physical. The brand mark, app icon, Home waveform, HUD
capsule (Timer position names a physical side), audio bars and media transports
stay left to right; `SoftSlider(timeline: true)` marks a media position and value
sliders mirror. Key caps and shortcut strings keep modifier-first order (`KeyCaps`
lays out left to right; `localizedDisplayString` carries Unicode isolates). Use
forward/backward SF Symbol variants for direction. The window buttons keep their
16-point inset from the leading edge; renders assert it in both directions.
Read-only user content aligns by its own writing direction (`naturalAlignment(for:)`,
`WritingDirection` for AppKit text); editable fields keep AppKit's interface
alignment, since changing it while editing disturbs the field editor. Check RTL
readiness with `-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES`
English renders and the RTL cases of `verify-native-shadows.swift` and
`verify-sidebar-selection.swift`.
An unsaved Chinese script follows the first Chinese preferred language
(`ChineseScript.systemDefault`: Simplified with zh-CN, otherwise Traditional, and
Auto when no Chinese language is listed). Unsaved Apple Speech and live-preview
locales are Mandarin in that script when a Chinese language is listed, otherwise the
first preferred language with its region (`ASRConfig.systemAppleLocale`), which
`AppleSpeechTranscriber.resolvedLocale` resolves to a supported locale of the same
language; never rewrite saved choices. `ASRConfig.effectiveChineseScript` applies
the saved script only to Mandarin, Cantonese and Auto (Apple Speech: its locale);
every other selected speech language gets Auto for refinement, speech hints,
previews, media windows and the deterministic converter: under the Traditional rule
models translated Japanese into Chinese, kanji-only text has no kana for the
converter's guard, and no other language may receive a Chinese rule. Models shows
Chinese script only where it applies: Mandarin or Cantonese selected, or Auto for a
user with a Chinese language or a saved script. Apple Speech and live-preview
language pickers list every locale the OS supports, the user's languages first.

## Trigger Delay

Settings > Keyboard shortcuts owns Trigger Delay: 0–1000 ms, default 0,
with typed entry and 50 ms steps. Delay only shortcut starts, also in Toggle while an earlier
dictation is processed; Toggle stop/cancel and menu/App Intent actions stay immediate.
Esc is the exception (AD-384): every app uses it, so while a dictation records it cancels only when
held for 0.8 seconds, and a shorter press loses nothing. The hold cancels the dictation it began in,
also when that recording ends meanwhile. Return waits for an Esc still held from the recording, and a
hold that is full during the paste leaves it unsent. After the 0.8 seconds wait `cancelSettleSeconds`
more for a release that a busy main thread held up, and judge only by what Carbon reported
(`EscapeKey`): reading the keyboard may need a permission. Keep Esc registered until the key comes up,
or the app in front gets the rest of the press.
While the shortcut is held to talk, Esc arrives with its modifiers, so `EscapeKey` also registers
`Hotkey.cancelKey` (AD-399): only while that shortcut is held and a dictation records, and until Esc
comes up. Both registrations are one key and make one press. Never register one with ⌘ or fn, or one
equal to a shortcut of the person's own. Rows that name Esc ask `AppContainer.escapeCancelsDictation`.
Delayed shortcuts use the Accessibility
event tap instead of Carbon. Buffer ordinary shortcut key events and return them
in order on a short press; discard them only when the hold qualifies. Modifier
events pass through so normal chords remain usable. Typing another key, changing
the chord or setup, focus changes and monitor interruptions cancel pending holds.
Changes in an earlier dictation, such as its end or its message closing, do not: what the press
does is decided when the delay ends. Only a recording that the press would stop or cancel drops it
(`DictationPipeline.pressEndsRecording`, AD-378).
Never start model loading, microphone capture or the HUD before the threshold.
Keep repeat, release, cancellation and persistence regressions in the core suite.
Profile and Edit shortcuts (AD-104) use the same delay and Hold/Toggle behavior.
One hold runs one action (`HotkeyService.holder`, AD-328), and whatever hides a release (sleep,
another user, a changed shortcut, a stopped monitor, a password field) must end the hold; for Esc
that cancels nothing.
When the person leaves, `HotkeyService.endHolds` lets go of every shortcut, called only by
`ScreenPresence.onLeave` (AD-446).
Letting go of a larger combination starts nothing. A shortcut whose keys include a
modifier-only one never starts at Trigger Delay 0; `HotkeyService.overlap` says so in Settings and
changes nothing. Ask macOS only through `HotkeySystem`: tests
never create a tap, register a shortcut or post a key. A change to `Sources/App/Hotkeys`,
`HotkeyPressState` or `HotkeyTriggerState` runs `HotkeySequenceTests` with `GLYVOX_LONG_TESTS=1`;
keep the shortest sequence of each fault as a fixed test.

## First-run setup

The optional, replayable onboarding has six steps (Welcome, Speech, Permissions,
Shortcut, Try It and Ready). Use a centered progress indicator with accessible
step names and revisitable earlier steps. Keep Set Up Later at the top and Back
and the primary action below the scroll view. Each step has one heading and a
centered column. Keep model and language options and shortcut customization
collapsed by default. Reveal language controls on an incompatibility. Setup
teaches non-technical users by doing; keep copy plain, name keys in words beside
their symbols (Control, Option) and never require typing a prompt or command.
It uses the normal permissions, model downloader, shortcut and dictation pipeline.
Persist skip separately from successful practice; typed text must never mark a
dictation complete, and only Try It's real pipeline delivery records success.
The Permissions step names only the purpose, the warning and where the steps appear; the steps are in the
panel beside System Settings and in Get Help, and on the page only while VoiceOver is on. Try It says Read
this aloud only while `PracticeHint` is `.speak` (AD-442).
Home's Finish Setup (`SetupReadiness.guidedStep`, AD-464) shows only for what the guide can fix: the
app's own speech model or key, and the two permissions. It resumes where setup was left, no later
than the missing step, and keeps the answer Set Up Later gave. Return in an `APIKeyField` saves; an
emptied field never deletes a key.
Guided setup (AD-179) has its own window (`WindowID.setup`, `SetupWindowView`), and
while it is open the main window stays closed: `AppContainer.showMainWindow` opens
whichever of the two applies and dismisses the other only when it exists
(`AppContainer.hasWindow`): dismissing a window that was never opened makes
SwiftUI build it offscreen, where the setup window's welcome demo kept redrawing
(about 15% CPU while Glyvox sat idle). Suppress automatic launch and restoration
of both windows. Once the menu-bar label supplies window actions, `presentLaunchWindow`
chooses exactly one window, including the main window for a working or skipped
setup. A new user sees only the setup window. Unfinished first runs resume
at the saved step. Returning users see setup at the missing model, key or
permission step. Access to only some apps does not open it for someone who finished
setup or has a dictation delivered to another app in History
(`dictatesWithPartialAccess`, AD-253); Home explains the limit. The menu-bar icon has one Glyvox Settings command. Explicit
page navigation, including History, recovery and Command-comma, puts off
active setup and opens the chosen page directly. Settings > Permissions > Guided setup reopens the guide.
Set Up Later answers only what is missing then (`skippedMissing`): launches stay
quiet until one finds nothing missing, after which a new loss opens setup again. A
profile's own missing model is Home's to report. The login item (AD-241) goes only through
`LoginItem`; isolated containers use `.memory()`, and tests, renders and fixtures never call
`SMAppService`. A login launch opens no window and preloads no model (an unfinished
transcription queue still loads its own), and setup leaves the item off
(`startsOnInFirstSetup`). Replay after success starts at Welcome. Old three-step progress migrates
without reopening a skipped setup. Speech's primary button is Download and Continue
while the chosen model is missing.
Every Open System Settings action for Microphone or Accessibility goes through
`AppContainer.openPermissionSettings`, which shows `PermissionGuide`: one small
nonactivating panel beside the System Settings window that never takes focus,
follows that window, hides while System Settings is not the frontmost app, and leaves once access is
granted (bringing Glyvox back), on Close, or when System Settings closes. For
Accessibility, enable the existing entry or click + and drag the running bundle
(`AppDragSource`) into the file picker, then click Open. On macOS 27.3 and later,
recommend only full access and explain the warning, the five confirmations and the
login password. `AccessibilityAccess` is the only code that asks macOS (`full`,
`someApps` or `none`). With `someApps`, setup is not complete and Home and
`glyvox doctor` explain the fix, but recording is not refused; shortcuts that need
the event tap say they do not respond, and before a paste `mayControl` asks about
the destination: only a clear no from an app that also refuses to be read withholds
it. Never judge access with `CGPreflightPostEventAccess()`.
Microphone shows the switch to turn on. It reads only window bounds, owner and layer, never window
content or titles, and never asks for Screen Recording. Do not raise the system's
Accessibility prompt beside it, except with VoiceOver on or from the help sheet
(`listsApp: true`), where dragging is not an option. A copy running from the disk
image or a translocated path says to move to Applications first.
Speech offers On this Mac (recommended) or an online service with the user's key.
New Mac setups preselect Cohere Transcribe 2 Nano (GGUF, automatic detection,
about 528 MB) when it supports the primary system language. Never replace a saved
choice. Use the measured recommendation for other languages and keep the measured
alternatives in the picker. Models keeps its own measured ranking.
`LocalSpeechRecommendation.rules` supplies one measured rule per primary system
language (choice above and at or below the 8 GB threshold, each alternative's Models
label, curated shortlist extras, whether the recommendation measured most accurate,
and its evidence); `unmeasuredRule(for:)` is the documented default. Chinese gets
Qwen3-ASR 1.7B with SenseVoice as the smaller choice, reversed at 8 GB or less;
English gets Parakeet TDT v2 with Qwen3-ASR 1.7B as the multilingual choice; Japanese
and Korean get Qwen3-ASR 1.7B with Whisper Large v3 Turbo as the lower-memory choice,
reversed at 8 GB or less (`eval/eja-asr`). Spanish, French, Portuguese, Russian,
Arabic, Hindi and Indonesian get Qwen3-ASR 1.7B (`eval/intl-asr`); at 8 GB or less
Spanish, French and Portuguese get Parakeet TDT v3 (Core ML), Russian GigaAM v3 E2E
RNN-T and Arabic and Indonesian Whisper Large v3 Turbo, each with Qwen3-ASR as the
alternative; Hindi keeps Qwen3-ASR on every Mac. Models that need an explicit speech
language (Canary, Cohere Transcribe 2B MLX, Cohere Transcribe Arabic) are never first-run choices.
Other languages get Whisper Large v3 Turbo. Onboarding copy follows the rule's
labels and says "Most accurate for <language> in Glyvox's tests" only where the
rule records it. A new language needs a measured rule with its evidence and Core
tests. Never recommend Qwen3-ASR 0.6B as a lighter
default. Never recommend or shortlist SenseVoice Cantonese (the WSYue fine-tune);
the Chinese 8 GB choice is the original multilingual SenseVoice. Each choice shows its download size and a one-line trade-off.
Try It uses an everyday meeting reminder without a brand name, in the chosen speech language
(`PracticeSentence`), using the interface catalog's sentence when they match;
the Refinement Test sample follows the speech language too (`RefinementSample`).
A local download starts only from an explicit action, continues through later
steps with progress above the footer actions, and becomes the app default only when complete
while setup is open; Set Up Later discards that pending choice. Shortcut practice
lights the real key caps through local event monitors and pauses dictation through
`HotkeyService.rehearsing`, independent of the recorder's suspension; Try It also
pauses until the chosen engine is usable. `PracticeHint` decides what it asks for: the
shortcut only when it can answer, a wait while the model is on its way, with a time only
while one is measured, or the step below (AD-369). Permissions preview only the microphone
dictation will use and update Accessibility by themselves. Practice never writes a setting (AD-347):
`AppSettings.recordingRefinement` and `effectiveProfile` (which also sets the destination)
answer differently while it runs, so nothing needs restoring after a quit or crash. It resolves the explicitly selected
app-default speech config through the shared AppSettings resolver, temporarily
ignoring saved profile bindings without mutating them. Ready offers refinement
after practice (AD-244): Apple Intelligence when the system reports it available and it can
write the speech language (`AppleIntelligenceRefiner.unsupportedLanguageName`, the
selected language or the first preferred one under Auto), else an installed Claude Code or
Codex (`SetupFacts.subscriptionTools`, which looks for executables only). Other ways sit
behind one line, and Turn Off reverts a choice. Choosing a tool first says where the words
go, then sends one sample (`RefinementTrial`: one minute, cancellable, never repeated by
itself) and saves only after a good answer. After a failure `claude auth status` or
`codex login status` runs once, and only its exit code is read. Never run a tool in the
background, in renders or in tests. Explain a system reason or an unsupported language
plainly (renders inject a language code with
`GLYVOX_RENDER_APPLE_INTELLIGENCE_UNSUPPORTED`); when Apple Intelligence is not enabled, offer Open System Settings
(Apple Intelligence & Siri) and keep setup open. When the saved active profile skips refinement (Verbatim), say
it keeps exact words and that the provider tidies profiles that refine; never
change profiles there. Never ask for a key, download or prompt there, and never replace
a returning user's other provider. Availability uses
`AppleIntelligenceRefiner.availability`; renders and fixtures inject it with
`GLYVOX_RENDER_APPLE_INTELLIGENCE` (`onboarding-done-ai-*` render states; a
`-verbatim` suffix activates Verbatim). Home renders take
`GLYVOX_RENDER_PENDING_RECORDINGS` and `GLYVOX_RENDER_HISTORY_ERROR`.
Onboarding key caps size to their printed key name and never truncate it. Never execute a saved
script during practice: Try It hides Retry, and a retry while practice runs only
copies. Glyvox never pastes into itself, so Try It's editor receives practice
dictations through the pipeline's explicit `PracticeDeliveryTarget` channel
(`PracticeEditorChannel`), chosen at recording start only while Glyvox is active
and that editor has focus; only that delivery or a real paste elsewhere completes
the step. Outside practice a self-target stays copy-only. Renders and fixtures
never load models. Use isolated preview containers for the `onboarding-*` Debug
renders; `native-ui` walks the production flow with injected permissions and real
key events, and completes Try It through the real pipeline with fake capture and
speech (`AppContainer.DictationBoundary`). It never proves a real microphone or
shortcut.
The speech model chosen last wins, whichever download ends first. `AppSettings.noteSpeechChoice`
alone knows which choice is the newest: choosing an installed model goes through `chooseSpeech`,
and every button or command that downloads a model to use it notes the choice first and asks
`isNewest` when it arrives. Never compare settings instead. The arriving model keeps the current
language; one that lacks that language stays chosen until the language fits. What the setup
window's buttons do lives in `OnboardingFlow`. A change to it, `OnboardingProgress` or practice runs
`SetupSequenceTests` with `GLYVOX_LONG_TESTS=1`; keep the shortest sequence of each fault as a fixed
test. Fixtures use `HotkeySystem.inert` and never register a shortcut.

## Experimental features

Follow `docs/feature-flags.md` for optional, reversible Mac experiments.
Use the single local, default-off `ExperimentalFeature` catalog in Settings.
No developer switches, remote configuration or tracking. Gate both controls
and new requests, preserve existing content, and require executed on/off
tests in CI and both app release scopes. Review each experiment at release.

## No usage analytics

The Glyvox Mac app collects no usage data (AD-174, the 2026-12-18 decision).
No build sends product events, analytics or crash reports. Website hosting
statistics and the website's anonymous daily totals are described separately under
apps/marketing above. At launch the app removes what 0.13.0 through 0.26.x may have left: the
`telemetry.consent` answer (`AppSettings`) and the SDK's `phc_…` queue folder
and pending crash report (`RetiredTelemetryData`, never in isolated
containers). Never add an analytics, tracking or crash-reporting SDK, a
telemetry setting or a usage-data request to the app; the website keeps only the
anonymous totals above. Local
statistics (Home, `SpeedMetricsStore`) stay on the Mac. `NoTelemetryTests` in
`scripts/test-release.py` checks the build configuration.
Log lines keep device names, file paths, app identifiers and system error text `.private`
(AD-361): the public bug report form asks people to paste them. Name an input with
`Microphone.logText`, an engine with `LogText.engine` and an error with `LogText.code`;
`PublicLogTests` in `test-release.py` checks every public value.

## Free distribution

Glyvox is free and open source (GPL-3.0-only) from 0.26.0 (the 2026-12-17
decision): every build has every feature, with no trial, license key, account,
purchase or access gate. Never add a paid gate, purchase flow or license check
to the app or the website. `GlyvoxDistribution` only tells official builds
(`official`, which `release.py` sets and verifies in the built app) from
self-built community editions (the `project.yml` default): official builds get
Sparkle updates; community editions update from source. Each release from 0.26.0 also publishes a
byte-identical `Glyvox.dmg`, so the website's download link,
`releases/latest/download/Glyvox.dmg`, always serves the newest build.
The Homebrew tap `ixchen0123/homebrew-tap` installs that same official build and
updates itself from GitHub Releases (`docs/updates.md`, Homebrew tap); never install
its cask on the maintainer's Mac, where it would replace the app in use.

## Updates

A new version is offered in the menu (AD-362, `docs/updates.md`): a check in the background only
notes it in `AppUpdater.reminder` and ends, since Sparkle's window would open behind the app in use
and hold up its daily checks. Never add a system notification or bring a window forward for an
update. The menu item always checks again, so the newest version installs. Only an answer from the
feed moves Last checked; a refused or failed check is made up for once. A restart that waits names
the work it waits for. `AppUpdater.swift` compiles alone in `verify-updater.py`, so it never imports
GlyvoxCore, and what it asks outside itself goes through `Surroundings`.

## Local releases

For an authorized end-to-end release request, use the project-local
`.agents/skills/push-and-release/SKILL.md`. It coordinates tests, scoped repairs,
commits, committed-source E2E, push and published-artifact verification through
the existing scripts. Creating, editing or inspecting the skill does not run a release.

When the user says "push and release", invoke that skill and execute through
publication without another approval request or verification blocker unless the
user explicitly specifies one. Missing permissions, hardware, services or other
unverified checks do not suspend the release. Record their status and reason,
complete the available work, then notify the user after pushing and releasing.
Fix actionable failures and continue; never label failed or missing checks as passed.
For incomplete live insertion acceptance, use `--unverified-live-insertion REASON`
as documented in `docs/updates.md`, without asking for additional permission.

Release notes come only from the version's English entry in
`apps/marketing/src/data/changelog.ts` (AD-222; `docs/updates.md`, Release
notes): every change has a `kind` (new, improved, fixed), and outside
contributors (non-maintainer authors, merged outside pull requests,
`Contributed-by: Name <login>` trailers) each get a `thanks` item in every
language. Add `Contributed-by:` whenever a commit rewrites someone's pull
request; agents' `Co-Authored-By` lines are not contributors. `release.py`
renders the GitHub notes and the appcast description from it and fails at
preparation without an entry, a kind or a thanks item. Never put test scope,
acceptance gaps or commit hashes in public notes: they stay in `release.json`
and the vault.

Choose the display version before release preparation. Below 1.0, substantial
features or broad UI/workflow redesigns increment the minor version and reset the
patch; focused fixes increment the patch. Reserve an unchanged display version
for rebuilds or packaging-only revisions. The Git-derived build number never
substitutes for a product-version bump. Update `project.yml`, run XcodeGen and
commit the regenerated `Sources/App/Info.plist`. See the version policy in
`docs/updates.md`; the changelog records what each version added.

When API-key or credential testing is explicitly excluded, prepare with
`--test-scope credential-free` and push with
`GLYVOX_RELEASE_TEST_SCOPE=credential-free`. The release records its exact test
scope and exclusions in `release.json`. This replaces only
credential/cloud tests and the cross-identity Keychain fixture with the local
allowlist; signing, updater installation, packaging and
downloaded-artifact checks remain required. Updater fixtures use disposable
Sparkle seeds through `--ephemeral-key`; packaging still uses the existing signing key.

The built Release app never stays runnable: `release.temporary_release_app` unregisters
it from Launch Services and deletes it after packaging (AD-186). Never open the app from
DerivedData or overwrite a copy that is running: Sparkle checks the running app against
the team on disk, so its updates then fail with "An error occurred while running the
updater". Install and open `/Applications/Glyvox.app`.

Never override release signing with `CODE_SIGN_IDENTITY=-`. macOS permissions
require a stable certificate-bound designated requirement; Sparkle signatures do
not provide that identity. Keep `scripts/release-signing.json` pinned. Certificate
or team changes need an explicit migration review, not an automatic fallback.
Verify the app inside the DMG and run the real updater identity checks. Do not
claim that signing tests prove permission continuity on an untested second Mac.
Keep Hardened Runtime on every build we sign with a team and ship: an unsandboxed
app holding Microphone and Accessibility access must not load injected code.
`Config/Signing.xcconfig` derives `ENABLE_HARDENED_RUNTIME` from the team (YES with
one, NO for team-less ad-hoc builds, whose own frameworks library validation would
refuse); never set it in `project.yml`. Ad-hoc contributor builds are
development-only. Releases pass `ENABLE_HARDENED_RUNTIME=YES` and verify the flag;
`scripts/verify-adhoc-launch.py` must launch a fresh ad-hoc clone. Renders and self-tests compile
only into Debug builds; never ship an environment- or argument-triggered path.
The one launch argument in Release builds is the command line's background start,
which only suppresses the initial window (see Command line and agent skill).

The DMG installer uses `scripts/build-dmg.py` through `package-update.py`.
Keep its locked `uv` dependencies, `scripts/dmg-layout.json` and the code-rendered
Retina artwork in `scripts/render-dmg-background.swift` together. Reuse the
outlined wordmark and silver capsule geometry. Inspect the actual mounted Finder
window, including installation copy when path/status bars remain visible. Never
add FinderInfo to the signed app to hide its extension; strict signing rejects
it. See `docs/installer/DESIGN.md` and `docs/updates.md` for the local preview path.

## Validation

Run the smallest set of checks that covers the change, in one batched pass;
never repeat checks for areas the change did not touch. `release.py` runs
everything, including the full-length tests (`GLYVOX_LONG_TESTS=1`).
It then runs the classes that read the long-test switch once more without it, as GitHub does
(AD-333). Read that switch only inside a test class.

| Change | Run |
| --- | --- |
| Core or App logic | The affected test classes while working; `xcodebuild … test` once before committing |
| App view or layout | Build; light/dark renders of the touched pages (`--render-window <page>`). Add a11y-audit only when controls, names or focus change, and Larger text only when copy length changes |
| Copy or localization | `localization.py check`; one render in each affected language |
| Delivery or insertion | `TextDeliveryRegressionTests`, then `verify-insertion-regressions.py` on that xcresult |
| A component with its own script (header blur, shadows, sidebar selection, download progress, app icons, data-cleanup quit, menu, native UI, settings search, models performance, History navigation) | That script or fixture, only when the component changes |
| Website only | `pnpm check:marketing`, `pnpm build:marketing`, one desktop and one phone browser pass |
| iPhone app only (`apps/ios`) | `moon run ios:build`, `moon run ios:test`, `moon run ios:localization`, simulator screenshots per `apps/ios/CLAUDE.md` |
| Core change | The Mac tests above plus an iOS Simulator build (`moon run ios:build`) |
| Docs or vault only | `check-vault.py` when the vault changed; nothing else |

Before merging a change to Swift sources, tests or scripts, run
`python3 -B scripts/test-release.py` (seconds; CI and release preparation stop when it fails) and
`scripts/verify-native-checks.py --typecheck --app <Debug.app>` (seconds; the Mac tests in moon,
CI and release preparation run it too): checks that compile app files alone list them by hand and
break silently (AD-314). Without `--typecheck` it runs every native check that has no other
place. Release preparation does that and stops when one fails (AD-333); by hand, run
`--only <check>` after changing one component.
Compile a standalone fixture through `standalone_sources.compile_fixture` and list new checks
there; `test-release.py` refuses one that nothing runs. Render checks with
`GLYVOX_RENDER_OFFSCREEN=1`, which keeps their windows off the screen.

Tests use injected time instead of waiting: `EngineFactory`'s `now`,
`DictationPipeline.recordingLimitSeconds` and `resetDelayScale`,
`TextInserter`'s delays and `HUDPreviewNotice`'s `sleep`. A timer-driven type
takes an injected sleep, and its tests drive a manual clock; never assert after
a real sleep that races a real deadline (they pass locally and fail on slower
CI runners). Where a real delay remains, leave a margin of seconds, not
milliseconds, between the action and the deadline. A unit test that sleeps longer than a second needs a
stated reason, and tests that model hours of audio shorten unless
`LongTests.enabled`. Do not add a UI-operation fixture for behavior a logic test
can cover.
The scheme's test action runs in English (`language: en`, `region: US` in
`project.yml`), so tests that compare English copy pass on a Mac set to any
language; tests of other languages resolve those languages explicitly.
Test files go in `TestScratch.directory`, never `FileManager.default.temporaryDirectory`:
it is that folder unless the test bundle or its checkout is on another volume, where it
is a per-process folder on that volume, removed at exit. Only three kinds of test
use the system folder: Unix sockets (paths hold 103 bytes), installers (they refuse an
app below `/Volumes`) and checks of what the app itself leaves there.
Tests never use this Mac's own speech models (AD-350): App and Core tests start without a model
folder (`TestModels`, `TestModelFolder`), and a test that does not put it back fails. A test that
asks what is installed, downloads or deletes calls `TestScratch.useModels(in:)` first; one that needs
a real model reads only `TestModelFolder.chosen`.
Tests open settings only through `TestScratch.defaults(_:)`, which keeps them in memory, and Debug
tools through `DebugScratch.defaults(_:)`, never `UserDefaults(suiteName:)`: a named suite leaves a
file in `~/Library/Preferences` for good, since removing its domain only empties it (AD-302). A test
about the settings file itself, or about how macOS clears settings, uses
`TestScratch.defaultsOnDisk(_:)` and is listed with its reason in `test-release.py`: macOS writes a
file opened by its path again after every change (AD-356). `test-release.py` checks both. `scripts/clean-test-settings.py` lists what earlier runs left
and deletes only with `--delete`.
Both test bundles run in parallel test clones (`parallelizable` in `project.yml`,
`-parallel-testing-enabled YES` in the scripts), so every test owns its fixtures:
temporary directories, defaults suites, pasteboards and servers, never shared
paths or global state another test can see. Prefer one scenario test with
independent phases over many near-identical methods; keep the method names that
scripts and docs cite.

- App icons: after a Debug build, run `python3 scripts/verify-app-icons.py --app <Debug.app>`.
  It checks real AppKit icon images, theme changes, independent preferences and
  restart/Auto resolution using a disposable settings suite. Inspect the native
  Settings pickers and light/dark renders as well.
- Vault: run `python3 scripts/check-vault.py` after writing to the Obsidian vault and
  `python3 -B scripts/test-vault-check.py` after changing `scripts/vault_check.py`.
- For a repeated insertion bug, verify the actual running build with
  `scripts/verify-running-app.py --app <intended-app>` before claiming a fix.
  On-disk Info.plist/build success cannot prove an old process loaded new code.
  Quit duplicate/stale copies normally, preserve recovery prompts, relaunch and
  compare loaded executable/core/UI UUIDs. A release does not update running Debug.
  Debug may load Core from Xcode's adjacent PackageFrameworks directory; require
  its loaded UUID to match the embedded framework instead of rejecting the path.
  Run the `LocalE2E insert` fixture against a disposable external editor field;
  require actual resulting text, not only a posted key event or simulated AX result.
  Missing Accessibility access blocks that live check and must remain explicit.
- Credential-free checks: `pnpm test:local` excludes API-key and cloud-provider
  suites, including fake keys. It includes the onboarding fixtures. Run `python3 scripts/verify-local-e2e-errors.py --app <Debug.app>` after
  changing the E2E harness: failed actions and failed report writes must exit nonzero.
  It also runs the whole `GlyvoxAppTests` target; the runner requires executed,
  passing App cases (`app-tests.json`).
  Every Core test class is listed in `scripts/test-local-e2e.py`, either to run or in
  `EXCLUDED_SUITES`/`EXCLUDED_CASES` with a reason; `test-release.py` names any that is not (AD-333).
  A declared test that did not run and is not excluded fails the run (`verify_all_ran`).
  `python3 scripts/test-local-e2e.py --provider-keys` runs the cloud-provider tests whose keys
  and replies are both made up, from products already built; CI runs it after the first list.
  A suite that reads saved keys, runs Claude Code or Codex, or needs an installed model
  belongs to neither (AD-333).
- Tests: `xcodebuild -project glyvox.xcodeproj -scheme glyvox -configuration Debug -skipPackagePluginValidation -skipMacroValidation test`
  (runs `GlyvoxCoreTests` and `GlyvoxAppTests` inside the app's DerivedData).
  Add `-collect-test-diagnostics never`, as the moon tasks do: a failing run otherwise
  archives the whole system log, about 0.6 GB. `cd Packages/GlyvoxCore && swift test` also
  works but builds a second ~6 GB tree in `Packages/GlyvoxCore/.build`.
- Build: the same command with `build`. Do not pass `-derivedDataPath`: a build tree inside the
  repo duplicates Xcode's and is how the repo grew to 10 GB.
  On the maintainer's Mac, call `xcodebuild` by name, never through `xcrun` or an
  absolute path: the `~/.local/bin` shim (`~/.agents/disk-guard/README.md`) gives
  worktrees a shared `DerivedData/glyvox-pool<N>` tree. A new tree writes 3 to 4.5 GB
  to the SSD; reusing one writes about 1 GB, and an incremental build about 0.1 GB.
  Find built apps with `-showBuildSettings`. iOS simulator tests never run in
  parallel: each parallel worker clones a simulator of about 10 GB.
- Shadow direction: compile `Sources/App/Views/SurfaceShadows.swift` with
  `scripts/verify-native-shadows.swift` using `xcrun swiftc`, then run the result.
  It checks raised, inset and translucent inset directions in both appearances
  through NSHostingView bitmap capture and ImageRenderer, and keeps translucent
  inner shadows inside their shape. `--legacy` reproduces the old outer-shadow failure.
- Sidebar selection: compile `NavigationStyle.swift`, `NeumorphicSurface.swift` and
  `SurfaceShadows.swift` with `scripts/verify-sidebar-selection.swift`, then run it.
  It captures its own window through the compositor and asserts that the well
  passes through intermediate positions, across a group gap, and settles on the row,
  with the icon island absent when the well settles, then on the new row's icon,
  gone from the old one and its shade clipped inside the well.
- Header blur: compile `Sources/App/Views/ProgressiveHeaderBlur.swift` with
  `scripts/verify-progressive-header.swift` using `xcrun swiftc`, then run it.
  Use `--live` for the compositor fixture: 13-point text must remain recognizable
  but visibly softened at the bottom of the header, then blur upward while
  its foreground label stays sharp. Do not judge onset using only broad stripes.
  `--island <png>` captures the fixture's own window through the compositor, which
  needs no Screen Recording access, and asserts the island clip, chrome-free blur
  and sharp content below the header; look at the saved PNG as well.
- Download progress: `python3 scripts/verify-download-progress.py --output <dir>`
  checks live fill interpolation, paused transfers, stage changes and the Reduce
  Motion branch in both appearances, using the production view in a disposable window.
- Accessibility (Debug): `glyvox --e2e-local <disposable-dir> --render-window a11y-audit <out>`
  walks the real AX tree of every page, overlay, onboarding step and the
  meeting transcript editor at Default and Larger text sizes (the Larger pass sets
  the preview settings' text size) and fails on unnamed or symbol-named controls,
  unnamed images, role-less elements, pickers without names and values, and missing
  headings/labels. Expected labels come from the string catalogs, so it runs in
  every shipped language. Renders accept
  `GLYVOX_RENDER_TEXT_SIZE=standard|large|larger`, `GLYVOX_RENDER_CONTRAST=1`,
  `GLYVOX_RENDER_REDUCE_MOTION=1` and `GLYVOX_RENDER_REDUCE_TRANSPARENCY=1`.
  A live VoiceOver walkthrough remains manual.
- Menu (Debug): `glyvox --e2e-local <disposable-dir> --render-window menu <out>`
  verifies the production native menu, provider/profile state, width fitting,
  processing and retained-recording actions; captures light/dark menu windows.
- UI (Debug builds): `glyvox --e2e-local <disposable-dir> --render-window all <dir>` and `--render-hud <png>`,
  then look at the PNGs.
  Every Debug tool needs `--e2e-local <disposable-dir>` and stops with status 64 before any data is
  opened without it (`DebugLaunch`, AD-401); sample data is no substitute. Only
  `GLYVOX_SELFTEST=connections` and `llm` use the person's own data. A new tool or self-test is
  added to `DebugLaunch` and `DebugLaunchTests`. A second container never uses the folder
  `AppContainer.shared` holds. Page pictures show providers that need a key
  (`RenderMode.offersKeyedProviders`; `GLYVOX_RENDER_FILTER=cloud` for the cloud list).
  `glyvox --e2e-local <disposable-dir> --render-window settings-search <dir>`
  exercises Settings search, conditional controls, result scrolling,
  cancellation and idle scroll work in live light/dark fixture windows.
  `transcribe --e2e-recording-ms <0...120000>` replays a supplied file through
  production recording/preparation/stop with a silent recorder. It requires
  isolated local models, no context/preview and disabled insertion. Report its
  stop-to-outcome endpoint after history separately from confirmed delivery;
  it never proves microphone capture or external-editor insertion.
  Views check `RenderMode`, never process arguments or `GLYVOX_RENDER_*` directly.
  `GLYVOX_RENDER_WIDTH` / `GLYVOX_RENDER_HEIGHT` set the window size (use a tall height to
  see lower sections); `GLYVOX_RENDER_EMPTY_HISTORY=1` shows Home's first-run state.
  `GLYVOX_RENDER_PROFILE_ONLY=1` with `--render-window native-ui <out>` checks
  inline name focus, Escape, duplicate names, Return, activation, creation and
  long names. Use `--e2e-local <dir>` with `GLYVOX_E2E_MODEL_ROOT=<dir>/models`.
  `history-vocabulary` with `GLYVOX_RENDER_OFFSCREEN=1` and `GLYVOX_RENDER_SAMPLE_DATA=1` draws
  History with the form that adds a picked word, where AppKit puts it.
  `profiles-by-app` and `home-by-app` render app rules; `home-by-app` takes
  `GLYVOX_RENDER_RULE_SPEECH=<kind>[:model]` for a blocked rule's speech model.
  `permission-guide-<accessibility|microphone>[-granted]` renders the permission
  panel; `GLYVOX_RENDER_GUIDE_SIDE=left|inside` places it on the other side or over
  System Settings. `--e2e-local <dir> --e2e-first-run` launches like a first run in
  isolated data, so guided setup decides which window opens.
  Set `GLYVOX_RENDER_MENU_NO_CAPTURE=1` for menu checks without displaying or
  capturing live menu windows.
  `onboarding-speech-expanded` and `onboarding-shortcut-expanded` show the optional
  controls. `onboarding-permissions-downloading` shows the footer progress.
  `GLYVOX_RENDER_SIDEBAR_COLLAPSED=1` renders the compact icon rail; compare
  it with the expanded sidebar at the same window height.
  `GLYVOX_RENDER_INTERFACE_LANGUAGE=<code>` chooses a next-launch language in the
  isolated store, so Settings shows the Language row's Relaunch state.
  `GLYVOX_RENDER_UNSAVED=1` leaves text that cannot be saved as it is on
  `profiles`, `base-prompt`, `language-notes` or `vocabulary`, with its reason, and an unfinished
  server address or model ID on `models` or `refinement`.
  `GLYVOX_RENDER_SHORT_WORD=1` types a misheard word on `vocabulary` that is
  too short to be replaced, with the sentence that says so.
  `GLYVOX_RENDER_HUD_DISCO=1` with `GLYVOX_RENDER_HUD_DISCO_INTENSITY=<0…1>`
  renders the recording-window previews at that Disco intensity.
  `GLYVOX_RENDER_HUD_IGNORED_PRESS=states|styles` with `--render-hud <png>` draws the recording
  window for a press during processing, `GLYVOX_RENDER_HUD_CANCEL=states|styles` what it says about
  Esc. `GLYVOX_RENDER_CALL_APP=1` renders `meeting-setup` and
  `meeting-recording` as if FaceTime were open.
  `GLYVOX_RENDER_SHORTCUTS=1` shows what Settings says about the shortcuts in
  the isolated settings without registering any.
  `GLYVOX_RENDER_SAMPLE_DATA=1` uses isolated preview records. Verify the
  progressive header blur in a live window; bitmap captures do not reproduce
  compositor backdrop blur. Check the full-height radius ramp, not just opacity.
  `GLYVOX_RENDER_VERIFY_NAVIGATION=1` with `--render-window history <dir>` checks
  bottom-to-top timeline synchronization, including an unchanged first active
  record, and pointer focus dismissal versus editing selection.
  `GLYVOX_RENDER_HISTORY_COUNT=2000` uses an isolated large-history fixture and
  checks pagination, search, native text sizing and scroll work. Combine it with
  navigation verification to assert zero regrouping and bounded card updates
  during scrolling; see `docs/history-performance.md`. Use enough
  history to overflow both columns; it does not modify records.
- Interactive `--preview-profiles` windows must call `startAppearanceUpdates()` so
  Auto, Light and Dark affect the window without starting hotkeys, models or the updater.
- Xcode previews (`#Preview`, Debug only) are for fast iteration, not a substitute for the renders
  above. Build them from `Debug/PreviewData.swift` (throwaway history, settings suite and data
  directory); never from `AppContainer.shared`, which would read the user's real data.
- Pipeline (Debug builds): launch with `--e2e-local <disposable-dir>` and
  `GLYVOX_SELFTEST=<wav>` (or `mic`, `lifecycle`, `window`), optionally
  `GLYVOX_SELFTEST_ASR=<ASRProviderKind raw value>[:model]` (e.g. `senseVoice`, `qwen3:<id>`), and read
  `/usr/bin/log show --predicate 'subsystem == "com.ixchen.glyvox"'`.
  Synthetic key events and screenshots from this shell do not work (no Accessibility /
  Screen Recording); do not rely on them. The user presses the real shortcut.
- Use `/usr/bin/log`, not `log`: zsh has a `log` builtin.
- Microphone capture on macOS uses the recorder's own AUHAL input unit
  (`CaptureUnit`, AD-163), never `AVAudioEngine`: input on, output off and the
  selected device set before the unit initializes. `AVAudioEngine` always opens the
  system default input and re-selects it by itself (`docs/microphones.md`).
  Never open, follow or re-route to the default device; System Default resolves
  to a device once at start. Listen to the capturing device only (alive, rate,
  input channels) on the main queue, recover the same device on a fresh unit
  without clearing captured samples, and set the client format to the device's
  own rate and channels (the unit never converts the rate). The microphone
  self-test must check interruption callbacks, resumed capture on the same
  device and the route, not sample count alone (`docs/microphones.md`).
  A running input is not proof of audio either (AD-160): Core Audio can start
  one that never delivers a buffer. The recorder checks for buffers (`CaptureStallPolicy`;
  limits in `docs/microphones.md`), restarts on a fresh unit keeping captured samples, and
  after two silent restarts in a row reports `AudioRecorderError.noAudio`. A
  recording held 1 s or more that captured no samples says no audio arrived
  instead of ending like a short tap.
  Audio that goes missing after the first buffer is added up (`CaptureGap`, AD-298). From
  1 s in total the notice after delivery says for how long, in one notice with a stop at
  the limit; such a dictation is never sent and never replaces selected text.
  A restart opens the same microphone again, never what System Default means by then, and works
  out the first-buffer limit from the new unit's format (AD-334). The recorder reaches Core Audio,
  its timers and the clock only through `CaptureSurroundings`; tests never open an input. A change to
  `AudioRecorder`, `CaptureStallPolicy`, `CaptureGap` or `MeetingCaptureSession` runs
  `MicrophoneSequenceTests` and `MeetingMicrophoneSequenceTests` with `GLYVOX_LONG_TESTS=1`; keep the
  shortest sequence of each fault as a fixed test.
- Mute other sounds while dictating (AD-457, `docs/microphones.md`) is off by default and goes only
  through `MutingRecorder` and `OutputMuter`. Only `OutputHardware.swift` may mute an output, and nothing
  ever changes a volume. An output is written down before it is muted, and what Glyvox did not mute is
  never unmuted. Recording never waits for an output. Tests, renders and fixtures use
  `OutputSystem.inert` or outputs in memory. A change to `OutputMuting.swift` or `OutputHardware.swift`
  runs `OutputMutingTests` with `GLYVOX_LONG_TESTS=1`.
- Source builds sign ad-hoc through `Config/Signing.xcconfig` unless the git-ignored
  `Config/Local.xcconfig` names a team (`Config/Local.xcconfig.example`).
  `scripts/generate-project.py` creates it for the pinned team when that certificate
  is installed; keep running it in new worktrees so Debug builds keep a stable
  identity and Accessibility grants. Never put a team in `project.yml`. Release
  builds pass the pinned identity, team and Hardened Runtime from
  `scripts/release-signing.json` on the command line and never read the local file.
  `GLYVOX_LOCAL_SIGNING=ad-hoc` reproduces a contributor build;
  `python3 scripts/verify-adhoc-launch.py` builds one in a disposable clone and
  launches it (CI runs it with `--app` on its ad-hoc build).
- MLX (Qwen3-ASR, Cohere) only works in Xcode-built products; `swift build` has no Metal library.
- sherpa-onnx (FireRedASR2, SenseVoice) is linked through `Packages/SherpaOnnxKit`, whose
  `Vendor/` xcframeworks are generated by `scripts/make-sherpa-xcframeworks.sh` (run once after
  clone; git-ignored). Preparation verifies committed native input hashes before
  unpacking and records the derived tree. Release export must verify the input
  identities, recipe and every generated file with `scripts/native_inputs.py`.
  Never generate a trusted manifest from an unverified Vendor tree.
  Speech and speaker models download only from an immutable Hub revision with every
  file's size and SHA-256 (`local-*.json`, `PinnedModelArtifacts.swift`, and Orukeet's
  archive in `SherpaTranscriber.Model.source`), never from a Hub branch. A k2-fsa GitHub
  release archive is only a backup, since upstream replaces those in place (AD-234):
  SenseVoice, SenseVoice Cantonese, FireRedASR2 and Haas-ja try theirs
  (`fallbackArchive`, same size and SHA-256 checks) when Hugging Face cannot be reached,
  times out or fails with a server error, never after a cancellation, a full disk or a
  failed check. When a model's only source is unreachable, setup and Models offer SenseVoice if
  it recognizes the speech language (`ModelDownloadAlternative`, AD-252). Only the person's
  press switches, and that download starts at the release archive. Never use a third-party mirror. A file that does not match its pin never
  offers a retry (`DownloadError.retryCanHelp`).
  Do not depend on the upstream sherpa-onnx package directly: its static
  `.framework` bundles get embedded by Xcode and break code signing. `SherpaTranscriber` calls
  the C API directly; do not re-add the 2,300-line upstream Swift wrapper.
  Keep the `GlyvoxCore` product dynamic and explicitly embedded in `project.yml` so its
  engines stay out of Xcode's preview JIT linker. Linking them there causes duplicate Sherpa symbols
  and can exceed the preview launch deadline. Use normal Canvas execution; legacy previews
  can drop the installed Metal toolchain from dependency builds on Xcode 27.
- speech-swift has no releases and is pinned to a revision in `Packages/GlyvoxCore/Package.swift`.
  Move the pin deliberately and re-run the Qwen3 and Cohere self-tests.
- Speech engines kept on purpose: Parakeet TDT 0.6B v3 INT8, Qwen3-ASR 1.7B/0.6B, FireRedASR2-AED, Cohere Transcribe 2B,
  Haas-ja v1.0 (Japanese), SenseVoice-small (original) and SenseVoice Cantonese (retired), Whisper Large v3, standard and compressed Turbo, Apple SpeechAnalyzer. Cloud APIs are Soniox v6 and v5, Groq Turbo,
  ElevenLabs Scribe v3 and v2, OpenAI GPT-Transcribe, Deepgram Nova-3, AssemblyAI-STT-3.7 and
  Universal-3.5 Pro (Universal-3.6 Pro preview, `universal-3-6-pro-preview`, only where it is in use),
  Cartesia Ink-Whisper, Speechmatics Enhanced, xAI Grok Voice Transcribe 2.0,
  Mistral Voxtral Mini Transcribe 3 (preview) and Voxtral Mini Transcribe,
  Gemini Transcribe 1 and Gemini 3.5 Transcribe, plus OpenRouter
  (see `docs/transcription-apis.md`). Each direct provider uses its native speech API.
  Models asks OpenRouter for its list only while it is chosen or in use
  (`OpenRouterSpeechCatalog.isNeeded`).
  Cartesia file transcription requires an explicit language. AssemblyAI requests
  include only the selected batch model; never send the 3.6 streaming ID to the
  batch endpoint or silently replace it with 3.5 Pro. AssemblyAI-STT-3.7 has its own
  fields: `language_detection` alone for Auto, otherwise `language_codes` with the language and
  English. It charges for vocabulary, so `keyterms_prompt` is left out without terms or with
  Vocabulary in speech recognition off (AD-344). Batch jobs/files are
  deleted on success, failure and cancellation when reachable; never send Gemini
  speech through a chat prompt or enable its smart mode as implicit refinement.
  Glyvox only announces a cloud model's retirement (AD-269); it never blocks or hides the model
  or picks another. `SpeechModelRetirement.all` and, for refinement, `RefinementModelRetirement.all`
  (AD-342) alone hold the dates: check them against their sources before each release. A new default never changes an earlier saved choice.
  OpenRouter's own dates (`OpenRouterDates`), for speech and refinement models, never come from those
  tables or enter them; for a speech model, a day it states replaces the maker's (AD-391). OpenRouter is
  asked without a key, at most once a day per model and only after a dictation it transcribed or refined
  was delivered; a date in the speech catalogue that Models and setup read anyway counts as an answer. The
  text says only that it may remove the model, and nothing once that day is over; from then on a speech
  request that finds no model says that it may have been retired.
  A model its provider replaces by itself is explained only in Models and `glyvox doctor`,
  never on Home; Glyvox accepts the announced replacement (AD-283). `RefinementModelRetirement` takes
  Google's replacements from `GeminiModelID.routed`; update both together. Home mentions a refinement
  model only while the chosen profile or an app rule refines.
  Only AssemblyAI reports, and so records, the model that answered.
  Core ML speech choices use `CoreMLSpeechModelCatalog` / `FluidAudioTranscriber`
  and FluidAudio's explicit `AsrModels.loadLocal` only; SDK auto-download/recovery is
  forbidden. FluidAudio is built with `traits: []` (AD-175): never enable its TTS trait,
  which bundles pronunciation data made with GPL-3.0-or-later eSpeak NG. Redux uses the upstream CPU/GPU encoder path to avoid its lengthy
  first ANE compile. Every component is pinned and verified. Decode windows are at most
  15 seconds, with exact variant/precision, European/English/Japanese language rules
  and session-owned model retention through unload/cancel. Orukeet reuses the verified
  sherpa-onnx transducer path. Distil-Whisper is English only (including Auto), uses
  `distil-whisper_` directories and shares the v3 tokenizer and native word timing.
  GGUF local choices are bundled in `local-gguf-models.json` and routed through
  `GGUFModelCatalog` / `GGUFTranscriber` with the pinned transcribe.cpp XCFramework.
  Show runtime/quantization in local rows and provider/runtime in profile choices
  so same-family variants stay distinguishable. Each artifact uses an immutable Hub
  revision, byte size and SHA-256. Verify both
  cached and new bytes before installation; failed or cancelled downloads keep the
  incomplete marker. Never copy a competitor's benchmark score into app ratings.
  `BundledModelCatalog` reviews every GGUF and Core ML catalogue entry (safe IDs and
  paths, owner/repo, 40-hex revision, positive sizes, SHA-256, languages, a buildable
  URL). A missing or invalid bundled catalogue, or one failing entry, makes that
  catalogue unavailable with a reinstall message in downloads, the recording check
  and Home's Speech row instead of crashing; nothing from it is downloaded and other
  engines keep working.
  Decode on a worker with one native compute operation per loaded model; retain the
  model until sessions end, signal cancellation through the abort callback and reject
  aborted prefixes. Engine messages go to the
  log only. Native diarization is off; Transcribe owns SpeakerKit
  and reports segment timing for GGUF models. Auto requires the exact model's language
  policy, including explicit source language for Canary, Cohere and Granite.
  Whisper choices are defined by `WhisperModelVariant`; keep Models, Profiles, language
  validation and Transcribe aligned. Retain existing model selections and exact engine IDs.
  Whisper decodes sequential windows of at most 25 seconds, disables the SDK's
  one-second tail clipping, and preserves cancellation/errors across every chunk.
  Check both sub-second speech and final words beyond 30 seconds after changes.
  Both synchronous and async audio chunk decoders check cancellation before and
  after each chunk, so cancelled recordings never continue into later windows.
  Apple Speech cancellation must cancel its result collector and explicitly finish
  the analyzer, so cancelled inference releases the engine lease without waiting
  for final results from a stopped input sequence.

## Production gate evidence

Release preparation runs `scripts/test-prompt-gate.py` and `scripts/verify-prompt.py`
against the committed export before packaging. It also runs
`test-acknowledgements.py` and `acknowledgements.py check` against the release's
SourcePackages. Keep `eval/results/prompt-validation.json`
bound to the current prompt assembly and all four evaluation datasets; no per-case
regressions are accepted, and every context-correction run must pass. Rebuild the CLI before collecting fresh three-run reports.
Artifact signing checks require Hardened Runtime as well as the pinned identity.
Releases from 0.28.1 are signed with the pinned Developer ID and notarized by Apple
(AD-004, `docs/updates.md` Signing and notarization): `scripts/notarization.py`
signs every nested program deepest first with a secure timestamp, then
`package-update.py` notarizes and staples the app and, before the Sparkle feed and
SHA-256 are made, the DMG. `scripts/verify-public-distribution.py` must pass on the
final app and DMG. Debug builds and fixtures keep the Apple Development certificate
of `scripts/development-signing.json`, which belongs to another team; it never signs
a release. From 0.29.0 the release team is `6U3BKTAQKF`. Its identity lives in a
dedicated keychain that `release_signing.release_keychain` adds to the search list
only while a release script runs (`~/.config/glyvox/signing.json`), and the notary
login stays in `~/.config/glyvox/notary.json` on the release Mac; never commit, print
or log either. Do not change the pinned identity again without the explicit migration review.

## Command line and agent skill

AD-211; `docs/cli.md` is the contract. The `glyvox` command (`Sources/CLI`, bundled
in `Contents/Helpers`) is a thin client of the running app over a private Unix
socket. It covers what the app can do, so a new setting or user-facing feature adds
its command, setting key and skill text in the same change, or a reason in
`SettingsCatalog.excluded` or `docs/cli.md`; tests fail when the catalogs, handlers,
generated references and stored properties disagree.
- `Packages/GlyvoxControl` (Foundation only, never `GlyvoxCore`) holds the one
  `CommandCatalog`, the protocol and the installers. `Sources/App/Control` answers
  through the app's own stores and pipelines; a handler never writes a file or
  preference behind a store. There is no MCP server and no network port.
- Both switches in Settings > Command line and AI agents are off by default and only
  a person changes them. Commands never trigger a system prompt: check permissions
  with non-prompting calls before any API that could ask, and return `setup_required`.
  Never return a saved key, and never log keys, text or transcripts.
- Deleting needs `--yes`; whole-scope cleanup and Reset end in the app's own
  confirmation. A command transcription never inserts, sends or runs a script.
- `TranscriptionQueue` runs one file at a time, survives quitting and yields to
  dictation at a checkpoint. A Text only section that an online service already has in full is
  finished first (`SpeechUploads`, AD-423), and one whose service failed is never sent again by
  itself. Window transcription starts `container.media` directly
  and the queue yields by itself. Never offer Resume for a transcript the queue owns
  (`queueOwns`): that check keeps two runners off one document. `--profile` never changes the active profile. Timed
  output (timestamps, speakers, srt, vtt) uses no refinement.
- A failure that the next files would meet as well holds the queue instead of failing them (AD-431).
  `TranscriptionHold.cause` alone decides it, and `Scope` keeps files with another service, key or
  model going. Only a failure that certainly cost nothing is tried again by itself: audio a service
  may charge for fails, and `charged` ends only with a whole file. Without a network nothing is
  counted. A new error of a service gets its cause there, and `SpeechUploads` learns whether it may
  have cost. JSON says why in `waiting`; a command ends with `setup_required` or `busy`, never hangs.
- JSON field names, error codes and exit codes are public: add, never rename or
  remove, inside schema 1.
- An error says what the command already did (AD-359). `ControlError.mayHaveRun` marks a
  request that reached the app; an error of a waiting command names its job; a deletion goes
  through `DeletionProgress`. `next` never opens the microphone, never carries `--yes` and
  never leads to a second transcription of a finished job. A delivery that may have happened
  in part says so (`scriptMayHaveRun`, `fileMayHaveText`), and `issue` carries the reason
  History keeps.
- The router refuses commands during a cleanup, but only when they begin. A command that waited for
  anything calls `checkDataIsOpen` right before it saves or starts work, or it would bring back what Reset
  deletes (AD-483).
- A count that cannot be read is null with a `notice`, never zero. A command that changes a
  transcript calls `checkIdle`, which answers `busy` while a person has unsaved changes to it;
  one that only shows another page runs (AD-363).
- `DictationPipeline.transcribeWork` names what a dictation waits for in Transcribe (AD-365).
  A new kind of work gets its own case, message and `activity` value, documented in
  `docs/cli.md`; never let it borrow another's reason. A count names what it counts:
  `CleanupPreview` keeps dictations and transcripts apart.
- Everything a connection sends goes through `ControlWriter` (AD-453): reporting progress never
  waits for the tool. Removing audio also empties `Control/Staging`, which can hold copies of
  recordings (AD-452). Text for people passes `HumanOutput.printable` on a terminal; files, pipes
  and JSON stay exact (AD-454). A custom speech server uses `asr.custom`, never the key of a
  provider (AD-451).
- `skills/glyvox` is the public skill, bundled in the app. Write `SKILL.md`,
  `output.md` and `recipes.md` by hand; generate `commands.md` and `settings.md` with
  `scripts/generate-cli-reference.py`. `.agents/skills` holds maintainer skills only.

## Dictation automation

App Intents control the existing pipeline in the background. Start must await
actual capture, with cancellation and a bounded startup wait. Reject commands
after approved shutdown. Never activate the app on successful automation.
Snapshot the output destination, script path and insertion method when recording
starts; keep that snapshot through speech recovery. Scripts receive only the
final text after conversion and dictionary processing, as literal UTF-8 stdin
through `CLIProcess`, without shell interpolation. Bound pipes and execution.
Never retry uncertain delivery or fall back to pasting. Quitting ends a running script and what
it started (`ScriptDelivery.stopForQuit`); what a finished script leaves running is never touched. Keep final text and
accurate delivery status in history. Review-only transcription and disabled
insertion must never execute scripts. Stop and Cancel return a result and never fail for
having nothing to do; Cancel stops a pending Return as Esc does (AD-360). A start is refused
during the release grace. One that times out while its model loads leaves the load running
(`continuedModelLoads`), never opens the microphone and says so. `scriptMayHaveRun` is false
only when the script certainly never started. See `docs/automation.md`.

## Send after pasting, profile destinations and shortcuts

AD-104 (`docs/automation.md`). Every part is off or unset by default and never
part of first-run setup or practice (`AppSettings.effectiveProfile` clears a
profile's output and send). Settings, profile output and the request are captured
at recording start (`RecordingSnapshot.request`, `.speed`, `OutputSnapshot`).
- Return is pressed once, only after a paste the original field confirmed and
  while focus is still there (`TextInserter.pressReturn`, no modifier flags,
  never retried). Shift pressed while recording toggles a lock (`sendLocked`,
  polled modifier flags) unless the shortcut uses Shift; `sendDecision` is the only
  place the rules live. A profile's `sendsAutomatically` sends only in apps on
  `SpeedMetricsSnapshot.aiDestinationPrefixes`, or in one whose own rule, never a
  family's, chooses that profile (AD-360). `neverSendsAutomatically` (browsers, email,
  work chat, personal messaging) wins over a rule; a web app needs its own rule. Add a
  bundle ID only with a source, and its copy in `eval/speed/speedlib.py`. An app without
  a send is explained once per launch; known browsers, email and chat apps never are. Email
  never sends, nor does a paste into Google's editors or a caretless web area
  (`InsertionResult.allowsReturn`); editors and terminals that cannot confirm send only with a Shift lock and
  `sendsWhenUnconfirmed`, an xterm.js terminal once its paste's receiver window ends;
  retries, edits, practice and a recording stopped at its limit never send. The cancel
  window counts from the release and overlaps processing (1 s Shift, 0.5 s
  automatic); one press of Esc, or Cancel Dictation in the menu, during it keeps the paste and sends
  nothing.
  A send can be cancelled until Return is pressed: `pressReturn` asks `isWithdrawn` last,
  and `isSendPending` ends in the same step as the key. Never put an `await` between them.
- Optional Review before pasting (AD-190) opens only when `ReviewMarks` finds
  something to check in a cursor dictation (`HighRiskFlags`, words the speech
  model was unsure of, speech-guard corrections; amounts compared through `SpokenNumbers`,
  never punctuation, case, spacing, fillers, Vocabulary replacements or ordinary
  rewording, nor a name refinement takes from Vocabulary or `<recent_terms>`, and
  removed words only when they held a number, negation or name);
  otherwise it pastes as before. The panel lists at most 20 places, each with two
  lines of context and its answers: Now or Original (1 and 2), an editable field
  for doubtful words, a clip played only on request from the current recording.
  Return pastes, Escape keeps the draft (skipping delivery). Pasting never posts
  Return or switches to a newly focused destination. `ReviewMarks.fillers` holds
  every filler `PromptBuilder.languageNotes` removes; change them together.
- `HighRiskFlags` (version 0, no engine confidence) flags numbers and negations
  refinement changed, names it introduced, code-like words not in Vocabulary
  (`identifiersHoldSend`) and speech-guard corrections. Flags and review compare amounts only through
  `SpokenNumbers.match` (AD-388), by meaning: 百分之五十 is 50%, 三點半 is 3:30. `RefinementFidelity`
  uses it just for an answer whose language nothing but numbers and signs can show (AD-387). In a
  sentence `CheckedRefinement` puts a changed number or day back as it was said (AD-473): after the
  fidelity check, before the Chinese script and Vocabulary, and under `keepsLength` only. A said one
  must be gone and an unsaid one stand in its very place. In doubt leave it to the flags: a wrong
  number put back is worse than one marked. An answer refused only for unsaid words, such as an
  example's "at four" for "at three", is checked again after that and must keep 80 percent of the
  speech. When a number is still wrong afterwards, other than one inside a Vocabulary term or a recent
  name, the raw transcript is used. Every dictation answer goes through it, never through
  `RefinementFidelity.check` alone. Give an amount a reading only where the
  words can mean nothing else; what cannot be read only equals itself. A percentage is no plain number, and a lost
  digit, a swapped month and day and the other half of the day always mark. A new language needs its
  words checked against every nearby number, not only the right one.
  A small spelled numeral that goes or comes is no change, one that stands where another stood is
  (AD-398, `takesPlace`): never add a list of measure words for it. K, M and B, 幾 and 多, the weekday
  and lengths of time count too. Each reading in `SpokenNumbersTests` has a wrong number beside it
  that looks right; add both. AD-398 lists what is left out on purpose.
  Units count too (AD-403): two amounts differ by unit only where both texts name one and none of its
  meanings fits; one that is missing, unknown or ambiguous changes nothing. What a person sees holds the
  whole unit: a place to check whose unit changed, so that Original brings back both, and the HUD's snippet
  (`SpokenNumbers.Amount.place`). `SpokenUnits` is a closed list:
  never add words that count things (個, 件, 張). Unit words are read in Chinese, English, Japanese and
  Korean, elsewhere mostly symbols; add a reading in every language that has it. AD-403 lists the accepted
  misses and false stops: never tune the rules for them alone.
  Calculate with integers read from text only through the overflow-reporting operations or `Decimal`: an
  overflow ends the app before the words are pasted.
  What a speaker took back is judged only by `SpokenCorrections` (AD-427), for flags and review alike:
  星期四不對是星期五 written as 星期四，不是星期五 has as many negations and says the opposite. It holds
  a send where the text negates what was settled on, keeps only what was taken back, leaves both open
  (大阪か神戸, "John or Jane") or swaps the two (AD-476). Coming back to the first leaves nothing open. Compare
  Japanese words without converting their script: 大阪 alone becomes 大坂. It lets one through
  only where the rest of the text is what was said, apart from fillers, marks and case. In doubt keep
  holding: never let a correction through for the words beside it alone. GB or PM beside the same amount is
  no new name only where that unit, or that half of the day, was said (`isSaidUnit`, AD-426).
  Days relative to today are read only by `SpokenDays` (AD-432), for flags, review and `SpokenCorrections`
  alike. Mark one only where it is gone and another of the same unit came, never where it is left out. A day
  is no amount in `SpokenNumbers.match`, or `RefinementFidelity` would discard the answer. Characters that may
  belong to other words (`otherWords`: 以前天天, 說明天氣) never prove a change; check a new word against them
  in its language. Keep one pattern per script: a single one for all takes twenty times as long.
  It reads the halves and parts of a day too (AD-437), but where an hour stands beside one, the hour
  decides.
  With review off, holding flags keep the
  text pasted and unsent; the HUD lists at most three snippets
  (`FlagHandling.showAndWait`) or only says it was not sent. Ordinary cleanup
  never flags. History stores `flags` (JSON), `sendRequest` and `submitted`
  (migration `v9-speed`); edits and practice store no flags.
- A profile's `output` overrides Output and automation: Insert at Cursor, Copy
  Only or Add to File (`FileAppendDelivery`: `{date}`, `{time}`, `{app}` only,
  coordinated writes, one line per dictation; a missing folder blocks recording
  before capture). History stores `copy` and `file`; both count as delivered
  when they succeed. `FileAppendDelivery` waits at most 10 seconds, or until Glyvox quits:
  `busy` means that nothing was or will be written, `uncertain` that writing began (AD-360).
  A failed write takes back only its own bytes. A script's own exit decides its result
  (`outputGrace`); what it leaves running keeps a stderr it can write to, since a closed pipe
  would end it. Claude Code and Codex are read to the end.
- At most two profile shortcuts and one Edit shortcut (`HotkeyService.applyExtras`,
  one Carbon or event-tap channel each; duplicates are refused). A profile
  shortcut replaces app rules and the captured-destination follow. The Edit
  shortcut needs refinement, refuses to open the microphone without a selection or
  with one too long to refine, edits with Clean's instructions when the profile skips
  refinement, replaces the selection at the cursor and never sends or flags.
- `SpeedMetricsStore` keeps `speed-metrics.json` beside History: accepted and
  ignored presses, capture timing by input transport and cursor delivery outcomes
  per destination bundle ID, undelivered ones by `InsertionFailure`. Counts only, never sent; History cleanup and Reset
  remove it. `scripts/speed-metrics.py` and `eval/speed/` read copies only.

## Live transcription preview

Settings > Live preview chooses a Preview source (`LivePreviewSource`): Apple
Speech (the default) or Selected speech model. AD-123 (the 2026-10-28 decision):
live text that is expected to equal the recording model's own output becomes the
transcript that refinement, the dictionary and delivery receive; any other live
text is display only and the recording is transcribed again after release. A
session that matches conforms to `LiveTranscriptSession` with
`reusesForTranscript`; release hands it to processing (`takeLiveTranscript`), and
`finishTranscript(capture:)` returns the transcript for the whole capture or nil
(failed, cancelled, missed audio, other model), when `transcribe` runs the normal
final path on the full capture. Kept-audio retries always use the final path.
Matching sessions: local Parakeet, SenseVoice, Orukeet and Haas-ja with the model source
(`ModelPreviewFinals`: committed windows decode through
`EngineFactory.transcribeLiveSegment`, the final path without its output guards, at preview priority,
only once the uncommitted audio exceeds a full `SherpaTranscriber.chunkSeconds`
window plus `AudioChunker.minimumTailSeconds`, cutting where `AudioChunker.split`
cuts, so segments equal the final path's; the windows after the last commit are decoded
at release; such sessions never drop audio); Apple Speech when it is the recording's
model, with either source in that model's own locale
(`SpeechPreview.startTranscript`: final transcription's `.transcription` options
plus volatile reporting, never `fastResults`; the capture supplies audio still in
flight and the analyzer finalizes through the end); and cloud providers whose
real-time model is the batch model with the same options
(Soniox only between the same versions: v6 with v6, v5 with v5;
`StreamingSpeechProvider.matchesBatchModel`). Apple Speech preview with another
recording model stays display only, analyzing on macOS 26+ in its own language
(independent of the selected final ASR provider; Models shows its language section
only while it is the source) with `.progressiveTranscription`. Install assets
explicitly in Models through `ModelDownloadStore`; preview never downloads. Bound
display-only audio queues and displayed text, replace provisional phrases, and
cancel without waiting before final ASR. Reject callbacks from old sessions.
Preview errors are nonfatal; display-only text never reaches history, refinement,
clipboard or scripts.
A local model's `finishTranscript` cuts the whole capture again, joins all windows once, and gives nil
when a committed window holds other samples than the capture or when the joined text would be decoded
again (`LocalASROutputGuard.decodesAgain`): then the whole recording is transcribed (AD-421). A window
being decoded at release is waited for and used. Whatever `AudioRecorder` adds to a recording that goes
on also goes to `samplesHandler`.
Cloud live text (`CloudLiveTranscriptSession`, `CloudStreaming`): with the model
source, a cloud model with a real-time adapter streams the recording to its
provider over a WebSocket on `ProviderTransport`'s ephemeral session (keys only in
headers or subprotocols, a short-lived token where a provider takes one in the URL;
`EngineFactory.cloudLiveTranscript` reads the key once, never interactively). Audio
is buffered until the connection opens; at release the rest of the capture and the
provider's end frames are sent and `CloudLiveTranscript.finishSeconds` (10 s),
plus time for audio not sent yet up to 30 s in all, bounds the wait for its final words. Matching adapters' final text is the transcript;
display-only adapters are cancelled at release and the batch request runs, so the
provider bills both, as Settings says. A session is closed only through
`CloudLiveTranscriptSession.shutDown`, which sends the provider's `stopFrames` once, in the background
(AD-411). For a new adapter, check in the provider's documentation whether closing the connection ends
the session and its billing. Settings names what live text costs: audio
streams to the provider while recording, including recordings that are then
cancelled. Groq, OpenRouter and custom endpoints have no live text. Adapters are
data in `ASR/Streaming/` with fake-socket tests; never reach a provider in tests.
Transcribe's live transcript stays on-device. Selected speech model with Whisper,
Qwen3-ASR, Cohere, FireRedASR2, GGUF or Core ML models opens no live-text window:
the HUD shows a one-line notice naming the
model without its runtime (`ModelSpeechPreview.recordingNotice`, no icon, shown
1.2 s by `HUDPreviewNotice`) above the capsule while recording continues, once per
profile and speech model until a recording previews or either changes, and Settings shows the active profile's
model with its readiness or reason and Open Models, reading installed state from
`SetupFacts`, and whether live text becomes the transcript or, for cloud
display-only adapters, is billed twice. The live-text window (`LivePreviewCard`) sits above the capsule and
follows `AppSettings.liveText` (`LiveTextOptions`, AD-108): Live text style (Glass,
the default 280-point translucent smoked glass of `HUDGlass`; Solid; light Frost;
a 420-point centered Subtitle bar; Text Only), Lines (1–4, default 2) and Live text
size (Small, Medium 12.5 pt default, Large), set in Settings > Live preview with
specimen tiles on a flat mid-gray backdrop. Reduce Transparency makes the
translucent styles opaque. It stays one line tall until text wraps, then shows the
newest lines with an older one fading under its top edge; one line keeps only the
newest words. Several lines lay out the whole text and show its bottom, so each new
line pushes the earlier ones up; never cap them with a line limit, which pins the
oldest lines and truncates the newest (AD-110). It never becomes a fixed-size box.
Text animation (`LiveTextOptions.reveal`: Fade default, Rise, Focus, Pop,
Typewriter, Wave, Glow, None) animates only newly arrived letters:
`LiveTextRevealTimeline` aligns each update with the last (grown, rewritten tail or
dropped head) and stamps only changed text, and `LiveTextRevealRenderer` draws each
letter's frame; its timeline stops once every letter settles. Reduce Motion turns
Rise, Pop and Wave into Fade; renders set `liveTextStill`. Settings shows a looping
specimen tile per effect that rests on the whole sentence in renders, inactive
windows and Reduce Motion. Dictation preview never loads, downloads or queues: it skips its tick while
any lease operation runs or waits, never rebuilds a recognizer, and every other
lease operation (load, final inference, media, unload) cancels it. Keep one decode
in flight, at least 1 s (or twice the last decode) between decodes, a 10 s window
committed at its quietest frame (display only), a 20 s buffer and 500 displayed characters
(1,500 in meetings); a decode slower than 3 s stops the preview with a message.
Shortcut release quiesces display-only local preview inside the existing 0.35 s
release grace, so final ASR runs once on the full capture; a matching session keeps
decoding through the grace instead. Transcribe recordings follow the same setting with a display-only
Live transcript row (six lines, no animation) fed by `MeetingPreviewMixer`; with
the model source, starting a recording prepares the installed model but never
downloads it, and the saved transcript still comes from Transcribe.

## Saved recording history

Audio retention is opt-in and independent of text history. `HistoryStore` owns
private UUID WAV sidecars and their SQLite references, including deletion,
retention and orphan cleanup. Audio assets have an independent lifetime: deleting
text must not orphan or remove retained recordings. Keep asset metadata free of
transcripts and app context, and clear links when audio is deleted. Recording
queries filter before pagination and count missing files in continuation offsets.
Only opening a recording for export takes the deletion writer lease (`openForExport`); the copy
reads the open file, can be stopped, and leaves the whole file or none (AD-406). Exported copies are
user-owned. Every copy, also one for a command, goes through `AudioExports`, so quitting names and
stops it, and removing audio or Reset is refused while one runs.
See `docs/recording-storage.md`. Preserve audio in pending-save recovery. Run full audio
cleanup at launch, hourly and after retention changes, never after each save; it
reloads audio views only when it changed something. Word totals sum the stored
`dictation.wordCount` (nullable; uncounted rows are counted from their text and
backfilled on open). `approximateWordCount`, also the refinement threshold, counts
Chinese and Japanese characters, Korean and alphabetic words by spaces, and Thai,
Lao, Khmer and Myanmar by dictionary word breaks. Playback has one owner
and stops when recording, deleting, leaving History or cleaning up audio. History
uses All/Recordings filters over one timeline; audio-only cards contain no deleted
transcript. Play/pause and seek share one transport, and only the selected progress
view observes its clock. Keep drag seeking fine enough for subsecond recordings;
keyboard seeking uses five-second steps. Verify using a silent injected transport,
never system playback. Save Audio uses NSSavePanel and preserves source bytes;
Show in Finder selects the managed file. Recording-only deletion preserves text.
A delete confirmation says that something is kept only after looking, at the moment of deleting;
when there is nothing, it does not mention it (AD-357).
Every search compares words through Core's `TextSearch` (AD-395): case, accents and width make no
difference and every other character, `%` and `_` included, stands for itself. In SQL use
`textMatches`, never `LIKE` on what a person typed. After a change to it, run
`HistoryMaintenanceBenchmarkTests.testSearchWithLargeHistory` (`docs/history-performance.md`).
Settings exposes four independent cleanup scopes through the shared
`DataCleanupCoordinator`. Preview errors retry the preview and must still reach
confirmation; only an already confirmed interrupted cleanup can resume directly.
`AppContainer.setUpTranscription` alone makes `media`, `mediaQueue` and `meeting`, once, when History
opens, at launch or later (AD-345). Work the app begins by itself goes in `startHistoryWork`, which
waits while a cleanup is counted, asked about or running. A deletion that finds History open without
them fails; never skip it with `media?`.
A blocked data-directory copy shows Data Unavailable and can quit without an
unfinished-history warning for a database it never opened. Recovery and completed
reset sheets must permit AppKit termination; only actively running cleanup blocks
it. Verify with `python3 scripts/verify-data-cleanup-quit.py`, including `--legacy`
for the silent negative check.
Keep new work fenced while its durable journal is pending. Strip deleted content
from pending saves/recovery so retries cannot resurrect it. Require the app-data
lease and reject running sibling copies before deleting shared data. One app copy
holds an exclusive lifetime data lease; cleanup/reset never downgrades it. A
blocked copy cannot read or repair shared JSON or start work. Cleanup
clears remote media jobs before journaling or deleting their IDs. A failed preparation
preserves documents and IDs, and a retry never repeats a completed destructive phase.
Reset closes writers before removing app-owned files, removes every Keychain account
of the app's services (provider keys and receipts left by licensed versions before
0.26.0) without reading values, and targets only the current app's TCC
identity. Never promise to remove old path-based Accessibility entries. Tests use
disposable roots and fake credentials/permission steps. See `docs/data-cleanup.md`. A cleanup begins only once its record is on disk, and
can always be ended: Retry, or Stop Cleanup, which keeps what is not removed yet (AD-331). After
Reset, finished or stopped, `needsReopening` refuses all work. Everything Reset changes outside
the data folder goes through `ResetActions`; tests pass stand-ins. Reset looks whether what it
deleted is gone (AD-346): settings only through `PreferenceReset`, which asks macOS and the file,
clears once more and otherwise fails with Retry. macOS writes that file up to ten seconds late;
meanwhile only new names that begin with `NSWindow Frame` are not leftovers. A mark that must
survive goes in `AppResetAdapters.resetMarks`. Never log a setting's name or value. A change to `DataCleanup.swift`
or `AppDataCleanup.swift` runs `CleanupSequenceTests` with `GLYVOX_LONG_TESTS=1`; keep the shortest
sequence of each fault as a fixed test.
Retranscription uses a review-only pipeline policy, including explicit retries;
it never inserts, runs delivery scripts, replaces the original entry or adds to
history/statistics. Only the user's Copy action changes the clipboard.

## Upgrades

Saved data survives every upgrade (AD-318, `docs/upgrades.md`). A released database
migration is never edited; a new one adds the rows of that version to
`UpgradePathTests.history`. Conversions save first and set their flag last. Stores write
back fields they do not know (`NewerFields`), and an unreadable setting never deletes
anything. A changed default that people rely on is written down once before it changes.

Nothing the app does by itself deletes or replaces data it cannot account for (AD-319).
A profiles or vocabulary file that cannot be read is never written over (AD-358): `unreadableOriginal`
offers Reload, which asks before it replaces changes made meanwhile, and only `hasUnsavedChanges`
counts as unsaved. `fileExists` also says no for a folder that cannot be entered: before saving over,
skipping or reporting something as removed, ask `UnreadableFile.isMissing`. A list that was not read
is never replaced and is read again before its next use.
Audio expires only under a saved choice: automatic cleanup takes its cutoff from
`AppSettings.savedAudioCutoff()`, and a retention control asks through `asksBeforeChoosing`.
`HistoryStore.pruneAudio` keeps links while the Recordings folder is missing and keeps files no
asset names unless they carry the mark of an interrupted save (`HistoryStore.unsavedMark`): every
writer publishes through `publishAudio` and clears the mark after the commit. The transcription queue sets a damaged list aside under a new
name and writes back jobs it does not know. A new automatic cleanup states what proves a file is
disposable and what happens when that proof is missing, empty or from a wrong clock.
A saved transcript this version cannot read hides no other and never blocks a cleanup for good:
only its provider IDs are read, a provider's refusal stops the cleanup so it can be retried, and
when the IDs cannot be read the cleanup goes on and says that Soniox may keep the audio.
The queue removes nothing before its saved list says that the file is finished, and a provider's
copy goes before the only transcript that names it (AD-322). `TranscribeSequenceTests` runs random
orders of recording, transcription, queue, cleanup and restart steps: a change to `MeetingController`,
`MediaJobRunner` or `TranscriptionQueue` runs it with `GLYVOX_LONG_TESTS=1`; keep the shortest
sequence of each fault as a fixed test.

`ProfileSequenceTests` runs random orders of typing, saving, commands, quitting, disk faults,
cleanup and restarts through the real stores (AD-326). A change to `ProfileStore`,
`DictionaryStore`, `EditingDrafts`, the editors or their command handlers runs it with
`GLYVOX_LONG_TESTS=1`; keep the shortest sequence of each fault as a fixed test. What is typed and
not saved lives in `Navigation.drafts`, never in a page's `@State`, since a page can go away at any
time. An editor writes back only what was typed in, says when the saved text changed meanwhile, and
keeps a refused name or word in its field with the reason. `persistenceError` means that what is
shown is not on disk; `setAsideNotice` explains a file that was set aside until the person dismisses it.

Changes to a transcript live in `Navigation.drafts` too, one `TranscriptDraft` per version (AD-363),
and saving writes only the changed places onto the version saved now. A sheet applies
`.allowsQuitting()`, since macOS otherwise ignores Quit while it is open. A change to
`TranscriptDraft`, `EditingDrafts` or the transcript editor runs `TranscriptDraftTests` with
`GLYVOX_LONG_TESTS=1`; keep the shortest sequence of each fault as a fixed test.

## Recording and recovery invariants

Dictation skips recognition for a silent recording (`AudioActivity.isSilent`:
under 0.16 s of 20 ms frames above about -50 dBFS, below measured quiet speech),
so recognizers never write subtitle lines onto a quiet room (AD-143); media
windows keep skipping only exact digital silence. Groq Whisper requests
`verbose_json` and drops segments Whisper rates as non-speech (no-speech
probability above 0.8, or above 0.6 with average log probability below -1) and an
opening segment that continues the script prompt; custom endpoints keep `json`.
On Mac a completed dictation with no recognized words is discarded at any
length (AD-435), including a retry. It never opens Home, uses a retry slot,
writes History or delivers text. At 3 seconds or more (`wordlessNoticeSeconds`)
explain the empty result, naming the microphone for silence. Practice and
History's review always say why. Reviewing saved audio never deletes the original.
Practice without words that lasted about a second or less explains the shortcut instead (`practiceTooShortNotice`, AD-369).

Microphone dictation has a hard 600-second maximum. Keep Settings and persisted
settings within `SpeechInputLimits.recordingSecondsRange` (10–600 seconds), with the
600-second default (`SpeechInputLimits.defaultRecordingSeconds`; 300 before 0.20.0)
and saved shorter choices preserved. Clamp older saved values.
The recording timer stops capture and processes once at the effective limit;
shorter provider limits still apply. The lock, sleep and a switch to another user end every
dictation recording at once, however it began (`DictationPipeline.personLeft`, AD-330, AD-335): its
words are processed as usual and never sent. `ScreenPresence.onLeave` reports those three; a dark
display alone ends nothing, and `keepsDisplaysOn` holds idle displays on while a dictation records, so
the Mac does not lock itself in the middle of one. While `ScreenPresence.hasLeft`, nothing opens
the microphone (AD-339): `DictationPipeline.startRecording`, which every shortcut, menu item and
command goes through, starts nothing and says nothing; App Intents, `glyvox dictate start` and
`glyvox record start` are refused (`RecordingPrerequisiteError.Kind.away`, `user_away`); level meters
close. Shortcuts depend on it, so whatever cannot be read counts as present: the lock and the user are
read live, and a sleep whose end nobody reported ends with a lit display, an unlock or a return to this
user, at the latest after a minute awake with a display on. A Transcribe recording goes on behind the
lock; sleep and another user stop and save it. While the screen is locked or shows another user (`TextInserter.Environment.isAway`),
nothing is pasted, sent or brought forward: the text is copied. Recording limits and the kept-audio checks use
the recording snapshot's speech config. Imported audio keeps its provider input limits.

Check recording prerequisites before opening the microphone or prewarming a
refiner: permission, insertion access, selected device/channel, model installation
and readiness, endpoint validity, and required speech/refinement credentials.
Never prompt for a credential implicitly. A blocked attempt opens Home with an
actionable reason, even when the HUD is hidden. A new reason speech or refinement cannot
run is added only to `EngineSetupFacts`, so the recording check, Home and the menu-bar icon
agree (AD-276); a check still running never raises the menu-bar alert. That icon's VoiceOver
name is the image's `accessibilityDescription`. Open the microphone as soon as the
prerequisites pass and capture the insertion target and app context while audio
buffers; any other exit before the recording state stops capture and discards
that audio. A hold released after at least 0.3 s of captured audio while the
destination is still being captured defers the stop: once the destination
resolves, the speech is processed, trimmed to the release plus the 0.35 s grace.
A shorter tap, a release before capture starts, the toggle's second press and an
explicit cancel still cancel. The timer and limit count from capture start. Log
`pressToCaptureMs` (acceptance to first buffer). Refinement Off and Verbatim do not
require refinement credentials; unexpected refinement errors still preserve raw text.
Recording callbacks, release timers and asynchronous results belong to their session.
`PipelineSequenceTests` runs random orders of events through the real pipeline and checks after
every step that the words are kept, pasted at most once and explained when they fail (AD-316). A
change to `DictationPipeline` or `TextInserter` runs it with `GLYVOX_LONG_TESTS=1`; keep the
shortest sequence of each fault as a fixed test. Compare a dictation's texts only through
`DictationPipeline.compared`, on a thread of its own (AD-403): `keepCancelledText` stays set until it ends,
and `isCurrent` is asked again before the result is used. Once quitting is approved,
`DictationPipeline.beginQuitting` refuses new recordings and `AppContainer.finishShutdown` saves the
words already recognized before anything else stops (AD-327). `QuitReview` lists only the
work that is there, says what is lost and what is kept, and names Discard only when something is
lost (AD-329). It says that audio is kept only when Glyvox holds it: a file being added, a summary
and a model download have their own sentences (AD-358). A message sends people to History only while
the text is saved there or still being saved (`pointsToHistory`). An answer still holds when the same dictation went on behind the question; another
dictation, a failed save or new unsaved work asks again, with another title and what is new first. Random sequences count only steps
that had an effect and fail the long run when a kind of step never happened. The first release while the destination is still
being found ends the recording, whatever is pressed after it, except a cancel. A failure that saving
explains after a newer dictation began waits in `unsaidNotices` until the newer one has said its own
and that message has been read. It starts with the time History shows and never points to Copy Last
Dictation, which holds the newer text. A command reports only its own session's failure
(`lastFailure`), never `lastIssue`.
A shortcut press ignored while an earlier dictation is processed is explained (AD-378): the
recording window shows Not recording, and after a Toggle press or a hold of 0.3 seconds one line
under the earlier result asks to say it again. Leave that line out when the person cancelled
the earlier dictation, when its limit notice already says it and when quitting; an open review
has its own message. VoiceOver waits until the microphone is off. Never keep the press to start
later: the first words would be missing without a sign.
Keep audio from technical speech failures in memory for explicit retry or discard, and warn before
quitting with recoverable audio or unsaved changes. Bound pending audio at `DictationPipeline.maximumPendingRecordings` (3)
dictation recoveries or `maximumPendingRecordingSeconds` (900) of audio.
Each entry keeps its own failure text, insertion target and delivery policy; Home,
the menu and retry act on the newest entry by ID, and a failed retry keeps the
same entry as the newest. Within that bound, a new recording captures at most min(its effective limit, 900 s − kept audio), stops
there with a notice saying why (appended to the failure and its recovery issue
when speech recognition then fails), and is refused (message, Home) only when three
dictations are kept or less than 10 s remain. Never evict audio for space. A retry for a
caretless target copies with a notice instead of re-activating and pasting into
whatever that window shows now; caret targets are still verified by read-back.
A retry with words resolves its entry only once the result is delivered and held for History
(or set as the review outcome), so cancelling during refinement keeps the audio.
A completed wordless dictation retry releases only its own entry, just like an explicit discard.
A dictation kept for retry survives Remove History as audio only, without its destination
or app. Retrying it saves the text in History as not delivered, says so, never pastes or
runs a script, and releases the audio only once that text is saved (AD-296). History's failed review is a single separate
entry cleared when its sheet closes. Saving failures must stay visible.
The recording window says once that History cannot be saved, and again only after a save
has worked in between; a text that reached neither its destination nor the clipboard is
mentioned every time. A failed file or script waits for the save before saying where the
text is (AD-299).
Engine loading, inference and unloading share the factory lease. On a Mac, requests to online
services run outside it and never unload a model; a custom server on this Mac and every request on
iPhone keep it. Reset and quit end them through `EngineFactory.endOnlineRequests` (AD-423). Downloads belong
to `ModelDownloadStore`, survive page navigation, and cannot select incomplete files.
A late download must not replace a newer provider choice. Release builds exclude
sample account data. Overlay focus stays inside the modal. Keyboard and VoiceOver
dismissal returns focus to its trigger; pointer dismissal clears it. Clicking
elsewhere clears stale control focus without interrupting clicks within an active
text editor. Cancel pending focus restoration when another pointer action begins.

Microphone choices exclude hidden Core Audio devices and temporary `CADefaultDeviceAggregate` bridges created by audio engines; user-created aggregate inputs remain available.

## Credential-free E2E verification

Use `scripts/test-local-e2e.py` for the explicit local-only test selection; the
whole core suite also includes API credential tests.
E2E and release runners use `-packageAuthorizationProvider netrc` so public
package downloads do not request Keychain access.
`LocalE2E` is Debug-only, uses a supplied data directory and optional
`GLYVOX_E2E_MODEL_ROOT`, and injects a nil credential reader.
GUI fixture bundles ending in `.e2e` must refuse startup
without `--e2e-local`, including automatic relaunch after a crash. Check the process
before UI operations. Never use normal preferences/history as E2E fixtures.
Use `scripts/verify-native-behaviors.py` and `scripts/verify-model-lifecycle.py`
for native regression fixtures. HUD fixtures run off-screen by default so
synthetic errors never interrupt normal use. Pass `--show-hud` only for an
intentional visual check; keep the default native layout, animation, timeout
and disposable-pasteboard assertions active. `verify-updater.py --ephemeral-key` uses a
disposable Sparkle seed and temporary update target. Record live, fixture,
source-review and unavailable coverage separately. See `docs/local-e2e.md`.
`--e2e-action capture-latency` is the one fixture that opens a real input: it reads
the microphone authorization status before any audio API, runs on the default
input only when access is already authorized (otherwise it reports unverified),
never requests access or switches devices, and keeps no audio or history.
`scripts/verify-insertion-matrix.py` is the optional live matrix across installed
editors (`docs/local-e2e.md`, Live insertion matrix). It never prompts: when the Debug app
is not trusted, every case is unverified. Never launch Ghostty (or any terminal)
with a command: Ghostty asks the user to allow command execution, so its receiver
is a printed manual step. `--e2e-insertion-field` modes are `exact` (the release gate), `suffix`
(terminals) and `none` (self-drawing editors). It uses no AppleScript, System
Events or synthetic input. Release `--insertion-matrix` (or
`GLYVOX_INSERTION_MATRIX=1`) runs it before the unchanged four-case TextEdit/Chrome
gate; other editors only add `insertionMatrix` to `release.json`.
`.github/workflows/ci.yml` runs the unsigned build, `test-local-e2e.py
--unsigned`, `verify-adhoc-launch.py` and the release, insertion-regression,
live-insertion, parallel-work, artifact-pruning and acknowledgement script tests on the `xcode-27` GitHub image
with Xcode 27.0. `--unsigned` is CI-only; release builds keep the pinned identity.
The ad-hoc negative control (a Hardened Runtime re-signed copy that dyld must
refuse) is mandatory where a probe shows the host enforces library validation
(`docs/updates.md`). CI verifies its
XcodeGen download against the release pin. Archives are cached, but the
Sherpa Vendor tree is rebuilt with hash checks each run. Lint workflows with
actionlint plus shellcheck; `.github/actionlint.yaml` declares new hosted labels.

## Media documents

Media import uses the independent document/job contracts in `docs/media-transcription.md`.
Keep audio ownership independent of text, preserve original words and times, and
checkpoint completed windows before continuing. Transcribe owns media import, saved
recordings, every transcript version and draft recovery; History owns dictations.
The page was Meetings before 0.18.0 (AD-113): user-facing copy says Transcribe,
Record Audio and recording, never meeting (Meeting Minutes is only a summary
template); internal types, the `meetings` route, identifiers, fixtures and storage keep
their meeting names.
Keep Transcribe after History and before the Models/Settings group, with Models first.
The user-facing page name is Settings; the internal configuration route stays stable.
Local media supports every `MediaConfiguration.LocalModel` with shared language
validation and explicit setup. Whisper retains native word times; other engines use
frame-aligned speaker segments and persist diarization before resumable ASR. Never
label segment times as word times or silently switch providers.
A transcript whose words are saved stays completed whatever happens to its provider's copy
(AD-353). Its cloud IDs leave the document only once `CloudCopies.takeOver` has them on disk, or the
provider deleted the copy; otherwise they stay for `settleFinished()` at the next launch. Deleting a
transcript, cleanup and Reset still stop when a provider refuses.
A provider job that ended without text leaves the transcript, so Resume creates another (AD-412); only
the provider's own answer about that job counts, never a timeout or a lost connection.
Work in Transcribe holds off idle sleep through `keepAwake`, taken in `MediaJobRunner.begin` and by the
queue's pump, and always given back when the work ends (AD-410). Only `AppContainer.keepAwake` asks
macOS. A new kind of work goes through `begin` and `end`, and `canPause` alone says whether Resume can
continue it (AD-409).
A passage a local model could not finish becomes a gap with its times (`TranscriptGap`,
AD-270) and the rest goes on. The editor, Copy, TXT, VTT and the command show it; `text` and
`originalText` hold words only. A transcript of nothing but gaps fails.
What an imported file itself lacks is a gap too, named in `TranscriptDocument.missingFromFile` and
saved with the new document (AD-397): no model can fill it, and it never makes a transcript fail.
Judge it only by a length the file states and decoded sound that falls at least a second short of
it, never by an estimate. An MP3 made of several is decoded part by part (`StatedLength`); numbers
read from a file may never overflow or be trusted as offsets.
The time limit of a section of a Text only transcript follows its length
(`MediaJobRunner.sectionTimeout`, AD-396), never `sessionPinProcessingSeconds`: a section that runs
out of time starts over on Resume. That limit covers speech only. A section saves its words before they
are refined (AD-413): `unrefinedTurn` marks them until refinement ends, and Resume refines them without
sending the audio again. A refinement that fails has ended. `TranscriptDocument` is encoded by hand and
writes back top-level fields it does not know.
Every text nobody waits to paste (Transcribe, a review from History, `glyvox refine`) is refined
through `RefinementParts` (AD-440): only plain cleanup by Apple Intelligence is divided, each part
is saved in `refinedPart`, which is cleared together with `unrefinedTurn` and never shown or
exported, and the time limit follows the length up to 300 seconds. `refinementOutcome` remembers
what stayed as recognized. Dictation keeps the person's limit.
Timed transcripts apply Vocabulary after the Chinese script (AD-394), in `rebuildTurns(vocabulary:)`:
only the edited text changes, never words, times or Original. Read it, like the script, before the job's
`Task` starts, never inside it: importing a file takes a while, and later changes belong to the next job.
It is never saved with the document, and a finished transcript never changes with it. That call replaces
every edited text, so only a running transcription makes it, and nothing may edit a timed transcript
that can still be resumed.
All new turns go through Vocabulary in one call (`TranscriptVocabulary`, AD-482): preparing it once per
turn stopped the window for seconds. A mark between them keeps a match from crossing turns.
Share visual and accessibility recovery actions. Test with direct files or injected
PCM and silent transports; never make the system play sound for verification.
A Transcribe card shows its title, one metadata line (date, duration, engine and
transcript count), a status dot and an actions menu, then at most a two-line
preview and one player row ending in the next step: Transcribe, Resume, or Open
Transcript with Copy. Transcribe starts at once (Text only, no refinement) and opens the
setup sheet only for uploads, a missing or unusable model, or when With timestamps was
chosen last; Transcription Options… always opens it (AD-288). The row shows a position only
once that recording was started. Progress follows each decoded window (`DecodeProgress`);
the time left appears only after six seconds of decoding are measured
(`TranscriptionPace`), never an elapsed time. Versions, Save Audio, Show in Finder and deletion stay in the
menu. New transcripts take the library's default title; the date stays in the
metadata. That title is saved in English and shown in the interface language through
`RecordingTitle` (AD-380); JSON and the `glyvox` command keep the saved one. A name somebody chose
stays as written; only one equal to the default can still count as unnamed.
The transcript editor keeps a fixed header (title, metadata, playback,
version, Copy, Export) and footer (Delete, Summarize, Save Changes) around
Summary, Speakers and a single Transcript card, and never opens with a focused title.
Renaming a speaker renames every passage of that speaker ID in Edited, Original
and exports without touching original words or assignments; a cleared name shows
the default label. `SpeakerLabel` owns that label (AD-321): `.localized` for what people read, copy
and export, `.english` for JSON and requests to a model. Never save a label as a name.
Each Speakers row offers a Recent menu from `SpeakerNameLibrary`
(`docs/media-transcription.md`): at most 100 names with last-used times, never
transcript text, speaker IDs or voice embeddings. Remove History and Remove History and Audio Files delete
the names and Reset removes their database; audio-only cleanup keeps them.
Summarize is a menu of four `MeetingSummaryTemplate`s (Brief Summary, Action Items,
Decisions & Follow-ups, Meeting Minutes; `docs/media-transcription.md`), and each asks for
confirmation first. Prompts stay English, ask for plain text in the transcript's own
languages and never invent owners, dates or names. Keep the 8,000-character sections
without a final merge request. A cancelled, failed or empty response leaves the
transcript and earlier summary unchanged.
A summary never uses dictation's time limit (AD-405): `MediaJobRunner` loads the model first
(`prepareRefinement`, at most 300 seconds), then gives each section `summaryRequestTimeout`.
Sections for Apple Intelligence follow `AppleIntelligenceRefiner.contextSize`, and one it still
refuses is divided. A failure a person can act on is a `MediaError` with its next step. A summary
takes its transcript's Chinese script (`summaryScript`), not the current setting, and each section
is converted before the parts are joined.
Apple Intelligence gets a summary's own instructions (`AppleIntelligenceSummarizer`, AD-438), never
PromptBuilder's request: framed as a dictation to clean up, it copied the transcript. Measure every changed
word with the real model, in every template, in Chinese and English and at several cuts, and read the
results. A passage it declines is left out, and the summary says so. `TranscriptWord.inOrder` moves only
words that Whisper timed out of order (AD-439).
A summary that ends early keeps its finished sections in memory only, one transcript at a time
(`UnfinishedSummary`, AD-414). They count only for the very same requests, model and thinking effort,
and every way to delete a transcript removes them.

## Recording capture (Transcribe)

Transcribe's audio recording uses ScreenCaptureKit audio/microphone outputs with no screen
frames or playback. Preserve a common timestamp axis, separate raw source PCM,
bounded conversion and recoverable drafts. Finalize new and recovered recordings
as 16 kHz stereo WAVs with the same microphone-plus-app mix in both channels.
Divide the source sum by the number of source files containing samples: average
two sources for headroom, and keep a single source's level when the other is
missing. Previously saved WAVs retain their bytes; Save Audio copies them without
remixing. Drain converters before publishing an asset; never discard captured
data on failed finalization.

The App audio chooser and the recording meters follow `docs/meeting-recording.md`.
Verify visible rows in the expanded popup, not only Accessibility entries or the closed
setup sheet. Apply `AudioLevel.meter` once, with no view gain or logarithmic curve.

FaceTime and Phone calls may miss the other person, with All Apps too (AD-379). Copy says "may"
and names those two, never all calls (`CallRecordingNotice`). The setup sheet says so while one of
them (`CallApp`, by bundle ID) is chosen, or runs with All Apps, and never blocks Start. With
All Apps, when neither ran at the start, the first to open is told once in the recording
window, never spoken.

Capture, media processing, dictation and cleanup are mutually exclusive. Stop and
save before quit or sleep, and keep recovery available from Transcribe.
A recording that ends without the user stopping it, or that cannot be saved, is told once
in the recording window (`MeetingController.onUnexpectedStop`, AD-295) after
`ScreenPresence` says someone can see it, and the menu keeps Recording Stopped… until
Transcribe has been open. A microphone that delivered no buffers for 3 seconds or more, in
breaks added up or at the end, is told the same way, also after the user's own stop, with the
time from which it is missing (`MeetingLoss`, AD-377). When both apply, only the end is told and
the details keep both. Judge by missing buffers, never by level, and say nothing while
recording. Missing app audio is only written in the details: apps that play nothing may deliver
none. Any other normal stop says nothing, and Quit never does. App audio that is only zeros
is noted like app audio that never arrived, with no level threshold; with All Apps only
when the microphone heard nothing either (AD-300). Recovering a draft cut off before any audio
arrived says so and removes it: `MeetingAudioStore.discardEmpty` is the only code that may
remove a draft during use, and only when both track files exist without a single byte; the one
exception is `removeDraft`, when a person deletes that recording's transcript on iPhone (AD-320). Never
promise audio to recover when every draft is empty (AD-313). While writing, keep room for the finished
WAV beside the 256 MiB reserve, check it again before recovery writes, and remove a
half-written WAV (AD-317). `MeetingAudioStore.explained` is the one place that turns the
system's disk-full codes into `MeetingError.diskSpace`. Use injected
capture sessions and direct PCM for tests. See `docs/meeting-recording.md`.
