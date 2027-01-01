import type { Words } from "./figures";
import type { GuideSlug } from "./guide-slugs";

/** The guide hub's groups, by what the reader wants to do. Each guide is in one. */
export const guideGroups: { id: string; title: Words; slugs: GuideSlug[] }[] = [
  {
    id: "start",
    title: ["Get started", "開始使用", "开始使用", "Para empezar", "はじめに"],
    slugs: [
      "offline-dictation-on-mac",
      "free-source-or-official-app",
      "compare-mac-dictation-apps",
    ],
  },
  {
    id: "dictate",
    title: ["Dictate", "聽寫", "听写", "Dictar", "音声入力"],
    slugs: [
      "dictate-to-claude-code-and-terminals",
      "mixed-chinese-english-dictation",
      "review-dictation-before-pasting",
    ],
  },
  {
    id: "recordings",
    title: [
      "Recordings and files",
      "錄音與檔案",
      "录音与文件",
      "Grabaciones y archivos",
      "録音とファイル",
    ],
    slugs: ["private-meeting-transcription", "let-ai-agents-use-glyvox"],
  },
  {
    id: "privacy-and-problems",
    title: [
      "Privacy and problems",
      "隱私與疑難排解",
      "隐私与疑难解答",
      "Privacidad y problemas",
      "プライバシーとトラブル",
    ],
    slugs: ["local-vs-cloud-dictation", "mac-dictation-not-working"],
  },
];
