# Private growth report

Only the owner can view https://dash.glyvox.com/. Protect the entire hostname
with a separate Cloudflare Access policy requiring the owner's exact email and
Google provider. Never reuse the dev allowlist. The Worker also checks the signed
Access assertion, issuer, application audience and the private `OWNER` binding.
Keep workers.dev and previews disabled. The response must never be cached.

Use `apps/marketing` as the working directory for these commands. Initialize
the private D1 with `pnpm exec wrangler d1 execute glyvox-dashboard --config dash/wrangler.jsonc --remote --file dash/schema.sql`.
Provision `OWNER` and `ACCESS_ISSUER` (the team's `https://<team>.cloudflareaccess.com`
address) privately with `pnpm exec wrangler secret put <name> --config dash/wrangler.jsonc`
before deploying, and keep both out of source control. A deploy fails while either is
missing, and the Worker denies every request without a valid issuer.
Deploy only this Worker with `pnpm exec wrangler deploy --config dash/wrangler.jsonc`.
Verify anonymous denial and authenticated refresh on the custom domain.

At minute 34 each hour UTC, the Worker snapshots GitHub repository and release
counts into `glyvox-dashboard`, and the running total of each website action into
its `site_hours` table. The first owner visit also starts a sync if none has run.
Each page load queries the website aggregates in `glyvox-growth` directly, which
also gives the hour in progress. The visible page refreshes at minute 41,
after the Mac's fill.

The 24-hour and 7-day ranges read every snapshot of the last eight days: a bar is
what was added between two snapshots, labelled with the viewer's local times, so a
missed sync shows as one wider, lighter bar at its hourly average and is never split.
Longer ranges, GitHub traffic and every breakdown use UTC days, with the last
snapshot per day and source. Hourly website rows hold totals per action only,
never by page, language or country, which could single out one visit, and are
deleted after 90 days. A failed sync
keeps the latest successful value and reports the gap. An owner visit retries
failed sources after five minutes. The Mac can also fill a failed public source
until the Worker succeeds again.

GitHub [traffic](https://docs.github.com/en/rest/metrics/traffic) requires
read access to Administration on this repository. The same credential
authenticates the project and release requests to avoid shared anonymous
rate limits. Restrict it to this repository and grant only read access to
Administration, Metadata, Pull requests and Contents. Until a dedicated,
repository-scoped `GITHUB_TRAFFIC` Worker secret is provisioned, the maintainer
Mac runs `python3 -B dash/bridge.py` hourly with its existing ixchen0123 CLI
session for views, clones, paths and referrers. It writes aggregates only,
skipping sources already synchronized in the cloud. Never copy the local login
to the Worker. When the Mac is unavailable, private traffic may become stale.
The next run restores available daily totals within GitHub's rolling 14 days.
Do not sum rolling totals or daily uniques. Missed hourly snapshots and
historical top lists cannot be reconstructed.

The Mac tile (按下載（Mac）) shows website download presses by Macs beside the
unchanged total, which also counts requests from systems Glyvox cannot run on
(AD-239). It reads the daily `os` counts, so it has no hourly view. On a day with fewer than five Mac
downloads, or before systems were counted, it shows a range: the certain count
and the most it can be. It still counts requests, not people: a program can claim
to be a Mac, and an iPad asking for desktop pages looks like one.

Beside the presses, two tiles show actual downloads (實際下載, AD-282): how much
GitHub's download counts of the release DMGs grew between snapshots. No new data is
collected. A press only asks for the file; these count files GitHub served.

- 官網檔案 is `Glyvox.dmg`, which the website and README link to. People can also take
  it from the release page.
- 全部檔案 adds the versioned DMGs, which in-app updates and Homebrew use, so it is
  not a count of new users.
- Each release downloads its own files several times to check them, before and after
  publication (4 to 8 each so far), and GitHub cannot tell those from visitors. All a
  file had counted by the first snapshot an hour or more after its release is shown
  in the lighter color and left out of the lower number. Visitors in that time are
  left out with it, and any later check of our own still counts.
- New files start from zero, and a file that is deleted or returns never adds its
  earlier downloads again.
- A UTC day closes with a snapshot from its last two hours, usually minute 34 of the
  last one, so a day can be off by the downloads after it. Without such a snapshot
  the day and the next share one lighter bar and one table row. A time no snapshot
  covers stays empty, never zero.

The website group's rate, actual downloads of `Glyvox.dmg` per 100 views, uses only
the days both are known and is a range while release checks are in it. It is hidden
under 100 views and when release checks could be more than half of the downloads. It
divides two separate totals: some of those files were taken from GitHub or the README.

## Optional local archive

Run `python3 -B scripts/growth/collect.py` for an independent local snapshot
or add `--render` to render offline. Keep history.json and index.html in the
owner-only `~/Library/Application Support/Glyvox Growth/` directory outside
the public site and repository. This page has daily data only: it takes each
day's snapshot as the end of that day, and leaves everything a new file had counted
by its first one out of the lower number. Use `python3 -B dash/bridge.py --seed`
only for the initial aggregate import.

## Counters

The site sends only enumerated event, language, page and optional guide target
in one header on an empty same-origin POST. It omits credentials and the
referrer header. A page view alone adds two more headers: the referrer's host
name (`X-Glyvox-Source`, `none` without one, never a path or query) and whether
the screen takes touch (`X-Glyvox-Touch`, which tells iPadOS from a Mac).
The feedback page is excluded. Views count visible loads. Copy, play, profile,
pipeline, disclosure and navigation counts describe controls, not outcomes.
Copy counts the key that copies the download link. Phones that open the share
sheet instead are not counted, so fewer copies do not mean fewer links taken.
Download routes redirect to one public DMG, including without JavaScript.
Only the five website placements per language and the README have routes.
Keep update feeds, metadata, CLI, release checks and asset URLs direct.

Production alone can write. Each request atomically increments a UTC total
and separate marginal counts in D1. Never add the dimensions together. The
dimensions are fixed lists in `worker/growth-classify.ts`, reduced on the
request from what it already carries, and the inputs themselves are never
stored (2026-12-21 decision):

| Dimension          | Counted for                    | From                                  | Labels                                                                                            |
| ------------------ | ------------------------------ | ------------------------------------- | ------------------------------------------------------------------------------------------------- |
| `page`, `language` | views, actions, site downloads | the page                              | site pages, five languages                                                                        |
| `target`           | guide opens                    | the link                              | guide slugs                                                                                       |
| `country`          | views, downloads, README       | `request.cf.country`                  | ISO codes, `unknown`                                                                              |
| `source`           | views                          | referrer host                         | google, bing, duckduckgo, brave, ai, github, hackernews, reddit, x, search, internal, web, direct |
| `device`           | views, downloads, README       | user agent, touch, `Sec-CH-UA-Mobile` | desktop, mobile, tablet                                                                           |
| `os`               | views, downloads, README       | user agent, touch                     | macos, windows, ios, android, linux, unlisted                                                     |
| `browser`          | views, downloads, README       | user agent                            | inapp, edge, opera, samsung, firefox, chrome, safari, unlisted                                    |
| `locale`           | views                          | first `Accept-Language` entry         | en, zh-hant, zh-hans, ja, ko, es, pt, fr, de, it, ru, unlisted                                    |

`unlisted` is a category outside the list; `other` is only the merge of small
groups. Countries are approximate. Groups below five per day, entry type and dimension
in `country`, `source`, `device`, `os`, `browser` and `locale` are combined
before display or local export. A new dimension rebuilds the table's CHECK
list with a migration like `worker/growth-v2.sql`, applied before the Worker that
writes it: `pnpm exec wrangler d1 execute glyvox-growth --remote --file worker/growth-v2.sql`.
Deliberately not counted: time on page, bounce, entry and exit pages, paths
through the site, new or returning visitors and conversion per visitor (each
needs a session or identifier), city or region (too fine), screen size beyond
the device class, referrer paths or search terms, campaign query parameters
(requests with a query are not counted), and any pairing of two dimensions. There are no IDs, IP addresses,
timestamps of individual events, cookies, sessions or query strings in the
custom store. No public reads. DNT, GPC, detected bots, prefetch and HEAD
are excluded. Throttling is keyed by action at each edge. Blocking, outages,
undetected bots, retries, shared links and opt-outs bias the totals. GitHub
attachment counts may include verification and updates. None of these are
installs, user journeys, motives or attributable stars.

## Production

Authorized by the maintainer and enabled on 2026-12-21. The production Worker
binds the private D1 `glyvox-growth` as `GROWTH` (`wrangler.jsonc`), with the one
table in `worker/growth.sql`. Without that binding the Worker stores nothing and
the download redirects still work. Never bind dev, and keep the hosting analytics
settings unchanged.

After a deployment run `python3 -B scripts/check-search.py --base-url https://glyvox.com`.
The automated checks (`check-search.py`, `check-live.mjs`, `indexnow.mjs`) send
`DNT: 1` with every request, never follow the download redirect and are not counted.
Keep that in any new check, and send `DNT: 1` with any manual request.

A browser is counted: opening the production site to look at it adds views, and
trying its controls or download keys adds those too. People and agents judge pages
in a local preview (`pnpm preview:marketing`, or a copy of `dist/`) or on the
development site, neither of which can write production counts. Confirm a production
deployment with the checks above. If production must be seen in a browser, use one
that sends Global Privacy Control or Do Not Track. Verify aggregates privately
through the report.

`scripts/growth/prepare.py` did the setup: `--database-id ID` writes the binding
and `--readme` verifies the live redirect, then switches the README's download
link to it. Use it again only if the database is recreated.
