// Which requests reach the Worker, and what it answers for a missing file.
// With a run_worker_first list and the "404-page" fallback, Cloudflare answers
// every unlisted path itself, so an endpoint missing from the list is dead.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { registerHooks } from "node:module";
import { test } from "node:test";
import { feedbackPath } from "../worker/feedback.ts";
import { imagePathPrefix } from "../worker/feedback-images.ts";

// The Worker's own imports have no extension; Wrangler resolves them.
registerHooks({
  resolve(specifier, context, next) {
    const bare = /^\.\/[\w-]+$/.test(specifier);
    return next(bare ? `${specifier}.ts` : specifier, context);
  },
});
const { default: worker } = await import("../worker/index.ts");

const config = JSON.parse(
  readFileSync(new URL("../wrangler.jsonc", import.meta.url), "utf8")
    .replace(/^\s*\/\/.*$/gm, "")
    .replace(/,(\s*[}\]])/g, "$1"),
);
const covers = (pattern, path) =>
  pattern.endsWith("*")
    ? path.startsWith(pattern.slice(0, -1))
    : path === pattern;

test("both sites send every Worker endpoint to the Worker", () => {
  for (const { assets } of [config, config.env.dev]) {
    for (const path of [
      feedbackPath,
      `${imagePathPrefix}key`,
      "/api/growth",
      "/download/en/hero",
      "/download/readme",
    ])
      assert.ok(
        assets.run_worker_first.some((pattern) => covers(pattern, path)),
        path,
      );
    assert.equal(assets.not_found_handling, "none");
  }
});

const immutable = "public, max-age=31536000, immutable";
const env = {
  ASSETS: {
    async fetch(request) {
      const { pathname } = new URL(request.url);
      if (pathname === "/404")
        return new Response("The 404 page", {
          headers: { "Content-Type": "text/html", ETag: '"a"' },
        });
      if (pathname === "/pricing/")
        return new Response(null, {
          status: 301,
          headers: { Location: "/#get-glyvox" },
        });
      return new Response(null, {
        status: 404,
        headers: { "Cache-Control": immutable },
      });
    },
  },
};
const get = (path) =>
  worker.fetch(new Request(`https://glyvox.com${path}`), env, {
    waitUntil() {},
  });

test("a missing file gets the 404 page and is never cached", async () => {
  for (const path of ["/nope/", "/_astro/gone.js"]) {
    const response = await get(path);
    assert.equal(response.status, 404);
    assert.equal(response.headers.get("Cache-Control"), "no-store");
    assert.equal(response.headers.get("ETag"), null);
    assert.equal(await response.text(), "The 404 page");
  }
});

test("a redirect passes through", async () => {
  const response = await get("/pricing/");
  assert.equal(response.status, 301);
  assert.equal(response.headers.get("Location"), "/#get-glyvox");
});
