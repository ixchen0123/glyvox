const words = new Intl.Segmenter("ja", { granularity: "word" });

/**
 * A Japanese heading in the pieces it may break between, so large type never
 * splits a word: each word takes the particles, endings and punctuation that
 * follow it. Text without kana comes back in one piece. Put <wbr> between the
 * pieces, under `word-break: keep-all`.
 */
export function phrases(text: string): string[] {
  if (!/[\u3040-\u30ff]/.test(text)) return [text];
  const pieces: string[] = [];
  for (const { segment } of words.segment(text)) {
    const last = pieces.at(-1);
    const joins =
      last !== undefined &&
      (/[「『（]$/.test(last) ||
        (/^[\u3040-\u309f\s\p{P}\p{S}]+$/u.test(segment) &&
          !/^[「『（]/.test(segment)));
    if (joins) pieces[pieces.length - 1] = last + segment;
    else pieces.push(segment);
  }
  return pieces;
}
