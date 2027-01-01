import type { Mark } from "../components/figures/Matrix.astro";
import type { Words } from "./figures";

/**
 * The comparison at a glance. Every mark restates a cell of the sourced tables
 * in the guide (compare-mac-dictation-apps); change both together. Something
 * the product's pages don't list is "no", a cell without an answer "unknown".
 */
export const comparisonColumns: Words[] = [
  [
    "Speech on your computer",
    "在自己的電腦上辨識",
    "在自己的电脑上识别",
    "Voz en tu ordenador",
    "自分のパソコンで認識",
  ],
  [
    "Recorded files",
    "錄音檔轉錄",
    "录音文件转录",
    "Archivos grabados",
    "録音ファイル",
  ],
  "Mac",
  "Windows",
  "Linux",
  "iPhone",
  "Android",
];

const marks: Record<string, Mark> = {
  "+": "yes",
  "~": "some",
  "-": "no",
  "?": "unknown",
};
/* Computer, files, Mac, Windows, Linux, iPhone, Android. */
export const comparisonRows = Object.entries({
  Glyvox: "+++----",
  Handy: "+-+++--",
  FluidVoice: "+++~~~~",
  OpenWhispr: "+++++++",
  VoiceInk: "+++--+-",
  Superwhisper: "+~+++++",
  MacWhisper: "+++--+-",
  "Wispr Flow": "--+++++",
  Typeless: "-?+++++",
  "Apple Dictation": "~-+--+-",
}).map(([name, row]) => ({
  name,
  marks: [...row].map((mark) => marks[mark]!),
}));

export const comparisonWords: Record<Mark, Words> = {
  yes: ["Yes", "有", "有", "Sí", "あり"],
  some: [
    "Partly, in beta or on a paid plan",
    "部分支援、測試版或需付費",
    "部分支持、测试版或需付费",
    "En parte, en beta o de pago",
    "一部、ベータ版または有料プラン",
  ],
  no: [
    "No, or not listed",
    "沒有，或未列出",
    "没有，或未列出",
    "No, o no aparece",
    "なし、または記載なし",
  ],
  unknown: ["Not checked", "未查證", "未核实", "Sin comprobar", "未確認"],
};
