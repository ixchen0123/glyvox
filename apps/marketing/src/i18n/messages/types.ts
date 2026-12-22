/**
 * The copy of the homepage and of the shared chrome (header and footer), one
 * file per language. Product facts and provider names come from
 * src/data; only wording lives here. App interface labels are in
 * src/data/app.ts.
 */

import type { GuideSlug } from "../../data/guides";

/** Pages a sentence can link to, in the sentence's language. */
export type LinkTarget =
  | "guides"
  | "downloadGuide"
  | "meetingGuide"
  | "mixedGuide"
  | "agentGuide"
  | "aiAgentsGuide"
  | "offlineGuide"
  | "localGuide"
  | "comparison";

/** A sentence with optional links, rendered by components/Rich.astro. */
export type Rich = (string | { link: LinkTarget; text: string })[];

/** Spoken sample text; fillers are struck through. */
export type Spoken = (string | { filler: string })[];

export interface Messages {
  /** The space between two sentences: "" in Chinese and Japanese. */
  gap: string;
  layout: { skip: string; rss: string };
  header: {
    guides: string;
    support: string;
    changelog: string;
    home: string;
    nav: string;
    github: string;
    source: string;
    get: string;
    menu: string;
    /** The language menu's name, in this language. */
    language: string;
    /** The light and dark key's name. */
    appearance: string;
  };
  footer: {
    nav: string;
    build: string;
    guides: string;
    support: string;
    feedback: string;
    changelog: string;
    rss: string;
    privacy: string;
    license: string;
  };
  home: {
    featureList: string[];
    title?: string;
    description?: string;
    /** One promise; lines only where a sentence breaks (zh). */
    headline: string[];
    /** Between headline phrases: " " in spaced scripts. */
    headlineGap: string;
    /** The sentence under the headline that says what Glyvox is. */
    lede: string;
    /** The hero's one key: the free download. */
    get: string;
    /** The hero's quiet link to the source code. */
    source: string;
    /** The one small line under the hero's actions: system requirements. */
    freeLabel: string;
    requirements: string;
    guidesTitle: string;
    copyLink: string;
    copied: string;
    moreFeatures: string;
    fewerFeatures: string;
    featuresTitle: string;
    faqTitle: string;
    faq: Record<
      | "agents"
      | "profiles"
      | "review"
      | "free"
      | "macs"
      | "offline"
      | "data"
      | "apple",
      [string, Rich]
    >;
    spoken: string;
    outputs: string[];
    typed: string;
    /**
     * The mixed-language tile. "script" is the app's Chinese script picker
     * over one sentence; "languages" shows one sentence per language, each
     * with English terms.
     */
    mixed:
      | { kind: "script"; sentences: [string, string] }
      | { kind: "languages"; samples: { lang: string; sentence: string }[] };
    tiles: Record<
      | "cursor"
      | "shortcut"
      | "profiles"
      | "vocabulary"
      | "history"
      | "fallback"
      | "privacy"
      | "mixed"
      | "plan"
      | "agent"
      | "review",
      [string, string]
    >;
    /** The agent tile's link to its guide. */
    agentMore: string;
    /**
     * The review tile: spoken words, then the whole cleaned text as the review
     * shows it (text before the mark, the marked words, text after) and the
     * panel's summary of places worth checking.
     */
    reviewArt: {
      spoken: string;
      refined: [before: string, marked: string, after: string];
      /** The original words offered beside the marked cleanup, as in the app's choice. */
      original: string;
      flag: string;
    };
    privacyArt: {
      mac: string;
      speech: string;
      refinement: string;
      cloud: string;
    };
  };
  preview: {
    title: string;
    /** Hold (the words before and after the keycaps), let go, the result. */
    steps: [[string, string], string, string];
    name: string;
    said: string;
    inserts: string;
    note: string;
    picker: string;
    run: string;
    noscript: string;
    spoken: Spoken;
    examples: { clean: string; concise: string; summary: string };
    stop: string;
    again: string;
    placeholder: string;
  };
  meetings: {
    title: string;
    /** The story's four beats: record, speaker lanes, turns, export. */
    steps: [string, string, string, string];
    sample: string;
    meeting: string;
    meta: string;
    turns: [number, string, string][];
    play: string;
    export: string;
    guide: string;
  };
  interface: {
    appearanceTitle: string;
    tryStyles: string;
    seeWindow: string;
    options: string;
    recording: string;
    styles: [string, string, string, string, string];
    material: string;
    surfaces: [string, string];
    timer: string;
    title: string;
    alt: string;
    compare: string;
    half: string;
    allLight: string;
    allDark: string;
    mixed: string;
    materials: string;
    caption: string;
    drag: string;
    press: [string, string];
    select: [string, string];
    travel: [string, string];
    callouts: Record<
      | "Carved mark"
      | "Pressed well"
      | "Raised button"
      | "Raised card"
      | "Engraved divider"
      | "Reactive capsules",
      [string, string]
    >;
  };
  pipeline: {
    title: string;
    speech: string;
    refinement: string;
    insertion: string;
    where: (stage: string) => string;
    mac: string;
    cloud: string;
    plan: string;
    speechMac: string;
    speechCloud: string;
    refinementMac: string;
    refinementCloud: string;
    refinementPlan: string;
    atCursor: string;
    insertionLine: string;
    /** What speech recognition hears: lowercase, with a filler word and
     * the name misheard as "cooper tino". Words are split on spaces. */
    heard: string;
    /** The same words after refinement: filler gone, punctuated, the name
     * still misheard (the vocabulary fixes it last). */
    refined: string;
    /** The vocabulary sample around the corrected name. */
    fix: [string, string];
  };
  /** The close (GetGlyvox.astro): the download, then the source build. */
  get: {
    title: string;
    download: {
      title: string;
      note: string;
      /** Before the link to Support's installing answers. */
      first: string;
      help: string;
      action: string;
    };
    source: { title: string; note: string; action: string };
  };
  /**
   * The guide picker's tile labels (components/GuideLinks.astro): a few
   * words each, the full guide title stays the link's accessible name where
   * the guide exists in this language.
   */
  guideLinks: { labels: Record<GuideSlug, string> };
}
