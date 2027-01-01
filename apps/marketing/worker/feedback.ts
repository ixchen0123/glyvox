// The feedback form's endpoint, POST /api/feedback (the form is
// src/components/FeedbackForm.astro). Each accepted submission becomes one
// `survey sent` event of a headless PostHog survey (feedback-config.json), so
// it shows in PostHog ▸ Surveys. It is sent from this Worker, not the page:
// the form works without the analytics SDK and without analytics consent
// (sending it is the visitor's own request), ad blockers that block PostHog's
// hosts do not drop it, and the visitor's IP address never reaches PostHog.
// Attached images go to a private R2 bucket and the response carries signed
// links to them (feedback-images.ts).
// Nothing here creates a public GitHub issue: the maintainer triages.
import config from "./feedback-config.json" with { type: "json" };
import languages from "../src/i18n/locales.json" with { type: "json" };
import {
  imageLimits,
  prepareImages,
  storeImages,
  type ImageEnv,
} from "./feedback-images.ts";

export const feedbackPath = "/api/feedback";

export const feedbackLimits = {
  detailsMin: 10,
  details: 5000,
  version: 80,
  mac: 120,
  email: 254,
  /** The whole request body, in bytes, without and with images. */
  body: 16_384,
  upload: imageLimits.count * imageLimits.bytes + 65_536,
  /** A person cannot read and fill the form faster than this. */
  minimumMs: 2500,
} as const;

export interface FeedbackLimiter {
  limit(options: { key: string }): Promise<{ success: boolean }>;
}

export interface FeedbackEnv extends ImageEnv {
  /** Workers rate limiting (wrangler.jsonc `ratelimits`), per network. */
  FEEDBACK_LIMIT?: FeedbackLimiter;
  /** Which survey receives submissions (wrangler.jsonc `vars`): only the
   * production Worker sets "production"; the dev site sets "dev". */
  FEEDBACK_SURVEY?: string;
}

export interface Feedback {
  kind: "problem" | "idea";
  details: string;
  version: string;
  mac: string;
  email: string;
  locale: string;
}

type Survey = (typeof config.surveys)["production"];

const codes = new Set(languages.map((language) => language.code));
export const emailShape = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

/** Plain text: no control characters except line breaks and tabs. */
function clean(value: unknown, max: number, multiline = false) {
  if (typeof value !== "string") return "";
  const text = value
    .replace(/\r\n?/g, "\n")
    .replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, "")
    .trim();
  const single = multiline ? text : text.replace(/\s+/g, " ");
  return single.length > max ? null : single;
}

/**
 * Validates one submission. `spam` is answered like a success so a bot
 * learns nothing: the hidden `website` field was filled, or the form was
 * sent sooner after it appeared than a person could (`elapsed`, set by the
 * page's script; a form sent without JavaScript has none).
 */
export function readFeedback(
  fields: Record<string, unknown>,
):
  { ok: true; feedback: Feedback } | { ok: false; reason: "invalid" | "spam" } {
  if (typeof fields.website === "string" && fields.website.trim() !== "")
    return { ok: false, reason: "spam" };
  const elapsed = Number(fields.elapsed);
  if (
    fields.elapsed !== undefined &&
    fields.elapsed !== "" &&
    (!Number.isFinite(elapsed) || elapsed < feedbackLimits.minimumMs)
  )
    return { ok: false, reason: "spam" };

  const kind = fields.kind;
  const details = clean(fields.details, feedbackLimits.details, true);
  const version = clean(fields.version, feedbackLimits.version);
  const mac = clean(fields.mac, feedbackLimits.mac);
  const email = clean(fields.email, feedbackLimits.email);
  const locale = typeof fields.locale === "string" ? fields.locale : "en";
  if (
    (kind !== "problem" && kind !== "idea") ||
    details === null ||
    details.length < feedbackLimits.detailsMin ||
    version === null ||
    mac === null ||
    email === null ||
    (email !== "" && !emailShape.test(email)) ||
    !codes.has(locale)
  )
    return { ok: false, reason: "invalid" };
  return { ok: true, feedback: { kind, details, version, mac, email, locale } };
}

const loopback = /^(127\.|::1$|::ffff:127\.|localhost$)/;

/**
 * The production survey only when the deployed production Worker says so
 * (`FEEDBACK_SURVEY`) and the request came through Cloudflare's edge, which
 * always sets a public CF-Connecting-IP. `wrangler dev` reads the top-level
 * (production) vars and rewrites the request URL to glyvox.com, so neither
 * alone can tell a local run apart; its client is a loopback address or none.
 * Everything else answers into the dev survey.
 */
export function surveyFor(
  setting: string | undefined,
  clientIp: string | null,
): { environment: "production" | "dev"; survey: Survey } {
  return setting === "production" && clientIp && !loopback.test(clientIp)
    ? { environment: "production", survey: config.surveys.production }
    : { environment: "dev", survey: config.surveys.dev };
}

/** The capture request body for one submission (PostHog's API survey
 * contract: one `survey sent` per submission ID, completed). Each sender is
 * a new anonymous ID with no person profile. */
export function captureBody(
  feedback: Feedback,
  target: ReturnType<typeof surveyFor>,
  submissionId: string,
  now: Date,
  images: string[] = [],
) {
  const { environment, survey } = target;
  const q = survey.questions;
  const answers: Record<string, string> = {
    [q.kind.id]: feedback.kind === "problem" ? "Problem" : "Idea",
    [q.details.id]: feedback.details,
  };
  if (feedback.version) answers[q.version.id] = feedback.version;
  if (feedback.mac) answers[q.mac.id] = feedback.mac;
  if (feedback.email) answers[q.email.id] = feedback.email;
  if (images.length) answers[q.images.id] = images.join("\n");
  return {
    api_key: config.token,
    event: "survey sent",
    distinct_id: `feedback-${submissionId}`,
    timestamp: now.toISOString(),
    properties: {
      $survey_id: survey.id,
      $survey_submission_id: submissionId,
      $survey_completed: true,
      $survey_questions: Object.values(q).map(({ id, question }) => ({
        id,
        question,
      })),
      ...Object.fromEntries(
        Object.entries(answers).map(([id, value]) => [
          `$survey_response_${id}`,
          value,
        ]),
      ),
      $process_person_profile: false,
      $geoip_disable: true,
      $lib: "glyvox-marketing-worker",
      site: "glyvox-marketing",
      environment,
      event_schema_version: 1,
      feedback_kind: feedback.kind,
      feedback_images: images.length,
      locale: feedback.locale,
    },
  };
}

const securityHeaders = {
  "Cache-Control": "no-store",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "strict-origin-when-cross-origin",
};

function json(status: number, body: object, extra: HeadersInit = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...securityHeaders,
      "Content-Type": "application/json; charset=utf-8",
      ...extra,
    },
  });
}

/** The form page in the submission's language, for forms sent without
 * JavaScript: the page shows #sent or #failed (CSS :target). */
function formPage(url: URL, locale: string, outcome: "sent" | "failed") {
  const prefix = locale === "en" ? "" : `/${locale}`;
  return new Response(null, {
    status: 303,
    headers: {
      ...securityHeaders,
      Location: new URL(`${prefix}/feedback/#${outcome}`, url).href,
    },
  });
}

/** What the rate limit counts: an IPv4 address, or the /64 network of an
 * IPv6 address, since one connection can use any address in it. */
export function networkOf(ip: string | null) {
  if (!ip?.includes(":")) return ip ?? "unknown";
  // IPv4 written as IPv6.
  if (ip.includes(".")) return ip.slice(ip.lastIndexOf(":") + 1);
  const [before, after] = ip
    .split("::")
    .map((part) => (part ? part.split(":") : []));
  const zeros = after ? 8 - before.length - after.length : 0;
  const groups = [...before, ...Array(zeros).fill("0"), ...(after ?? [])];
  const network = groups
    .slice(0, 4)
    .map((group) => parseInt(group, 16).toString(16));
  return `${network.join(":")}::/64`;
}

/** The language of the page a form is on, before its fields are read. */
function pageLocale(request: Request) {
  const page = request.headers.get("Referer") ?? "";
  const first = URL.canParse(page) ? new URL(page).pathname.split("/")[1] : "";
  return codes.has(first) ? first : "en";
}

export async function handleFeedback(
  request: Request,
  env: FeedbackEnv,
  send: typeof fetch = fetch,
  now: () => Date = () => new Date(),
  newId: () => string = () => crypto.randomUUID(),
): Promise<Response> {
  const url = new URL(request.url);
  if (request.method !== "POST")
    return json(405, { error: "method" }, { Allow: "POST" });
  // Only this site's own pages may send: browsers always add Origin to a POST.
  if (request.headers.get("Origin") !== url.origin)
    return json(403, { error: "origin" });

  const type = request.headers.get("Content-Type") ?? "";
  const isJson = type.startsWith("application/json");
  const isMultipart = type.startsWith("multipart/form-data");
  if (
    !isJson &&
    !isMultipart &&
    !type.startsWith("application/x-www-form-urlencoded")
  )
    return json(415, { error: "type" });
  // The page's script asks for JSON answers; a form the browser posts by
  // itself (no JavaScript) gets redirected back to the page.
  const isForm =
    !isJson &&
    !(request.headers.get("Accept") ?? "").includes("application/json");
  const limit = isMultipart ? feedbackLimits.upload : feedbackLimits.body;
  const declared = Number(request.headers.get("Content-Length") ?? 0);
  if (declared > limit) return json(413, { error: "size" });
  // Before the message and its images are read.
  if (env.FEEDBACK_LIMIT) {
    const key = networkOf(request.headers.get("CF-Connecting-IP"));
    const { success } = await env.FEEDBACK_LIMIT.limit({ key });
    if (!success)
      return isForm
        ? formPage(url, pageLocale(request), "failed")
        : json(429, { error: "busy" }, { "Retry-After": "60" });
  }
  const raw = new Uint8Array(await request.arrayBuffer());
  if (raw.length > limit) return json(413, { error: "size" });

  let fields: Record<string, unknown>;
  let files: File[] = [];
  try {
    if (isMultipart) {
      const data = await new Response(raw, {
        headers: { "Content-Type": type },
      }).formData();
      fields = {};
      for (const [name, value] of data) {
        if (typeof value === "string") fields[name] = value;
        else if (name === "images") files.push(value as File);
      }
    } else {
      const text = new TextDecoder().decode(raw);
      fields = isJson
        ? (JSON.parse(text) as Record<string, unknown>)
        : Object.fromEntries(new URLSearchParams(text));
    }
    if (!fields || typeof fields !== "object" || Array.isArray(fields))
      throw new Error("not an object");
  } catch {
    return json(400, { error: "invalid" });
  }
  const locale =
    typeof fields.locale === "string" && codes.has(fields.locale)
      ? fields.locale
      : "en";
  const failed = (status: number, error: string) =>
    isForm ? formPage(url, locale, "failed") : json(status, { error });

  const read = readFeedback(fields);
  if (!read.ok && read.reason === "spam")
    return isForm ? formPage(url, locale, "sent") : json(200, { ok: true });
  if (!read.ok) return failed(400, "invalid");
  const images = await prepareImages(files);
  if (!images) return failed(400, "images");
  const { FEEDBACK_IMAGES: bucket, FEEDBACK_IMAGE_SECRET: secret } = env;
  if (images.length && (!bucket || !secret)) {
    console.error("feedback: images sent but no bucket or secret configured");
    return failed(502, "unavailable");
  }

  const submissionId = newId();
  const stored: string[] = [];
  try {
    const links =
      images.length && bucket && secret
        ? (
            await storeImages(
              images,
              submissionId,
              { FEEDBACK_IMAGES: bucket, FEEDBACK_IMAGE_SECRET: secret },
              url.origin,
              now(),
              stored,
            )
          ).links
        : [];
    const response = await send(`${config.host}/i/v0/e/`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(
        captureBody(
          read.feedback,
          surveyFor(
            env.FEEDBACK_SURVEY,
            request.headers.get("CF-Connecting-IP"),
          ),
          submissionId,
          now(),
          links,
        ),
      ),
      signal: AbortSignal.timeout(8000),
    });
    if (!response.ok) throw new Error(`PostHog answered ${response.status}`);
  } catch (error) {
    console.error("feedback: capture failed", String(error));
    // Images of a message that never arrived are not kept.
    if (stored.length) await bucket?.delete(stored).catch(() => {});
    return failed(502, "unavailable");
  }
  return isForm ? formPage(url, locale, "sent") : json(200, { ok: true });
}
