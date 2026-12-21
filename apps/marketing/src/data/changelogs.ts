import type { Locale } from "../i18n";
import type { PageCopy } from "../locales/types";
import {
  changelog,
  type ChangelogEntry,
  type ChangelogText,
} from "./changelog";
import { changelog as zhTw } from "../locales/zh-tw/changelog";
import { changelog as zhCn } from "../locales/zh-cn/changelog";
import { changelog as es } from "../locales/es/changelog";
import { changelog as ja } from "../locales/ja/changelog";

const translations: Record<Exclude<Locale, "en">, ChangelogText> = {
  "zh-tw": zhTw,
  "zh-cn": zhCn,
  es,
  ja,
};

/**
 * The changelog in `locale`: dates, versions and links from the English
 * entries, words from the language's file. A missing or misshapen entry
 * fails the build, so no language falls back to English.
 */
export function changelogFor(locale: Locale): ChangelogEntry[] {
  if (locale === "en") return changelog;
  const text = translations[locale];
  const extra = Object.keys(text).filter(
    (id) => !changelog.some((entry) => entry.id === id),
  );
  if (extra.length)
    throw new Error(`${locale} changelog has unknown entries: ${extra}`);
  return changelog.map((entry) => {
    const words = text[entry.id];
    if (!words || words.changes.length !== entry.changes.length)
      throw new Error(
        `${locale} changelog: ${entry.id} is missing or has a different number of changes.`,
      );
    if ((words.thanks?.length ?? 0) !== (entry.thanks?.length ?? 0))
      throw new Error(
        `${locale} changelog: ${entry.id} needs one thanks line per contributor.`,
      );
    return {
      ...entry,
      title: words.title,
      // Kinds belong to the change, not its words: keep the English ones.
      changes: words.changes.map((change, index) => ({
        ...change,
        kind: entry.changes[index].kind,
      })),
      thanks: entry.thanks?.map((person, index) => ({
        ...person,
        for: words.thanks![index],
      })),
    };
  });
}

/**
 * A source link's words in the page's language. The English data names its
 * links "Release notes", "Source code" or "Initial source".
 */
export function changelogSourceLabel(
  copy: PageCopy["changelog"],
  label: string,
): string {
  const labels: Record<string, string> = {
    "Release notes": copy.releaseNotes,
    "Source code": copy.sourceCode,
    "Initial source": copy.initialSource,
  };
  if (!labels[label]) throw new Error(`Unknown changelog link: ${label}`);
  return labels[label];
}
