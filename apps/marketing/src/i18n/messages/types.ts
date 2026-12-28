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

/**
 * A line as Glyvox writes it and as it was spoken, for the homepage's one
 * gesture (src/scripts/hero-motion.ts). `written` is what the page says:
 * trusted HTML, where <wbr>, <br> and .keep only decide line breaks. In
 * `spoken`, {…} marks words that cleanup removes and | starts a line. Without
 * the marked words both must read the same, give or take a comma.
 */
export type Line = [written: string, spoken: string];

/** The built-in profiles in the homepage's sample (names in data/app.ts). */
export type SampleProfile = "clean" | "concise" | "summary";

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
    /** For structured data and llms.txt. */
    featureList: string[];
    title?: string;
    description?: string;
    /** The one promise. `phone` is the spoken version's line breaks there. */
    headline: { written: string; spoken: string; phone: string };
    /** The sentence under the headline that says what Glyvox is. */
    lede: Line;
    /** The key that shows the spoken page: at rest, after one use, held. */
    hold: { idle: string; again: string; held: string; name: string };
    /** The hero's one key: the free download, or on phones its link. */
    get: string;
    copyLink: string;
    /** The same key where the phone can share, and why it hands over a link. */
    shareLink: string;
    linkReason: string;
    copied: string;
    /** The hero's quiet link to the source code. */
    source: string;
    requirements: string;
    /** On a Mac, stands there instead once the download was pressed. */
    next: string;
    /** One spoken thought, written by three profiles for three apps. */
    ways: {
      title: Line;
      lead: Line;
      spoken: string;
      /** The same, quoted, for pages without JavaScript. */
      once: string;
      apps: [app: string, profile: SampleProfile, text: string][];
      /** That the examples are written, and what takes the filler words out. */
      note: string;
      /** The link to the guide about Review before pasting. */
      review: string;
    };
    words: {
      title: Line;
      lead: Line;
      /** One sentence in two languages, in turns: `lang` first, then English. */
      mix: { lang: string; runs: string[] };
      heard: string;
      names: [heard: string, name: string][];
    };
    where: {
      title: Line;
      speech: string;
      refinement: string;
      mac: string;
      plan: string;
      cloud: string;
      speechMac: string;
      speechCloud: string;
      refinementMac: string;
      refinementPlan: string;
      refinementCloud: string;
    };
    agent: {
      title: Line;
      lead: Line;
      ask: Line;
      /** What each sample file says, in the order of the view's file names. */
      files: Line[];
      note: string;
      /** Links to the agents guide and the Claude Code guide. */
      guides: [string, string];
    };
    record: {
      title: Line;
      lead: Line;
      name: string;
      meta: string;
      speakers: [string, string];
      /** The two speakers take turns. */
      turns: string[];
    };
    /** The close: the download, what setup asks for, then the source build. */
    download: {
      title: Line;
      notarized: string;
      /** The link to Support's installing answers. */
      help: string;
      action: string;
      /** The Applications folder, as Finder names it. */
      folder: string;
      setup: string;
      model: [size: string, text: string];
      /** The two permissions, by the names macOS gives them. */
      permissions: [microphone: string, accessibility: string];
      /** What newer macOS versions call the second one. */
      renamed: string;
      /** The link to Support's permission steps. */
      permissionsHelp: string;
      /** What refinement is, beside its switch. */
      optional: string;
      /** The link to the build instructions. */
      build: string;
      /** The Settings window picture's description. */
      window: string;
    };
    faqTitle: string;
    faq: Record<
      "agents" | "review" | "offline" | "data" | "apple",
      [string, Rich]
    >;
  };
  /**
   * Every guide in a few words, for the homepage's links, the footer and
   * the guides themselves.
   */
  guideLinks: { labels: Record<GuideSlug, string> };
}
