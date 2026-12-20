import { localizedPath, type Locale } from "../i18n";
import { pages } from "../locales";

import { guideSlugs, type GuideSlug } from "./guide-slugs";

export { guideSlugs, type GuideSlug };

export interface Guide {
  slug: GuideSlug;
  title: string;
  metaTitle?: string;
  description: string;
  summary: string;
  href: string;
}

// These are product guides, not a catalogue of keyword variations. Keep each
// guide's setup instructions and limits aligned with the native app. Every
// guide exists in every language at /<code>/guides/<slug>/; titles,
// descriptions and summaries are copy in src/locales/<code>/pages.ts.

/** The guides in `locale`, in that language, linking to that language. */
export const guidesFor = (locale: Locale): Guide[] =>
  guideSlugs.map((slug) => ({
    slug,
    ...pages[locale].guides[slug],
    href: localizedPath(`/guides/${slug}/`, locale),
  }));

/** The English guides. */
export const guides = guidesFor("en");

/** Each guide's graphic in the guide picker (GuideGlyph.astro), by slug. */
export type GuideGlyphKind =
  | "mixed"
  | "terminal"
  | "agent"
  | "review"
  | "offline"
  | "dataflow"
  | "get"
  | "speakers"
  | "compare";

export const guideGlyphs: Record<GuideSlug, GuideGlyphKind> = {
  "mixed-chinese-english-dictation": "mixed",
  "dictate-to-claude-code-and-terminals": "terminal",
  "let-ai-agents-use-glyvox": "agent",
  "review-dictation-before-pasting": "review",
  "offline-dictation-on-mac": "offline",
  "local-vs-cloud-dictation": "dataflow",
  "free-source-or-official-app": "get",
  "private-meeting-transcription": "speakers",
  "compare-mac-dictation-apps": "compare",
};
