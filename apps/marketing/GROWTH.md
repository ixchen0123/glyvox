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

## Activation

Only after explicit authorization for provisioning, deployment and push,
use the existing Cloudflare account from this directory. Keep the hosting
analytics settings unchanged. Do not add a binding to dev.

1. Create the dedicated D1 with `pnpm exec wrangler d1 create glyvox-growth`
   and apply `worker/growth.sql` with `pnpm exec wrangler d1 execute glyvox-growth --remote --file worker/growth.sql`.
2. Run `python3 -B scripts/growth/prepare.py --database-id ID` using the
   returned UUID. This stages the production binding and enables collection
   by the private report. Without that binding the Worker stores nothing.
3. Check and build the site, verify the preview and follow the repository
   merge and deployment process. Check the published site with
   `python3 -B scripts/check-search.py --base-url https://glyvox.com`.
   The probes never follow the download redirect and opt out of counting.
4. Only then run `python3 -B scripts/growth/prepare.py --readme` in the
   working branch. It verifies the live redirect before switching the link.
   Merge the README through the normal checks before pushing. Keep the
   redirect working independently of the database. Verify the first real
   aggregates privately. No public test traffic should be counted.
