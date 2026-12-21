// Fixed categories for the anonymous counters (GROWTH.md). Each input is read
// once on the request and reduced to one label from these lists; the referrer
// host, user agent and Accept-Language themselves are never stored.

// Where a page view came from. The page sends only the referrer's host name.
const sources: [string, RegExp][] = [
  ["internal", /^(?:www\.)?glyvox\.com$/],
  ["google", /(?:^|\.)google\.[a-z.]+$/],
  ["bing", /(?:^|\.)bing\.com$/],
  ["duckduckgo", /(?:^|\.)duckduckgo\.com$/],
  ["brave", /^search\.brave\.com$/],
  [
    "ai",
    /^(?:chatgpt\.com|chat\.openai\.com|(?:www\.)?perplexity\.ai|claude\.ai|gemini\.google\.com|copilot\.microsoft\.com|chat\.deepseek\.com|grok\.com)$/,
  ],
  ["github", /(?:^|\.)github\.com$/],
  ["hackernews", /^news\.ycombinator\.com$/],
  ["reddit", /(?:^|\.)reddit\.com$/],
  ["x", /^(?:(?:www\.|mobile\.)?(?:x|twitter)\.com|t\.co)$/],
  [
    "search",
    /(?:^|\.)(?:yahoo\.[a-z.]+|baidu\.com|yandex\.[a-z.]+|ecosia\.org|naver\.com|kagi\.com|startpage\.com|qwant\.com|search\.naver\.com|so\.com|sogou\.com|seznam\.cz)$/,
  ],
];
export const sourceLabels = [
  ...sources.map(([label]) => label),
  "web",
  "direct",
];

// `host` is the page's referrer host, or "none" when the visit had no referrer.
export function sourceOf(host: string | null): string | undefined {
  if (host === null) return undefined;
  if (host === "none") return "direct";
  const name = host.toLowerCase();
  if (!/^[a-z0-9.-]{1,253}$/.test(name) || !name.includes(".")) return "web";
  // Gemini answers from gemini.google.com, before the general Google rule.
  if (name === "gemini.google.com") return "ai";
  return sources.find(([, rule]) => rule.test(name))?.[0] ?? "web";
}

export const osLabels = [
  "macos",
  "windows",
  "ios",
  "android",
  "linux",
  "unlisted",
];
export function osOf(ua: string, touch = false): string {
  if (/iPhone|iPad|iPod/.test(ua)) return "ios";
  // iPadOS asks for desktop pages with a Mac user agent; only touch tells it apart.
  if (/Macintosh|Mac OS X/.test(ua)) return touch ? "ios" : "macos";
  if (/Windows/.test(ua)) return "windows";
  if (/Android/.test(ua)) return "android";
  if (/CrOS/.test(ua)) return "unlisted";
  if (/Linux|X11/.test(ua)) return "linux";
  return "unlisted";
}

export const deviceLabels = ["desktop", "mobile", "tablet"];
export function deviceOf(
  ua: string,
  touch = false,
  mobileHint?: string | null,
) {
  if (/iPad|Tablet|PlayBook|Silk|Kindle/.test(ua)) return "tablet";
  if (/Macintosh/.test(ua) && touch) return "tablet";
  if (/Android/.test(ua)) return /Mobile/.test(ua) ? "mobile" : "tablet";
  if (mobileHint === "?1" || /iPhone|iPod|Mobile|Opera Mini|IEMobile/.test(ua))
    return "mobile";
  return "desktop";
}

// Order matters: in-app views and Chromium forks also name Chrome or Safari.
const browsers: [string, RegExp][] = [
  [
    "inapp",
    /FBAN|FBAV|Instagram|Line\/|MicroMessenger|Twitter|LinkedInApp|; wv\)/,
  ],
  ["edge", /Edg(?:e|A|iOS)?\//],
  ["opera", /OPR\/|Opera/],
  ["samsung", /SamsungBrowser/],
  ["firefox", /Firefox\/|FxiOS/],
  ["chrome", /Chrome\/|CriOS/],
  ["safari", /Safari\//],
];
export const browserLabels = [...browsers.map(([label]) => label), "unlisted"];
export function browserOf(ua: string): string {
  return browsers.find(([, rule]) => rule.test(ua))?.[0] ?? "unlisted";
}

// The visitor's first preferred language, as one of the languages worth a
// translation decision. Chinese keeps its two scripts apart.
export const localeLabels = [
  "en",
  "zh-hant",
  "zh-hans",
  "ja",
  "ko",
  "es",
  "pt",
  "fr",
  "de",
  "it",
  "ru",
  "unlisted",
];
export function localeOf(header: string | null): string {
  const first = (header ?? "").split(",")[0].trim().split(";")[0].toLowerCase();
  const [language, ...rest] = first.split("-");
  if (language === "zh") {
    if (
      rest.includes("hant") ||
      rest.some((p) => ["tw", "hk", "mo"].includes(p))
    )
      return "zh-hant";
    return "zh-hans";
  }
  return localeLabels.includes(language) && language !== "unlisted"
    ? language
    : "unlisted";
}

export function countryOf(country: string | undefined): string {
  return country &&
    /^[A-Z]{2}$/.test(country) &&
    country !== "XX" &&
    country !== "T1"
    ? country
    : "unknown";
}
