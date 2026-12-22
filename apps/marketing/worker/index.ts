// The site is static assets (wrangler.jsonc). A matching asset is served
// without this Worker, with the headers from public/_headers; the Worker
// handles downloads, anonymous counters, feedback and missing assets, for which
// it serves the static 404 page with `Cache-Control: no-store`: under /_astro/ the
// _headers rule would otherwise mark the 404 immutable for a year, so a
// browser that asked for a new hashed file a moment before a deploy reached
// it kept the 404 and lost that script until the next build.
// Anonymous totals and fixed DMG redirects live in growth.ts alongside the feedback form's POST /api/feedback
// (feedback.ts) and its signed image links (feedback-images.ts).
import { feedbackPath, handleFeedback, type FeedbackEnv } from "./feedback";
import { handleImage, imagePathPrefix } from "./feedback-images";
import { growth, type GrowthEnv } from "./growth";

interface Env extends FeedbackEnv, GrowthEnv {
  ASSETS: { fetch(request: Request): Promise<Response> };
}

export default {
  async fetch(
    request: Request,
    env: Env,
    ctx: Parameters<typeof growth>[2],
  ): Promise<Response> {
    const { pathname } = new URL(request.url);
    if (pathname === feedbackPath) return handleFeedback(request, env);
    if (pathname.startsWith(imagePathPrefix)) return handleImage(request, env);
    const metrics = await growth(request, env, ctx);
    if (metrics) return metrics;
    const asset = await env.ASSETS.fetch(request);
    // Redirects from public/_redirects and refused methods pass through.
    if (asset.status !== 404) return asset;
    const page = await env.ASSETS.fetch(
      new Request(new URL("/404", request.url)),
    );
    const response = new Response(page.body, {
      status: 404,
      headers: page.headers,
    });
    response.headers.set("Cache-Control", "no-store");
    response.headers.delete("ETag");
    response.headers.set("X-Content-Type-Options", "nosniff");
    response.headers.set("Referrer-Policy", "strict-origin-when-cross-origin");
    response.headers.set(
      "Permissions-Policy",
      "microphone=(), camera=(), geolocation=()",
    );
    response.headers.set("X-Frame-Options", "DENY");
    return response;
  },
};
