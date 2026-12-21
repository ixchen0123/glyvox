import { test } from "node:test";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { growth } from "../worker/growth.ts";
import {
  classify,
  actions,
  placements,
  languages,
  downloadPath,
} from "../src/lib/growth.ts";

const origin = "https://glyvox.com";
function harness() {
  const db = new DatabaseSync(":memory:");
  db.exec(
    readFileSync(new URL("../worker/growth.sql", import.meta.url), "utf8"),
  );
  const env = {
    GROWTH: {
      prepare: (sql) => ({
        bind: (...args) => ({ run: () => db.prepare(sql).run(...args) }),
      }),
    },
  };
  async function call(
    path,
    options = {},
    cf = { country: "TW" },
    binding = env,
  ) {
    const pending = [];
    const req = new Request(new URL(path, origin), {
      ...options,
      headers: { "user-agent": "Mozilla/5.0", ...options.headers },
    });
    const res = await growth(Object.assign(req, { cf }), binding, {
      waitUntil: (p) => pending.push(p),
    });
    await Promise.all(pending);
    return res;
  }
  return { call, rows: () => db.prepare("SELECT * FROM growth").all() };
}
const post = (action, headers = {}) => ({
  method: "POST",
  headers: { "X-Glyvox-Action": action, origin, ...headers },
});
test("five locales, no feedback, unknown path or identity", () => {
  for (const lang of languages) {
    const base = lang === "en" ? "" : "/" + lang;
    assert.deepEqual(classify(base + "/"), { locale: lang, page: "home" });
    assert.equal(classify(base + "/feedback/"), undefined);
    assert.equal(classify(base + "/private/"), undefined);
  }
});
test("all placements issue fixed no-store redirects and atomically increment marginal totals", async () => {
  const { call, rows } = harness();
  for (const lang of languages)
    for (const slot of placements) {
      const res = await call(downloadPath(lang, slot));
      assert.equal(res.status, 302);
      assert.equal(
        res.headers.get("Location"),
        "https://github.com/ixchen0123/glyvox/releases/latest/download/Glyvox.dmg",
      );
      assert.equal(res.headers.get("cache-control"), "no-store");
      assert.equal(res.headers.has("set-cookie"), false);
    }
  await call("/download/readme");
  assert.equal(
    rows().find((r) => r.event === "download" && r.dimension === "total").n,
    25,
  );
  assert.equal(
    rows().find((r) => r.event === "readme" && r.dimension === "total").n,
    1,
  );
  assert.equal(rows().filter((r) => r.dimension === "language").length, 5);
  assert.equal((await call("/download/en/evil")).status, 404);
  assert.equal(
    (await call("/download/readme", { method: "POST" })).status,
    405,
  );
});
test("head, prefetch, bot, dev, query and privacy signals bypass counting", async () => {
  const { call, rows } = harness();
  for (const headers of [
    { "sec-purpose": "prefetch" },
    { "sec-gpc": "1" },
    { DNT: "1" },
    { "user-agent": "Googlebot" },
  ]) {
    await call("/download/readme", { headers });
    await call("/api/growth", post("visit/en/home", headers));
  }
  await call("/download/readme", { method: "HEAD" });
  await call("/download/readme", {}, { botManagement: { verifiedBot: true } });
  await call("/download/readme?url=https://example.org/");
  await call("https://dev.glyvox.com/download/readme");
  assert.equal(rows().length, 0);
});
test("no public reads, no arbitrary input, payloads, cross-site or form data", async () => {
  const { call, rows } = harness();
  assert.equal((await call("/api/growth")).status, 405);
  for (const bad of [
    "visit/fr/home",
    "visit/en/feedback",
    "play/en/privacy",
    "github/en/home/id",
    "guide/ja/home",
    "guide/ja/home/unknown",
    "x/en/home",
    "visit/en/home/",
  ]) {
    assert.equal((await call("/api/growth", post(bad))).status, 400);
  }
  assert.equal(
    (await call("/api/growth", { ...post("visit/en/home"), body: "anything" }))
      .status,
    400,
  );
  assert.equal(
    (
      await call(
        "/api/growth",
        post("visit/en/home", { origin: "https://example.org" }),
      )
    ).status,
    403,
  );
  assert.equal(rows().length, 0);
});
test("only aggregate fields reach SQL and guide destinations are bounded", async () => {
  const { call, rows } = harness();
  for (const action of actions) {
    const token =
      action +
      "/zh-tw/home" +
      (action === "guide" ? "/private-meeting-transcription" : "");
    const res = await call(
      "/api/growth",
      post(token, {
        "cf-connecting-ip": "192.0.2.3",
        referer: "https://example.org/private",
        cookie: "token=private",
      }),
    );
    assert.equal(res.status, 204);
  }
  assert.equal(
    rows().filter((r) => r.dimension === "total").length,
    actions.length,
  );
  assert.equal(
    rows().find((r) => r.dimension === "target").bucket,
    "private-meeting-transcription",
  );
  assert.doesNotMatch(JSON.stringify(rows()), /token=|192\.0|example.org/);
});
test("absent, throttled or broken counters never block the download", async () => {
  const { call, rows } = harness();
  for (const binding of [
    {},
    {
      GROWTH: {
        prepare() {
          throw Error();
        },
      },
    },
    { GROWTH: {}, GROWTH_LIMIT: { limit: async () => ({ success: false }) } },
  ]) {
    assert.equal((await call("/download/readme", {}, {}, binding)).status, 302);
  }
  assert.equal(rows().length, 0);
});
test("fixed categories for source, device, system, browser and language", async () => {
  const c = await import("../worker/growth-classify.ts");
  const mac =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
  const iphone =
    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0 Mobile/15E148 Safari/604.1";
  const pixel =
    "Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36";
  const tab =
    "Mozilla/5.0 (Linux; Android 14; SM-X710) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36";
  const win =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36 Edg/131.0";
  assert.deepEqual(
    [c.osOf(mac), c.deviceOf(mac), c.browserOf(mac)],
    ["macos", "desktop", "safari"],
  );
  assert.deepEqual(
    [c.osOf(mac, true), c.deviceOf(mac, true)],
    ["ios", "tablet"],
  );
  assert.deepEqual(
    [c.osOf(iphone), c.deviceOf(iphone), c.browserOf(iphone)],
    ["ios", "mobile", "chrome"],
  );
  assert.deepEqual([c.osOf(pixel), c.deviceOf(pixel)], ["android", "mobile"]);
  assert.equal(c.deviceOf(tab), "tablet");
  assert.deepEqual([c.osOf(win), c.browserOf(win)], ["windows", "edge"]);
  assert.equal(
    c.browserOf(
      "Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0",
    ),
    "firefox",
  );
  for (const [host, label] of [
    ["none", "direct"],
    ["www.google.com.tw", "google"],
    ["www.bing.com", "bing"],
    ["duckduckgo.com", "duckduckgo"],
    ["search.brave.com", "brave"],
    ["chatgpt.com", "ai"],
    ["gemini.google.com", "ai"],
    ["github.com", "github"],
    ["news.ycombinator.com", "hackernews"],
    ["old.reddit.com", "reddit"],
    ["t.co", "x"],
    ["search.yahoo.co.jp", "search"],
    ["glyvox.com", "internal"],
    ["blog.example.org", "web"],
    ["localhost", "web"],
    ["evil host/../", "web"],
  ])
    assert.equal(c.sourceOf(host), label, host);
  assert.equal(c.sourceOf(null), undefined);
  for (const [header, label] of [
    ["zh-TW,zh;q=0.9,en;q=0.8", "zh-hant"],
    ["zh-Hant-HK", "zh-hant"],
    ["zh-CN", "zh-hans"],
    ["ja-JP", "ja"],
    ["pt-BR", "pt"],
    ["nl-NL", "unlisted"],
    [null, "unlisted"],
  ])
    assert.equal(c.localeOf(header), label);
  assert.equal(c.countryOf("TW"), "TW");
  for (const value of [undefined, "XX", "T1", "tw", "<script>"])
    assert.equal(c.countryOf(value), "unknown");
  for (const list of [
    c.sourceLabels,
    c.osLabels,
    c.deviceLabels,
    c.browserLabels,
    c.localeLabels,
  ])
    for (const label of list) assert.match(label, /^[a-z-]{1,12}$/);
});
test("a page view counts each category on its own, never together and never raw", async () => {
  const { call, rows } = harness();
  const res = await call(
    "/api/growth",
    post("visit/zh-tw/home", {
      "user-agent":
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
      "accept-language": "zh-TW,zh;q=0.9",
      "x-glyvox-source": "www.google.com",
      referer: "https://www.google.com/search?q=private",
    }),
    { country: "JP" },
  );
  assert.equal(res.status, 204);
  const got = Object.fromEntries(rows().map((r) => [r.dimension, r.bucket]));
  assert.deepEqual(got, {
    total: "all",
    language: "zh-tw",
    page: "home",
    country: "JP",
    device: "desktop",
    os: "macos",
    browser: "safari",
    locale: "zh-hant",
    source: "google",
  });
  assert.doesNotMatch(JSON.stringify(rows()), /Mozilla|search\?|private|q=0/);
  // Other actions carry no visitor categories at all.
  await call(
    "/api/growth",
    post("play/en/home", { "x-glyvox-source": "github.com" }),
  );
  assert.deepEqual(
    rows()
      .filter((r) => r.event === "play")
      .map((r) => r.dimension)
      .sort(),
    ["language", "page", "total"],
  );
  // Downloads add device, system and browser to the country.
  await call("/download/readme");
  assert.deepEqual(
    rows()
      .filter((r) => r.event === "readme")
      .map((r) => r.dimension)
      .sort(),
    ["browser", "country", "device", "os", "total"],
  );
});
test("do not track and global privacy control still stop the new categories", async () => {
  const { call, rows } = harness();
  for (const headers of [{ DNT: "1" }, { "sec-gpc": "1" }])
    await call(
      "/api/growth",
      post("visit/en/home", { ...headers, "x-glyvox-source": "github.com" }),
    );
  assert.equal(rows().length, 0);
});
test("the migration keeps every earlier count and accepts the new dimensions", () => {
  const db = new DatabaseSync(":memory:");
  db.exec(`CREATE TABLE growth (
  day TEXT NOT NULL, event TEXT NOT NULL,
  dimension TEXT NOT NULL CHECK (dimension IN ('total','country','language','page','target')),
  bucket TEXT NOT NULL, n INTEGER NOT NULL CHECK (n > 0),
  PRIMARY KEY (day,event,dimension,bucket)) WITHOUT ROWID;
INSERT INTO growth VALUES ('2026-12-20','visit','total','all',7),('2026-12-20','download','country','TW',3);`);
  db.exec(
    readFileSync(new URL("../worker/growth-v2.sql", import.meta.url), "utf8"),
  );
  assert.equal(db.prepare("SELECT SUM(n) AS n FROM growth").get().n, 10);
  db.exec(
    "INSERT INTO growth VALUES ('2026-12-21','visit','source','google',1)",
  );
  assert.throws(() =>
    db.exec("INSERT INTO growth VALUES ('2026-12-21','visit','ip','x',1)"),
  );
  assert.equal(
    db
      .prepare("SELECT sql FROM sqlite_master WHERE name='growth'")
      .get()
      .sql.includes("'locale'"),
    true,
  );
});
