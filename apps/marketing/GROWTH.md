# Private growth report

From the repository root, run `python3 -B apps/marketing/scripts/growth/collect.py`
daily on the maintainer Mac with the existing ixchen0123 GitHub CLI session.
The script does not sign in. The owner-only directory
`~/Library/Application Support/Glyvox Growth/` holds history.json and the
standalone index.html. Keep both private and out of the site and repository.
Use `--render` for offline rendering. Failures retain the last successful
source, mark it stale and exit nonzero. A later run backfills available traffic.
GitHub [traffic](https://docs.github.com/en/rest/metrics/traffic) covers a rolling
14 days. Do not sum rolling totals or daily uniques. Stars, open issues, pull
requests, forks, top paths and referrers, and public release asset counts are
daily UTC snapshots. Repeated runs replace that day's values.

## Counters

The site sends only enumerated event, language, page and optional guide target
in one header on an empty same-origin POST. It omits credentials and referrer.
The feedback page is excluded. Views count visible loads. Copy, play, profile,
pipeline, disclosure and navigation counts describe controls, not outcomes.
Download routes redirect to one public DMG, including without JavaScript.
Only the five website placements per language and the README have routes.
Keep update feeds, metadata, CLI, release checks and asset URLs direct.

Production alone can write. Each request atomically increments a UTC total
and separate marginal counts in D1. Never add the dimensions together. The
country of a download is approximate. Country groups below five per day and
entry type are combined before local export. There are no IDs, IP addresses,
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
The probes never follow the download redirect and opt out of counting. No public
test traffic should be counted: send `DNT: 1` with any manual request. Verify
aggregates privately through the report.

`scripts/growth/prepare.py` did the setup: `--database-id ID` writes the binding
and `--readme` verifies the live redirect, then switches the README's download
link to it. Use it again only if the database is recreated.
