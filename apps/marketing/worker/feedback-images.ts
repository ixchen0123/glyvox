// Images attached to a feedback message (worker/feedback.ts). They go to a
// private R2 bucket (wrangler.jsonc `FEEDBACK_IMAGES`, which deletes them
// after 90 days), never to PostHog: the survey response carries one signed
// link per image, and GET /api/feedback/image/<key> serves an image only for
// a valid, unexpired signature (`FEEDBACK_IMAGE_SECRET`). The bytes are
// checked to be PNG, JPEG, WebP or GIF whatever the upload claims, and photo
// metadata (EXIF location, XMP, comments, the display a colour profile names)
// is removed before storing; a JPEG keeps its orientation so photos still show
// upright.

export const imageLimits = {
  count: 3,
  /** Each image, in bytes. The page shrinks larger pictures before sending. */
  bytes: 6 * 1024 * 1024,
  /** Links and stored files last as long as the bucket's lifecycle rule. */
  days: 90,
} as const;

export const imagePathPrefix = "/api/feedback/image/";

export type ImageKind = "png" | "jpg" | "webp" | "gif";

const contentTypes: Record<ImageKind, string> = {
  png: "image/png",
  jpg: "image/jpeg",
  webp: "image/webp",
  gif: "image/gif",
};

/** The subset of R2Bucket this file uses (tests pass a Map-backed fake). */
export interface ImageBucket {
  put(
    key: string,
    value: Uint8Array,
    options?: { httpMetadata?: { contentType?: string } },
  ): Promise<unknown>;
  get(key: string): Promise<{
    body: ReadableStream | Uint8Array | ArrayBuffer | string;
    httpMetadata?: { contentType?: string };
  } | null>;
  delete(keys: string | string[]): Promise<unknown>;
}

export interface ImageEnv {
  FEEDBACK_IMAGES?: ImageBucket;
  FEEDBACK_IMAGE_SECRET?: string;
}

const encoder = new TextEncoder();

const ascii = (bytes: Uint8Array, start: number, length: number) =>
  String.fromCharCode(...bytes.subarray(start, start + length));

/** What the bytes are, whatever the upload's name or type says. */
export function sniffImage(bytes: Uint8Array): ImageKind | null {
  if (
    bytes.length > 8 &&
    bytes[0] === 0x89 &&
    ascii(bytes, 1, 3) === "PNG" &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a
  )
    return "png";
  if (
    bytes.length > 3 &&
    bytes[0] === 0xff &&
    bytes[1] === 0xd8 &&
    bytes[2] === 0xff
  )
    return "jpg";
  if (
    bytes.length > 12 &&
    ascii(bytes, 0, 4) === "RIFF" &&
    ascii(bytes, 8, 4) === "WEBP"
  )
    return "webp";
  if (bytes.length > 6 && /^GIF8[79]a$/.test(ascii(bytes, 0, 6))) return "gif";
  return null;
}

function concat(parts: Uint8Array[]) {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
  let at = 0;
  for (const part of parts) {
    out.set(part, at);
    at += part.length;
  }
  return out;
}

/** The orientation (1–8) in a JPEG's Exif APP1 payload, or 0. */
function exifOrientation(payload: Uint8Array) {
  if (payload.length < 14 || ascii(payload, 0, 6) !== "Exif\0\0") return 0;
  const tiff = payload.subarray(6);
  const view = new DataView(tiff.buffer, tiff.byteOffset, tiff.byteLength);
  const order = ascii(tiff, 0, 2);
  if (order !== "II" && order !== "MM") return 0;
  const little = order === "II";
  const ifd = view.getUint32(4, little);
  if (ifd + 2 > tiff.length) return 0;
  const count = view.getUint16(ifd, little);
  for (let i = 0; i < count; i++) {
    const entry = ifd + 2 + i * 12;
    if (entry + 12 > tiff.length) return 0;
    if (view.getUint16(entry, little) === 0x0112) {
      const value = view.getUint16(entry + 8, little);
      return value >= 1 && value <= 8 ? value : 0;
    }
  }
  return 0;
}

/** An APP1 segment holding only an orientation tag. */
function orientationSegment(orientation: number) {
  return Uint8Array.from([
    0xff,
    0xe1,
    0x00,
    0x22,
    ...[0x45, 0x78, 0x69, 0x66, 0x00, 0x00], // Exif\0\0
    0x4d,
    0x4d,
    0x00,
    0x2a,
    0x00,
    0x00,
    0x00,
    0x08, // MM, 42, IFD0 at 8
    0x00,
    0x01, // one entry
    0x01,
    0x12,
    0x00,
    0x03,
    0x00,
    0x00,
    0x00,
    0x01,
    0x00,
    orientation,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00, // no next IFD
  ]);
}

/** What a browser reads of a colour profile. The rest can name the display a
 * screenshot was taken on, with its serial number. */
const colourTags = new Set(
  (
    "wtpt chad cicp rXYZ gXYZ bXYZ rTRC gTRC bTRC kTRC " +
    "A2B0 A2B1 A2B2 B2A0 B2A1 B2A2"
  ).split(" "),
);

/** A colour profile of the same length with nothing but its colours. One
 * that makes no sense comes back empty, and a browser ignores it. */
function onlyColours(profile: Uint8Array) {
  const out = new Uint8Array(profile.length);
  if (profile.length < 132 || ascii(profile, 36, 4) !== "acsp") return out;
  const view = new DataView(profile.buffer, profile.byteOffset, profile.length);
  out.set(profile.subarray(0, 128));
  out.fill(0, 24, 36); // when it was made
  out.fill(0, 48, 56); // for which device
  out.fill(0, 80, 128); // by whom, and its checksum
  // Real ones have about 20 parts.
  const count = Math.min(view.getUint32(128), 100);
  let kept = 0;
  for (let i = 0; i < count; i++) {
    const entry = 132 + i * 12;
    if (entry + 12 > profile.length) break;
    const from = view.getUint32(entry + 4);
    const end = from + view.getUint32(entry + 8);
    if (end > profile.length || !colourTags.has(ascii(profile, entry, 4)))
      continue;
    out.set(profile.subarray(from, end), from);
    out.set(profile.subarray(entry, entry + 12), 132 + 12 * kept++);
  }
  new DataView(out.buffer).setUint32(128, kept);
  return out;
}

/** Where a scan's image data ends: at the next marker that is not part of it
 * (a stuffed zero, a restart or a fill byte), or at the end of the file. */
function scanEnd(bytes: Uint8Array, from: number) {
  for (let i = from; ; i++) {
    i = bytes.indexOf(0xff, i);
    if (i < 0 || i + 1 >= bytes.length) return bytes.length;
    const next = bytes[i + 1];
    if (next !== 0 && next !== 0xff && !(next >= 0xd0 && next <= 0xd7))
      return i;
  }
}

/** Keeps APP0 (JFIF), a colour profile (ICC in APP2), APP14 (Adobe) and the
 * image data; drops every other APP segment and comments. Ends with the
 * first image: a phone can add a second one or a video after it, each with
 * the place it was taken. */
function stripJpeg(bytes: Uint8Array): Uint8Array | null {
  const kept: Uint8Array[] = [];
  /** A colour profile, in one or more numbered parts. */
  const profile: Uint8Array[] = [];
  let orientation = 0;
  let scanned = false;
  let i = 2;
  while (i < bytes.length) {
    // Once there is a picture, whatever makes no sense after it is left out.
    if (bytes[i] !== 0xff) {
      if (scanned) break;
      return null;
    }
    let marker = bytes[i + 1];
    while (marker === 0xff && i + 2 < bytes.length) marker = bytes[++i + 1];
    if (marker === 0xd9) {
      kept.push(bytes.subarray(i, i + 2));
      break;
    }
    if ((marker >= 0xd0 && marker <= 0xd7) || marker === 0x01) {
      kept.push(bytes.subarray(i, i + 2));
      i += 2;
      continue;
    }
    const end = i + 2 + ((bytes[i + 2] << 8) | bytes[i + 3]);
    if (i + 4 > bytes.length || end > bytes.length || marker === 0xd8) {
      if (scanned) break;
      return null;
    }
    // A progressive file has several scans, with tables between them.
    if (marker === 0xda) {
      const next = scanEnd(bytes, end);
      kept.push(bytes.subarray(i, next));
      scanned = true;
      i = next;
      continue;
    }
    const segment = bytes.slice(i, end);
    if (marker === 0xe1) orientation ||= exifOrientation(segment.subarray(4));
    const colours =
      marker === 0xe2 &&
      segment.length > 18 &&
      ascii(segment, 4, 12) === "ICC_PROFILE\0";
    if (colours) profile.push(segment);
    if (colours || marker < 0xe1 || marker === 0xee) kept.push(segment);
    i = end;
  }
  profile.sort((a, b) => a[16] - b[16]);
  const clean = onlyColours(concat(profile.map((part) => part.subarray(18))));
  let from = 0;
  for (const part of profile) {
    part.set(clean.subarray(from, from + part.length - 18), 18);
    from += part.length - 18;
  }
  if (orientation > 1) {
    const at = kept[0]?.[1] === 0xe0 ? 1 : 0;
    kept.splice(at, 0, orientationSegment(orientation));
  }
  return concat([bytes.subarray(0, 2), ...kept]);
}

/** What a browser draws: the image, its colours, transparency and animation.
 * Anything else can say where a picture comes from. */
const pngChunks = new Set(
  (
    "IHDR PLTE IDAT IEND tRNS gAMA cHRM sRGB cICP mDCV cLLI " +
    "sBIT bKGD pHYs acTL fcTL fdAT"
  ).split(" "),
);
const webpChunks = new Set(["VP8 ", "VP8L", "ALPH", "ANIM", "ANMF"]);

/** What a PNG's colour profile may unpack to. */
const profileLimit = 1024 * 1024;

/** All of a stream, or null when it is broken or longer than the limit. */
async function readAll(stream: ReadableStream<Uint8Array>, limit: number) {
  const reader = stream.getReader();
  const parts: Uint8Array[] = [];
  let length = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) return concat(parts);
      length += value.length;
      if (length > limit) break;
      parts.push(value);
    }
  } catch {
    return null;
  }
  reader.cancel().catch(() => {});
  return null;
}

function crc32(bytes: Uint8Array) {
  let crc = ~0;
  for (const byte of bytes) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit++)
      crc = (crc >>> 1) ^ (0xedb88320 & -(crc & 1));
  }
  return ~crc >>> 0;
}

/** An iCCP chunk with only the colours of the profile in `data`, which is a
 * name, a zero, the method (zero) and the packed profile; or null. */
async function pngProfile(data: Uint8Array) {
  const packed = data.slice(data.indexOf(0) + 2);
  const profile = await readAll(
    new Response(packed).body!.pipeThrough(new DecompressionStream("deflate")),
    profileLimit,
  );
  if (!profile?.length) return null;
  const clean = await readAll(
    new Response(onlyColours(profile)).body!.pipeThrough(
      new CompressionStream("deflate"),
    ),
    profileLimit,
  );
  if (!clean) return null;
  const chunk = new Uint8Array(4 + 4 + 5 + clean.length + 4);
  const view = new DataView(chunk.buffer);
  view.setUint32(0, 5 + clean.length);
  chunk.set(encoder.encode("iCCPICC\0\0"), 4);
  chunk.set(clean, 13);
  view.setUint32(13 + clean.length, crc32(chunk.subarray(4, -4)));
  return chunk;
}

async function stripPng(bytes: Uint8Array): Promise<Uint8Array | null> {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const kept: Uint8Array[] = [bytes.subarray(0, 8)];
  let profiled = false;
  let i = 8;
  while (i + 12 <= bytes.length) {
    const length = view.getUint32(i);
    const end = i + 12 + length;
    if (end > bytes.length) return null;
    const type = ascii(bytes, i + 4, 4);
    if (type === "iCCP") {
      const profile =
        !profiled && (await pngProfile(bytes.subarray(i + 8, end - 4)));
      if (profile) kept.push(profile);
      profiled = true; // A PNG has one.
    } else if (pngChunks.has(type)) kept.push(bytes.subarray(i, end));
    i = end;
    if (type === "IEND") return concat(kept);
  }
  return null;
}

function stripWebp(bytes: Uint8Array): Uint8Array | null {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const end = Math.min(bytes.length, 8 + view.getUint32(4, true));
  const kept: Uint8Array[] = [];
  let i = 12;
  while (i + 8 <= end) {
    const size = view.getUint32(i + 4, true);
    const next = i + 8 + size + (size % 2);
    if (i + 8 + size > end) return null;
    const type = ascii(bytes, i, 4);
    if (type === "VP8X") {
      const chunk = bytes.slice(i, Math.min(next, end));
      chunk[8] &= ~(0x08 | 0x04); // no EXIF, no XMP
      kept.push(chunk);
    } else if (type === "ICCP") {
      const chunk = bytes.slice(i, Math.min(next, end));
      chunk.set(onlyColours(chunk.subarray(8, 8 + size)), 8);
      kept.push(chunk);
    } else if (webpChunks.has(type))
      kept.push(bytes.subarray(i, Math.min(next, end)));
    i = next;
  }
  const body = concat(kept);
  const out = new Uint8Array(12 + body.length);
  out.set(bytes.subarray(0, 12));
  out.set(body, 12);
  new DataView(out.buffer).setUint32(4, out.length - 8, true);
  return out;
}

/** The bytes a GIF colour table takes, from the flags of the block before it. */
const gifTable = (flags: number) =>
  flags & 0x80 ? 3 * 2 ** ((flags & 7) + 1) : 0;

/** Where a GIF block's parts end, after the empty one; -1 when cut off. */
function gifPartsEnd(bytes: Uint8Array, from: number) {
  let i = from;
  while (i < bytes.length) {
    const size = bytes[i];
    i += size + 1;
    if (size === 0) return i;
  }
  return -1;
}

/** Keeps each picture, how long and how it is shown, and how often the GIF
 * repeats. Comments, XMP, text blocks, whatever else those blocks hold and
 * what follows the last picture are left out. */
function stripGif(bytes: Uint8Array): Uint8Array | null {
  let i = 13 + gifTable(bytes[10]);
  const kept: Uint8Array[] = [bytes.subarray(0, i)];
  let pictures = 0;
  while (i < bytes.length) {
    if (bytes[i] === 0x2c) {
      // Cut off while it was sent: what there is can still be shown.
      const end = gifPartsEnd(bytes, i + 11 + gifTable(bytes[i + 9]));
      kept.push(bytes.subarray(i, end < 0 ? bytes.length : end));
      pictures++;
      if (end < 0) break;
      i = end;
      continue;
    }
    const end = bytes[i] === 0x21 ? gifPartsEnd(bytes, i + 2) : -1;
    if (end < 0) break;
    const label = bytes[i + 1];
    const size = bytes[i + 2];
    if (label === 0xf9 && size >= 4)
      kept.push(
        Uint8Array.from([0x21, 0xf9, 4, ...bytes.subarray(i + 3, i + 7), 0]),
      );
    // The timing before a text block belongs to the text.
    else if (label === 0x01 && ascii(kept[kept.length - 1], 0, 2) === "!\xf9")
      kept.pop();
    else if (
      label === 0xff &&
      /^(NETSCAPE2\.0|ANIMEXTS1\.0)$/.test(ascii(bytes, i + 3, size)) &&
      bytes[i + 14] >= 3 &&
      bytes[i + 15] === 1
    )
      kept.push(
        bytes.subarray(i, i + 14),
        Uint8Array.from([3, 1, bytes[i + 16], bytes[i + 17], 0]),
      );
    i = end;
  }
  return pictures ? concat([...kept, Uint8Array.of(0x3b)]) : null;
}

/** The image without metadata, or null when its structure is broken. */
export async function stripMetadata(bytes: Uint8Array, kind: ImageKind) {
  if (kind === "jpg") return stripJpeg(bytes);
  if (kind === "png") return stripPng(bytes);
  if (kind === "webp") return stripWebp(bytes);
  return stripGif(bytes);
}

export interface PreparedImage {
  bytes: Uint8Array;
  kind: ImageKind;
}

/** Reads the uploads: null when any is not a usable image or there are too
 * many or too large. Empty file inputs (no file chosen) are ignored. */
export async function prepareImages(
  files: File[],
): Promise<PreparedImage[] | null> {
  const chosen = files.filter((file) => file.size > 0);
  if (chosen.length > imageLimits.count) return null;
  const prepared: PreparedImage[] = [];
  for (const file of chosen) {
    if (file.size > imageLimits.bytes) return null;
    const raw = new Uint8Array(await file.arrayBuffer());
    const kind = sniffImage(raw);
    if (!kind) return null;
    const bytes = await stripMetadata(raw, kind);
    if (!bytes) return null;
    prepared.push({ bytes, kind });
  }
  return prepared;
}

async function signature(secret: string, key: string, expires: number) {
  const hmac = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const mac = await crypto.subtle.sign(
    "HMAC",
    hmac,
    encoder.encode(`${key}.${expires}`),
  );
  return [...new Uint8Array(mac)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

/** Stores the images under the submission's ID and returns their signed
 * links, in order. */
export async function storeImages(
  images: PreparedImage[],
  submissionId: string,
  env: Required<ImageEnv>,
  origin: string,
  now: Date,
  /** Receives each key as soon as it is stored, so a caller can delete
   * what was stored when a later step fails. */
  keys: string[] = [],
) {
  const expires =
    Math.floor(now.getTime() / 1000) + imageLimits.days * 24 * 60 * 60;
  const links: string[] = [];
  for (const [index, image] of images.entries()) {
    const key = `${submissionId}/${index + 1}.${image.kind}`;
    await env.FEEDBACK_IMAGES.put(key, image.bytes, {
      httpMetadata: { contentType: contentTypes[image.kind] },
    });
    keys.push(key);
    const sig = await signature(env.FEEDBACK_IMAGE_SECRET, key, expires);
    links.push(`${origin}${imagePathPrefix}${key}?exp=${expires}&sig=${sig}`);
  }
  return { keys, links };
}

const keyShape =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[1-3]\.(png|jpg|webp|gif)$/;

function equal(a: string, b: string) {
  if (a.length !== b.length) return false;
  let difference = 0;
  for (let i = 0; i < a.length; i++)
    difference |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return difference === 0;
}

const imageHeaders = {
  "Cache-Control": "private, max-age=3600",
  "X-Content-Type-Options": "nosniff",
  "Content-Security-Policy":
    "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; sandbox",
  "Cross-Origin-Resource-Policy": "same-origin",
  "Referrer-Policy": "no-referrer",
  "X-Robots-Tag": "noindex, nofollow",
};

/** GET /api/feedback/image/<submission>/<n>.<ext>?exp=…&sig=… */
export async function handleImage(
  request: Request,
  env: ImageEnv,
  now: () => Date = () => new Date(),
): Promise<Response> {
  const notFound = () =>
    new Response("Not found", {
      status: 404,
      headers: { "Cache-Control": "no-store", "X-Robots-Tag": "noindex" },
    });
  if (request.method !== "GET" && request.method !== "HEAD")
    return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
  if (!env.FEEDBACK_IMAGES || !env.FEEDBACK_IMAGE_SECRET) return notFound();
  const url = new URL(request.url);
  const key = url.pathname.slice(imagePathPrefix.length);
  const expires = Number(url.searchParams.get("exp"));
  const sig = url.searchParams.get("sig") ?? "";
  if (
    !keyShape.test(key) ||
    !Number.isInteger(expires) ||
    expires * 1000 < now().getTime() ||
    !equal(sig, await signature(env.FEEDBACK_IMAGE_SECRET, key, expires))
  )
    return notFound();
  const object = await env.FEEDBACK_IMAGES.get(key);
  if (!object) return notFound();
  const kind = key.slice(key.lastIndexOf(".") + 1) as ImageKind;
  return new Response(
    request.method === "HEAD" ? null : (object.body as BodyInit),
    {
      headers: {
        ...imageHeaders,
        "Content-Type": contentTypes[kind],
        "Content-Disposition": `inline; filename="feedback-${key.replace("/", "-")}"`,
      },
    },
  );
}
