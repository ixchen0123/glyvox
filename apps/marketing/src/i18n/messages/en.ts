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
      "Hold a key, speak in any app, and clean text lands at your cursor. Runs on your Mac or the services you choose. Free and open source.",
      "Hold a key, speak in any{, like, literally any} app, and{, um,} clean text lands at your cursor. Runs on your Mac{, or, uh,} or the services you choose. Free{, yeah,} and open source.",
    ],
    hold: {
      idle: "Hold to see what was said",
      again: "Your turn. Hold it.",
      held: "Let go",
      name: "Hold to show this page the way it was spoken. Only the picture changes; the text you are reading stays the same.",
    },
    get: "Download free for Mac",
    copyLink: "Copy Mac download link",
    copied: "Link copied. Open it on your Mac.",
    source: "View on GitHub",
    requirements: "macOS 15+ on Apple silicon · Notarized by Apple",
    ways: {
      title: [
        "One thought, three ways to write it",
        "One{, uh,} thought, three{, like, three} ways to write it",
      ],
      lead: [
        "Each app can use its own profile.",
        "{So} each app can use its{, its} own profile.",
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
      note: "These examples are scripted. Filler words go once you turn on refinement.",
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
      lines: [
        [
          "zh-Hant",
          "明天 demo 前先把 API key 換掉，再 push 到 main。",
          "{呃，}明天 demo 前先把{那個} API key 換掉，{然後}再 push 到 main。",
        ],
        [
          "ja",
          "demo の前に API key を差し替えて、main に push してください。",
          "{えっと、}demo の前に{、あの、}API key を差し替えて、main に push してください。",
        ],
        [
          "es",
          "Antes de la demo, cambia la API key y haz push a main.",
          "{Bueno,} antes de la demo, cambia{, eh,} la API key y haz push a main.",
        ],
      ],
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
      refinementPlan: "Uses the Claude or ChatGPT plan you already pay for.",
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
          "I kept forgetting what people told me.",
          "{I, um,} I kept forgetting what people{, like,} told me.",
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
      note: "Sample files. Needs Glyvox 0.33.0 or later, and it is off until you turn it on.",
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
      app: "Download the app",
      note: "Free for Apple silicon Macs with macOS 15 or later. Open the DMG, drag Glyvox to Applications, then launch it to set up your first dictation.",
      notarized:
        "Notarized by Apple: checked for malicious software and signed with a Developer ID.",
      help: "How to install it",
      action: "Download for Mac",
      setup: "What setup asks for",
      facts: [
        [
          "A speech model",
          "Setup downloads one, about 528 MB. The size can vary by language. After that, dictation works offline.",
        ],
        [
          "Two permissions",
          "Microphone, to hear you. Accessibility, to paste at your cursor.",
        ],
        ["One wait", "The first time, the model has to download and load."],
      ],
      window:
        "The Settings window in Glyvox: cards for the microphone and the appearance beside the sidebar.",
      build: "Build it yourself",
      buildNote:
        "The same app from its GPL-3.0 source, to read, change or contribute to. Needs Xcode, and a copy you build doesn’t update itself.",
      buildAction: "Build instructions",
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
      profiles: [
        "Can I use a different style in each app?",
        [
          "Yes. Enable Profile by app in Profiles. Assign Clean to Mail and Verbatim to Terminal. See ",
          { link: "agentGuide", text: "how to dictate to coding agents" },
          ".",
        ],
      ],
      review: [
        "Can I check the text before it pastes?",
        [
          "Yes. In Profiles, turn on Review before pasting for the profiles you choose. When one of them is about to paste at the cursor and Glyvox finds something worth checking, it stops and marks the spot in the sentence: a number, negation, name or code word that cleanup changed, or a word the speech model was unsure of when the model reports that. Chinese and Japanese are checked too. Each mark offers the cleaned and the original wording; pick one with a click, then press Return to paste. When nothing needs checking, the text pastes straight away. Reviewed text is never sent automatically. A word misheard with confidence that cleanup left alone is not marked.",
        ],
      ],
      free: [
        "Is Glyvox free?",
        [
          "Yes. Glyvox is free and open source (GPL-3.0-only). There is no paid edition or Glyvox account. Local dictation has no usage fee. Optional cloud services may charge you separately. See ",
          {
            link: "downloadGuide",
            text: "how the download and a source build differ",
          },
          ".",
        ],
      ],
      macs: [
        "Which Macs does it run on?",
        [
          "Macs with Apple silicon running macOS 15 or later. Local speech models download once and then run on the Mac; setup shows each one’s size before you download it.",
        ],
      ],
      offline: [
        "Does it work offline?",
        [
          "Yes. Download a local speech model first. You can dictate offline with cleanup off, or use a local model for cleanup too. See ",
          { link: "offlineGuide", text: "which model fits your language" },
          ".",
        ],
      ],
      data: [
        "What leaves my Mac?",
        [
          "Local speech recognition and cleanup run on your Mac. Cloud recognition sends audio to your provider. Cloud cleanup sends text and any context you enable. The app you paste into may sync the result. See ",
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
      "compare-mac-dictation-apps": "Compare Glyvox",
    },
  },
};
