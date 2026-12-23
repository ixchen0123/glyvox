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
  assert.deepEqual(
    hours.files.map(([, added]) => added),
    [0, 6],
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

test("Mac downloads are a range where a day's systems are merged or missing", () => {
  const page = readFileSync(
    new URL("../scripts/growth/dashboard.html", import.meta.url),
    "utf8",
  );
  const [source] = page.match(/function macDownloads\([\s\S]*?\n {6}\}/);
  const mac = new Function(`return ${source}`)();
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
