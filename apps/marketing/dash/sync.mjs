const repository = "ixchen0123/glyvox";
const api = "https://api.github.com/repos/" + repository;
export const traffic = ["views", "clones", "paths", "sources"];
export const sources = ["repo", "assets", ...traffic];

async function github(path, token) {
  const response = await fetch(api + path, {
    headers: {
      "User-Agent": "Glyvox-Growth",
      Accept: "application/vnd.github+json",
      ...(token ? { Authorization: "Bearer " + token } : {}),
    },
    redirect: "manual",
    signal: AbortSignal.timeout(12000),
  });
  if (!response.ok) throw Error("GitHub " + response.status);
  return {
    value: await response.json(),
    link: response.headers.get("Link") || "",
  };
}
const number = (n) => {
  if (!Number.isSafeInteger(n) || n < 0) throw Error("Invalid count");
  return n;
};
const counts = (r) => ({ count: number(r.count), uniques: number(r.uniques) });
function pathLabel(path) {
  const value = path.split("?")[0].replace(/^\/ixchen0123\/glyvox(?=\/|$)/, "");
  if (
    ["", "/", "/blob/main/CONTRIBUTING.md", "/blob/main/docs/cli.md"].includes(
      value,
    )
  )
    return value || "/";
  const kind = value.split("/")[1];
  return [
    "issues",
    "pulls",
    "releases",
    "stargazers",
    "tree",
    "blob",
    "edit",
  ].includes(kind)
    ? kind
    : "其他";
}
export async function readSource(source, token) {
  if (source === "repo") {
    const { value: r } = await github("", token);
    const { value, link } = await github("/pulls?state=open&per_page=1", token);
    const last = link.match(/[?&]page=(\d+)[^>]*>; rel="last"/);
    const prs = number(last ? Number(last[1]) : value.length);
    return {
      stars: number(r.stargazers_count),
      forks: number(r.forks_count),
      issues: number(r.open_issues_count - prs),
      prs,
    };
  }
  if (source === "assets") {
    const out = [];
    for (let page = 1; page <= 10; page++) {
      const { value, link } = await github(
        "/releases?per_page=100&page=" + page,
        token,
      );
      for (const r of value)
        if (!r.draft)
          for (const a of r.assets)
            if (/\.dmg$/i.test(a.name))
              out.push({
                tag: r.tag_name,
                id: a.id,
                name: a.name,
                published: r.published_at,
                count: number(a.download_count),
              });
      if (!link.includes('rel="next"')) return out;
    }
    throw Error("Release pagination limit");
  }
  if (!traffic.includes(source) || !token)
    throw Error("Traffic requires separate permission");
  const popular = source === "paths" || source === "sources";
  const { value } = await github(
    "/traffic/" +
      (popular
        ? "popular/" + (source === "paths" ? "paths" : "referrers")
        : source),
    token,
  );
  if (popular)
    return value.map((r) => ({
      ...counts(r),
      label:
        source === "paths"
          ? pathLabel(r.path)
          : /^[a-z0-9.-]{1,80}$/i.test(r.referrer)
            ? r.referrer.toLowerCase()
            : "其他",
    }));
  return {
    ...counts(value),
    daily: Object.fromEntries(
      value[source].map((r) => [
        r.timestamp.slice(0, 10),
        [number(r.count), number(r.uniques)],
      ]),
    ),
  };
}

export const insert = `INSERT INTO snapshots(source,hour,stamp,payload,origin)
 VALUES(?,?,?,?,?) ON CONFLICT(source,hour) DO UPDATE SET
 stamp=excluded.stamp,payload=excluded.payload,origin=excluded.origin
 WHERE excluded.stamp>snapshots.stamp`;
const insertSite = `INSERT INTO site_hours(hour,stamp,payload) VALUES(?,?,?)
 ON CONFLICT(hour) DO UPDATE SET stamp=excluded.stamp,payload=excluded.payload
 WHERE excluded.stamp>site_hours.stamp`;
// Running totals per action only, never by page, language or country.
async function siteTotals(env) {
  const { results } = await env.GROWTH.prepare(
    "SELECT event,SUM(n) AS n FROM growth WHERE dimension='total' GROUP BY event",
  ).all();
  return Object.fromEntries(results.map((r) => [r.event, number(r.n)]));
}
export async function synchronize(
  env,
  now = new Date(),
  selected = [...sources, "site"],
) {
  const stamp = now.toISOString(),
    hour = stamp.slice(0, 13);
  const failures = [];
  const results = await Promise.all(
    selected.map(async (source) => {
      let status = "ok",
        writes = [];
      if (traffic.includes(source) && !env.GITHUB_TRAFFIC) status = "bridge";
      else
        try {
          if (source === "site") {
            const payload = JSON.stringify(await siteTotals(env));
            writes.push(
              env.REPORT.prepare(insertSite).bind(hour, stamp, payload),
              env.REPORT.prepare(
                "DELETE FROM site_hours WHERE hour<date(?,'-90 days')",
              ).bind(stamp),
            );
          } else {
            const payload = await readSource(source, env.GITHUB_TRAFFIC);
            writes.push(
              env.REPORT.prepare(insert).bind(
                source,
                hour,
                stamp,
                JSON.stringify(payload),
                "cloud",
              ),
            );
          }
        } catch (error) {
          failures.push(source);
          const code = /^GitHub (\d{3})$/.exec(error.message)?.[1];
          status =
            "failed:" +
            (code || (error.name === "TimeoutError" ? "timeout" : "response"));
        }
      writes.push(
        env.REPORT.prepare(
          `INSERT INTO sync_state(source,attempt,status) VALUES(?,?,?)
 ON CONFLICT(source) DO UPDATE SET attempt=excluded.attempt,status=excluded.status
 WHERE excluded.attempt>=sync_state.attempt`,
        ).bind(source, stamp, status),
      );
      return writes;
    }),
  );
  await env.REPORT.batch(results.flat());
  if (failures.length)
    throw Error("Synchronization failed: " + failures.join(", "));
}

const recentHours = "hour>=strftime('%Y-%m-%dT%H','now','-8 days')";
// Every hourly snapshot after the first keeps only the files that changed.
function changes(rows) {
  const seen = new Map();
  return rows.map((r) => {
    const files = JSON.parse(r.payload).filter(
      (a) => seen.get(a.id) !== a.count,
    );
    for (const a of files) seen.set(a.id, a.count);
    return [r.stamp, files.map(({ id, name, count }) => ({ id, name, count }))];
  });
}
// What each file had counted in the first snapshot an hour or more after its
// release, or so far when there is none. Releasing downloads every file a few
// times to check it, and GitHub cannot tell those from a visitor's.
async function earlyDownloads(env, rows) {
  const settled = {};
  for (const r of rows)
    for (const { id, published } of JSON.parse(r.payload))
      if (published)
        settled[id] = new Date(Date.parse(published) + 3600000).toISOString();
  const { results } = await env.REPORT.prepare(
    `SELECT stamp,payload FROM snapshots WHERE source='assets' AND hour IN (
 SELECT (SELECT hour FROM snapshots
 WHERE source='assets' AND hour>=substr(value,1,13) AND stamp>=value
 ORDER BY hour LIMIT 1) FROM json_each(?)) ORDER BY hour`,
  )
    .bind(JSON.stringify([...new Set(Object.values(settled))]))
    .all();
  const early = {};
  for (const r of results)
    for (const { id, count } of JSON.parse(r.payload))
      if (r.stamp >= settled[id]) early[id] ??= count;
  for (const { id, count } of JSON.parse(rows.at(-1).payload))
    if (settled[id]) early[id] ??= count;
  return early;
}

export async function history(env) {
  const h = { failed: [], updated: {}, bridge: [] };
  const [state, hourly, siteHours, snaps] = await env.REPORT.batch([
    env.REPORT.prepare("SELECT * FROM sync_state"),
    env.REPORT.prepare(
      `SELECT source,stamp,payload FROM snapshots
 WHERE source IN ('repo','assets') AND ${recentHours} ORDER BY hour`,
    ),
    env.REPORT.prepare(
      `SELECT stamp,payload FROM site_hours WHERE ${recentHours} ORDER BY hour`,
    ),
    env.REPORT.prepare(`WITH recent AS (
 SELECT source,MAX(hour) hour FROM snapshots WHERE hour>=date('now','-104 days')
 GROUP BY source,substr(hour,1,10)
 UNION SELECT source,MAX(hour) hour FROM snapshots GROUP BY source)
 SELECT s.* FROM snapshots s JOIN recent USING(source,hour) ORDER BY s.hour`),
  ]);
  const from = (source) => hourly.results.filter((r) => r.source === source);
  h.hours = {
    repo: from("repo").map((r) => [r.stamp, JSON.parse(r.payload)]),
    files: changes(from("assets")),
    site: siteHours.results.map((r) => [r.stamp, JSON.parse(r.payload)]),
  };
  const files = snaps.results.filter((r) => r.source === "assets");
  h.taken = Object.fromEntries(
    files.map((r) => [r.stamp.slice(0, 10), r.stamp]),
  );
  if (files.length) h.early = await earlyDownloads(env, files);
  for (const r of snaps.results) {
    const value = JSON.parse(r.payload);
    const daily = value.daily;
    delete value.daily;
    const day = r.stamp.slice(0, 10);
    (h[r.source] ??= {})[day] = value;
    if (daily) Object.assign((h["daily_" + r.source] ??= {}), daily);
    h.updated[r.source] = r.stamp;
    if (r.origin === "bridge" && !h.bridge.includes(r.source))
      h.bridge.push(r.source);
    if (r.origin === "cloud") h.bridge = h.bridge.filter((k) => k !== r.source);
  }
  if (!state.results.length && !env.GITHUB_TRAFFIC) h.bridge = [...traffic];
  for (const r of state.results) {
    if (
      r.status.startsWith("failed") &&
      (!h.updated[r.source] || h.updated[r.source] < r.attempt)
    )
      h.failed.push(r.source);
    if (r.status === "bridge" && !h.bridge.includes(r.source))
      h.bridge.push(r.source);
  }
  h.attempt =
    state.results
      .map((r) => r.attempt)
      .sort()
      .at(-1) ??
    Object.values(h.updated).sort().at(-1) ??
    new Date().toISOString();
  try {
    const { results } = await env.GROWTH.prepare(
      `SELECT day,event,dimension,
 CASE WHEN dimension IN ('country','source','device','os','browser','locale') AND n<5 THEN 'other' ELSE bucket END AS label,
 SUM(n) AS n FROM growth
 WHERE day>=date('now',CASE dimension WHEN 'total' THEN '-179 days' ELSE '-89 days' END)
 GROUP BY 1,2,3,4 ORDER BY day`,
    ).all();
    h.site = results;
    h.updated.site = new Date().toISOString();
    // The hour in progress.
    h.hours.site.push([h.updated.site, await siteTotals(env)]);
  } catch {
    if (!h.failed.includes("site")) h.failed.push("site");
  }
  return h;
}
