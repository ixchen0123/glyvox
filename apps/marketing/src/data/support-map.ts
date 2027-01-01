import type { Words } from "./figures";

/**
 * The four places a dictation passes, in order, each with the questions on the
 * Support page that begin there. `to` is the id of a question in
 * src/locales/<code>/Support.astro; the label is the symptom in a few words.
 */
export interface Stop {
  id: "keys" | "voice" | "model" | "text";
  title: Words;
  questions: { to: string; label: Words }[];
}
export const mapTitle: Words = [
  "Where does it stop?",
  "卡在哪一步？",
  "卡在哪一步？",
  "¿Dónde se detiene?",
  "どこで止まりますか？",
];
export const stops: Stop[] = [
  {
    id: "keys",
    title: ["The keys", "快速鍵", "快捷键", "Las teclas", "キー"],
    questions: [
      {
        to: "no-response",
        label: [
          "Nothing starts",
          "按了沒反應",
          "按了没反应",
          "No empieza nada",
          "押しても始まらない",
        ],
      },
      {
        to: "fn-key",
        label: [
          "fn doesn’t work",
          "fn 鍵沒有作用",
          "fn 键不起作用",
          "fn no funciona",
          "fn キーが効かない",
        ],
      },
      {
        to: "other-shortcut",
        label: [
          "Another shortcut starts",
          "先啟動了別的快速鍵",
          "先触发了别的快捷键",
          "Se activa otro atajo",
          "別のショートカットが始まる",
        ],
      },
    ],
  },
  {
    id: "voice",
    title: ["Your voice", "你的聲音", "你的声音", "Tu voz", "声"],
    questions: [
      {
        to: "no-sound",
        label: [
          "Nothing is recorded",
          "沒有錄到聲音",
          "没有录到声音",
          "No se graba nada",
          "何も録音されない",
        ],
      },
      {
        to: "stopped",
        label: [
          "It stopped by itself",
          "錄到一半自己停了",
          "录到一半自己停了",
          "Se detuvo sola",
          "途中で止まった",
        ],
      },
      {
        to: "call-recording",
        label: [
          "A call has only my voice",
          "通話只錄到我的聲音",
          "通话只录到我的声音",
          "En la llamada solo se oye mi voz",
          "通話に自分の声しかない",
        ],
      },
    ],
  },
  {
    id: "model",
    title: [
      "The speech model",
      "語音模型",
      "语音模型",
      "El modelo de voz",
      "音声モデル",
    ],
    questions: [
      {
        to: "failed",
        label: [
          "A dictation failed",
          "聽寫失敗",
          "听写失败",
          "Un dictado falló",
          "音声入力に失敗した",
        ],
      },
      {
        to: "wrong-language",
        label: [
          "The wrong language",
          "辨識成別的語言",
          "识别成别的语言",
          "Sale en otro idioma",
          "違う言語になる",
        ],
      },
      {
        to: "first-dictation",
        label: [
          "The first one is slow",
          "第一次特別慢",
          "第一次特别慢",
          "El primero tarda",
          "最初だけ時間がかかる",
        ],
      },
    ],
  },
  {
    id: "text",
    title: ["The text", "游標處的文字", "光标处的文字", "El texto", "テキスト"],
    questions: [
      {
        to: "no-text",
        label: [
          "No text appears",
          "沒有出現文字",
          "没有出现文字",
          "No aparece texto",
          "文字が出ない",
        ],
      },
      {
        to: "copied",
        label: [
          "It says “Dictation copied”",
          "只顯示「聽寫內容已拷貝」",
          "只显示“听写内容已复制”",
          "Dice «Dictado copiado»",
          "「音声入力をコピーしました」と出る",
        ],
      },
      {
        to: "fillers",
        label: [
          "Filler words stay",
          "贅字還在",
          "口头语还在",
          "Siguen las muletillas",
          "「えーと」が残る",
        ],
      },
    ],
  },
];
