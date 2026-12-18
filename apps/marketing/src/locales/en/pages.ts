import type { PageCopy } from "../types";

export const en: PageCopy = {
  chrome: {
    breadcrumb: "Breadcrumb",
    home: "Home",
    guides: "Guides",
    related: "Related guides",
    onThisPage: "On this page",
  },
  notFound: {
    title: "Page not found | Glyvox",
    heading: "This page doesn’t exist",
    action: "Go to the homepage",
  },
  hub: {
    title: "Mac dictation setup and model guides | Glyvox",
    description:
      "Glyvox guides: offline dictation, mixed Chinese and English, coding agents, local or cloud models, private transcription, app comparisons and how to get it.",
    heading: "Dictation guides",
    help: [
      "Already set up and something is wrong?",
      "Check permissions, shortcuts and common problems.",
    ],
    get: "Get Glyvox",
    changes: "See What Changed",
  },
  support: {
    title: "Glyvox support: permissions, shortcuts and models",
    description:
      "Fix common Glyvox problems with installing, permissions, dictation, models and updates, or report a bug.",
    heading: "Support",
  },
  privacy: {
    title: "Glyvox privacy: what stays on your Mac",
    description:
      "How Glyvox handles dictation data and feedback, and why neither the app nor this website collects usage data or analytics.",
    heading: "Privacy",
  },
  feedback: {
    title: "Glyvox feedback: report a problem or suggest an idea",
    description:
      "Tell Glyvox’s developer about a problem or an idea, without an account. Only the developer reads it. Or discuss it in public on GitHub.",
    heading: "Feedback",
    send: "Tell the developer",
    public: "Discuss it in public",
    intro:
      "Report a problem or suggest an idea. You don’t need an account, and only Glyvox’s developer reads what you send.",
    kind: "What is this about?",
    problem: "Problem",
    idea: "Idea",
    problemLabel: "What happened?",
    problemHint: "What you did, what you expected and what happened instead.",
    ideaLabel: "What would you like Glyvox to do?",
    ideaHint: "What you’re trying to do, and what gets in the way today.",
    optional: "(optional)",
    version: "Glyvox version",
    versionHint: "Settings ▸ Updates shows it.",
    mac: "macOS version and Mac",
    macPlaceholder: "macOS 26.1, MacBook Air M3",
    email: "Email",
    emailHint: "Only if you’d like a reply.",
    images: "Screenshots",
    imagesHint:
      "Up to 3 images: PNG, JPEG, WebP or GIF. You can also paste or drop them here.",
    addImages: "Add Images",
    removeImage: (name) => `Remove ${name}`,
    imageCount: (count) =>
      count === 1 ? "1 of 3 images attached" : `${count} of 3 images attached`,
    imagesFull: "You can attach up to 3 images.",
    imageUnreadable:
      "That file isn’t an image the form can read. Use PNG, JPEG, WebP or GIF.",
    imageTooLarge:
      "That image is too large to send, even made smaller. Try a smaller one.",
    imagesInvalid:
      "One of the images couldn’t be used. Use PNG, JPEG, WebP or GIF, up to 3 images.",
    note: [
      "Leave out API keys and anything you dictated that you wouldn’t share, in text and in screenshots. ",
      "How feedback is stored",
      ".",
    ],
    submit: "Send Feedback",
    sending: "Sending…",
    sentTitle: "Thanks, your feedback was sent",
    sentBody: "If you left your email, any reply will go there.",
    another: "Send More",
    failed:
      "Your feedback couldn’t be sent. Try again in a minute, or open an issue on GitHub.",
    busy: "Too many messages came from this network. Try again in a minute.",
    invalid: "Check the fields marked below.",
    publicBody:
      "Problems and ideas are also tracked on GitHub, where anyone can follow and comment. Search first: someone may have reported it already. Issues are public.",
    searchIssues: "Search Issues",
    newIssue: "Open an Issue",
  },
  changelog: {
    title: "Glyvox changelog: every release, newest first",
    description:
      "Glyvox release history, from the first source build to speech models per profile, local intelligence and a new native interface.",
    heading: "Changelog",
    nav: "Release versions",
    latest: "Latest release",
    source: "Source",
    releaseNotes: "Release notes",
    sourceCode: "Source code",
    initialSource: "Initial source",
    sourceFor: (label, version) => `${label} for ${version}`,
    firstBuild: "the first source build",
    availability: [
      "Published installers are free builds signed with Apple Development and not yet notarized. See ",
      "installation guidance",
      ".",
    ],
  },
  guides: {
    "offline-dictation-on-mac": {
      title: "Set up offline dictation on your Mac",
      description:
        "Set up Glyvox with local speech recognition and optional local cleanup: Mac requirements, which model to choose, permissions and profiles.",
      summary:
        "Choose a speech model for your language, keep cleanup local, and make your first dictation.",
    },
    "mixed-chinese-english-dictation": {
      title: "Dictate mixed Chinese and English on a Mac",
      description:
        "Choose a local speech model for Mandarin mixed with English terms, with Glyvox’s own measurement of errors, terms kept, size, memory and speed.",
      summary:
        "Pick a local model for mixed Mandarin and English, with Glyvox's own measured trade-offs.",
    },
    "dictate-to-claude-code-and-terminals": {
      title: "Dictate prompts into Claude Code, Codex and terminals",
      metaTitle: "Dictate prompts into Claude Code, Codex and terminals",
      description:
        "Speak prompts into Claude Code, Codex and terminals on a Mac: how pasting works in self-drawing terminals, refinement on your plan, and what leaves your Mac.",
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
      title: "Download Glyvox or build it from source",
      description:
        "Glyvox is free and open source. Compare the signed download, which updates itself, with building it in Xcode to change the code or contribute.",
      summary:
        "Both are free. Compare setup, first launch, updates and what you can change.",
    },
    "private-meeting-transcription": {
      title: "Transcribe meetings privately on your Mac",
      description:
        "Use the Transcribe page to record a meeting’s app audio and your microphone or import a file, then transcribe it on your Mac with optional speaker labels.",
      summary:
        "Record a call or import a file, label speakers, and export subtitles.",
    },
    "compare-mac-dictation-apps": {
      title:
        "Compare Glyvox with VoiceInk, Handy, Typeless and Apple Dictation",
      metaTitle: "Glyvox vs VoiceInk, Handy, Typeless and Apple Dictation",
      description:
        "A dated comparison of Glyvox, VoiceInk, Handy, Typeless and Apple Dictation: price, source, where speech runs, file transcription and where each is better.",
      summary:
        "See prices, data flow and transcription of recordings and files side by side, including where others are better.",
    },
  },
};
