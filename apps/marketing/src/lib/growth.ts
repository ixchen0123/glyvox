import locales from "../i18n/locales.json" with { type: "json" };

export const languages = locales.map((item) => item.code);
export const pages = new Map<string, string>(
  locales
    .find((item) => item.code === "zh-tw")!
    .paths.map((path) => [path, path.split("/").at(-2) || "home"]),
);
pages.delete("/feedback/");
export const actions = [
  "visit",
  "github",
  "guide",
  "copy",
  "play",
  "clean",
  "concise",
  "summary",
  "speech-mac",
  "speech-cloud",
  "refinement-mac",
  "refinement-cloud",
  "refinement-plan",
  "faq",
  "more",
];
export const placements = [
  "hero",
  "footer",
  "support",
  "free-source-or-official-app",
  "let-ai-agents-use-glyvox",
];
export function downloadPath(language: string, placement: string) {
  if (!languages.includes(language) || !placements.includes(placement))
    throw new Error("Unknown download source");
  return `/download/${language}/${placement}`;
}
export function classify(path: string) {
  const first = path.split("/")[1];
  const locale = languages.includes(first) && first !== "en" ? first : "en";
  const page = pages.get(locale === "en" ? path : path.slice(first.length + 1));
  return page ? { locale, page } : undefined;
}
