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
