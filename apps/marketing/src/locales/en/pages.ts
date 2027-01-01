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
    versionHint: "Settings → Updates shows it.",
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
        "Turn on review per profile in Glyvox: it stops before pasting only when something needs a look, such as a changed number or name, and you pick the right words.",
      summary:
        "Stop only when something needs a look, pick the right words, then paste.",
    },
    "offline-dictation-on-mac": {
      title: "Set up offline dictation on your Mac",
      description:
        "Speech to text on your Mac without an internet connection: which local model to choose, Mac requirements, permissions and AI cleanup that also stays local.",
      summary:
        "Choose a speech model for your language, keep cleanup local, and make your first dictation.",
    },
    "mixed-chinese-english-dictation": {
      title: "Dictate mixed Chinese and English on a Mac",
      description:
        "Speak Mandarin with English terms in one sentence, no language switching. Glyvox’s own measurement of local models: errors, terms kept, size and speed.",
      summary:
        "Pick a local model for mixed Mandarin and English, with Glyvox’s own measured trade-offs.",
    },
    "dictate-to-claude-code-and-terminals": {
      title: "Dictate to Claude Code and Codex in a Mac terminal",
      description:
        "Voice to text for Claude Code and Codex on a Mac. When the built-in /voice is enough, when to use Glyvox, and how to check a prompt before it is pasted.",
      summary:
        "Compare the built-in /voice with Glyvox, then review prompts before pasting.",
    },
    "let-ai-agents-use-glyvox": {
      title: "Transcribe audio with Claude Code or Codex",
      description:
        "Ask Claude Code or Codex to transcribe a folder of audio on your Mac and export subtitles with Glyvox. How to turn it on, what the agent sees and the limits.",
      summary:
        "Ask for a profile, a transcribed folder and subtitles in one message.",
    },
    "local-vs-cloud-dictation": {
      title: "Mac dictation privacy: local or cloud models",
      description:
        "Where your voice and text go with local and cloud dictation. See what each Glyvox setup sends, to whom, and how to keep both on your Mac.",
      summary:
        "See where your audio and text go with each combination of models.",
    },
    "free-source-or-official-app": {
      title: "Download Glyvox or build it from source",
      metaTitle: "Open source dictation for Mac: download or build Glyvox",
      description:
        "Glyvox is free and open source. Compare the signed download, which checks for updates, with building it in Xcode to change the code or contribute.",
      summary:
        "Both are free. Compare setup, first launch, updates and what you can change.",
    },
    "private-meeting-transcription": {
      title: "Transcribe meetings locally on your Mac",
      description:
        "Record a meeting’s app audio and your microphone, or import an audio or video file, and turn it into text on your Mac, with optional speaker labels.",
      summary:
        "Record a meeting or import a file, label speakers, and export subtitles.",
    },
    "mac-dictation-not-working": {
      title: "Mac dictation not working? What to check first",
      description:
        "Dictation on your Mac doesn’t respond or writes nothing? Check the setting, shortcut, Voice Control and microphone, then Terminal, Google Docs and Chrome.",
      summary:
        "Check the Mac’s own settings in order, then Terminal, Google Docs and Chrome.",
    },
    "compare-mac-dictation-apps": {
      title: "Compare ten dictation apps for Mac",
      metaTitle: "Mac dictation apps compared: Wispr Flow, Glyvox and more",
      description:
        "Apple Dictation, Wispr Flow, Superwhisper, VoiceInk, Typeless, Handy and four more Mac apps compared by price, local processing, files and devices.",
      summary:
        "Compare costs, local processing, files and devices across ten apps.",
    },
  },
};
