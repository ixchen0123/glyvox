import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import { authorized } from "./auth.mjs";
import { history, synchronize } from "./sync.mjs";

test("only the correct signed Access application and owner can read", async (t) => {
  const algorithm = { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" };
  const keys = await crypto.subtle.generateKey(
    {
      ...algorithm,
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
    },
    false,
    ["sign", "verify"],
  );
  const jwk = await crypto.subtle.exportKey("jwk", keys.publicKey);
  t.mock.method(globalThis, "fetch", async (url, options) => {
    assert.equal(
      url,
      "https://example.cloudflareaccess.com/cdn-cgi/access/certs",
    );
    assert.equal(options.redirect, "manual");
    return Response.json({ keys: [{ ...jwk, kid: "test" }] });
  });
  const owner = "owner@example.org";
  const enc = (v) => Buffer.from(JSON.stringify(v)).toString("base64url");
  const claims = {
    sub: "fixture",
    type: "app",
    email: owner,
    iss: "https://example.cloudflareaccess.com",
    aud: ["4ea6bce0ada252b1f94b2b74031fbd7dadd1f8eb1c220d1877e4d6c606215c6a"],
    exp: Date.now() / 1000 + 60,
  };
  const env = {
    OWNER: owner,
    ACCESS_ISSUER: "https://example.cloudflareaccess.com",
  };
  const check = async (change = {}, invalid = false, settings = env) => {
    const data =
      enc({ alg: "RS256", kid: "test" }) + "." + enc({ ...claims, ...change });
    const sig = await crypto.subtle.sign(
      algorithm,
      keys.privateKey,
      Buffer.from(invalid ? "wrong" : data),
    );
    return authorized(
      new Request("https://dash.glyvox.com/", {
        headers: {
          "Cf-Access-Jwt-Assertion":
            data + "." + Buffer.from(sig).toString("base64url"),
        },
      }),
      settings,
    );
  };
  assert.equal(await check(), true);
  for (const change of [
    { email: "visitor@example.org" },
    { type: "service" },
    { aud: ["dev"] },
    { exp: 0 },
    { iss: "https://example.org" },
    { nbf: Date.now() },
  ])
    assert.equal(await check(change), false);
  assert.equal(await check({}, true), false);
  // A missing or foreign tenant denies everyone instead of trusting its keys.
  for (const ACCESS_ISSUER of [
    undefined,
    "",
    "https://example.org",
    "https://example.cloudflareaccess.com.example.org",
  ])
    assert.equal(
      await check({ iss: ACCESS_ISSUER }, false, { ...env, ACCESS_ISSUER }),
      false,
    );
  assert.equal(
    await authorized(
      new Request("https://dash.glyvox.com/", {
        headers: { "Cf-Access-Authenticated-User-Email": owner },
      }),
      env,
    ),
    false,
  );
});

function database(path) {
  const db = new DatabaseSync(":memory:");
  db.exec(readFileSync(new URL(path, import.meta.url), "utf8"));
  return {
    db,
    prepare(sql) {
      const stmt = db.prepare(sql);
      const run = (...args) => ({ results: stmt.all(...args) });
      return {
        bind: (...args) => ({ all: () => run(...args) }),
        all: () => run(),
      };
    },
    batch: async (queries) => queries.map((q) => q.all()),
  };
}
function fixture(t) {
  const env = {
    REPORT: database("./schema.sql"),
    GROWTH: database("../worker/growth.sql"),
  };
  const previous = globalThis.fetch;
  t.after(() => {
    globalThis.fetch = previous;
    env.REPORT.db.close();
    env.GROWTH.db.close();
  });
  globalThis.fetch = async (url, options) => {
    assert.equal(options.redirect, "manual");
    const path = new URL(url).pathname.split("/").at(-1);
    const values = {
      glyvox: { stargazers_count: 6, forks_count: 1, open_issues_count: 5 },
      pulls: [{}],
      releases: [
        {
          tag_name: "v1",
          published_at: "2026-12-19T03:00:00Z",
          assets: [{ name: "Glyvox.dmg", id: 1, download_count: 3 }],
        },
      ],
      views: {
        count: 7,
        uniques: 3,
        views: [{ timestamp: "2026-12-19T00:00:00Z", count: 7, uniques: 3 }],
      },
      clones: { count: 0, uniques: 0, clones: [] },
      paths: [{ path: "/ixchen0123/glyvox/tree/hidden", count: 4, uniques: 2 }],
      referrers: [
        { referrer: "https://example.org/hidden", count: 4, uniques: 2 },
      ],
    };
    return Response.json(values[path], {
      headers:
        path === "pulls"
          ? { link: '<https://api.github.com/?page=3>; rel="last"' }
          : {},
    });
  };
  return env;
}

test("hourly upsert, privacy threshold and stale snapshots on outage", async (t) => {
  const env = fixture(t);
  env.GROWTH.db.exec(
    "INSERT INTO growth VALUES(date('now'),'download','country','JP',4),(date('now'),'download','country','TW',5)",
  );
  const now = new Date(),
    day = now.toISOString().slice(0, 10);
  await synchronize(env, now);
  await synchronize(env, now);
  assert.equal(
    env.REPORT.db.prepare("SELECT COUNT(*) n FROM snapshots").get().n,
    2,
  );
  const h = await history(env);
  assert.equal(h.bridge.length, 4);
  assert.deepEqual(h.repo[day], { stars: 6, forks: 1, issues: 2, prs: 3 });
  assert.deepEqual(h.site.map((r) => r.label).sort(), ["TW", "other"]);
  const working = globalThis.fetch;
  globalThis.fetch = async () => new Response(null, { status: 403 });
  await assert.rejects(synchronize(env, new Date(+now + 3600000)));
  const after = await history(env);
  assert.deepEqual(after.repo, h.repo);
  assert.deepEqual(after.failed.sort(), ["assets", "repo"]);
  globalThis.fetch = working;
  await synchronize(env, new Date(+now + 3700000), ["assets"]);
  const retried = await history(env);
  assert.deepEqual(retried.failed, ["repo"]);
  assert.deepEqual(
    retried.assets[Object.keys(retried.assets).sort().at(-1)],
    h.assets[day],
  );
});

test("private Traffic is aggregated and cloud reads supersede bridge", async (t) => {
  const env = fixture(t);
  env.GITHUB_TRAFFIC = "test-only";
  await synchronize(env);
  const h = await history(env);
  assert.deepEqual(h.daily_views["2026-12-19"], [7, 3]);
  assert.equal(h.bridge.length, 0);
  assert.ok(!JSON.stringify(h).includes("hidden"));
  assert.ok(!JSON.stringify(h).includes("test-only"));
});

test("hourly changes: totals only, published files, the hour in progress", async (t) => {
  const env = fixture(t);
  const add = (event, dimension, bucket, n) =>
    env.GROWTH.db
      .prepare(
        "INSERT INTO growth VALUES(date('now'),?,?,?,?) ON CONFLICT DO UPDATE SET n=n+excluded.n",
      )
      .run(event, dimension, bucket, n);
  const now = Date.now();
  add("visit", "total", "all", 3);
  add("visit", "page", "home", 3);
  await synchronize(env, new Date(now - 2 * 3600000));
  add("visit", "total", "all", 2);
  const github = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    if (!String(url).includes("/releases")) return github(url, options);
    const file = (tag_name, id, download_count) => ({
      tag_name,
      assets: [{ name: "Glyvox.dmg", id, download_count }],
    });
    return Response.json([file("v2", 2, 4), file("v1", 1, 5)]);
  };
  await synchronize(env, new Date(now - 3600000));
  add("visit", "total", "all", 1);
  const { hours } = await history(env);
  assert.deepEqual(
    hours.site.map(([, totals]) => totals),
    [{ visit: 3 }, { visit: 5 }, { visit: 6 }],
  );
  const file = (id, count) => ({ id, name: "Glyvox.dmg", count });
  assert.deepEqual(
    hours.files.map(([, changed]) => changed),
    [[file(1, 3)], [file(2, 4), file(1, 5)]],
  );
  assert.deepEqual(hours.repo[1][1], { stars: 6, forks: 1, issues: 2, prs: 3 });
  await synchronize(env, new Date(now + 91 * 86400000), ["site"]);
  assert.equal(
    env.REPORT.db.prepare("SELECT COUNT(*) n FROM site_hours").get().n,
    1,
  );
});

test("visitor categories under five merge into other before they leave D1", async (t) => {
  const env = fixture(t);
  const add = (event, dimension, bucket, n) =>
    env.GROWTH.db
      .prepare("INSERT INTO growth VALUES(date('now'),?,?,?,?)")
      .run(event, dimension, bucket, n);
  add("visit", "total", "all", 40);
  add("visit", "page", "privacy", 1);
  for (const [dimension, big, small] of [
    ["country", "TW", "LI"],
    ["source", "google", "reddit"],
    ["device", "desktop", "tablet"],
    ["os", "macos", "linux"],
    ["browser", "safari", "opera"],
    ["locale", "zh-hant", "ko"],
  ]) {
    add("visit", dimension, big, 9);
    add("visit", dimension, small, 2);
  }
  const { site } = await history(env);
  const labels = site.map((r) => r.label);
  for (const kept of [
    "TW",
    "google",
    "desktop",
    "macos",
    "safari",
    "zh-hant",
    "privacy",
  ])
    assert.ok(labels.includes(kept), kept);
  for (const hidden of ["LI", "reddit", "tablet", "linux", "opera", "ko"])
    assert.ok(!labels.includes(hidden), hidden);
});

const page = readFileSync(
  new URL("../scripts/growth/dashboard.html", import.meta.url),
  "utf8",
);
/** Functions of the page's own script, given what they read around them. */
function pageFunctions(names, scope = {}) {
  const sources = names.map(
    (name) =>
      page.match(new RegExp(`function ${name}\\([\\s\\S]*?\\n {6}\\}`))[0],
  );
  return new Function(
    ...Object.keys(scope),
    `${sources.join("\n")}\nreturn { ${names.join(", ")} };`,
  )(...Object.values(scope));
}

test("Mac downloads are a range where a day's systems are merged or missing", () => {
  const { macDownloads: mac } = pageFunctions(["macDownloads"]);
  // [at most, certain]
  assert.deepEqual(mac(45, { macos: 10, windows: 35 }), [10, 10]);
  assert.deepEqual(mac(21, { macos: 9, linux: 8, other: 4 }), [9, 9]);
  assert.deepEqual(mac(7, { other: 7 }), [4, 0]);
  assert.deepEqual(mac(3, { other: 3 }), [3, 0]);
  assert.deepEqual(mac(12, { windows: 12 }), [0, 0]);
  assert.deepEqual(mac(58, { macos: 10, windows: 35 }), [23, 10]);
  assert.deepEqual(mac(27), [27, 0]);
  assert.deepEqual(mac(0), [0, 0]);
});

const HOUR = 3600000,
  DAY = 24 * HOUR;
const spans = (b, step) => b.to - b.from >= 1.5 * step;

test("a release's own checks are told apart from later downloads", async (t) => {
  const env = fixture(t);
  const start = Math.floor(Date.now() / HOUR) * HOUR - 10 * HOUR + 34 * 60000;
  const published = new Date(start + 0.6 * HOUR).toISOString();
  const releases = [];
  globalThis.fetch = async (url) => {
    assert.match(String(url), /\/releases\?/);
    return Response.json(releases);
  };
  const sync = async (hour, counts) => {
    releases.splice(
      0,
      Infinity,
      ...Object.entries(counts).map(([tag, [plain, versioned]]) => ({
        tag_name: tag,
        published_at: tag === "old" ? "2026-01-01T00:00:00Z" : published,
        assets: [
          { name: "Glyvox.dmg", id: tag + 1, download_count: plain },
          { name: `Glyvox-${tag}.dmg`, id: tag + 2, download_count: versioned },
        ],
      })),
    );
    await synchronize(env, new Date(start + hour * HOUR), ["assets"]);
  };
  await sync(0, { old: [10, 20] });
  // GitHub counts late: the checks of a release can miss its first snapshot.
  await sync(1, { old: [11, 20], new: [0, 0] });
  const open = await history(env);
  assert.deepEqual(open.early, { old1: 10, old2: 20, new1: 0, new2: 0 });
  await sync(2, { old: [11, 20], new: [5, 7] });
  await sync(3, { old: [11, 21], new: [6, 7] });
  // The next snapshots failed.
  await sync(7, { old: [11, 21], new: [9, 8] });

  const h = await history(env);
  assert.deepEqual(h.early, { old1: 10, old2: 20, new1: 5, new2: 7 });
  const { fileBins } = pageFunctions(["fileBins"]);
  const rows = h.hours.files.map(([at, files]) => [Date.parse(at), files]);
  const bins = (only) =>
    fileBins(rows, only, h.early).map((b) => [
      (b.to - b.from) / HOUR,
      b.value,
      b.part,
    ]);
  assert.deepEqual(bins("Glyvox.dmg"), [
    [1, 1, 1],
    [1, 5, 0],
    [1, 1, 1],
    [4, 3, 3],
  ]);
  assert.deepEqual(bins(), [
    [1, 1, 1],
    [1, 12, 0],
    [1, 2, 2],
    [4, 4, 4],
  ]);
});

test("files that come, go or return never add their old downloads again", () => {
  const { fileBins } = pageFunctions(["fileBins"]);
  const file = (id, count) => ({ id, name: "Glyvox.dmg", count });
  const values = fileBins([
    [0, [file(1, 100)]],
    [1, [file(2, 6)]],
    [2, [file(1, 103), file(2, 5)]],
    [3, [file(1, 103), file(2, 7)]],
  ]).map((b) => [b.value, b.part]);
  // Without release counts, all a new file had when first seen is uncertain.
  assert.deepEqual(values, [
    [6, 0],
    [3, 3],
    [1, 1],
  ]);
});

test("a period shows missing days as unknown and shares a gap's downloads", () => {
  const { within } = pageFunctions(["within"], { DAY, spans });
  const bins = [
    { from: 2 * DAY, to: 3 * DAY, value: 4, part: 4 },
    { from: 3 * DAY, to: 5 * DAY, value: 6, part: 5 },
  ];
  assert.deepEqual(within(bins, DAY, 5 * DAY, DAY), [
    { from: DAY, to: 2 * DAY, value: null },
    ...bins,
  ]);
  // Half of the last bin lies outside, so none of it is certain.
  assert.deepEqual(within(bins, 2 * DAY, 4 * DAY, DAY), [
    bins[0],
    { ...bins[1], part: 0 },
  ]);
});

test("the download rate needs enough views and few release checks", () => {
  const days = ["2027-01-01", "2027-01-02", "2027-01-03"];
  const rate = (bins, views, siteStart = days[0]) =>
    pageFunctions(["downloadRate"], {
      metrics: [{ id: "plain" }],
      dayBins: () =>
        bins.map(([value, part], i) => ({
          from: Date.parse(days[i]),
          to: Date.parse(days[i]) + DAY,
          value,
          part,
        })),
      known: (all) => all.filter((b) => b.value != null),
      sum: (all, key = "value") => all.reduce((t, b) => t + b[key], 0),
      siteDays: new Map(days.map((day, i) => ["visit" + day, views[i]])),
      siteStart,
      span: (a, b) => (a === b ? a : a + "–" + b),
    }).downloadRate(days);
  const steady = [
    [4, 4],
    [3, 3],
    [5, 5],
  ];
  assert.deepEqual(rate(steady, [50, 50, 100]), ["每 100 次瀏覽實際下載 6 次"]);
  // A day without downloads data leaves its views out too.
  assert.deepEqual(rate([[4, 4], [null], [5, 5]], [50, 500, 100]), [
    "每 100 次瀏覽實際下載 6 次",
  ]);
  assert.deepEqual(
    rate(
      [
        [4, 4],
        [8, 3],
        [5, 5],
      ],
      [50, 50, 100],
    ),
    ["每 100 次瀏覽實際下載 6–8.5 次"],
  );
  assert.deepEqual(rate(steady, [30, 30, 30]), []);
  assert.deepEqual(
    rate(
      [
        [14, 4],
        [3, 3],
        [9, 5],
      ],
      [50, 50, 100],
    ),
    [],
  );
  assert.deepEqual(rate(steady, [50, 50, 100], days[2]), [
    "每 100 次瀏覽實際下載 5 次",
  ]);
  assert.deepEqual(rate(steady, [50, 50, 100], null), []);
});
