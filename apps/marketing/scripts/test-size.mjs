import { test } from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { check } from "./check-size.mjs";

const budget = {
  html: 2,
  css: 2,
  js: 2,
  later: 2,
  fonts: 2,
  images: 2,
  heroMotion: 1,
};
// Random text does not compress, so its size on the wire is known.
const heavy = (kb) => randomBytes(kb * 768).toString("base64");
const page = (extra = "") =>
  `<link rel="stylesheet" href="/_astro/a.css"><script type="module" src="/_astro/a.js"></script><img src="/a.webp">Text${extra}`;

function site(t, files = {}) {
  const dist = mkdtempSync(join(tmpdir(), "glyvox-size-"));
  t.after(() => rmSync(dist, { recursive: true, force: true }));
  const all = {
    "index.html": page(),
    "ja/index.html": page(),
    "a.webp": "",
    "_astro/a.css":
      "@font-face{src:url(/_astro/latin.woff2);unicode-range:U+0-FF}@font-face{src:url(/_astro/greek.woff2);unicode-range:U+370-3FF}",
    "_astro/latin.woff2": "",
    "_astro/greek.woff2": heavy(9),
    "_astro/a.js":
      'import"./shared.js";import("./hero-motion.x.js");import("./lazy.js")',
    "_astro/shared.js": "",
    "_astro/lazy.js": 'import"./lazy-shared.js"',
    "_astro/lazy-shared.js": "",
    "_astro/hero-motion.x.js": "",
    ...files,
  };
  for (const [name, text] of Object.entries(all)) {
    mkdirSync(dirname(join(dist, name)), { recursive: true });
    writeFileSync(join(dist, name), text);
  }
  return check(dist, budget).problems;
}

test("a homepage within its budget passes, whatever it does not download", (t) =>
  assert.deepEqual(site(t), []));
for (const [kind, file, text] of [
  ["html", "ja/index.html", page(heavy(3))],
  ["css", "_astro/a.css", `/*${heavy(3)}*/`],
  ["js", "_astro/shared.js", heavy(3)],
  ["later", "_astro/lazy-shared.js", heavy(3)],
  ["fonts", "_astro/latin.woff2", heavy(3)],
  ["images", "a.webp", heavy(3)],
  ["heroMotion", "_astro/hero-motion.x.js", heavy(1.5)],
])
  test(`${kind} over its limit fails`, (t) => {
    const problems = site(t, { [file]: text });
    assert.ok(
      problems.some((problem) => problem.includes(` ${kind}: `)),
      problems.join("\n"),
    );
  });
test("the first screen's program cannot hide in another chunk", (t) => {
  const problems = site(t, { "_astro/a.js": 'import"./shared.js"' });
  assert.match(problems.join("\n"), /no hero-motion chunk/);
});
