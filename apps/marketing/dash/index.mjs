import template from "../scripts/growth/dashboard.html";
import { authorized } from "./auth.mjs";
import { history, synchronize } from "./sync.mjs";

const headers = {
  "Cache-Control": "private, no-store, max-age=0",
  "CDN-Cache-Control": "no-store",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
  "X-Frame-Options": "DENY",
  "X-Robots-Tag": "noindex, nofollow, noarchive",
  "Permissions-Policy": "microphone=(), camera=(), geolocation=()",
};
const empty = (status) => new Response(null, { status, headers });

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (url.origin !== "https://dash.glyvox.com" || url.pathname !== "/")
      return empty(404);
    if (!["GET", "HEAD"].includes(request.method)) return empty(405);
    if (!(await authorized(request, env.OWNER))) return empty(403);
    if (request.method === "HEAD") return empty(200);
    try {
      // Seed on the first owner visit if the scheduled job has not run yet.
      if (
        !(await env.REPORT.prepare("SELECT 1 FROM sync_state LIMIT 1").first())
      )
        ctx.waitUntil(synchronize(env));
      const data = await history(env);
      const nonce = crypto.randomUUID().replaceAll("-", "");
      const html = template
        .replace("<script>", `<script nonce="${nonce}">`)
        .replace("__HISTORY__", () =>
          JSON.stringify(data).replaceAll("<", "\\u003c"),
        );
      return new Response(html, {
        headers: {
          ...headers,
          "Content-Type": "text/html; charset=utf-8",
          "Content-Security-Policy": `default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
        },
      });
    } catch {
      return empty(503);
    }
  },
  async scheduled(controller, env) {
    await synchronize(env, new Date(controller.scheduledTime));
  },
};
