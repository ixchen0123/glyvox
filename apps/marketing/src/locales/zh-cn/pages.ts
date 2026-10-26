import type { PageCopy } from "../types";

// TRANSLATE: placeholder English copy; translate every string.
export const zhCn: PageCopy = {
  chrome: {
    breadcrumb: "Breadcrumb",
    home: "Home",
    guides: "Guides",
    related: "Related guides",
  },
  notFound: {
    title: "Page not found — Glyvox",
    heading: "This page doesn’t exist",
    action: "Go to the homepage",
  },
  hub: {
    title: "Mac dictation setup and model guides | Glyvox",
    description:
      "Practical Glyvox guides for offline Mac dictation in your language, mixed Chinese and English, dictating into Claude Code and terminals, local and cloud models, private meeting transcription, comparisons with other apps, and the free source build or official app.",
    heading: "Dictation guides",
    help: [
      "Already set up and something is wrong?",
      "Check permissions, shortcuts and common problems.",
    ],
    pricing: "Compare Pricing",
    changes: "See What Changed",
  },
  support: {
    title: "Support — Glyvox",
    description:
      "Fix common Glyvox problems with permissions, shortcuts and models, or report a bug.",
    heading: "Support",
  },
  privacy: {
    title: "Privacy | Glyvox",
    description:
      "How Glyvox handles dictation data, optional app usage data and website analytics, and how to change either choice.",
    heading: "Privacy",
  },
  changelog: {
    title: "Changelog — Glyvox",
    description:
      "Glyvox release history, from the first source build to speech models per profile, local intelligence and a new native interface.",
    heading: "Changelog",
    nav: "Release versions",
    latest: "Latest release",
    source: "Source",
    releaseNotes: "Release notes",
    initialSource: "Initial source",
    sourceFor: (label, version) => `${label} for ${version}`,
    firstBuild: "the first source build",
    availability: [
      "Published installers are personal-use builds signed with Apple Development, without notarization. See ",
      "installation guidance",
      ".",
    ],
  },
  guides: {
    "offline-dictation-on-mac": {
      title: "Set up offline dictation on your Mac",
      description:
        "Set up Glyvox with local speech recognition and optional local AI cleanup. Check Mac requirements, which model to choose, Glyvox's own English, Japanese and Korean measurement, permissions and profiles.",
      summary:
        "Choose a speech model for your language, keep cleanup local, and make your first dictation.",
    },
    "mixed-chinese-english-dictation": {
      title: "Dictate mixed Chinese and English on a Mac",
      description:
        "Choose a local speech model for sentences that mix Mandarin and English terms. Glyvox's own measurement compares errors, English terms kept, size, memory and speed.",
      summary:
        "Pick a local model for mixed Mandarin and English, with Glyvox's own measured trade-offs.",
    },
    "dictate-to-claude-code-and-terminals": {
      title: "Dictate prompts into Claude Code, Codex and terminals",
      description:
        "Speak prompts into Claude Code, Codex and terminal apps on a Mac. See how pasting works in self-drawing terminals, refinement on your existing plan, and what leaves your Mac.",
      summary:
        "Speak prompts into coding agents and terminals, and refine them on the plan you already pay for.",
    },
    "local-vs-cloud-dictation": {
      title: "Choose local or cloud dictation",
      description:
        "Compare Glyvox's local and cloud speech and refinement options. See where audio, transcripts and enabled app context go before choosing a setup.",
      summary:
        "See where your audio and text go with each combination of models.",
    },
    "free-source-or-official-app": {
      title: "Choose the free source build or official app",
      description:
        "Compare Glyvox's complete free source build with its one-time official app license, including setup, updates, Mac limits and current availability.",
      summary:
        "Compare setup, updates and license terms, including what is available now.",
    },
    "private-meeting-transcription": {
      title: "Transcribe meetings privately on your Mac",
      description:
        "Record app audio and your microphone or import a file, then transcribe it on your Mac with optional speaker labels. Check permissions, limits and exports.",
      summary:
        "Record a call or import a file, label speakers, and export subtitles.",
    },
    "compare-mac-dictation-apps": {
      title:
        "Compare Glyvox with VoiceInk, Handy, Typeless and Apple Dictation",
      description:
        "A dated comparison of Glyvox, VoiceInk, Handy, Typeless and Apple Dictation on macOS 27: price, source, where speech runs, meetings and where each is better.",
      summary:
        "See prices, data flow and meeting support side by side, including where others are better.",
    },
  },
};
