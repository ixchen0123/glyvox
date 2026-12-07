# Website analytics

PostHog measures the website's acquisition and intent funnel. This integration
does not instrument the macOS app. A source link is not an install, a checkout
click is not a sale, and the automatic sample animation is not engagement.

The Mac app has its own opt-in telemetry in official builds, sent to the same
project with `app=glyvox-mac` on every event; see `docs/telemetry.md` in the
repository and the privacy page's `#app-telemetry` section. Filter website
dashboards to exclude `app=glyvox-mac`, and keep both privacy sections accurate.

## Configuration

Glyvox uses [US Cloud project 645700](https://us.posthog.com/project/645700/settings/project-details). Copy the public
`phc_` project token from project settings into the build environment:

```dotenv
PUBLIC_POSTHOG_ENABLED=true
PUBLIC_POSTHOG_KEY=phc_your_project_token
PUBLIC_POSTHOG_HOST=https://us.i.posthog.com
```

For EU projects use `https://eu.i.posthog.com`. Local configuration goes in
`apps/marketing/.env`, which is ignored. Copy `.env.example` first. Astro embeds
these values at build time; Worker runtime variables cannot configure an already
built static bundle. Moon includes the env files and variables in its build inputs.
Set the same values in the actual deployment build environment before rebuilding.
The GitHub marketing workflow currently validates the package and does not deploy.

Only `https://glyvox.com` collects production events. Missing configuration,
development hosts and previews remain off. Enabled builds reject malformed keys
and unknown ingestion hosts. Never put a `phx_` personal API key in `PUBLIC_*`,
the repository or browser code. Disabling `PUBLIC_POSTHOG_ENABLED` and rebuilding
is the collection rollback.

## Consent and data

The shared Astro layout loads the pinned `posthog-js` package dynamically after
consent. There is one manual `$pageview` per document after consent; this static
site does not use ClientRouter. Do not also enable automatic pageviews. If
ClientRouter is added, revise navigation handling and test duplicate capture.

The notice offers equally styled Allow and Decline actions, in the page's language (`analytics` in `src/i18n/messages`). `/privacy/` allows
revocation; consent is stored for 180 days. No PostHog script or request runs
before consent or after an initial decline. GPC and DNT keep collection off.
SDK opt-out and a final event gate handle withdrawal, including another tab and
withdrawal while the SDK loads. Previously delivered events are not deleted.

Person profiles, identification, replay, autocapture, heatmaps, dead/rage clicks,
exceptions, console recording, surveys, flags, tours and experiments are off.
There is no audio or transcript collection. IP storage and GeoIP enrichment are
disabled. The service still receives the network connection, so this is not a
claim that no personal data can ever reach a processor.

The event allowlist preserves anonymous/session IDs, browser and device types,
known page paths (every English page and each language's translations from
`src/i18n/locales.json`) and numeric Web Vitals. It removes arbitrary properties,
nested person/DOM data, query strings, hashes, referral paths and advertising
click IDs. Only `utm_source`, `utm_medium`, `utm_campaign` and `utm_content` are
accepted, with 1–80 ASCII letters, digits, underscores or hyphens. Never put
personal information in campaign labels. `utm_term` is excluded. Unknown paths
become `/404/`; referral origins remain, without paths or credentials.

## Events and decisions

All events include `site=glyvox-marketing`, `environment=production` and
`event_schema_version=1`. Keep the contract in `src/lib/analytics-policy.ts`.

| Event                                          | What it answers                                                                                              |
| ---------------------------------------------- | ------------------------------------------------------------------------------------------------------------ |
| `$pageview`, `$pageleave`                      | Which pages and referral sources attract visits? How long do consented visits last?                          |
| `$web_vitals`                                  | Do LCP, INP, CLS or FCP show a performance problem?                                                          |
| `pricing_clicked`                              | Which placements lead visitors to pricing, in any language?                                                  |
| `source_clicked`, `build_instructions_clicked` | How much interest is there in self-building?                                                                 |
| `license_plan_selected`                        | Which Mac count do visitors actively select?                                                                 |
| `demo_started`, `demo_profile_selected`        | Do visitors intentionally try the authored samples and profiles?                                             |
| `guide_clicked`                                | Which guides do visitors open from another page, in any language?                                            |
| `checkout_clicked`                             | Do pricing visitors follow an enabled checkout link? `plan` means the clicked offer, not the purchased plan. |
| `support_clicked`, `release_clicked`           | Do visitors seek help or release details?                                                                    |

`placement` is limited to header, hero, sample, footer, offer and content.
`plan` is one-mac or three-macs. `guide` is one of the guide slugs in
`guideSlugs` (every language shares a slug; `$pathname` tells the language);
`src/data/guides.ts` and the test keep them aligned. Links to the page already
open and to the guide hub are not guide clicks. Demo events exclude autoplay. Disabled checkout
controls send nothing. No download event is invented while the site has no
installer download CTA. The same link rules apply on every page in every
language: build, source, checkout, pricing (`pricingPaths`: `/pricing/` and
each `/<code>/pricing/`) and guide links are classified by destination, not
by page copy. Track a future verified download CTA separately from
completed app installation. Actual revenue requires verified payment-side events
and a separate identity/consent design; do not infer it from a redirect.

## Feedback form

`/feedback/` (every language) is not analytics: it is a message the visitor
chooses to send. It never loads `posthog-js`, sets no cookie or storage and
works with analytics declined, GPC/DNT or a blocker. The form posts to the
site's own Worker, `POST /api/feedback` (`worker/feedback.ts`), which:

- accepts only `POST` from this site's own origin, as JSON, a plain form post
  or `multipart/form-data` (the page's script sends multipart with
  `Accept: application/json`; a post without it is the no-JavaScript path,
  answered with a 303 back to `#sent` or `#failed`), bodies up to 16 KB
  without images, and the fields `kind` (problem or idea), `details`
  (10–5,000 characters), optional `version`, `mac` and `email`, and `locale`;
- takes up to three `images` (6 MB each; the page redraws larger pictures and
  HEIC as JPEG before sending), recognised by their bytes as PNG, JPEG, WebP
  or GIF whatever their name or type, and removes their metadata (Exif and
  its location, XMP, comments, PNG text chunks; a JPEG keeps only its
  orientation) before storing them in the private R2 bucket `FEEDBACK_IMAGES`
  (`glyvox-feedback`, `glyvox-feedback-dev` for the dev site) as
  `<submission id>/<n>.<ext>`. The buckets' lifecycle rule deletes objects
  after 90 days. Images are never sent to PostHog: the response's Images
  answer lists one link per image,
  `/api/feedback/image/<key>?exp=…&sig=…`, signed with HMAC-SHA-256 by the
  `FEEDBACK_IMAGE_SECRET` Worker secret and valid for the same 90 days; the
  route serves only a valid, unexpired signature, sandboxed and not indexed.
  If PostHog does not take the message, its images are deleted;
- drops submissions from bots silently (a filled hidden `website` field, or
  `elapsed` under 2.5 s since the page loaded) and rate-limits five per minute
  per client IP with the Workers rate-limiting binding (`FEEDBACK_LIMIT`);
- sends one `survey sent` event per submission to PostHog's capture API with a
  new anonymous `distinct_id`, `$process_person_profile: false`,
  `$geoip_disable: true`, a fresh `$survey_submission_id`, `$survey_completed`
  and `$survey_response_<question id>` for answered questions only, plus
  `site`, `environment`, `feedback_kind`, `feedback_images` (a count) and
  `locale`. The visitor's IP address
  is used only for the rate limit and is never sent.

The surveys are headless (`api`) PostHog surveys, launched, with the same six
questions (the sixth, Images, holds the signed links): [Website feedback](https://us.posthog.com/project/645700/surveys/01a24eab-a7fe-0000-2b01-c7f5ec7d516c)
for production and [Website feedback (dev site)](https://us.posthog.com/project/645700/surveys/01a24eab-afd5-0000-ab7a-e4f6eb1e541c)
for everything else. `worker/feedback-config.json` holds their IDs, question
IDs and the public project token. Only the production Worker
(`FEEDBACK_SURVEY=production` in `wrangler.jsonc`) behind Cloudflare's edge
answers into the production survey; the `dev` environment sets `dev`, and
`wrangler dev`, which reads the production vars and rewrites request URLs to
glyvox.com, is recognised by its loopback client. Changing a question in
PostHog keeps its ID; adding one means adding it to the config, the form, the
Worker and `scripts/test-feedback.mjs` together.

Read responses in PostHog ▸ Surveys. Triage there: reproduce actionable reports
as GitHub issues or vault Work items without the sender's email or other
personal details, and reply by email only when one was given. The privacy page's
`#feedback` section describes this flow; keep it in step.

## PostHog project setup

Use Web Analytics for visitors, sources, landing pages, bounce and Web Vitals.
Keep project IP discarding enabled, web autocapture and session replay disabled,
and Web Vitals enabled; the SDK applies the same restrictions after consent.
Pin `pricing_clicked` and `build_instructions_clicked` as intent goals; enable a
checkout goal only when sales open. `guide_clicked` measures interest in a
guide, not a step toward purchase. Expect consent and blocker undercounting.
Direct pricing landings appear in pageviews even without `pricing_clicked`.

[Glyvox website dashboard](https://us.posthog.com/project/645700/dashboard/2169951)
uses nine saved insights with production/site
filters, including acquisition, page popularity, source/build interest, demo
use, guide interest, plan interest and visit/pricing/checkout funnels. The
checkout funnel, "Pricing pages to checkout intent, all languages", starts on
any pricing page (`pricingPaths`). It replaced the English and Traditional
Chinese "Pricing pages to checkout intent" insight, which replaced the
English-only "Pricing to checkout intent"; a rerun adds the new insight beside
them, so delete the old ones by hand. Unique visitors use
anonymous IDs and the funnels use a one-day conversion window.

```sh
# Print the exact dashboard and insight definitions without network access.
node apps/marketing/scripts/setup-posthog.mjs

# In a trusted shell, provide the selected project ID, region's app host and
# a personal API key with dashboard:read/write and insight:read/write scopes.
# POSTHOG_UI_HOST=https://us.posthog.com or https://eu.posthog.com
# POSTHOG_PROJECT_ID=<project ID>
# POSTHOG_PERSONAL_API_KEY=<personal key, never PUBLIC_*>
node apps/marketing/scripts/setup-posthog.mjs --apply
```

The provisioner can create one marked dashboard and only its missing insights. It
leaves unrelated dashboards intact, supports rerunning after partial failure,
and checks that the saved insights exist. Review event volume and retention in
project settings before opening the site. Website events alone do not establish
app activation or retention.

PostHog recommends a reverse proxy to improve delivery through blockers. Its
managed proxy is the first option to assess for this static site. Enabling one
requires a verified project/domain configuration, extending the host validation
and checking that consent still gates every request. A proxy is not configured
by this integration. Do not turn off Cloudflare Access to make analytics work.

## Verification

`pnpm check:marketing` includes consent, data filtering, dashboard provisioner
and feedback endpoint regressions (`scripts/test-feedback.mjs`, a fake PostHog). `pnpm build:marketing` validates the generated website and discovery
files. For a local browser test, run the collector and development server:

```sh
node apps/marketing/scripts/analytics-collector.mjs
PUBLIC_POSTHOG_LOCAL_TEST=true pnpm --filter @glyvox/marketing dev
```

Use the actual address printed by Astro. The development-only flag fixes the
project token to `phc_localfixture`, routes to `127.0.0.1:4329`, and marks events
`local-test`. The production build removes this branch. Inspect the collector's
`/results` for zero requests before consent, one pageview after allowing,
intent events, sanitized URL/UTM data, and no new requests after withdrawal.
Check the notice and privacy page at desktop and mobile widths.

After a separately authorized deployment, verify the exact deployed build and
real events in the intended project's Activity/Web Analytics. A local collector
or a successful build does not prove PostHog ingestion or a saved live dashboard.

## Official references

Reviewed 2026-10-05 against `posthog-js` 1.435.8:

- [Astro integration](https://posthog.com/docs/libraries/astro), shared layout and pageview handling.
- [JavaScript configuration](https://posthog.com/docs/libraries/js/config), explicit defaults and capture controls.
- [Data collection](https://posthog.com/docs/privacy/data-collection), consent and storage controls.
- [Web Analytics](https://posthog.com/docs/web-analytics), acquisition and goals.
- [Reverse proxy](https://posthog.com/docs/advanced/proxy), delivery recommendation.
- [Dashboards API](https://posthog.com/docs/api/dashboards) and [Insights API](https://posthog.com/docs/api/insights), provisioning and permissions.
