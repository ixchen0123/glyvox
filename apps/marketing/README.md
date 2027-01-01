# Glyvox marketing

The Glyvox marketing website, public at https://glyvox.com since 2026-12-19.
Astro renders static HTML, CSS, and a small
TypeScript program for the homepage; Cloudflare Workers serves the generated assets. It is a second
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
  in the commit. The homepage's animation program is `src/scripts/hero-motion.ts`,
  loaded with a dynamic import, under its own `heroMotion` limit of 15 KB.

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
2. From the root, run `pnpm --filter @glyvox/marketing run deploy`. The result is
   public at once. (Without `run`, pnpm starts its own `deploy` command instead.)
3. Verify that `https://dev.glyvox.com` still redirects to Access and that the
   alternate Worker URLs remain disabled.

### Checks around a deploy

`deploy` and `deploy:dev` are the only ways to publish the site; a bare
`wrangler deploy` skips these checks.

- Before: `pnpm run check` and the build run first, and nothing is uploaded unless
  both pass. `scripts/test-routing.mjs` keeps every Worker endpoint reachable.
- After: `scripts/check-live.mjs` asks the deployed site for the feedback form's
  route, the counters, the download redirects, missing pages and files, every
  language and the release files the download and the app's updater fetch. It sends no
  feedback and adds nothing to the counters. Failed checks repeat for 25 seconds while
  the new version spreads.
- When the site fails, it prints the `wrangler rollback` command for the version
  before. A missing release file is a GitHub release problem that a rollback cannot
  fix, so it is reported apart.
- Exit code 0 is a pass, 1 a failure and 2 "NOT VERIFIED". `deploy:dev` always ends
  with 2, because Access asks for a sign-in: the deploy worked, but someone has to
  sign in and look. Never report it as passed.
- `pnpm run live:check` repeats the checks without deploying, and
  `node scripts/check-live.mjs <url>` checks a local `wrangler dev`.
- `python3 scripts/check-search.py --base-url https://glyvox.com` compares every
  served page with the build in `dist/`.

A new Worker endpoint, download address or language gets its check in
`scripts/check-live.mjs` in the same change.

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
- `pnpm --filter @glyvox/marketing deploy:dev` checks, builds and deploys it, then
  ends with NOT VERIFIED (see Checks around a deploy).

For **Cloudflare Workers Builds** connected to this monorepo:

| Setting           | Value                                                                                                  |
| ----------------- | ------------------------------------------------------------------------------------------------------ |
| Root directory    | Repository root                                                                                        |
| Build command     | `pnpm install --frozen-lockfile && pnpm build:marketing`                                               |
| Deploy command    | `pnpm --filter @glyvox/marketing run deploy`                                                           |
| Build variables   | `NODE_VERSION=24.21.0`, `PNPM_VERSION=10.34.5`; production `SITE_URL` defaults to `https://glyvox.com` |
| Build watch paths | `apps/marketing/**`, root package/workspace/lock files, `.moon/**`, `.prototools`                      |

`pnpm --filter @glyvox/marketing deploy:check` rebuilds and runs a local
deployment dry run without publishing. `wrangler.jsonc` includes clean HTML
routing and the paths the Worker answers (`/download/*` and `/api/*`); the Worker
also serves the 404 page, uncached. `public/_headers` sets browser security headers
and immutable caching for Astro's hashed assets.

## Content and assets

- `PRODUCT.md` records the audience, factual claims, and release boundary.
- `DESIGN.md` records the visual system; `src/styles/global.css` holds its values.
- `src/views/` holds one view per page, shared by every language; `src/pages/`
  only routes to them. `src/pages/design.astro` is an unlinked, `noindex` part
  reference at `/design/`, excluded from the sitemap.
- Homepage copy is in `src/i18n/messages/<code>.ts`, everything else in
  `src/locales/<code>/`. A homepage line is `[written, spoken]`; see `Said.astro`
  and DESIGN.md, The homepage.
- `changelog.astro` renders the product history from `src/data/changelog.ts`. Add
  entries newest first and keep unpublished changes explicitly marked as unreleased.
- `src/components/ui/` holds the shared parts: `Brand`, `Button`, `Section`,
  `Surface` and `Disclosure`. Use them for new pages.
- `src/components/pictures/` and `src/components/figures/` hold the drawings
  (`DESIGN.md`, Pictures). `src/data/figures.ts` names each drawn setting with the
  labels of the app's string catalogs and of macOS: when one of those labels
  changes, change it there too. `src/data/comparison-marks.ts` and the tables of
  the comparison guide change together.
- `src/data/site.ts` owns the GitHub, build-instruction, issue and release
  destinations, the download (`download`: `Glyvox.dmg` from the latest GitHub
  release) and the GPL-3.0 license link. Glyvox is free, so the site has no
  prices, plans or checkout.
- `src/scripts/hero-motion.ts` is the homepage's one gesture: while ⌃⌥ or the
  page's key is held, every line shows how it was spoken. The examples are written
  text; nothing is recorded or sent.
- `scripts/check-neutral.mjs` runs in `pnpm check` and fails on any colour with a
  hue except `--accent`, the caret.
- The logo is one file, `src/assets/wordmark.svg`, drawn by `ui/Brand.astro`.
  `uv run apps/marketing/scripts/render-brand.py` writes neutral capsule SVGs to
  `public/brand/` for use outside the site. They are not the site's logo.
- `scripts/render-app-window.sh` renders the homepage's Settings window from a
  Debug build in every language, light and dark.
- `scripts/render-app-icon.swift` writes the website's `glyvox-icon.png` and
  `favicon.png` along with the app's icon set.
- Text uses DM Sans, self-hosted through `@fontsource-variable/dm-sans` under its
  included SIL Open Font License, copied to `public/fonts/dm-sans-OFL.txt`. Chinese
  and Japanese characters use the visitor's system faces. No third-party font requests
  are included. See [anonymous counters](GROWTH.md) for first-party totals. The privacy
  page discloses that Cloudflare may measure visits and page performance.
  The feedback form's
  contract is in [FEEDBACK.md](FEEDBACK.md).
- The download key redirects to `siteLinks.download`, the DMG GitHub serves from
  the latest release. Never link a build that is not published there.
- Do not publish app window renders made from a personal profile. `--render-window` runs only
  with `--e2e-local` and an empty folder; without `GLYVOX_RENDER_MIC_DEVICES` it still shows this
  Mac's device name.

## UI verification

Look at pages in a local preview or on the development site, never on the production
site: a browser there adds to its own counts (`GROWTH.md`).

Check the pages a change touches at desktop and phone size, in light and dark,
in Chrome and in Safari's engine. For the homepage, hold the key (⌃⌥, the
on-page key, the phone's bar), let go early and late, press a third key,
switch the appearance while holding, change where each step runs with the
pointer and the arrow keys, and look for letters left behind. Then check
keyboard focus, anchor links, the phone menu, the language menu, Reduce Motion
and the page with JavaScript disabled. `?play=none` skips the opening
demonstration for captures.
