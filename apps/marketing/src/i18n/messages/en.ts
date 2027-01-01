import type { Messages } from "./types";

export const en: Messages = {
  gap: " ",
  layout: { skip: "Skip to content", rss: "Glyvox releases" },
  header: {
    guides: "Guides",
    support: "Support",
    changelog: "Changelog",
    home: "Glyvox home",
    nav: "Main navigation",
    github: "Glyvox on GitHub",
    source: "Source on GitHub",
    get: "Get Glyvox",
    menu: "Menu",
    language: "Language",
    appearance: "Switch between light and dark",
  },
  footer: {
    nav: "Footer",
    build: "Build instructions",
    guides: "Guides",
    support: "Support",
    feedback: "Feedback",
    changelog: "Changelog",
    rss: "RSS",
    privacy: "Privacy",
    license: "License",
  },
  home: {
    featureList: [
      "Dictation at the cursor",
      "Command-line control for scripts and AI agents",
      "Per-app writing profiles",
      "Local or cloud speech recognition and cleanup",
      "Searchable dictation history and custom vocabulary",
      "Audio and video transcription with optional speaker labels",
      "Optional review that stops only when something is worth checking",
    ],
    headline: {
      written:
        'Dictation <br>for you <br class="phone">and your <br><span class="keep">AI agents.</span>',
      spoken:
        "Dictation{, um, so, like,}|for you {and,} and your|{uh, what’s it called,}|AI agents.",
      phone:
        "Dictation{, um,}|{like,} for you|and your{, uh,}|{what’s it called,}|AI agents.",
    },
    lede: [
      "Hold a key, speak in any app, and clean text lands at your cursor.",
      "Hold a key, speak in any{, like, literally any} app, and{, um,} clean text lands at your cursor.",
    ],
    hold: {
      idle: "Hold to see what was said",
      again: "Your turn. Hold it.",
      held: "Let go",
      name: "Hold to show this page the way it was spoken. Only the picture changes; the text you are reading stays the same.",
    },
    get: "Download free for Mac",
    copyLink: "Copy Mac download link",
    shareLink: "Send the link to your Mac",
    linkReason: "It installs on a Mac",
    copied: "Link copied. Open it on your Mac.",
    source: "View on GitHub",
    requirements:
      "Free and open source · Works offline · macOS 15+ on Apple silicon · Notarized by Apple",
    next: "Next, open Glyvox.dmg and drag Glyvox to Applications.",
    ways: {
      title: [
        "One thought, three ways to write it",
        "One{, uh,} thought, three{, like, three} ways to write it",
      ],
      lead: [
        "Each app can have its own writing style, called a profile.",
        "{So} each app can have its{, its} own writing style, called{, um,} a profile.",
      ],
      spoken:
        "{Um,} hi Maya, I’ll send the draft tomorrow morning. {And, uh,} could we move our check-in to two?",
      once: "Spoken once: “Um, hi Maya, I’ll send the draft tomorrow morning. And, uh, could we move our check-in to two?”",
      apps: [
        [
          "Mail",
          "clean",
          "Hi Maya, I’ll send the draft tomorrow morning. Could we move our check-in to two?",
        ],
        [
          "Messages",
          "concise",
          "Maya, draft coming tomorrow morning. Can we move our check-in to two?",
        ],
        [
          "Notes",
          "summary",
          '<span class="item">• Send Maya the draft tomorrow morning</span><span class="item">• Ask to move the check-in to two</span>',
        ],
      ],
      note: "Scripted examples. Dropping filler words takes refinement, an optional AI step.",
      review: "Check changes before it pastes",
    },
    words: {
      title: [
        "Mix languages, keep names right",
        "Mix{, um,} languages, keep{, like,} names right",
      ],
      lead: [
        "Add a name to Vocabulary once, and Glyvox knows how you write it.",
        "Add a name to{, uh,} Vocabulary once, and Glyvox knows{, like, knows} how you write it.",
      ],
      mix: {
        lang: "zh-Hant",
        runs: [
          "明天",
          "demo",
          "前先把",
          "API key",
          "換掉，再",
          "push",
          "到",
          "main。",
        ],
      },
      heard: "Heard as",
      names: [
        ["cooper tino", "Cupertino"],
        ["clawed code", "Claude Code"],
        ["post grass", "Postgres"],
      ],
    },
    where: {
      title: [
        "You choose where each step runs",
        "You choose{, like, you choose} where each{, uh,} step runs",
      ],
      speech: "Speech",
      refinement: "Refinement",
      mac: "This Mac",
      plan: "Subscription",
      cloud: "Cloud",
      speechMac: "Audio never leaves your Mac.",
      speechCloud: "Audio goes to the provider, on your own API key.",
      refinementMac: "A local model cleans up the transcript. It stays here.",
      refinementPlan:
        "The transcript goes to Claude or ChatGPT, on your own plan.",
      refinementCloud: "The transcript goes to the provider you pick.",
    },
    agent: {
      title: [
        "Your AI agents can use it too",
        "Your{, um,} AI agents can{, like,} use it too",
      ],
      lead: [
        "Tell Claude Code or Codex what you need. Once you allow it, it runs Glyvox for you.",
        "Tell Claude Code or{, uh, or} Codex what you need. Once you allow it, it{, like,} runs Glyvox for you.",
      ],
      ask: [
        "Turn the interviews folder into text and subtitles.",
        "{Okay so, um,} turn the{, the} interviews folder into text and{, uh,} subtitles.",
      ],
      files: [
        [
          "I always open the calendar first.",
          "{I, um,} I always open{, like,} the calendar first.",
        ],
        [
          "We moved the launch to Thursday.",
          "We{, uh,} moved the launch to{ Wednesday, no, wait,} Thursday.",
        ],
        [
          "The second version was easier to read.",
          "The{, the} second version was{, like,} easier to read.",
        ],
        [
          "Ask me again after the demo.",
          "{Um,} ask me again after{, you know,} the demo.",
        ],
      ],
      note: "Sample files. Agent access is off until you turn it on.",
      guides: [
        "Let AI agents use Glyvox",
        "Dictate to Claude\u00a0Code and Codex",
      ],
    },
    record: {
      title: [
        "Turn any recording into a transcript",
        "Turn any{, uh, any} recording into a{, like,} transcript",
      ],
      lead: [
        "Record in Glyvox or import audio and video.",
        "Record in Glyvox or{, um,} import audio and video.",
      ],
      name: "Podcast interview",
      meta: "Oct 21 · 42:18",
      speakers: ["Host", "Guest"],
      turns: [
        "So why record every conversation?",
        "I kept forgetting what people told me.",
        "And now?",
        "Now I search them like email.",
      ],
    },
    download: {
      title: ["Get Glyvox", "Get{, um, just get} Glyvox"],
      notarized: "Notarized by Apple",
      help: "How to install it",
      action: "Download for Mac",
      folder: "Applications",
      setup: "What setup asks for",
      model: [
        "528 MB",
        "A speech model, downloaded once. Then dictation works offline. Size varies by language.",
      ],
      permissions: ["Microphone", "Accessibility"],
      renamed:
        "From macOS 27.3, Accessibility is called System & App Protection Override.",
      optional: "Optional and off at first. Removes filler words.",
      build: "Build it from source",
      permissionsHelp: "How to turn them on",
      window:
        "The Settings window in Glyvox: cards for the microphone and the appearance beside the sidebar.",
    },
    faqTitle: "Questions",
    faq: {
      agents: [
        "Can Claude Code or Codex use Glyvox?",
        [
          "Yes, from 0.33.0. In Settings → Command line and AI agents, allow command-line control, then install the command and the skill. Your agent can then create a profile, transcribe a whole folder and export text or subtitles. It is off by default, and text the agent reads may be sent to its AI service. See ",
          { link: "aiAgentsGuide", text: "how to set up your AI agent" },
          ".",
        ],
      ],
      review: [
        "Can I check the text before it pastes?",
        [
          "Yes. In Profiles, turn on Review before pasting for the profiles you choose. When one of them is about to paste at the cursor and Glyvox finds something worth checking, it stops and marks the spot in the sentence: a number, unit, negation, name or code word that cleanup changed, or a word the speech model was unsure of when the model reports that. With the Clean profile and its original instructions, a number or day that cleanup clearly changed is usually put back as you said it first. Chinese and Japanese are checked too. Each mark offers the cleaned and the original wording; pick one with a click, then press Return to paste. When nothing needs checking, the text pastes straight away. Reviewed text is never sent automatically. A word misheard with confidence that cleanup left alone is not marked.",
        ],
      ],
      offline: [
        "Does it work offline?",
        [
          "Yes. Download a local speech model first. You can dictate offline with cleanup off, or use a local model for cleanup too. If cleanup uses an online service, Claude Code or Codex, your words are pasted without it while you’re offline. See ",
          { link: "offlineGuide", text: "which model fits your language" },
          ".",
        ],
      ],
      data: [
        "What leaves my Mac?",
        [
          "Local speech recognition and cleanup run on your Mac. Cloud recognition sends audio to your provider. Cloud cleanup sends text, your vocabulary, the profile instructions and any context you enable. The app you paste into may sync the result. See ",
          { link: "localGuide", text: "local or cloud dictation" },
          ".",
        ],
      ],
      apple: [
        "How is it different from Apple Dictation?",
        [
          "You choose the speech model, an editable profile tidies what you said, it learns your names and terms, and it keeps a searchable history. See the dated ",
          { link: "comparison", text: "comparison" },
          ", including where other apps are better.",
        ],
      ],
    },
  },
  guideLinks: {
    labels: {
      "review-dictation-before-pasting": "Review before pasting",
      "offline-dictation-on-mac": "Offline dictation",
      "mixed-chinese-english-dictation": "Mixed Chinese and English",
      "dictate-to-claude-code-and-terminals": "Claude\u00a0Code, Codex",
      "let-ai-agents-use-glyvox": "AI agents",
      "local-vs-cloud-dictation": "Local or cloud",
      "free-source-or-official-app": "Download or build",
      "private-meeting-transcription": "Transcribe meetings privately",
      "mac-dictation-not-working": "Mac dictation not working",
      "compare-mac-dictation-apps": "Compare Glyvox",
    },
  },
};
