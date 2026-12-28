/**
 * The site's drawn voice: one bar per step, in words with short pauses. The
 * same seed always draws the same voice, so builds do not change by chance.
 */
export function levels(count: number, seed: number): number[] {
  let state = seed * 0x9e3779b1;
  const random = () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const list: number[] = [];
  while (list.length < count) {
    const word = 4 + Math.floor(random() * 6);
    const loud = 0.6 + random() * 0.4;
    for (let i = 0; i < word; i++)
      list.push(
        loud *
          Math.sin((Math.PI * (i + 0.8)) / (word + 0.6)) *
          (0.62 + random() * 0.38),
      );
    for (let i = 0; i <= random() * 2; i++) list.push(0.05);
  }
  // The last word fades out instead of stopping short.
  return list
    .slice(0, count)
    .map((level, i) => level * Math.min(1, (count - i) / 4));
}

/** The bars as path data, dealt into `groups` paths that can move apart. */
export function bars(
  list: number[],
  { height = 84, step = 10, width = 5, groups = 1 } = {},
): string[] {
  const paths = Array.from({ length: groups }, () => "");
  list.forEach((level, i) => {
    if (!level) return;
    const long = Math.max(0.1, Math.round((height - width) * level));
    paths[(i * 2) % groups] +=
      `M${i * step + step / 2} ${(height - long) / 2}v${long}`;
  });
  return paths;
}
