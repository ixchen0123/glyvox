import type { GuideSlug } from "../data/guides";

/**
 * The copy of every page outside the homepage (its copy lives in
 * src/i18n/messages), one file per language in src/locales/<code>/pages.ts.
 * Long page bodies (guides, Support, Privacy) are Astro files beside it, and
 * the changelog's release notes are in changelog.ts. Every language has the
 * whole site: there are no English-only pages.
 */
export interface PageCopy {
  /** Shared by the guides and the guide hub. */
  chrome: {
    breadcrumb: string;
    home: string;
    guides: string;
    related: string;
    /** The name of a guide or text page's list of its sections. */
    onThisPage: string;
  };
  notFound: { title: string; heading: string; action: string };
  hub: {
    title: string;
    description: string;
    heading: string;
    /** "Already set up and something is wrong?" + the link to Support. */
    help: [string, string];
    /** The quiet link to the homepage's Get Glyvox section. */
    get: string;
    changes: string;
  };
  support: { title: string; description: string; heading: string };
  privacy: { title: string; description: string; heading: string };
  /** The feedback page (FeedbackPage.astro, FeedbackForm.astro). */
  feedback: {
    title: string;
    description: string;
    heading: string;
    /** Section titles: the private form, then GitHub. */
    send: string;
    public: string;
    intro: string;
    kind: string;
    problem: string;
    idea: string;
    problemLabel: string;
    problemHint: string;
    ideaLabel: string;
    ideaHint: string;
    /** Marks an optional field after its label, with its brackets. */
    optional: string;
    version: string;
    versionHint: string;
    mac: string;
    macPlaceholder: string;
    email: string;
    emailHint: string;
    /** Up to three attached images (FeedbackForm.astro, scripts/feedback.ts). */
    images: string;
    imagesHint: string;
    addImages: string;
    /** A thumbnail's remove button, named with the file's name. */
    removeImage: (name: string) => string;
    /** Announced after a change: how many of the three are attached. */
    imageCount: (count: number) => string;
    imagesFull: string;
    imageUnreadable: string;
    imageTooLarge: string;
    /** The Worker refused an image (wrong type, too large, too many). */
    imagesInvalid: string;
    /** Before, inside and after the link to Privacy's feedback section. */
    note: [string, string, string];
    submit: string;
    sending: string;
    sentTitle: string;
    sentBody: string;
    another: string;
    failed: string;
    busy: string;
    invalid: string;
    publicBody: string;
    searchIssues: string;
    newIssue: string;
  };
  changelog: {
    title: string;
    description: string;
    heading: string;
    /** The version menu's accessible name, then its key's label. */
    nav: string;
    versions: string;
    latest: string;
    /** The first entry has no version. */
    source: string;
    releaseNotes: string;
    /** For versions whose installer is no longer published. */
    sourceCode: string;
    initialSource: string;
    /** The source link's accessible name, e.g. "Release notes for 0.14.0". */
    sourceFor: (label: string, version: string) => string;
    firstBuild: string;
    /** Heading over the people outside the project a release credits. */
    thanks: string;
    /** A contributor's GitHub profile link, e.g. "Nathan Roll on GitHub". */
    profile: (name: string) => string;
    /** The words after a contributor's name, from the entry's `thanks` text. */
    thanked: (words: string) => string;
    /** Before and after the link to Support. */
    availability: [string, string, string];
  };
  /**
   * Each guide's title, search description and one-line hub summary.
   * `metaTitle` replaces "<title> | Glyvox" in the browser tab and search
   * results where that would pass 60 characters (CJK counts double).
   */
  guides: Record<
    GuideSlug,
    { title: string; metaTitle?: string; description: string; summary: string }
  >;
}
