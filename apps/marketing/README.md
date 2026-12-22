# Glyvox marketing

The Glyvox marketing website, public at https://glyvox.com since 2026-12-19.
Astro renders static HTML, CSS, and a small
TypeScript demo; Cloudflare Workers serves the generated assets. It is a second
Moon project in the existing repository, not a nested Git repository.

## Development

From the repository root, install the pinned tools with `proto install`, then:

```sh
pnpm install
pnpm dev:marketing       # Astro, http://localhost:4321
pnpm check:marketing     # Astro/TypeScript diagnostics and formatting
pnpm build:marketing     # apps/marketing/dist
pnpm preview:marketing   # build, then Cloudflare's local runtime on port 8787
```

`pnpm exec moon run marketing:build` is the underlying task. Moon remains pinned
to 2.5.5; Node 24.21.0 and pnpm 10.34.5 are pinned in `.prototools`. The root
`package.json` also provides Moon for environments without proto. All JavaScript
packages share the root `pnpm-lock.yaml`; install dependencies from the root.

Use `pnpm --filter @glyvox/marketing format` after editing website files.
The website workflow checks, builds, and dry-runs Wrangler on Linux; it does not deploy.

## Site contract and size budget

`pnpm build:marketing` ends with two checks that let a page be rebuilt without
quietly breaking what the site already promises:

- `scripts/check-contract.py` compares the build with `site-contract.json`:
  every page and anchor in every language, the feeds and other discovery files,
  every `public/_redirects` rule, and every control the anonymous totals count.
  Anything missing fails. After adding a page, anchor, redirect or counted
  control, run `pnpm --filter @glyvox/marketing contract:record`; it only adds.
- To take something away on purpose, delete it from its list and name it under
  `retired` with a reason and, except for a counted control, the place its
  visitors go. That place must exist, and a retired page also needs its
  `_redirects` rules:

  ```json
  "retired": {
    "anchors": { "/#old": { "to": "/#new", "why": "Merged into one section" } },
    "counted": { "/ more": { "why": "Every feature is shown" } }
  }
  ```

- A counted control names its action in `data-growth` (`src/lib/growth.ts` lists
  them; `src/scripts/growth.ts` sends them). Move the attribute along with the
  control. Downloads, guide links and GitHub links are recognized by address.
- `scripts/check-size.mjs` holds each homepage to `size-budget.json`, in
  compressed KB for its HTML, CSS, scripts, scripts loaded on demand, fonts and
  images. Lower a limit when the page gets lighter; raise one only with a reason
  in the commit. A new first screen builds its animation program as
  `src/scripts/hero-motion.ts`, loaded with a dynamic import, under its own
  `heroMotion` limit of 15 KB.

`pnpm check:marketing` runs both checks' own tests, which break a small site in
every way they guard against.

## Cloudflare origin

Initialized on 2026-09-18 with Cloudflare's C3 CLI and its official
[Astro Framework Starter](https://github.com/cloudflare/templates/tree/main/astro-blog-starter-template):

```sh
pnpm dlx create-cloudflare@2.72.9 apps/marketing \
  --template=cloudflare/templates/astro-blog-starter-template \
  --no-git --no-deploy --no-open --no-agents --no-auto-update
```

Template repository revision at initialization:
`fa7b8572e96fa5ac3bc0b5b4ed20193ed75ce90a`.
The starter's sample blog, fonts, and placeholder images were replaced. Astro
was updated from the template's 5.16.9 to 7.3.3, and unused MDX, RSS, and server
adapter dependencies were removed.

The deployment follows Cloudflare's
[Astro static-site configuration](https://developers.cloudflare.com/workers/framework-guides/web-apps/astro/):
`assets.directory` is `dist`, with no Worker entry point or runtime adapter.
Add `@astrojs/cloudflare` only if a future feature actually needs server rendering.

## Publishing

The deployment target is `https://glyvox.com` in the project's Cloudflare
account (`9f4d2a24a5cb90bf0cc79c62e579081f`). Wrangler manages the custom domain
for the `glyvox-marketing` Worker. Both `workers.dev` and version preview URLs
are disabled, so each site has one address.

`glyvox.com` is public. The owner opened it on 2026-12-19, after the first Glyvox
release. Cloudflare Access still protects `dev.glyvox.com`:

- Access application: `Glyvox — Private Preview`
  (`26665d5c-491d-477f-9a77-f20bad9b12c0`), covering `dev.glyvox.com` and
  the hostnames of the retired domain. Do not add `glyvox.com` back or delete the application.
- Policy `6a54dda8-9a0f-4545-abe9-f03c60e97cc3`, shared with the owner's other sites,
  requires both the existing owner's exact email and the `Google 登入`
  Google provider. Do not add an Everyone, Bypass, or unrestricted Google-login policy.
- Application sessions last six hours. Other identity providers and Cloudflare
  One Client authentication are disabled for this application.

Access is configured separately in Cloudflare; the Wrangler domain configuration
does not create or change an Access application. Each environment needs its own
`FEEDBACK_IMAGE_SECRET` (`wrangler secret put FEEDBACK_IMAGE_SECRET`, with
`--env dev` for the development site).

1. Authenticate Wrangler with the project's account.
2. From the root, run `pnpm check:marketing`, then
   `pnpm --filter @glyvox/marketing deploy:check`.
3. Run `pnpm --filter @glyvox/marketing deploy`. The result is public at once.
4. Verify that `https://glyvox.com` answers 200 without signing in, that
   `https://dev.glyvox.com` still redirects to Access, and that the alternate
   Worker URLs remain disabled.

Astro uses `https://glyvox.com` for canonical/social URLs, the sitemap, and its
`robots.txt` reference. `SITE_URL` can override it for a deliberately separate
deployment. This is a build-time setting; changing a runtime Worker variable does
not update generated pages.

### HTTP upgrade

The separate `wrangler.http.jsonc` route matches only `http://glyvox.com/*`.
It preserves the path and query with a 308 response. HTTPS goes directly to
the existing custom domain. No feedback bindings or assets belong on the HTTP
route. Validate changes with `pnpm exec wrangler deploy --config wrangler.http.jsonc --dry-run`
in this directory, then omit `--dry-run` for an authorized production rollout.
Verify the Location header on the root and a translated deep link.

### Development site

`https://dev.glyvox.com` is the development copy of the website, served by the
`glyvox-marketing-dev` Worker (`wrangler.jsonc` environment `dev`). Its build
sets `PUBLIC_SITE_ENV=dev`: every page is `noindex`, `robots.txt` disallows all
crawlers. Otherwise it is the production site, with the
same download and source links. The Cloudflare Access application above must cover the
`dev.glyvox.com` hostname before deploying.

- `pnpm --filter @glyvox/marketing build:dev` builds `dist-dev/`.
- `pnpm --filter @glyvox/marketing deploy:dev:check` adds a Wrangler dry run.
- `pnpm --filter @glyvox/marketing deploy:dev` builds and deploys it.

For **Cloudflare Workers Builds** connected to this monorepo:

| Setting           | Value                                                                                                  |
| ----------------- | ------------------------------------------------------------------------------------------------------ |
| Root directory    | Repository root                                                                                        |
| Build command     | `pnpm install --frozen-lockfile && pnpm build:marketing`                                               |
| Deploy command    | `pnpm --filter @glyvox/marketing exec wrangler deploy`                                                 |
| Build variables   | `NODE_VERSION=24.21.0`, `PNPM_VERSION=10.34.5`; production `SITE_URL` defaults to `https://glyvox.com` |
| Build watch paths | `apps/marketing/**`, root package/workspace/lock files, `.moon/**`, `.prototools`                      |

`pnpm --filter @glyvox/marketing deploy:check` rebuilds and runs a local
deployment dry run without publishing. `wrangler.jsonc` includes clean HTML
routing and the custom 404 page. `public/_headers` sets browser security headers
and immutable caching for Astro's hashed assets.

## Content and assets

- `PRODUCT.md` records the audience, factual claims, and release boundary.
- `DESIGN.md` and `.impeccable/design.json` record the implemented visual system
  and component examples for future pages.
- `src/pages/index.astro` owns the homepage (hero and sample, bento, pipeline,
  build). `support.astro` is the Support page; `/pricing/` no longer exists and
  redirects to the homepage's Get Glyvox section (`public/_redirects`).
  `changelog.astro` renders the product history from `src/data/changelog.ts`. Add
  entries newest first and keep unpublished changes explicitly marked as unreleased.
  `design.astro` is an unlinked, `noindex` component reference at `/design/`,
  excluded from the sitemap.
- `src/components/ui/` holds the reusable components: `Brand`, `Button`,
  `Section`, `Surface`, `Chips`, `Keys`, `Hud`, `Waveform`, `BentoTile` and
  `Disclosure`.
  Use them for new pages;
  DESIGN.md documents their props.
- `SiteHeader.astro` and `SiteFooter.astro` are shared by every page.
  `src/data/site.ts` owns the GitHub, build-instruction, issue and release
  destinations, the download (`download`: `Glyvox.dmg` from the latest GitHub
  release) and the GPL-3.0 license link. Glyvox is free, so the site has no
  prices, plans or checkout.
- `src/components/DictationPreview.astro` and `src/scripts/preview.ts` implement
  an explicitly labelled sample that plays once when it scrolls into view. Its HUD
  copies the app's `IndicatorPanel` states (timer, Decoding, Refining). It does not
  record audio, call an API, or imply measured timing.
- The homepage's provider lists mirror the app's provider enums. Update them when
  an engine is added or removed.
- `src/styles/global.css` translates the app window's material value for value
  (`Theme`, `SoftControls`, `NeumorphicSurface`, `HomeHero`, `IndicatorPanel`) for
  light and dark mode. `scripts/check-neutral.mjs` runs in `pnpm check` and fails
  on any colour with a hue; the app's three status-dot colours are the only
  exception.
- The hero is Home's waveform card (`HeroCard.astro`, `ui/Waveform.astro`); its
  bars are decorative, not data. `src/scripts/dictate.ts` makes its caption work:
  holding ⌃⌥ (or pressing and holding the waveform) plays a pretend dictation
  that adds a bar; nothing is recorded. `src/scripts/waveform.ts` copies the
  app's hover magnification, `src/scripts/segmented.ts` slides every segmented
  picker's thumb, and `src/scripts/keys.ts` sinks ⌃ and ⌥ keycaps while the
  visitor holds those keys.
- The sticky header (`SiteHeader.astro`) draws the app's progressive header blur
  with six stacked `backdrop-filter` layers; see DESIGN.md.
- The mark (`ui/Brand.astro`) is the app sidebar's `SidebarBrandMark`
  (`Sources/App/Views/MainWindow.swift`) in CSS: a raised capsule with carved
  grooves and no lettering. Change it together with the Swift view.
- `uv run apps/marketing/scripts/render-brand.py` writes neutral capsule SVGs to
  `public/brand/` (`glyvox-mark.svg`, and `glyvox-logo.svg` with the app
  wordmark's lettering) for use outside the site. They are not the site's logo.
- `scripts/render-app-icon.swift` writes the website's `glyvox-icon.png` and
  `favicon.png` along with the app's icon set.
- Motion: `src/scripts/voice.ts` lifts the hero's waveform with pointer and scroll
  speed; `src/scripts/story.ts` runs the homepage's entrance rises with GSAP and
  ScrollTrigger (`gsap` is a dependency under GSAP's no-charge standard license);
  `bento.ts`, `meetings.ts` and `pipeline.ts` play the bento graphics, the
  Transcribe player and the provider board's run once on screen and answer the
  pointer. None of them play with reduced motion, and every element's resting
  CSS is its final state.
- Bento tiles use `ui/BentoTile.astro` (one graphic, a title, one line); the provider
  section is `PipelineStory.astro` (one board: Speech, Refinement and Insertion
  columns, each with its own place choice and provider table); the
  homepage close is `GetGlyvox.astro`: the signed download beside the source
  build.
- Text uses SF Pro through the system font stack on Apple devices. Inter is
  self-hosted through `@fontsource-variable/inter` as the fallback elsewhere, under
  its included SIL Open Font License, copied to `public/fonts/inter-OFL.txt`; it is
  only downloaded where the system face is missing. No third-party font requests
  are included. See [anonymous counters](GROWTH.md) for first-party totals. The privacy
  page discloses that Cloudflare may measure visits and page performance.
  The feedback form's
  contract is in [FEEDBACK.md](FEEDBACK.md).
- The download key redirects to `siteLinks.download`, the DMG GitHub serves from
  the latest release. Never link a build that is not published there.
- Do not publish app window renders made from a personal profile: `--render-window`
  uses the real profile store, device name and dictation count.

## UI verification

Check the homepage, support, changelog, `/design/` and the custom 404 in the
browser at desktop and mobile sizes, in both light and dark appearance.
Exercise the autoplay, Run again, Stop mid-run, all three profile buttons (the
thumb must land on the selected one), the hero waveform's hover,
the hero's hold-to-dictate (⌃⌥ and press-and-hold; a third key cancels), the
sticky header's blur over scrolled content, the provider board's choices (pointer, arrow keys, without JavaScript),
the FAQ's open and close,
and anchor links; check keyboard focus and reduced motion (no autoplay, immediate
result). The static example and navigation
remain useful with JavaScript disabled.
