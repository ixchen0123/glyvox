import { actions, languages, pages, placements } from "../src/lib/growth.ts";
import {
  browserOf,
  countryOf,
  deviceOf,
  localeOf,
  osOf,
  sourceOf,
} from "./growth-classify.ts";

export interface GrowthEnv {
  GROWTH?: {
    prepare(sql: string): {
      bind(...args: string[]): { run(): Promise<unknown> };
    };
  };
  GROWTH_LIMIT?: {
    limit(options: { key: string }): Promise<{ success: boolean }>;
  };
}
type Context = { waitUntil(promise: Promise<unknown>): void };
type EdgeRequest = Request & {
  cf?: { country?: string; botManagement?: { verifiedBot?: boolean } };
};
const labels = [...pages.values()];
const origin = "https://glyvox.com";
const dmg =
  "https://github.com/ixchen0123/glyvox/releases/latest/download/Glyvox.dmg";
const headers = {
  "Cache-Control": "no-store",
  "X-Robots-Tag": "noindex",
  "Referrer-Policy": "no-referrer",
};
const empty = (status = 204) => new Response(null, { status, headers });

function eligible(req: EdgeRequest, url: URL) {
  const h = req.headers;
  return (
    url.origin === origin &&
    !url.search &&
    h.get("DNT") !== "1" &&
    h.get("Sec-GPC") !== "1" &&
    !req.cf?.botManagement?.verifiedBot &&
    !/prefetch|prerender/i.test(
      [h.get("purpose"), h.get("sec-purpose"), h.get("x-moz")].join(" "),
    ) &&
    !!h.get("user-agent") &&
    !/bot|spider|crawler|preview|headless|curl|wget|python|github-actions|glyvoxsearchcheck|lighthouse|sparkle|facebookexternalhit|monitor/i.test(
      h.get("user-agent")!,
    )
  );
}

// Each reduced to a fixed label; the user agent itself is never stored.
function client(req: Request, touch = false) {
  const ua = req.headers.get("user-agent") ?? "";
  return {
    device: deviceOf(ua, touch, req.headers.get("Sec-CH-UA-Mobile")),
    os: osOf(ua, touch),
    browser: browserOf(ua),
  };
}
const optional = (key: string, value: string | undefined) =>
  value ? { [key]: value } : {};

async function count(
  env: GrowthEnv,
  event: string,
  dimensions: Record<string, string>,
) {
  if (!env.GROWTH) return;
  // Bound bursts per action at the edge without a client identifier.
  if (
    env.GROWTH_LIMIT &&
    !(await env.GROWTH_LIMIT.limit({ key: event })).success
  )
    return;
  const entries = Object.entries({ total: "all", ...dimensions });
  const values = entries.map(() => "(date('now'),?,?,?,1)").join(",");
  await env.GROWTH.prepare(
    `INSERT INTO growth(day,event,dimension,bucket,n) VALUES ${values} ON CONFLICT(day,event,dimension,bucket) DO UPDATE SET n=n+1`,
  )
    .bind(...entries.flatMap(([key, value]) => [event, key, value]))
    .run();
}

export async function growth(
  req: EdgeRequest,
  env: GrowthEnv,
  ctx: Context,
): Promise<Response | undefined> {
  const url = new URL(req.url);
  const submit = (event: string, dimensions: Record<string, string>) => {
    if (env.GROWTH && eligible(req, url))
      ctx.waitUntil(count(env, event, dimensions).catch(() => {}));
  };
  if (url.pathname.startsWith("/download/")) {
    const parts = url.pathname.split("/");
    const [, , language, page] = parts;
    const readme = url.pathname === "/download/readme";
    if (
      !readme &&
      (parts.length !== 4 ||
        !languages.includes(language) ||
        !placements.includes(page))
    )
      return empty(404);
    if (!["GET", "HEAD"].includes(req.method)) return empty(405);
    if (req.method === "GET") {
      const where = { country: countryOf(req.cf?.country), ...client(req) };
      submit(
        readme ? "readme" : "download",
        readme ? where : { ...where, language, page },
      );
    }
    return new Response(null, {
      status: 302,
      headers: { ...headers, Location: dmg },
    });
  }
  if (url.pathname !== "/api/growth") return;
  if (req.method !== "POST") return empty(405);
  if (
    req.headers.get("Origin") !== origin ||
    (req.headers.get("Sec-Fetch-Site") ?? "same-origin") !== "same-origin"
  )
    return empty(403);
  const token = req.headers.get("X-Glyvox-Action") || "";
  const [event, language, page, target, ...extra] = token.split("/");
  if (
    (req.body && !(await req.body.getReader().read()).done) ||
    extra.length ||
    !languages.includes(language) ||
    !labels.includes(page) ||
    !actions.includes(event) ||
    (!["visit", "github", "guide"].includes(event) && page !== "home") ||
    (event === "guide"
      ? !target || !pages.has("/guides/" + target + "/")
      : target !== undefined)
  )
    return empty(400);
  // Only a page view carries where it came from and on what kind of device.
  const visit =
    event === "visit"
      ? {
          country: countryOf(req.cf?.country),
          ...client(req, req.headers.get("X-Glyvox-Touch") === "1"),
          locale: localeOf(req.headers.get("Accept-Language")),
          ...optional("source", sourceOf(req.headers.get("X-Glyvox-Source"))),
        }
      : {};
  submit(event, { language, page, ...(target ? { target } : {}), ...visit });
  return empty();
}
