// The feedback endpoint (worker/feedback.ts) with a fake PostHog: nothing
// here reaches the network.
import assert from "node:assert/strict";
import { test } from "node:test";
import {
  captureBody,
  feedbackLimits,
  handleFeedback,
  readFeedback,
  surveyFor,
} from "../worker/feedback.ts";
import config from "../worker/feedback-config.json" with { type: "json" };

const valid = {
  kind: "problem",
  details: "The shortcut stops working after sleep.",
  version: "0.21.4",
  mac: "macOS 26.1, MacBook Air M3",
  email: "",
  locale: "zh-tw",
  website: "",
  elapsed: "9000",
};

function request(body, { origin = "https://glyvox.com", form = false } = {}) {
  const headers = {
    "Content-Type": form
      ? "application/x-www-form-urlencoded"
      : "application/json",
    "CF-Connecting-IP": "203.0.113.9",
  };
  if (origin) headers.Origin = origin;
  return new Request("https://glyvox.com/api/feedback", {
    method: "POST",
    headers,
    body: form
      ? new URLSearchParams(body).toString()
      : typeof body === "string"
        ? body
        : JSON.stringify(body),
  });
}

function fakePostHog(status = 200) {
  const calls = [];
  const send = async (url, init) => {
    calls.push({ url, body: JSON.parse(init.body) });
    return new Response("{}", { status });
  };
  return { calls, send };
}

const fixed = () => new Date("2026-12-07T04:00:00Z");
const id = () => "11111111-2222-4333-8444-555555555555";

test("a valid submission becomes one completed survey response", async () => {
  const posthog = fakePostHog();
  const response = await handleFeedback(
    request(valid),
    { FEEDBACK_SURVEY: "production" },
    posthog.send,
    fixed,
    id,
  );
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true });
  assert.equal(posthog.calls.length, 1);
  const [{ url, body }] = posthog.calls;
  assert.equal(url, `${config.host}/i/v0/e/`);
  const survey = config.surveys.production;
  assert.equal(body.event, "survey sent");
  assert.equal(body.api_key, config.token);
  assert.match(body.api_key, /^phc_/);
  assert.equal(body.distinct_id, `feedback-${id()}`);
  const p = body.properties;
  assert.equal(p.$survey_id, survey.id);
  assert.equal(p.$survey_submission_id, id());
  assert.equal(p.$survey_completed, true);
  assert.equal(p.$process_person_profile, false);
  assert.equal(p.environment, "production");
  assert.equal(p[`$survey_response_${survey.questions.kind.id}`], "Problem");
  assert.equal(
    p[`$survey_response_${survey.questions.details.id}`],
    valid.details,
  );
  assert.equal(p[`$survey_response_${survey.questions.version.id}`], "0.21.4");
  // Unanswered questions are omitted, and nothing identifies the sender.
  assert.equal(`$survey_response_${survey.questions.email.id}` in p, false);
  assert.equal(JSON.stringify(body).includes("203.0.113.9"), false);
  assert.deepEqual(
    p.$survey_questions.map((q) => q.id),
    Object.values(survey.questions).map((q) => q.id),
  );
});

test("only the deployed production Worker answers into the production survey", async () => {
  assert.equal(
    surveyFor("production", "203.0.113.9").environment,
    "production",
  );
  // The dev site, a missing setting and wrangler dev's loopback client.
  for (const [setting, ip] of [
    ["dev", "203.0.113.9"],
    [undefined, "203.0.113.9"],
    ["production", "127.0.0.1"],
    ["production", "::1"],
    ["production", null],
  ])
    assert.equal(surveyFor(setting, ip).environment, "dev", `${setting} ${ip}`);
  const body = captureBody(
    readFeedback(valid).feedback,
    surveyFor("dev", "203.0.113.9"),
    id(),
    fixed(),
  );
  assert.equal(body.properties.$survey_id, config.surveys.dev.id);
  assert.notEqual(config.surveys.dev.id, config.surveys.production.id);
  // The handler reads the setting from the Worker's environment.
  const posthog = fakePostHog();
  await handleFeedback(request(valid), {}, posthog.send, fixed, id);
  assert.equal(posthog.calls[0].body.properties.environment, "dev");
});

test("both surveys ask the same questions", () => {
  const shape = (survey) =>
    Object.entries(survey.questions).map(([key, q]) => [key, q.question]);
  assert.deepEqual(shape(config.surveys.dev), shape(config.surveys.production));
});

test("invalid fields are refused before anything is sent", async () => {
  for (const change of [
    { kind: "question" },
    { details: "short" },
    { details: "x".repeat(feedbackLimits.details + 1) },
    { email: "not an email" },
    { locale: "fr" },
    { version: "v".repeat(feedbackLimits.version + 1) },
  ]) {
    const posthog = fakePostHog();
    const response = await handleFeedback(
      request({ ...valid, ...change }),
      {},
      posthog.send,
    );
    assert.equal(response.status, 400, JSON.stringify(change));
    assert.equal(posthog.calls.length, 0);
  }
  const posthog = fakePostHog();
  assert.equal(
    (await handleFeedback(request("{not json"), {}, posthog.send)).status,
    400,
  );
  assert.equal(
    (await handleFeedback(request("[1]"), {}, posthog.send)).status,
    400,
  );
  assert.equal(posthog.calls.length, 0);
});

test("bots get a success answer and nothing is sent", async () => {
  for (const change of [
    { website: "https://spam.example" },
    { elapsed: "300" },
  ]) {
    const posthog = fakePostHog();
    const response = await handleFeedback(
      request({ ...valid, ...change }),
      {},
      posthog.send,
    );
    assert.equal(response.status, 200);
    assert.equal(posthog.calls.length, 0);
  }
});

test("other sites, methods, types and oversized bodies are refused", async () => {
  const posthog = fakePostHog();
  const send = posthog.send;
  assert.equal(
    (
      await handleFeedback(
        request(valid, { origin: "https://evil.example" }),
        {},
        send,
      )
    ).status,
    403,
  );
  assert.equal(
    (await handleFeedback(request(valid, { origin: null }), {}, send)).status,
    403,
  );
  assert.equal(
    (
      await handleFeedback(
        new Request("https://glyvox.com/api/feedback"),
        {},
        send,
      )
    ).status,
    405,
  );
  const text = new Request("https://glyvox.com/api/feedback", {
    method: "POST",
    headers: { Origin: "https://glyvox.com", "Content-Type": "text/plain" },
    body: "hi",
  });
  assert.equal((await handleFeedback(text, {}, send)).status, 415);
  const big = request({ ...valid, details: "x".repeat(feedbackLimits.body) });
  assert.equal((await handleFeedback(big, {}, send)).status, 413);
  assert.equal(posthog.calls.length, 0);
});

test("the rate limit is keyed on the client IP and stops sending", async () => {
  const keys = [];
  const limiter = {
    limit: async ({ key }) => {
      keys.push(key);
      return { success: false };
    },
  };
  const posthog = fakePostHog();
  const response = await handleFeedback(
    request(valid),
    { FEEDBACK_LIMIT: limiter },
    posthog.send,
  );
  assert.equal(response.status, 429);
  assert.deepEqual(keys, ["203.0.113.9"]);
  assert.equal(posthog.calls.length, 0);
});

test("a PostHog failure is reported, not hidden", async () => {
  const posthog = fakePostHog(503);
  const response = await handleFeedback(request(valid), {}, posthog.send);
  assert.equal(response.status, 502);
  const thrown = await handleFeedback(request(valid), {}, async () => {
    throw new TypeError("network");
  });
  assert.equal(thrown.status, 502);
});

test("a form sent without JavaScript returns to the page in its language", async () => {
  const { elapsed, ...noScript } = valid;
  const posthog = fakePostHog();
  const sent = await handleFeedback(
    request(noScript, { form: true }),
    {},
    posthog.send,
  );
  assert.equal(sent.status, 303);
  assert.equal(
    sent.headers.get("Location"),
    "https://glyvox.com/zh-tw/feedback/#sent",
  );
  assert.equal(posthog.calls.length, 1);
  const failed = await handleFeedback(
    request({ ...noScript, locale: "en", details: "" }, { form: true }),
    {},
    posthog.send,
  );
  assert.equal(
    failed.headers.get("Location"),
    "https://glyvox.com/feedback/#failed",
  );
});

test("text is cleaned: control characters removed, single lines collapsed", () => {
  const read = readFeedback({
    ...valid,
    details: "  Line one\r\nLine two\u0007  ",
    mac: "macOS 26\n  MacBook",
  });
  assert.equal(read.ok, true);
  assert.equal(read.feedback.details, "Line one\nLine two");
  assert.equal(read.feedback.mac, "macOS 26 MacBook");
});
