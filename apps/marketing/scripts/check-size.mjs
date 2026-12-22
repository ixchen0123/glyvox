// Fails when a homepage outgrows size-budget.json, in any language. Counts what
// one visit can transfer, compressed (Brotli 5, close to what Cloudflare
// serves) and in KB of 1024 bytes:
//   html     the page
//   css      its stylesheets
//   js       scripts it loads at once, with their static imports
//   later    scripts it loads on demand: the 3D ribbon, GSAP, the fallback
//   fonts    the Inter subsets its text needs where SF Pro is missing
//   images   every picture on the page, both appearances
// `heroMotion` is the first screen's animation program. The redesigned
// homepage builds it as a chunk of its own named hero-motion (a dynamic import
// of src/scripts/hero-motion.ts), so its size stays visible.
// Run from apps/marketing after astro build: node scripts/check-size.mjs
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { basename, join } from "node:path";
import { brotliCompressSync, constants } from "node:zlib";

const cache = new Map();
const memo = (key, make) =>
  cache.get(key) ?? (cache.set(key, make()), cache.get(key));
const compressed = (path) =>
  memo(
    `size ${path}`,
    () =>
      brotliCompressSync(readFileSync(path), {
        params: { [constants.BROTLI_PARAM_QUALITY]: 5 },
      }).length,
  );
const stored = (path) => memo(`raw ${path}`, () => readFileSync(path).length);
const matches = (text, pattern) =>
  [...text.matchAll(pattern)].map((match) => match[1]);

/** The page's scripts: `now` with their static imports, and the rest. */
function scripts(html, assets) {
  const now = new Set();
  const later = new Set();
  const read = (name) =>
    memo(`text ${assets}/${name}`, () =>
      readFileSync(join(assets, name), "utf8"),
    );
  const visit = (name, into) => {
    if (now.has(name) || into.has(name)) return;
    into.add(name);
    for (const next of matches(read(name), /(?:from|import)\s*"\.\/([^"]+)"/g))
      visit(next, into);
  };
  for (const tag of html.match(/<(?:script|link)\b[^>]*>/g) ?? []) {
    const source =
      /<script/.test(tag) || /rel="modulepreload"/.test(tag)
        ? /(?:src|href)="\/_astro\/([^"]+\.js)"/.exec(tag)?.[1]
        : undefined;
    if (source) visit(source, now);
  }
  // Inline module scripts import chunks too.
  for (const name of matches(html, /import\s*"\/_astro\/([^"]+\.js)"/g))
    visit(name, now);
  const pending = [...now].map(read).concat(html);
  while (pending.length)
    for (const name of matches(
      pending.pop(),
      /import\(\s*["'`](?:\.|\/_astro)\/([^"'`]+)["'`]\s*\)/g,
    ))
      if (!now.has(name) && !later.has(name)) {
        const before = new Set(later);
        visit(name, later);
        for (const added of later)
          if (!before.has(added)) pending.push(read(added));
      }
  return { now, later };
}

function measure(dist, page) {
  const path = join(dist, page, "index.html");
  const html = readFileSync(path, "utf8");
  const assets = join(dist, "_astro");
  const total = (paths, size) => paths.reduce((sum, p) => sum + size(p), 0);
  const { now, later } = scripts(html, assets);
  const sheets = [
    ...new Set(matches(html, /<link rel="stylesheet" href="\/([^"]+)"/g)),
  ].map((name) => join(dist, name));

  // Only the subsets whose unicode-range the page's text touches download.
  const text = html
    .replace(/<(script|style)\b[\s\S]*?<\/\1>/g, "")
    .replace(/<[^>]+>/g, "");
  const points = new Set([...text].map((char) => char.codePointAt(0)));
  const css =
    sheets.map((sheet) => readFileSync(sheet, "utf8")).join("") +
    matches(html, /<style[^>]*>([\s\S]*?)<\/style>/g).join("");
  const fonts = new Set();
  for (const face of css.match(/@font-face\s*\{[^}]*\}/g) ?? []) {
    const file = /url\(["']?\/_astro\/([^"')]+)/.exec(face)?.[1];
    const ranges = /unicode-range:([^;}]+)/.exec(face)?.[1].split(",") ?? [
      "U+0-10FFFF",
    ];
    const needed = ranges.some((range) => {
      const [low, high = low] = range.trim().slice(2).split("-");
      const from = parseInt(low.replaceAll("?", "0"), 16);
      const to = parseInt(high.replaceAll("?", "F"), 16);
      return [...points].some((point) => point >= from && point <= to);
    });
    if (file && needed) fonts.add(join(assets, file));
  }

  const images = new Set();
  for (const tag of html.match(/<(?:img|source|link rel="icon")\b[^>]*>/g) ??
    [])
    for (const value of matches(tag, /(?:src|srcset|href)="([^"]+)"/g))
      for (const entry of value.split(",")) {
        const file = join(dist, entry.trim().split(/\s+/)[0]);
        if (existsSync(file)) images.add(file);
      }

  const hero = [...now, ...later].filter((name) => /^hero-motion\b/.test(name));
  const chunk = (name) => join(assets, name);
  return {
    html: compressed(path),
    css: total(sheets, compressed),
    js: total([...now].map(chunk), compressed),
    later: total([...later].map(chunk), compressed),
    fonts: total([...fonts], stored),
    images: total([...images], stored),
    ...(hero.length && { heroMotion: total(hero.map(chunk), compressed) }),
    ribbon: [...now, ...later].some((name) => /^hero3d-scene\b/.test(name)),
  };
}

export function check(dist, budget) {
  const homes = [
    "",
    ...readdirSync(dist, { withFileTypes: true })
      .filter(
        (entry) =>
          entry.isDirectory() && /^[a-z]{2}(-[a-z]{2})?$/.test(entry.name),
      )
      .map((entry) => entry.name),
  ];
  const problems = [];
  const largest = {};
  for (const home of homes) {
    const { ribbon, ...sizes } = measure(dist, home);
    for (const [kind, bytes] of Object.entries(sizes)) {
      const size = bytes / 1024;
      largest[kind] = Math.max(largest[kind] ?? 0, size);
      const limit = budget[kind];
      if (!(size <= limit))
        problems.push(
          `/${home} ${kind}: ${size.toFixed(1)} KB, over ${limit} KB.`,
        );
    }
    if (!ribbon && !sizes.heroMotion)
      problems.push(
        `/${home}: no hero-motion chunk. Name the first screen's program hero-motion so its ${budget.heroMotion} KB limit applies.`,
      );
  }
  return { problems, largest, homes };
}

if (basename(process.argv[1] ?? "") === "check-size.mjs") {
  const root = new URL("..", import.meta.url).pathname;
  const budget = JSON.parse(
    readFileSync(join(root, "size-budget.json"), "utf8"),
  );
  const { problems, largest, homes } = check(join(root, "dist"), budget);
  if (problems.length) {
    console.error(
      `Homepage over its size budget (size-budget.json):\n  ${problems.join("\n  ")}`,
    );
    process.exit(1);
  }
  console.log(
    `Homepage sizes within budget in ${homes.length} languages (largest KB of limit): ${Object.entries(
      largest,
    )
      .map(([kind, size]) => `${kind} ${size.toFixed(1)}/${budget[kind]}`)
      .join(", ")}.`,
  );
}
