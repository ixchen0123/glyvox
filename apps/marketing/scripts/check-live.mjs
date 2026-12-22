// Checks a site after a deploy (`pnpm run deploy` and `deploy:dev` run it):
// feedback, counters, downloads, missing files and the app's update source.
// It leaves no trace: feedback is only sent in ways the Worker refuses before
// reading it, downloads are asked for with HEAD, everything carries DNT and a
// user agent the counters skip, and GitHub is asked what it holds, not for the
// files.
//
//   node scripts/check-live.mjs          https://glyvox.com
//   node scripts/check-live.mjs --dev    https://dev.glyvox.com
//   node scripts/check-live.mjs <url>    a local `wrangler dev`
//
// Exit codes: 0 all passed, 1 something failed, 2 nothing failed but something
// could not be checked. 2 is not a pass.
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

export const targets = {
  production: { site: "https://glyvox.com", worker: "glyvox-marketing" },
  dev: { site: "https://dev.glyvox.com", worker: "glyvox-marketing-dev" },
};
const repository = "ixchen0123/glyvox";
const dmg = `https://github.com/${repository}/releases/latest/download/Glyvox.dmg`;
const latest = `https://api.github.com/repos/${repository}/releases/latest`;
/** What the website's download and the app's updater (SUFeedURL) fetch. */
export const releaseFiles = ["Glyvox.dmg", "appcast.xml"];
const languages = ["", "zh-tw/", "zh-cn/", "es/", "ja/"];
const headers = { "User-Agent": "GlyvoxSearchCheck/1.0", DNT: "1" };

const behindAccess = (response) =>
  response.status === 302 &&
  /^https:\/\/[^/]+\.cloudflareaccess\.com\//.test(
    response.headers.get("Location") ?? "",
  );

/** Each check: a name and a function that returns what is wrong, or "". */
export function siteChecks(site, ask) {
  const is = (wanted, found) =>
    wanted === found ? "" : `${found}, expected ${wanted}`;
  const status = async (path, wanted, options) =>
    is(wanted, (await ask(site + path, options)).status);
  const missing = async (path) => {
    const response = await ask(site + path);
    return is(
      "404 no-store",
      `${response.status} ${response.headers.get("Cache-Control")}`,
    );
  };
  const redirect = async (path, code, to, options) => {
    const response = await ask(site + path, options);
    const found = new URL(response.headers.get("Location") ?? "", site).href;
    return is(`${code} ${to}`, `${response.status} ${found}`);
  };
  const post = (extra) => ({ method: "POST", headers: extra });
  const foreign = post({ Origin: "https://example.org" });
  const unique = () => Math.random().toString(36).slice(2);
  return [
    ["feedback reaches the Worker", () => status("/api/feedback", 405)],
    [
      "feedback from another site is refused",
      () => status("/api/feedback", 403, foreign),
    ],
    [
      "unsigned feedback image is refused",
      () => missing("/api/feedback/image/none"),
    ],
    ["counters reach the Worker", () => status("/api/growth", 405)],
    ["counters refuse another site", () => status("/api/growth", 403, foreign)],
    [
      "missing hashed file is not cached",
      () => missing(`/_astro/${unique()}.js`),
    ],
    [
      "unknown download is refused",
      () => status("/download/en/none", 404, { method: "HEAD" }),
    ],
    [
      "old pricing address",
      () => redirect("/pricing/", 301, `${site}/#get-glyvox`),
    ],
    ...[
      "readme",
      "en/hero",
      "zh-tw/hero",
      "zh-cn/hero",
      "es/hero",
      "ja/hero",
    ].map((path) => [
      `download ${path}`,
      () => redirect(`/download/${path}`, 302, dmg, { method: "HEAD" }),
    ]),
    ...languages.flatMap((language) => [
      [`page /${language}`, () => status(`/${language}`, 200)],
      [
        `page /${language}feedback/`,
        () => status(`/${language}feedback/`, 200),
      ],
      [
        `release feed /${language}changelog.xml`,
        () => status(`/${language}changelog.xml`, 200),
      ],
      [
        `missing page under /${language}`,
        () => missing(`/${language}${unique()}/`),
      ],
    ]),
  ];
}

/** The app updates from GitHub, so a rollback of the website cannot fix it. */
export async function updateSource(ask) {
  let response;
  try {
    response = await ask(latest);
  } catch (error) {
    return { unverified: `GitHub did not answer: ${error.message}` };
  }
  if (response.status !== 200)
    return { unverified: `GitHub answered ${response.status}` };
  const { tag_name: tag, assets } = await response.json();
  const gone = releaseFiles.filter(
    (name) =>
      !assets.some(
        (asset) =>
          asset.name === name && asset.state === "uploaded" && asset.size > 0,
      ),
  );
  return gone.length
    ? { failed: `${tag} has no ${gone.join(" or ")}` }
    : { passed: tag };
}

/**
 * Runs everything. A new version takes a moment to reach every location, so
 * failed checks run again before they count.
 */
export async function checkLive(
  site,
  {
    fetch: send = fetch,
    log = console.log,
    sleep = (ms) => new Promise((done) => setTimeout(done, ms)),
    attempts = 6,
  } = {},
) {
  const ask = (url, options = {}) =>
    send(url, {
      redirect: "manual",
      signal: AbortSignal.timeout(15_000),
      ...options,
      headers: { ...headers, ...options.headers },
    });
  const outcome = { failed: 0, unverified: 0, update: 0 };

  const first = await ask(`${site}/`).catch(() => undefined);
  if (first && behindAccess(first)) {
    log(`NOT VERIFIED  ${site} asks for a sign-in; none of its pages, forms`);
    log("              or downloads were checked. Sign in and look yourself.");
    outcome.unverified++;
  } else if (site === targets.dev.site && first?.status === 200) {
    log(`FAIL  ${site} is open to everyone; Cloudflare Access is not on it`);
    outcome.failed++;
  } else {
    let left = siteChecks(site, ask);
    for (let attempt = 1; left.length; attempt++) {
      const results = await Promise.all(
        left.map(async ([name, check]) => {
          try {
            return await check();
          } catch (error) {
            return `no answer (${error.message})`;
          }
        }),
      );
      const last = attempt === attempts;
      left.forEach(([name], index) => {
        if (!results[index]) log(`ok    ${name}`);
        else if (last) log(`FAIL  ${name}: ${results[index]}`);
      });
      left = left.filter((_, index) => results[index]);
      if (last) outcome.failed = left.length;
      if (last || !left.length) break;
      await sleep(5_000);
    }
  }

  const update = await updateSource(ask);
  if (update.passed) log(`ok    update source (${update.passed})`);
  else if (update.failed) {
    log(`FAIL  update source: ${update.failed}. This is the GitHub release;`);
    log("      rolling back the website does not change it.");
    outcome.update++;
  } else {
    log(`NOT VERIFIED  update source: ${update.unverified}`);
    outcome.unverified++;
  }
  return outcome;
}

/** The command that puts back the version served before the current one. */
export function rollbackHelp(worker, deployments) {
  const [, before] = [...deployments].sort((a, b) =>
    b.created_on.localeCompare(a.created_on),
  );
  const command = "pnpm --dir apps/marketing exec wrangler";
  const id = before?.versions[0].version_id;
  return id
    ? [
        `To put back the version before this one (from ${before.created_on}), run`,
        "from the repository root:",
        `  ${command} rollback ${id} --name ${worker}`,
      ]
    : [
        "The earlier versions could not be listed. From the repository root, find",
        "the one before this and put it back:",
        `  ${command} deployments list --name ${worker}`,
        `  ${command} rollback <version-id> --name ${worker}`,
      ];
}

function deploymentsOf(worker) {
  try {
    return JSON.parse(
      execFileSync(
        "pnpm",
        ["exec", "wrangler", "deployments", "list", "--name", worker, "--json"],
        {
          cwd: fileURLToPath(new URL("..", import.meta.url)),
          encoding: "utf8",
          stdio: ["ignore", "pipe", "ignore"],
          timeout: 30_000,
        },
      ),
    );
  } catch {
    return [];
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [argument] = process.argv.slice(2);
  const target =
    argument === "--dev"
      ? targets.dev
      : argument
        ? { site: argument.replace(/\/$/, "") }
        : targets.production;
  console.log(`Checking ${target.site}`);
  const { failed, unverified, update } = await checkLive(target.site);
  if (failed) {
    console.log(
      `\n${failed} failed. The deployed site has these problems now.`,
    );
    if (target.worker)
      console.log(
        rollbackHelp(target.worker, deploymentsOf(target.worker)).join("\n"),
      );
  } else if (unverified)
    console.log(
      `\nNOT VERIFIED: ${unverified} part(s) could not be checked. This is not a pass.`,
    );
  else if (!update) console.log("\nAll live checks passed.");
  process.exitCode = failed || update ? 1 : unverified ? 2 : 0;
}
