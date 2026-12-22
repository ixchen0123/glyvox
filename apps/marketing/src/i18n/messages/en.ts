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
    headline: ["Dictation for you", "and your AI\u00a0agents."],
    headlineGap: " ",
    lede: "Hold a key, speak in any app, and clean text lands at your cursor. Runs on your Mac or the services you choose. Free and open source.",
    get: "Download free for Mac",
    copyLink: "Copy Mac download link",
    copied: "Link copied. Open it on your Mac.",
    moreFeatures: "More dictation features",
    fewerFeatures: "Show fewer features",
    source: "View on GitHub",
    freeLabel: "Free",
    requirements: "macOS 15+ on Apple silicon · Notarized by Apple",
    guidesTitle: "Setup guides",
    featuresTitle: "What Glyvox handles for you",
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
          "Yes. In Profiles, turn on Review before pasting for the profiles you choose. When one of them is about to paste at the cursor and Glyvox finds something worth checking, it stops and marks the spot in the sentence: a number, negation, name or code word that cleanup changed, or a word the speech model was unsure of when the model reports that. Chinese text is checked too. Each mark offers the cleaned and the original wording; pick one with a click, then press Return to paste. When nothing needs checking, the text pastes straight away. Reviewed text is never sent automatically. A word misheard with confidence that cleanup left alone is not marked.",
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
    // Illustrative outputs for the bento graphics (decorative, sample text).
    spoken: "Um, tell Maya the, uh, draft is coming tomorrow.",
    outputs: [
      "Tell Maya the draft is coming tomorrow.",
      "Draft to Maya tomorrow.",
      "Maya gets the draft tomorrow.",
    ],
    typed: "Hi Maya, I’ll send the draft tomorrow morning.",
    mixed: {
      kind: "languages",
      samples: [
        {
          lang: "es",
          sentence: "Antes de la demo, cambia la API key y haz push a main.",
        },
        {
          lang: "ja",
          sentence:
            "demo の前に API key を差し替えて、main に push してください。",
        },
        {
          lang: "zh-Hant",
          sentence: "明天 demo 前先把 API key 換掉，再 push 到 main。",
        },
        {
          lang: "fr",
          sentence: "Avant la démo, change l’API key et fais un push sur main.",
        },
      ],
    },
    tiles: {
      cursor: ["Inserts at your cursor", "In whatever app you’re typing in."],
      shortcut: ["One shortcut", "Hold ⌃⌥, or record your own."],
      profiles: ["Profiles", "Four built in, each one editable."],
      vocabulary: ["Vocabulary", "Teach it names and jargon once."],
      history: ["History", "Search it, flip to the original, copy."],
      fallback: ["Nothing is lost", "If cleanup fails, the raw text goes in."],
      privacy: [
        "Stays on your Mac",
        "Local models send nothing; keys stay in the Keychain.",
      ],
      mixed: [
        "Your language, English mixed in",
        "Mix English and technical terms into your sentences. Chinese can come out 繁體 or 简体.",
      ],
      plan: [
        "Your Claude or ChatGPT plan",
        "Claude Code or Codex, no API key.",
      ],
      agent: [
        "Your AI agents can use it too",
        "Dictate prompts to Claude Code or Codex. Once you allow it, they can also create profiles, transcribe a folder and export subtitles.",
      ],
      review: [
        "Check before pasting",
        "Optional, per profile. When a number, negation or name changes, it stops so you can pick the right words before pasting.",
      ],
    },
    agentMore: "See how it works",
    reviewArt: {
      spoken: "Update staging. Do not deploy.",
      refined: ["Update staging. ", "Deploy.", ""],
      original: "Do not deploy.",
      flag: "1 place to check",
    },
    privacyArt: {
      mac: "This Mac",
      speech: "Speech",
      refinement: "Refinement",
      cloud: "Cloud, if you choose",
    },
  },
  preview: {
    title: "One thought, three ways to write it",
    steps: [
      ["Hold", "and speak"],
      "Let go, and Glyvox tidies it",
      "It lands at your cursor",
    ],
    name: "Sample dictation",
    said: "What you said",
    inserts: "What you get with refinement",
    note: "This example uses a script and never turns on your mic. Your first practice shows the transcript. You can turn on refinement afterwards.",
    picker: "Refinement profile",
    run: "Run sample",
    noscript:
      "Showing the Clean profile. Turn on JavaScript to run the sample.",
    spoken: [
      "“",
      { filler: "Um," },
      " let Maya know I’ll send the draft tomorrow morning. ",
      { filler: "And, uh," },
      " ask if we can move our check-in to two.”",
    ],
    examples: {
      clean:
        "Hi Maya, I’ll send the draft tomorrow morning. Could we move our check-in to two?",
      concise:
        "Maya, I’ll send the draft tomorrow morning. Can we move our check-in to two?",
      summary:
        "Send Maya the draft tomorrow morning. Ask to move the check-in to two.",
    },
    stop: "Stop",
    again: "Run again",
    placeholder: "The text appears here when you let go.",
  },
  meetings: {
    title: "Turn any recording into a transcript",
    steps: [
      "Record or import",
      "Speakers split into lanes",
      "Written out, turn by turn",
      "Export to text or subtitles",
    ],
    sample: "Sample transcript",
    meeting: "Podcast interview",
    meta: "Oct 21 · 42:18 · Whisper Large v3 Turbo",
    turns: [
      [1, "0:02", "So why record every conversation?"],
      [2, "0:06", "I kept forgetting what people told me."],
      [1, "0:13", "And now?"],
      [2, "0:15", "Now I search them like email."],
    ],
    play: "Play sample",
    export: "Export",
    guide: "Transcription guide",
  },
  interface: {
    appearanceTitle: "Make the recording window yours",
    tryStyles:
      "Try five animations, switch between raised and flat controls, or hide the timer.",
    seeWindow: "Compare light and dark modes",
    title: "A closer look at Glyvox",
    options:
      "Choose separate icons for light and dark mode, resize the text, or add color to your recording animation with Disco.",
    recording: "Recording window",
    styles: ["Classic", "Cube", "Sonic", "Orbit", "Silk"],
    material: "Interface style",
    surfaces: ["Neumorphism", "Flat"],
    timer: "Show timer",
    alt: "Glyvox’s Settings page in light mode: a sidebar beside raised cards for the microphone and appearance, including the six recording-window styles.",
    compare: "Compare light and dark appearance",
    half: "Half light, half dark",
    allLight: "All light",
    allDark: "All dark",
    mixed: "{light}% light, {dark}% dark",
    materials: "Materials in the window",
    caption: "Rendered from the app with the Graphite accent.",
    drag: "Drag to compare light and dark.",
    press: ["Keys that press in", "Hold ⌃⌥ on your keyboard to press them."],
    select: [
      "Selection that slides",
      "The well moves first; the icon’s island follows.",
    ],
    travel: [
      "Controls with travel",
      "Knobs and thumbs slide inside their tracks.",
    ],
    callouts: {
      "Carved mark": ["Carved mark", "Its waveform is cut in."],
      "Pressed well": ["Pressed well", "The current page sinks in."],
      "Raised button": ["Raised button", "Controls stand up to press."],
      "Raised card": ["Raised card", "Each section lifts off the page."],
      "Engraved divider": ["Engraved divider", "Rows split by a groove."],
      "Reactive capsules": [
        "Reactive capsules",
        "Five styles follow your voice.",
      ],
    },
  },
  pipeline: {
    title: "You choose where each step runs",
    speech: "Speech",
    refinement: "Refinement",
    insertion: "Insertion",
    where: (stage) => `Where ${stage.toLowerCase()} runs`,
    mac: "This Mac",
    cloud: "Cloud",
    plan: "Subscription",
    speechMac: "Audio never leaves your Mac.",
    speechCloud: "Audio goes to the provider, on your own API key.",
    refinementMac: "A local model cleans up the transcript. It stays here.",
    refinementCloud: "The transcript goes to the provider you pick.",
    refinementPlan: "Uses the Claude or ChatGPT plan you already pay for.",
    atCursor: "At your cursor",
    insertionLine:
      "Vocabulary fixes names last, then the text goes into the app you’re typing in.",
    heard: "um meet me in cooper tino at nine",
    refined: "Meet me in cooper tino at nine.",
    fix: ["Meet me in", "at nine."],
  },
  get: {
    title: "Get Glyvox",
    download: {
      title: "Download the app",
      note: "Free for Apple silicon Macs with macOS 15 or later. Open the DMG, drag Glyvox to Applications, then launch it to set up your first dictation.",
      first:
        "Notarized by Apple: checked for malicious software and signed with a Developer ID.",
      help: "How to install it",
      action: "Download for Mac",
    },
    source: {
      title: "Build it yourself",
      note: "The same app from its GPL-3.0 source, to read, change or contribute to. Needs Xcode, and a copy you build doesn’t update itself.",
      action: "Build instructions",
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
