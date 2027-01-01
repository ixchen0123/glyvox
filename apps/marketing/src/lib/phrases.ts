const segmenter = {
  ja: new Intl.Segmenter("ja", { granularity: "word" }),
  zh: new Intl.Segmenter("zh", { granularity: "word" }),
};
const cut = (language: "ja" | "zh", text: string) =>
  [...segmenter[language].segment(text)].map(({ segment }) => segment);

// Japanese: hiragana ends the word before it, except a new word after a
// particle (方法が|あります). The segmenter cuts some words in two (クラ|ウド) and
// compounds at every part (音声|入力), so a run of kanji stays whole, and one of
// katakana unless two long words meet (フィードバック|フォーム).
const endings =
  /^(です|でし|ます|まし|ませ|だけ|から|まで|など|しか|する|した|して|なる|ある|いる|ない|なく|こと|もの|とき|ため)/;
const suffix = /^(語|名|版|前|後|用|化|種|起|直す)$/;
function joinsJapanese(last: string, word: string) {
  if (/^[\u3040-\u309f]+$/.test(word))
    return !(
      /[、。！？]$/.test(last) ||
      (/[がはをにでとも]$/.test(last) &&
        word.length > 1 &&
        !endings.test(word) &&
        !(word === "より" && last.endsWith("に")))
    );
  if (suffix.test(word)) return !/[\p{P}]$/u.test(last);
  if (/^[\u30a1-\u30ff]/.test(word))
    return (
      /[\u30a1-\u30ff]$/.test(last) &&
      !(/[\u30a1-\u30ff]{5}$/.test(last) && word.length > 3)
    );
  return /\p{Script=Han}$/u.test(last) && /^\p{Script=Han}/u.test(word);
}

// Chinese: words of the product that the segmenter cuts wrongly (貼|上前,
// 智能|体能), and single characters that belong to the word after them. Any
// other single character ends the word before it.
const terms =
  /(中英混著|中英混着|語音輸入|语音输入|錄音檔|转文字|貼上|潤稿|逐字稿|轉錄|講者|供應商|開發者|資料夾|快速鍵|提示詞|命令列|金鑰|編輯器|控制項|麥克風|智慧|本機|當機|頁面|釘選|看得到|看得見|聽得到|沒把握|同一種|同一頁|上一次|點按|選用|未選取|取用|改為|對字|仍可|智能体|本机|实时|润色|转录稿|粘贴|录制|录音|音频|控件|麦克风|服务商|开发者|发言人|文件夹|快捷键|提示词|命令行|密钥|编辑器|页面|源代码|许可证|离线|付费|实测|内置|焕然一新|自己的话|没把握|同一种|改为|选中|中性|取用|仍可|路由|转写|定一个|简繁体|录什么|打不出字|选对|選對)/;
const leading =
  /^[在與与和從从依按把將将讓让被對对為为給给由用以或更最很太不沒没無无有是要會会能可也都就還还才再先只已剛刚各每該该哪這这那第新你我一二兩两三四五六七八九十]$/;

/**
 * A Chinese or Japanese heading in the pieces it may break between, so large
 * type never splits a word: each word takes the particles, endings and
 * punctuation that follow it. Other text comes back in one piece. Put <wbr>
 * between the pieces (components/Phrases.astro), under `word-break: keep-all`.
 */
export function phrases(text: string): string[] {
  const japanese = /[\u3040-\u30ff]/.test(text);
  if (!japanese && !/\p{Script=Han}/u.test(text)) return [text];
  const words = japanese
    ? cut("ja", text)
    : text
        .split(terms)
        .flatMap((part) => (terms.test(part) ? [part] : cut("zh", part)));
  const pieces: string[] = [];
  let ahead = false;
  for (const word of words) {
    const last = pieces.at(-1) ?? "";
    const opens = /^[「『“（]/.test(word) || (word === "/" && /\s$/.test(last));
    const joins =
      ahead ||
      /[「『“（/]$/.test(last) ||
      (!opens &&
        (/^[\s\p{P}\p{S}]+$/u.test(word) ||
          (japanese
            ? joinsJapanese(last, word)
            : /^\p{Script=Han}$/u.test(word) && !leading.test(word))));
    if (last && joins) pieces[pieces.length - 1] = last + word;
    else pieces.push(word);
    ahead = !japanese && leading.test(word);
  }
  // Nor does the last line hold one character of Chinese.
  if (
    !japanese &&
    pieces.length > 1 &&
    /^\p{Script=Han}\P{L}*$/u.test(pieces.at(-1)!)
  )
    pieces.push(pieces.splice(-2).join(""));
  return pieces;
}

/**
 * The same for the plain <h3> headings of a rendered article and for its
 * questions (ui/Disclosure.astro), whose text gets a box of its own.
 */
export const phraseHeadings = (html: string) =>
  html
    .replace(
      /(<h3[^>]*>)([^<&]+)(?=<\/h3>)/g,
      (_, tag: string, text: string) =>
        tag + phrases(text.trim()).join("<wbr>"),
    )
    .replace(
      /(<summary[^>]*>)([^<&]+)(?=<span class="disclosure-icon")/g,
      (whole, tag: string, text: string) => {
        const pieces = phrases(text.trim());
        return pieces.length > 1
          ? `${tag}<span class="phrases">${pieces.join("<wbr>")}</span>`
          : whole;
      },
    );
