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
      "Set up Mac dictation, review edits before pasting, dictate to coding agents, choose local or cloud models and transcribe recordings with Glyvox.",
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
      "How Glyvox handles dictation, feedback and anonymous website counts. See what stays on your Mac and what Cloudflare may measure.",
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
    versions: "Versions",
    latest: "Latest release",
    source: "Source",
    releaseNotes: "Release notes",
    sourceCode: "Source code",
    initialSource: "Initial source",
    sourceFor: (label, version) => `${label} for ${version}`,
    firstBuild: "the first source build",
    thanks: "Thanks",
    profile: (name) => `${name} on GitHub`,
    thanked: (words) => `for ${words}.`,
    availability: [
      "Installers from 0.29.0 on are signed with a Developer ID and notarized by Apple. See ",
      "installation guidance",
      ".",
    ],
  },
  guides: {
    "review-dictation-before-pasting": {
      title: "Review Mac dictation before pasting",
      description:
        "Turn on review per profile in Glyvox to see the whole dictation before it pastes, with changed numbers, negations and names marked, then edit or restore.",
      summary:
        "See the whole text with changes marked, fix what is wrong, then paste.",
    },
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
        "Dictate to Claude Code and Codex on Mac. Set a profile for Terminal, check changes before pasting and choose when to send.",
      summary:
        "Review a prompt before pasting and choose a profile for each app.",
    },
    "let-ai-agents-use-glyvox": {
      title: "Let AI agents use Glyvox",
      metaTitle: "Let AI agents use Glyvox from the Mac command line",
      description:
        "Let Claude Code or Codex create a Glyvox profile, transcribe a folder and export subtitles. How to turn it on, what the agent can see and the limits.",
      summary:
        "Ask for a profile, a transcribed folder and subtitles in one message.",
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
        "Compare Mac dictation apps by price, local processing, file workflows and control over editing before you paste.",
      summary: "Compare costs, local processing and when to choose each app.",
    },
  },
};
