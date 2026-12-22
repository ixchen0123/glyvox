// The checks around a deploy, against the real Worker with pretend files:
// nothing here reaches the network.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { registerHooks } from "node:module";
import { test } from "node:test";
import {
  checkLive,
  releaseFiles,
  rollbackHelp,
  targets,
} from "./check-live.mjs";

// The Worker's own imports have no extension; Wrangler resolves them.
registerHooks({
  resolve(specifier, context, next) {
    const bare = /^\.\/[\w-]+$/.test(specifier);
    return next(bare ? `${specifier}.ts` : specifier, context);
  },
});
const { default: worker } = await import("../worker/index.ts");

const site = targets.production.site;
const immutable = { "Cache-Control": "public, max-age=31536000, immutable" };
const pages =
  /^\/(?:(?:zh-tw|zh-cn|es|ja)\/)?(?:feedback\/|changelog\.xml)?$|^\/404$/;
const files = {
  async fetch(request) {
    const { pathname } = new URL(request.url);
    if (pathname === "/pricing/")
      return new Response(null, {
        status: 301,
        headers: { Location: "/#get-glyvox" },
      });
    if (pages.test(pathname)) return new Response("A page");
    return new Response(null, { status: 404, headers: immutable });
  },
};
const release = (names) =>
  Response.json({
    tag_name: "v1",
    assets: names.map((name) => ({ name, state: "uploaded", size: 1 })),
  });

/** Runs the checks; `answer` may replace the Worker's response to a request. */
async function run(answer = () => {}, address = site) {
  const requests = [];
  const lines = [];
  const outcome = await checkLive(address, {
    attempts: 2,
    sleep: async () => {},
    log: (line) => lines.push(line),
    async fetch(url, options) {
      const request = new Request(url, options);
      requests.push(request);
      const replaced = await answer(request, requests.length);
      if (replaced) return replaced;
      return url.startsWith("https://api.github.com/")
        ? release(releaseFiles)
        : worker.fetch(request, { ASSETS: files }, { waitUntil() {} });
    },
  });
  return { outcome, requests, text: lines.join("\n") };
}

test("a healthy site passes", async () => {
  const { outcome, text } = await run();
  assert.deepEqual(outcome, { failed: 0, unverified: 0, update: 0 }, text);
});

test("the checks send no feedback and count nothing", async () => {
  for (const request of (await run()).requests) {
    const { pathname } = new URL(request.url);
    assert.equal(request.headers.get("DNT"), "1");
    assert.match(request.headers.get("User-Agent"), /GlyvoxSearchCheck/);
    assert.equal(request.body, null);
    if (request.method === "POST")
      assert.equal(request.headers.get("Origin"), "https://example.org");
    if (pathname.startsWith("/download/")) assert.equal(request.method, "HEAD");
    assert.doesNotMatch(request.url, /github\.com\/.*\/download\//);
  }
});

test("an endpoint answered by the static files fails", async () => {
  const { outcome, text } = await run(
    (request) =>
      /^\/api\/feedback|^\/_astro\//.test(new URL(request.url).pathname) &&
      files.fetch(request),
  );
  assert.equal(outcome.failed, 4, text);
  assert.match(text, /FAIL {2}feedback reaches the Worker: 404, expected 405/);
  assert.match(text, /FAIL {2}missing hashed file is not cached/);
});

test("a check that recovers while the version spreads passes", async () => {
  let refused = false;
  const { outcome } = await run((request) => {
    if (refused || !request.url.endsWith("/api/growth")) return;
    refused = true;
    return new Response(null, { status: 404 });
  });
  assert.ok(refused);
  assert.equal(outcome.failed, 0);
});

test("a site behind the sign-in is not verified, never passed", async () => {
  const signIn = (request) =>
    request.url.startsWith(targets.dev.site) &&
    new Response(null, {
      status: 302,
      headers: { Location: "https://team.cloudflareaccess.com/login" },
    });
  const { outcome, text } = await run(signIn, targets.dev.site);
  assert.deepEqual(outcome, { failed: 0, unverified: 1, update: 0 });
  assert.match(text, /NOT VERIFIED/);
  const open = await run(undefined, targets.dev.site);
  assert.equal(open.outcome.failed, 1, "a public development site must fail");
});

test("the update source is checked apart from the site", async () => {
  const github = (response) => (request) =>
    request.url.startsWith("https://api.github.com/") && response();
  const gone = await run(github(() => release(["Glyvox.dmg"])));
  assert.deepEqual(gone.outcome, { failed: 0, unverified: 0, update: 1 });
  assert.match(gone.text, /no appcast\.xml/);
  const limited = await run(github(() => new Response(null, { status: 403 })));
  assert.equal(limited.outcome.unverified, 1);

  const project = readFileSync(
    new URL("../../../project.yml", import.meta.url),
    "utf8",
  );
  const feed = project.match(/SUFeedURL: (\S+)/)[1];
  assert.ok(
    releaseFiles.some((name) => feed.endsWith(`/latest/download/${name}`)),
  );
});

test("a failure names the version to put back", () => {
  const deployment = (created_on, version_id) => ({
    created_on,
    versions: [{ version_id }],
  });
  const help = rollbackHelp("glyvox-marketing", [
    deployment("2026-12-21T02:00:00Z", "older"),
    deployment("2026-12-21T04:00:00Z", "current"),
    deployment("2026-12-21T03:00:00Z", "previous"),
  ]).join("\n");
  assert.match(help, /rollback previous --name glyvox-marketing/);
  assert.match(
    rollbackHelp("glyvox-marketing", []).join("\n"),
    /deployments list/,
  );
});

test("a deploy starts with every check and ends with the live ones", () => {
  const { scripts } = JSON.parse(
    readFileSync(new URL("../package.json", import.meta.url), "utf8"),
  );
  for (const name of ["deploy", "deploy:dev"]) {
    assert.match(scripts[name], /^pnpm run check && pnpm run build/);
    assert.match(scripts[name], /&& node scripts\/check-live\.mjs( --dev)?$/);
    assert.doesNotMatch(scripts[name], /\|\||;/);
  }
});
