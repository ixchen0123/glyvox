// The feedback endpoint (worker/feedback.ts) with a fake PostHog: nothing
// here reaches the network.
import assert from "node:assert/strict";
import { test } from "node:test";
import { crc32, deflateSync, inflateSync } from "node:zlib";
import {
  captureBody,
  feedbackLimits,
  handleFeedback,
  networkOf,
  readFeedback,
  surveyFor,
} from "../worker/feedback.ts";
import {
  handleImage,
  imageLimits,
  sniffImage,
  stripMetadata,
} from "../worker/feedback-images.ts";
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

test("a network that sent too many is answered before its message is read", async () => {
  const keys = [];
  const limiter = {
    limit: async ({ key }) => {
      keys.push(key);
      return { success: false };
    },
  };
  const posthog = fakePostHog();
  const sent = (headers) =>
    new Request("https://glyvox.com/api/feedback", {
      method: "POST",
      headers: {
        Origin: "https://glyvox.com",
        "Content-Type": "multipart/form-data; boundary=x",
        "CF-Connecting-IP": "203.0.113.9",
        ...headers,
      },
      body: "a message that is never read",
    });
  const refused = sent({ Accept: "application/json" });
  const response = await handleFeedback(
    refused,
    { FEEDBACK_LIMIT: limiter },
    posthog.send,
  );
  assert.equal(response.status, 429);
  assert.equal(response.headers.get("Retry-After"), "60");
  assert.equal(refused.bodyUsed, false);
  assert.deepEqual(keys, ["203.0.113.9"]);
  // Without JavaScript: back to the page the form is on, in its language.
  for (const [page, back] of [
    ["/zh-tw/feedback/", "/zh-tw/feedback/#failed"],
    ["/feedback/", "/feedback/#failed"],
    ["", "/feedback/#failed"],
  ]) {
    const form = await handleFeedback(
      sent(page ? { Referer: `https://glyvox.com${page}` } : {}),
      { FEEDBACK_LIMIT: limiter },
      posthog.send,
    );
    assert.equal(form.status, 303);
    assert.equal(form.headers.get("Location"), `https://glyvox.com${back}`);
  }
  assert.equal(posthog.calls.length, 0);
});

test("the rate limit counts a network, not each of its IPv6 addresses", () => {
  for (const [ip, key] of [
    ["203.0.113.9", "203.0.113.9"],
    ["::ffff:203.0.113.9", "203.0.113.9"],
    ["2001:db8:12:34:aaaa:bbbb:cccc:dddd", "2001:db8:12:34::/64"],
    ["2001:DB8:0012:34::1", "2001:db8:12:34::/64"],
    ["2001:db8::1", "2001:db8:0:0::/64"],
    ["2001:db8:12:35::1", "2001:db8:12:35::/64"],
    ["::1", "0:0:0:0::/64"],
    [null, "unknown"],
  ])
    assert.equal(networkOf(ip), key);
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

// Images (worker/feedback-images.ts): tiny hand-built files whose metadata
// says "secret", a Map-backed bucket and a fixed signing secret.
const enc = new TextEncoder();
const bytes = (...parts) =>
  Uint8Array.from(
    parts.flatMap((part) =>
      typeof part === "string" ? [...enc.encode(part)] : [...part],
    ),
  );
const be32 = (n) => [
  (n >>> 24) & 255,
  (n >>> 16) & 255,
  (n >>> 8) & 255,
  n & 255,
];
const le32 = (n) => [
  n & 255,
  (n >>> 8) & 255,
  (n >>> 16) & 255,
  (n >>> 24) & 255,
];
const pngChunk = (type, data) =>
  bytes(be32(data.length), type, data, [0, 0, 0, 0]);
const png = bytes(
  [0x89],
  "PNG",
  [0x0d, 0x0a, 0x1a, 0x0a],
  pngChunk("IHDR", bytes(be32(1), be32(1), [8, 6, 0, 0, 0])),
  pngChunk("tEXt", bytes("Comment\0secret place")),
  pngChunk("IDAT", bytes([1, 2, 3])),
  pngChunk("IEND", bytes()),
);
const exif = bytes(
  "Exif\0\0II",
  [0x2a, 0, 8, 0, 0, 0],
  [1, 0],
  [0x12, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0],
  [0, 0, 0, 0],
  "GPS secret",
);
const segment = (marker, payload) =>
  bytes(
    [0xff, marker, (payload.length + 2) >> 8, (payload.length + 2) & 255],
    payload,
  );
const jpeg = bytes(
  [0xff, 0xd8],
  segment(0xe0, bytes("JFIF\0", [1, 1, 0, 0, 1, 0, 1, 0, 0])),
  segment(0xe1, exif),
  segment(0xe1, bytes("http://ns.adobe.com/xap/1.0/\0<x>secret</x>")),
  segment(0xfe, bytes("secret comment")),
  segment(0xdb, bytes([0, 1, 2, 3])),
  segment(0xda, bytes([1, 2, 3])),
  [9, 9, 9, 0xff, 0xd9],
);
const riffChunk = (type, data) =>
  bytes(type, le32(data.length), data, data.length % 2 ? [0] : []);
const webpBody = bytes(
  riffChunk("VP8X", bytes([0x0c, 0, 0, 0, 0, 0, 0, 0, 0, 0])),
  riffChunk("VP8L", bytes([1, 2, 3, 4, 5])),
  riffChunk("EXIF", bytes("secret!!")),
);
const webp = bytes("RIFF", le32(webpBody.length + 4), "WEBP", webpBody);
const gifPicture = bytes(
  [0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0x80],
  [9, 9, 9, 8, 8, 8], // its own two colours
  [2, 2, 0x44, 1, 0],
);
const gif = bytes(
  "GIF89a",
  [1, 0, 1, 0, 0x80, 0, 0],
  [0, 0, 0, 255, 255, 255],
  gifPicture,
  [0x3b],
);
const has = (data, text) => Buffer.from(data).includes(Buffer.from(text));

function fakeBucket() {
  const objects = new Map();
  return {
    objects,
    async put(key, value, options) {
      objects.set(key, { body: value, httpMetadata: options?.httpMetadata });
    },
    async get(key) {
      return objects.get(key) ?? null;
    },
    async delete(keys) {
      for (const key of [keys].flat()) objects.delete(key);
    },
  };
}
const secret = "test-secret";
const imageEnv = (bucket) => ({
  FEEDBACK_IMAGES: bucket,
  FEEDBACK_IMAGE_SECRET: secret,
});

function upload(files, { fields = valid, json = true } = {}) {
  const form = new FormData();
  for (const [name, value] of Object.entries(fields)) form.append(name, value);
  for (const [name, data, type = "image/png"] of files)
    form.append("images", new File([data], name, { type }));
  const headers = {
    Origin: "https://glyvox.com",
    "CF-Connecting-IP": "203.0.113.9",
  };
  if (json) headers.Accept = "application/json";
  return new Request("https://glyvox.com/api/feedback", {
    method: "POST",
    headers,
    body: form,
  });
}

test("images are recognised by their bytes, not their names", () => {
  assert.equal(sniffImage(png), "png");
  assert.equal(sniffImage(jpeg), "jpg");
  assert.equal(sniffImage(webp), "webp");
  assert.equal(sniffImage(gif), "gif");
  for (const other of [
    bytes("<svg xmlns='http://www.w3.org/2000/svg'/>"),
    bytes("<!doctype html><script>alert(1)</script>"),
    bytes([0, 0, 0, 0x18], "ftypheic"),
  ])
    assert.equal(sniffImage(other), null);
});

test("metadata is removed; a JPEG keeps only its orientation", async () => {
  const p = await stripMetadata(png, "png");
  assert.equal(has(p, "secret"), false);
  assert.equal(has(p, "IHDR") && has(p, "IDAT") && has(p, "IEND"), true);

  const j = await stripMetadata(jpeg, "jpg");
  assert.equal(has(j, "secret"), false);
  assert.equal(has(j, "JFIF"), true);
  // SOI, JFIF, then the orientation-only Exif (orientation 6 kept).
  assert.deepEqual([...j.subarray(0, 2)], [0xff, 0xd8]);
  const app1 = j.indexOf(0xe1, 2) - 1;
  assert.equal(j[app1], 0xff);
  assert.equal(has(j.subarray(app1, app1 + 36), "Exif"), true);
  assert.equal(j[app1 + 4 + 6 + 8 + 2 + 9], 6);
  assert.deepEqual([...j.subarray(-5)], [9, 9, 9, 0xff, 0xd9]);

  const w = await stripMetadata(webp, "webp");
  assert.equal(has(w, "secret"), false);
  assert.equal(has(w, "EXIF"), false);
  assert.equal(new DataView(w.buffer).getUint32(4, true), w.length - 8);
  const flags = w[12 + 8];
  assert.equal(flags & 0x0c, 0);

  assert.equal(
    await stripMetadata(bytes([0xff, 0xd8, 0xff, 0xe1, 0xff]), "jpg"),
    null,
  );
});

test("nothing after the first picture of a JPEG is kept", async () => {
  const scan = (...data) =>
    bytes(segment(0xda, bytes([1, 2, 3])), data, [0xff, 0, 0xff, 0xd3, 8]);
  const start = bytes(
    [0xff, 0xd8],
    segment(0xe2, bytes("MPF\0", "where the second picture starts")),
    segment(0xe2, bytes("ICC_PROFILE\0", [1, 1], "colours")),
    segment(0xdb, bytes([0, 1, 2, 3])),
    scan(5),
  );
  // A progressive picture: tables and another scan, with a comment between.
  const more = [segment(0xc4, bytes([6, 6])), scan(7), [0xff, 0xd9]];
  const comment = segment(0xfe, bytes("secret comment"));
  const clean = await stripMetadata(bytes(start, ...more), "jpg");
  assert.equal(has(clean, "ICC_PROFILE"), true);
  assert.equal(has(clean, "MPF"), false);
  const end = bytes(scan(5), ...more);
  assert.deepEqual(clean.subarray(-end.length), end);
  // The second picture of an HDR photo, and the video of a motion photo.
  for (const after of [jpeg, bytes([0, 0, 0, 0x18], "ftypmp42 secret video")])
    assert.deepEqual(
      await stripMetadata(bytes(start, comment, ...more, after), "jpg"),
      clean,
    );
  // Cut off while it was sent: what there is can still be shown.
  const cut = await stripMetadata(bytes(start), "jpg");
  assert.deepEqual(cut.subarray(-scan(5).length), scan(5));
  assert.equal(
    has(await stripMetadata(bytes(start, jpeg), "jpg"), "secret"),
    false,
  );
});

test("blocks a browser does not draw are left out", async () => {
  const colours = pngChunk("sRGB", bytes([0]));
  const p = await stripMetadata(
    bytes(
      png.subarray(0, 33),
      colours,
      pngChunk("caBX", bytes("secret origin")),
      png.subarray(33),
    ),
    "png",
  );
  assert.equal(has(p, "secret"), false);
  assert.equal(has(p, "sRGB"), true);
  const body = bytes(
    riffChunk("ICCP", bytes("colours")),
    riffChunk("VP8 ", bytes([1, 2])),
    riffChunk("C2PA", bytes("secret origin")),
  );
  const w = await stripMetadata(
    bytes("RIFF", le32(body.length + 4), "WEBP", body),
    "webp",
  );
  assert.equal(has(w, "secret"), false);
  assert.equal(has(w, "ICCP") && has(w, "VP8 "), true);
});

test("a GIF keeps its pictures, timing and loop, and nothing else", async () => {
  const blocks = (...parts) =>
    bytes(...parts.map((part) => bytes([part.length], part)), [0]);
  const extension = (label, ...parts) => bytes([0x21, label], blocks(...parts));
  const start = gif.subarray(0, 19);
  const loop = extension(0xff, bytes("NETSCAPE2.0"), bytes([1, 0, 0]));
  const timing = extension(0xf9, bytes([5, 10, 0, 1]));
  // 249 from the left: not to be taken for a timing block.
  const placed = bytes([0x2c, 0xf9], gifPicture.subarray(2));
  const clean = bytes(start, loop, timing, placed, timing, gifPicture, [0x3b]);
  const comment = extension(0xfe, bytes("secret "), bytes("comment"));
  const marked = bytes(
    start,
    comment,
    loop,
    extension(0xff, bytes("XMP DataXMP"), bytes("secret place")),
    timing,
    placed,
    extension(0x01, bytes("where text goes"), bytes("secret text")),
    comment,
    timing,
    extension(0x01, bytes("where text goes"), bytes("secret text")),
    timing,
    gifPicture,
    [0x3b],
    "secret after the end",
  );
  assert.deepEqual(await stripMetadata(clean, "gif"), clean);
  assert.deepEqual(await stripMetadata(marked, "gif"), clean);
  assert.deepEqual(await stripMetadata(gif, "gif"), gif);
  // More hidden in the blocks that stay.
  assert.deepEqual(
    await stripMetadata(
      bytes(
        start,
        extension(
          0xff,
          bytes("NETSCAPE2.0"),
          bytes([1, 0, 0]),
          bytes("secret"),
        ),
        extension(0xf9, bytes([5, 10, 0, 1], "secret")),
        placed,
        timing,
        gifPicture,
        [0x3b],
      ),
      "gif",
    ),
    clean,
  );
  // Cut off while it was sent, or broken after its first picture.
  const half = gif.subarray(0, -4);
  assert.deepEqual(await stripMetadata(half, "gif"), bytes(half, [0x3b]));
  assert.deepEqual(
    await stripMetadata(bytes(gif.subarray(0, -1), "secret"), "gif"),
    gif,
  );
  for (const none of [start, bytes("GIF89a"), bytes(start, comment, [0x3b])])
    assert.equal(await stripMetadata(none, "gif"), null);
});

test("a colour profile keeps its colours, not the display it describes", async () => {
  // Every Mac screenshot holds its display's model and serial number.
  const profile = (...tags) => {
    let at = 132 + tags.length * 12;
    const table = tags.map(([type, data]) => {
      const entry = bytes(type, be32(at), be32(data.length));
      at += data.length;
      return entry;
    });
    const header = new Uint8Array(128);
    header.set(be32(at));
    header.set(bytes("secret date!"), 24);
    header.set(bytes("acsp"), 36);
    header.set(bytes("secret s"), 48);
    header.set(bytes("secret checksum!"), 84);
    return bytes(
      header,
      be32(tags.length),
      ...table,
      ...tags.map(([, data]) => data),
    );
  };
  const before = profile(
    ["desc", bytes("secret name")],
    ["rXYZ", bytes("red here")],
    ["mmod", bytes("secret serial")],
    ["rTRC", bytes("curve")],
  );
  const check = (after) => {
    assert.equal(after.length, before.length);
    assert.equal(has(after, "secret") || has(after, "mmod"), false);
    assert.equal(has(after, "acsp"), true);
    const view = new DataView(after.buffer, after.byteOffset);
    assert.equal(view.getUint32(128), 2);
    for (const [at, type, data] of [
      [132, "rXYZ", "red here"],
      [144, "rTRC", "curve"],
    ]) {
      const from = view.getUint32(at + 4);
      assert.equal(has(after.subarray(at, at + 4), type), true);
      assert.equal(view.getUint32(at + 8), data.length);
      assert.equal(has(after.subarray(from, from + data.length), data), true);
    }
  };
  const withProfile = (data) =>
    bytes(png.subarray(0, 33), pngChunk("iCCP", data), png.subarray(33));
  const p = await stripMetadata(
    withProfile(bytes("secret display\0", [0], deflateSync(before))),
    "png",
  );
  const length = new DataView(p.buffer).getUint32(33);
  const chunk = p.subarray(37, 41 + length);
  assert.equal(has(chunk, "iCCP"), true);
  assert.equal(has(p, "secret"), false);
  assert.equal(new DataView(p.buffer).getUint32(41 + length), crc32(chunk));
  check(new Uint8Array(inflateSync(chunk.subarray(chunk.indexOf(0) + 2))));
  // One that cannot be read is left out, however much it unpacks to.
  for (const broken of [
    bytes("secret\0", [0], "secret"),
    bytes("secret\0", [0], deflateSync(new Uint8Array(5 * 1024 * 1024))),
    bytes("secret"),
  ])
    assert.equal(
      has(await stripMetadata(withProfile(broken), "png"), "iCCP"),
      false,
    );

  const icc = (number, data) =>
    segment(0xe2, bytes("ICC_PROFILE\0", [number, 2], data));
  const j = await stripMetadata(
    bytes(
      [0xff, 0xd8],
      // In two parts, the second one first.
      icc(2, before.subarray(100)),
      icc(1, before.subarray(0, 100)),
      segment(0xda, bytes([1, 2, 3])),
      [9, 0xff, 0xd9],
    ),
    "jpg",
  );
  const second = before.length - 100;
  check(
    bytes(
      j.subarray(2 + 18 + second + 18, 2 + 18 + second + 18 + 100),
      j.subarray(2 + 18, 2 + 18 + second),
    ),
  );

  // A part with nothing in it.
  const empty = await stripMetadata(
    bytes(
      [0xff, 0xd8],
      segment(0xe2, bytes("ICC_PROFILE\0")),
      segment(0xda, bytes([1, 2, 3])),
      [9, 0xff, 0xd9],
    ),
    "jpg",
  );
  assert.equal(has(empty, "ICC_PROFILE"), false);

  const body = bytes(riffChunk("ICCP", before), riffChunk("VP8 ", bytes([1])));
  const w = await stripMetadata(
    bytes("RIFF", le32(body.length + 4), "WEBP", body),
    "webp",
  );
  check(w.slice(20, 20 + before.length));
});

test("images are stored stripped and the response links to them", async () => {
  const bucket = fakeBucket();
  const posthog = fakePostHog();
  const response = await handleFeedback(
    upload([
      ["shot.png", png],
      ["photo.jpg", jpeg, "image/jpeg"],
    ]),
    { FEEDBACK_SURVEY: "production", ...imageEnv(bucket) },
    posthog.send,
    fixed,
    id,
  );
  assert.equal(response.status, 200);
  assert.deepEqual(
    [...bucket.objects.keys()],
    [`${id()}/1.png`, `${id()}/2.jpg`],
  );
  for (const { body } of bucket.objects.values())
    assert.equal(has(body, "secret"), false);
  const p = posthog.calls[0].body.properties;
  const survey = config.surveys.production;
  const links = p[`$survey_response_${survey.questions.images.id}`].split("\n");
  assert.equal(links.length, 2);
  assert.equal(p.feedback_images, 2);
  assert.match(
    links[0],
    /^https:\/\/glyvox\.com\/api\/feedback\/image\/11111111-2222-4333-8444-555555555555\/1\.png\?exp=\d+&sig=[0-9a-f]{64}$/,
  );

  // The link serves the stored image, as an image that cannot run script.
  const served = await handleImage(
    new Request(links[1]),
    imageEnv(bucket),
    fixed,
  );
  assert.equal(served.status, 200);
  assert.equal(served.headers.get("Content-Type"), "image/jpeg");
  assert.match(served.headers.get("Content-Security-Policy"), /sandbox/);
  assert.deepEqual(
    new Uint8Array(await served.arrayBuffer()),
    bucket.objects.get(`${id()}/2.jpg`).body,
  );
  // A changed signature, key or expiry, or an expired link, finds nothing.
  const url = new URL(links[0]);
  const tampered = [
    links[0].replace(/sig=./, "sig=0"),
    links[0].replace("/1.png", "/2.png"),
    links[0].replace(/exp=(\d+)/, (_, n) => `exp=${Number(n) + 1}`),
  ];
  for (const link of tampered)
    assert.equal(
      (await handleImage(new Request(link), imageEnv(bucket), fixed)).status,
      404,
    );
  const later = () =>
    new Date((Number(url.searchParams.get("exp")) + 1) * 1000);
  assert.equal(
    (await handleImage(new Request(links[0]), imageEnv(bucket), later)).status,
    404,
  );
  assert.equal(
    (
      await handleImage(
        new Request(links[0]),
        { FEEDBACK_IMAGES: bucket },
        fixed,
      )
    ).status,
    404,
  );
});

test("too many, too large or non-image files are refused before storing", async () => {
  for (const files of [
    [
      ["1.png", png],
      ["2.png", png],
      ["3.png", png],
      ["4.png", png],
    ],
    [["page.svg", bytes("<svg/>"), "image/png"]],
    [["big.png", new Uint8Array(imageLimits.bytes + 1)]],
  ]) {
    const bucket = fakeBucket();
    const posthog = fakePostHog();
    const response = await handleFeedback(
      upload(files),
      imageEnv(bucket),
      posthog.send,
    );
    assert.equal(response.status, 400, files[0][0]);
    assert.deepEqual(await response.json(), { error: "images" });
    assert.equal(bucket.objects.size, 0);
    assert.equal(posthog.calls.length, 0);
  }
  // An empty file input (nothing chosen) is no image.
  const posthog = fakePostHog();
  const empty = await handleFeedback(
    upload([["", bytes(), "application/octet-stream"]]),
    {},
    posthog.send,
  );
  assert.equal(empty.status, 200);
  assert.equal(
    `$survey_response_${config.surveys.dev.questions.images.id}` in
      posthog.calls[0].body.properties,
    false,
  );
});

test("images of a message PostHog did not take are deleted", async () => {
  const bucket = fakeBucket();
  const response = await handleFeedback(
    upload([["shot.png", png]]),
    imageEnv(bucket),
    fakePostHog(503).send,
  );
  assert.equal(response.status, 502);
  assert.equal(bucket.objects.size, 0);
  // Without a bucket the images cannot be kept, so nothing is sent.
  const posthog = fakePostHog();
  const missing = await handleFeedback(
    upload([["shot.png", png]]),
    {},
    posthog.send,
  );
  assert.equal(missing.status, 502);
  assert.equal(posthog.calls.length, 0);
});

test("a multipart form sent without JavaScript is redirected", async () => {
  const { elapsed, ...noScript } = valid;
  const bucket = fakeBucket();
  const sent = await handleFeedback(
    upload([["shot.gif", gif, "image/gif"]], { fields: noScript, json: false }),
    imageEnv(bucket),
    fakePostHog().send,
    fixed,
    id,
  );
  assert.equal(sent.status, 303);
  assert.equal(
    sent.headers.get("Location"),
    "https://glyvox.com/zh-tw/feedback/#sent",
  );
  assert.equal(bucket.objects.has(`${id()}/1.gif`), true);
  const refused = await handleFeedback(
    upload([["x.txt", bytes("hello"), "text/plain"]], {
      fields: noScript,
      json: false,
    }),
    imageEnv(fakeBucket()),
    fakePostHog().send,
  );
  assert.equal(
    refused.headers.get("Location"),
    "https://glyvox.com/zh-tw/feedback/#failed",
  );
});
