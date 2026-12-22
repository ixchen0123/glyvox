// The homepage's one gesture: while the key is held, every line shows how it
// was spoken; let go, and it is written again.
//
// The written line is always the page's real text and keeps its box, so the
// layout never moves. While anything moves, a hidden-from-assistive-technology
// copy of its words lies over it (.stage) and leaves when it is done. Ink: that
// copy is blurred and its contrast raised again, so edges round off and
// neighbouring letters flow together. CSS filters only: Safari draws SVG
// filters on the CPU.

type Key = number | "caret" | null;
interface Spot {
  text: string;
  /** Which written word this is; null for a word that cleanup removes. */
  key: Key;
  x: number;
  y: number;
  w: number;
  h: number;
  /** Size, as a share of the written line's. */
  s: number;
}
interface Place {
  x: number;
  y: number;
  s: number;
}
interface Glyph extends Place {
  el: HTMLElement;
  text: string;
  key: Key;
  han: boolean;
  /** Width at the written size. */
  w: number;
  /** How far the text sits below its line box. */
  off: number;
  /** How far a word has grown out of its neighbour, 0 to 1. */
  e: number;
  from: Place & { e: number };
  to: Place | null;
  home: Place;
  at: Place;
  dying: boolean;
  near: Glyph | null;
  far: Glyph | null;
  /** Its place in a row of removed words. */
  run: number;
  gap: number;
  delay: number;
  dur: number;
  /** The caret's height while someone speaks. */
  k: number;
}
/** Removed words in a row, leaning on the word beside them that stays. */
interface Pack {
  side: Glyph | null;
  before: boolean;
  list: Glyph[];
}
interface Token {
  text: string;
  node: Text;
  start: number;
  end: number;
}
type State = "written" | "said";
type Kind = "spread" | "gather" | "morph";
interface Move {
  origin?: { x: number; y: number };
  instant?: boolean;
  pace?: number;
  kind?: Kind;
}

const root = document.documentElement;
const still = matchMedia("(prefers-reduced-motion: reduce)");
const phone = matchMedia("(max-width: 700px)");
const all = <T extends HTMLElement = HTMLElement>(
  selector: string,
  scope: ParentNode = document,
) => [...scope.querySelectorAll<T>(selector)];

// Han and kana, with the long vowel mark, which Unicode files under no script.
const CJK = "\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}ー";
// One Han or kana character, one word, or one other sign.
const WORD = `(?![${CJK}])[\\p{L}\\p{N}`;
const TOKEN = new RegExp(
  `[${CJK}]|(?:${WORD}\\u2060/.’'\\-])*${WORD}]|\\S`,
  "gu",
);
const HAN = new RegExp(`[${CJK}]`, "u");

const clamp = (value: number, low = 0, high = 1) =>
  Math.min(high, Math.max(low, value));
const lerp = (from: number, to: number, t: number) => from + (to - from) * t;
// Growing out: a little too far, then back.
const spring = (t: number) =>
  t >= 1 ? 1 : 1 - Math.exp(-6.2 * t) * Math.cos(5.4 * t);
const settle = (t: number) =>
  t >= 1 ? 1 : 1 - Math.exp(-7 * t) * (1 + 5.2 * t) * (1 - t);
// Closing up: half a beat late, then home in one go.
const gather = (t: number) =>
  clamp(
    t < 0.26
      ? 0.25 * (t / 0.26) ** 2.2
      : 1 - 0.75 * (1 - (t - 0.26) / 0.74) ** 3.4,
  );

const range = document.createRange();
function tokens(scope: Node) {
  const found: Token[] = [];
  const walk = document.createTreeWalker(scope, NodeFilter.SHOW_TEXT);
  while (walk.nextNode()) {
    const node = walk.currentNode as Text;
    for (const { 0: text, index: start } of node.data.matchAll(TOKEN))
      found.push({ text, node, start, end: start + text.length });
  }
  return found;
}
function measure(
  token: Token,
  box: DOMRect,
  start = token.start,
  end = token.end,
) {
  range.setStart(token.node, start);
  range.setEnd(token.node, end);
  const r = range.getClientRects()[0] ?? range.getBoundingClientRect();
  return { x: r.left - box.left, y: r.top - box.top, w: r.width, h: r.height };
}

/**
 * Longest common subsequence: for each word of `b`, its index in `a`, or -1.
 * Of repeated words the last one counts, as cleanup keeps it.
 */
function match(a: string[], b: (string | null)[]) {
  const size = Array.from({ length: a.length + 1 }, () =>
    new Array<number>(b.length + 1).fill(0),
  );
  for (let i = 1; i <= a.length; i++)
    for (let j = 1; j <= b.length; j++)
      size[i][j] =
        a[i - 1] === b[j - 1]
          ? size[i - 1][j - 1] + 1
          : Math.max(size[i - 1][j], size[i][j - 1]);
  const map = new Array<number>(b.length).fill(-1);
  for (let i = a.length, j = b.length; i && j;) {
    if (a[i - 1] === b[j - 1] && size[i][j] === size[i - 1][j - 1] + 1)
      map[--j] = --i;
    else if (size[i][j - 1] >= size[i - 1][j]) j--;
    else i--;
  }
  return map;
}

/** Paper and ink as the page shows them now, 0 to 1 (both are neutral). */
function tones(): [number, number] {
  const { backgroundColor, color } = getComputedStyle(root);
  const gray = (value: string) => Number(value.match(/[\d.]+/)?.[0]) / 255;
  return [gray(backgroundColor), gray(color)];
}

const active = new Set<Block>();
let frame = 0;
function loop(now: number) {
  for (const block of active) block.draw(now);
  frame = active.size ? requestAnimationFrame(loop) : 0;
}
function run(block: Block) {
  active.add(block);
  frame ||= requestAnimationFrame(loop);
}

const known = new WeakMap<Element, Block>();
function blockOf(el: HTMLElement) {
  let block = known.get(el);
  if (!block) known.set(el, (block = new Block(el)));
  return block;
}

class Block {
  state: State = "written";
  /** An entrance of its own is still to come. */
  busy = false;
  readonly written: HTMLElement;
  /** Big titles: removed words grow out letter by letter. */
  private readonly display: boolean;
  private readonly inky: boolean;
  private han: boolean;
  private glyphs: Glyph[] = [];
  private packs: Pack[] = [];
  private spots: Partial<Record<State, Spot[]>> = {};
  private size = 0;
  private height = 0;
  private caretHeight = 0;
  private stage: HTMLElement | null = null;
  private wet!: HTMLElement;
  private tone: [number, number] = [1, 0];
  private caret: Glyph | undefined;
  private kind: Kind = "spread";
  private pace = 1;
  private start = 0;
  private wetEnd = 0;
  private finish = 0;
  private moving = false;

  constructor(readonly el: HTMLElement) {
    this.written = el.querySelector<HTMLElement>(":scope > .written")!;
    this.display = el.hasAttribute("data-display");
    this.inky = this.display || el.hasAttribute("data-ink");
    this.han = HAN.test(this.written.textContent!);
  }

  private get base() {
    return (this.size ||= parseFloat(getComputedStyle(this.written).fontSize));
  }

  /** The window changed: measure again. */
  reset() {
    this.spots = {};
    this.size = 0;
    this.end();
  }

  /** The spoken line, and where {…} marks words that cleanup removes. */
  private speech() {
    const { said = "", saidPhone } = this.el.dataset;
    const drop: [number, number][] = [];
    let text = "";
    let open = 0;
    for (const c of (phone.matches && saidPhone) || said)
      if (c === "{") open = text.length;
      else if (c === "}") drop.push([open, text.length]);
      else text += c === "|" ? "\n" : c;
    return { text, drop };
  }

  private caretSpot(scope: Element, box: DOMRect, s: number): Spot[] {
    const caret = scope.querySelector(".caret");
    if (!caret) return [];
    const r = caret.getBoundingClientRect();
    const [x, y] = [r.left - box.left, r.top - box.top];
    return [
      { text: "", key: "caret", s, x, y, w: r.width / s, h: r.height / s },
    ];
  }

  private writtenSpots() {
    if (this.spots.written) return this.spots.written;
    const box = this.el.getBoundingClientRect();
    this.height = box.height;
    const caret = this.caretSpot(this.written, box, 1);
    if (caret[0]) this.caretHeight = caret[0].h;
    return (this.spots.written = [
      ...tokens(this.written).map((token, key) => ({
        text: token.text,
        key,
        s: 1,
        ...measure(token, box),
      })),
      ...caret,
    ]);
  }

  saidSpots() {
    if (this.spots.said) return this.spots.said;
    const written = this.writtenSpots();
    const { text, drop } = this.speech();
    const probe = document.createElement("span");
    probe.className = "probe";
    probe.setAttribute("aria-hidden", "true");
    probe.textContent = text;
    if (text.includes("\n")) probe.style.whiteSpace = "pre";
    if (written.some((spot) => spot.key === "caret")) {
      const caret = document.createElement("i");
      caret.className = "caret";
      caret.classList.toggle("stop", /[。？]$/.test(probe.textContent!));
      probe.append(caret);
    }
    this.el.append(probe);

    // The largest size that stays inside the written line's box.
    const room = Math.min(
      Number(this.el.dataset.room ?? 0),
      phone.matches && !this.inky ? 0.7 : Infinity,
    );
    // It may run past that box, but keeps clear of what comes next: the next
    // element, or the line under its row.
    const next = this.el.nextElementSibling?.getBoundingClientRect();
    const row = this.el.closest(".rows > *")?.getBoundingClientRect();
    const end = next?.height ? next.top : (row?.bottom ?? Infinity);
    const space = end - this.el.getBoundingClientRect().bottom - 14;
    const limit =
      this.height + 1 + Math.min(this.base * room, Math.max(0, space));
    const spacing =
      parseFloat(getComputedStyle(this.written).letterSpacing) || 0;
    let s = Number(this.el.dataset.max ?? 1);
    for (; s > 0.4; s -= 0.02) {
      probe.style.fontSize = `${this.base * s}px`;
      probe.style.letterSpacing = `${spacing * s}px`;
      if (
        probe.offsetHeight <= limit &&
        probe.scrollWidth <= probe.clientWidth + 1
      )
        break;
    }

    const box = this.el.getBoundingClientRect();
    const list = tokens(probe);
    const removed = (token: Token) =>
      drop.some(([from, to]) => token.start >= from && token.start < to);
    const keys = match(
      written.filter((g) => g.key !== "caret").map((g) => g.text.toLowerCase()),
      list.map((token) => (removed(token) ? null : token.text.toLowerCase())),
    );
    // In a sentence written anew, one Han character on its own is chance:
    // it would cross the whole line alone.
    if (!drop.length) {
      const before = [...keys];
      list.forEach((token, i) => {
        if (
          before[i] >= 0 &&
          HAN.test(token.text) &&
          before[i - 1] !== before[i] - 1 &&
          before[i + 1] !== before[i] + 1
        )
          keys[i] = -1;
      });
    }
    const spots: Spot[] = [];
    list.forEach((token, i) => {
      const key = keys[i] >= 0 ? keys[i] : null;
      if (key !== null || !this.display) {
        spots.push({ text: token.text, key, s, ...measure(token, box) });
        return;
      }
      [...token.text].forEach((letter, k) => {
        const at = token.start + k;
        spots.push({
          text: letter,
          key,
          s,
          ...measure(token, box, at, at + 1),
        });
      });
    });
    spots.push(...this.caretSpot(probe, box, s));
    probe.remove();
    return (this.spots.said = spots);
  }

  private begin() {
    if (this.stage) return;
    const spots = this.writtenSpots();
    this.stage = document.createElement("span");
    this.stage.className = "stage";
    this.stage.setAttribute("aria-hidden", "true");
    this.wet = document.createElement("span");
    this.wet.className = "wet";
    this.stage.append(this.wet);
    this.el.append(this.stage);
    this.el.classList.add("is-staged");
    this.glyphs = spots.map((spot) => this.spawn(spot));
    this.seat(this.glyphs);
    this.tone = tones();
  }

  private spawn(spot: Spot): Glyph {
    const { text, key, x, y, s } = spot;
    const caret = key === "caret";
    const el = document.createElement(caret ? "i" : "span");
    if (caret) el.className = "caret";
    else el.textContent = text;
    if (key === null) el.className = "filler";
    (caret ? this.stage! : this.wet).append(el);
    const place = { x, y, s };
    return {
      el,
      text,
      key,
      han: HAN.test(text),
      w: caret ? spot.w : spot.w / s,
      ...place,
      off: 0,
      e: 1,
      from: { ...place, e: 1 },
      to: null,
      home: place,
      at: place,
      dying: false,
      near: null,
      far: null,
      run: 0,
      gap: 0,
      delay: 0,
      dur: 1,
      k: 1,
    };
  }

  /** Measures once how far each text sits below its own line box. */
  private seat(list: Glyph[]) {
    const words = list.filter((g) => g.key !== "caret");
    const tops = words.map((g) => {
      range.selectNodeContents(g.el);
      return range.getBoundingClientRect().top;
    });
    const top = this.wet.getBoundingClientRect().top - this.wet.offsetTop;
    words.forEach((g, i) => (g.off = tops[i] - top));
  }

  go(state: State, { origin, instant, pace = 1, kind }: Move = {}) {
    if (this.state === state && kind !== "morph") return;
    kind ??= state === "said" ? "spread" : "gather";
    const spots = state === "said" ? this.saidSpots() : this.writtenSpots();
    if (instant || still.matches) {
      this.end();
      if (state === "written") return;
      this.begin();
      this.state = state;
      for (const g of this.glyphs) g.el.remove();
      this.glyphs = spots.map((spot) => this.spawn(spot));
      this.seat(this.glyphs);
      for (const g of this.glyphs) this.paint(g);
      if (!still.matches) this.hum();
      return;
    }
    this.state = state;
    this.begin();

    // Words in both versions move, unless their line is too far away.
    const targets = new Map(
      spots.filter((g) => g.key !== null).map((g) => [g.key, g]),
    );
    const live = new Map<Key, Glyph>();
    const reach = this.display ? 1.15 : 0.55;
    const sameRow = (a: Place, b: Place) =>
      Math.abs(a.y - b.y) < this.base * 0.4;
    const old = this.glyphs.sort((a, b) =>
      sameRow(a, b) ? a.x - b.x : a.y - b.y,
    );
    for (const g of old) {
      g.from = { x: g.x, y: g.y, s: g.s, e: g.e };
      g.near = g.far = null;
      const target =
        g.key !== null && !live.has(g.key) ? targets.get(g.key) : undefined;
      if (
        target &&
        (g.key === "caret" || Math.abs(target.y - g.y) < target.h * reach)
      ) {
        g.to = target;
        g.dying = false;
        if (g.text !== target.text) {
          // The same word, no longer first in its sentence.
          g.el.textContent = g.text = target.text;
          g.w = target.w / target.s;
        }
        g.e = 1;
        live.set(g.key, g);
      } else {
        // A word still growing keeps the place it was growing to.
        if (g.to || g.e >= 1 || g.key !== null)
          g.home = { x: g.x, y: g.y, s: g.s };
        g.to = null;
        g.dying = true;
      }
    }

    // Removed words grow out of the word beside them, and go back into it.
    const link = (list: Glyph[], free: (g: Glyph) => boolean) => {
      for (const forward of [true, false]) {
        let last: Glyph | null = null;
        let n = 0;
        for (const g of forward ? list : [...list].reverse()) {
          if (g.key === "caret") continue;
          if (!free(g)) {
            last = g;
            n = 0;
            continue;
          }
          const beside: Glyph | null =
            last && sameRow(last.at, g.at) ? last : null;
          if (forward) {
            g.run = n++;
            if (beside) g.near = beside;
          } else if (!g.near && beside) g.far = beside;
        }
      }
    };
    for (const g of old) g.at = g.from;
    link(old, (g) => g.dying);
    const leaving = this.pack(old.filter((g) => g.dying));

    const fresh: Glyph[] = [];
    const order = spots.map((spot) => {
      const moved = spot.key !== null && live.get(spot.key);
      if (moved) return moved;
      const g = this.spawn(spot);
      g.e = g.from.e = 0;
      fresh.push(g);
      return g;
    });
    if (fresh.length) this.seat(fresh);
    for (const g of order) g.at = g.to ?? g.home;
    link(order, (g) => !g.to);
    this.glyphs = [...old, ...fresh];
    this.packs = [
      ...leaving,
      ...this.pack(order.filter((g) => !g.to && g.key !== "caret")),
    ];

    const box = this.el.getBoundingClientRect();
    const o = origin ?? { x: box.left, y: box.top };
    const speed = Math.max(innerWidth, 700) / 620;
    // Ink spreads from the caret.
    const far = (p: Place) =>
      Math.min(
        420,
        Math.hypot(p.x + box.left - o.x, (p.y + box.top - o.y) * 1.15) / speed,
      );
    // A line moves as one, so that its words never run into each other.
    const wave = (g: Glyph) =>
      Math.min(
        110,
        Math.abs(g.from.y + box.top + (this.base * g.from.s) / 2 - o.y) * 0.22,
      );
    const timing = (g: Glyph): [number, number] => {
      if (!this.inky) {
        // Small text: make room, then appear; never two copies at once.
        if (g.to) return kind === "spread" ? [50, 200] : [60, 220];
        if (g.dying) return [0, 45];
        return kind === "spread"
          ? [190 + Math.min(g.run, 12) * 6, 130]
          : [250, 110];
      }
      if (kind === "gather") {
        if (g.to) return [0, 460];
        return g.dying ? [0, this.display ? 270 : 210] : [185, 290];
      }
      if (kind === "morph") {
        if (g.dying) return [0, 230];
        return g.to ? [50, 480] : [110 + Math.min(g.run, 12) * 12, 420];
      }
      if (g.to) return [wave(g), 540];
      if (g.dying) return [wave(g), 200];
      const letters = Math.min(g.run, 14) * (g.han ? 20 : 13);
      return [far(g.home) * 0.34 + 20 + letters, 560];
    };
    let move = 0;
    for (const g of this.glyphs) {
      const [delay, dur] = timing(g);
      g.delay = delay * pace;
      g.dur = dur * pace;
      move = Math.max(move, g.delay + g.dur);
    }
    this.kind = kind;
    this.pace = pace;
    this.start = performance.now();
    this.wetEnd = this.inky ? move + (kind === "spread" ? -60 : 70) * pace : 0;
    this.finish = Math.max(
      move,
      this.wetEnd + (this.inky && kind !== "gather" ? 140 * pace : 0),
    );
    this.moving = true;
    this.draw(this.start);
    run(this);
  }

  private pack(list: Glyph[]) {
    const packs: Pack[] = [];
    let last: Pack | undefined;
    for (const g of list) {
      const side =
        g.near && !g.near.dying ? g.near : g.far && !g.far.dying ? g.far : null;
      const before = !side || side === g.near;
      const end = last?.list.at(-1);
      if (
        last &&
        end &&
        last.side === side &&
        last.before === before &&
        Math.abs(end.home.y - g.home.y) < this.base * 0.4
      )
        last.list.push(g);
      else packs.push((last = { side, before, list: [g] }));
    }
    for (const { side, before, list: row } of packs) {
      let x = !side
        ? row[0].home.x
        : before
          ? side.at.x + side.w * side.at.s
          : side.at.x;
      if (!before) row.reverse();
      for (const g of row) {
        const end = g.home.x + g.w * g.home.s;
        g.gap = before ? g.home.x - x : x - end;
        x = before ? end : g.home.x;
      }
    }
    return packs;
  }

  draw(now: number) {
    if (!this.stage) {
      active.delete(this);
      return;
    }
    if (!this.moving) {
      this.voice(now);
      return;
    }
    const t = now - this.start;
    const spread = this.kind === "spread";
    if (this.inky) this.ink(t);
    for (const g of this.glyphs) {
      if (!g.to) continue;
      const p = clamp((t - g.delay) / g.dur);
      const e = this.kind === "gather" ? gather(p) : settle(p);
      g.x = lerp(g.from.x, g.to.x, e);
      g.y = lerp(g.from.y, g.to.y, e);
      g.s = lerp(g.from.s, g.to.s, e);
      this.paint(g);
    }
    // Ink turns gray only once dry, and is wet (black) again to go back in.
    const dry = spread
      ? clamp((t - this.wetEnd + 200 * this.pace) / (340 * this.pace))
      : 1 - clamp(t / 70);
    for (const { side, before, list } of this.packs) {
      let x = !side
        ? list[0].home.x
        : before
          ? side.x + side.w * side.s
          : side.x;
      list.forEach((g, i) => {
        const p = clamp((t - g.delay) / g.dur);
        g.e = g.dying
          ? g.from.e * (1 - p ** 1.7)
          : lerp(g.from.e, 1, spread && this.inky ? spring(p) : settle(p));
        const e = g.e;
        if (!this.inky) {
          Object.assign(g, g.home);
          g.el.style.opacity = clamp(e).toFixed(2);
          this.paint(g);
          return;
        }
        // Out of its neighbour's edge, or the line's start. While small it
        // stays inside the neighbour, so that their ink joins.
        const size = side ? side.s : g.home.s;
        if (!i && side)
          x -= (before ? 0.16 : -0.42) * this.base * side.s * (1 - clamp(e));
        g.s = size * Math.max(0.02, e);
        const w = g.w * g.s;
        const gap = g.gap * e * Math.abs(e);
        g.x = before ? x + gap : x - gap - w;
        x = before ? g.x + w : g.x;
        g.y = (side ? side.y : g.home.y) + this.base * 0.95 * (size - g.s);
        g.el.style.opacity = clamp(e * 7).toFixed(2);
        if (g.key === null)
          g.el.style.color =
            dry >= 1
              ? ""
              : `color-mix(in srgb, var(--filler) ${(dry * 100).toFixed(0)}%, var(--ink))`;
        this.paint(g);
      });
    }
    if (t < this.finish) return;
    this.moving = false;
    if (this.state === "written") {
      this.end();
      return;
    }
    this.wet.style.filter = "";
    for (const g of this.glyphs) if (g.dying) g.el.remove();
    this.glyphs = this.glyphs.filter((g) => !g.dying);
    this.hum();
  }

  private paint(g: Glyph) {
    const x = g.x.toFixed(2);
    if (g.key !== "caret") {
      const y = (g.y - g.off * g.s).toFixed(2);
      g.el.style.transform = `translate(${x}px,${y}px) scale(${g.s.toFixed(4)})`;
      return;
    }
    const h = this.caretHeight;
    const y = (g.y - ((g.k - 1) * h * g.s) / 2).toFixed(2);
    g.el.style.width = `${g.w}px`;
    g.el.style.height = `${h}px`;
    g.el.style.transform = `translate(${x}px,${y}px) scale(${g.s.toFixed(4)},${(g.s * g.k).toFixed(4)})`;
  }

  /**
   * As much contrast as blur, so an edge is always about one pixel wide. The
   * blur starts and ends at nothing, so neither end jumps.
   */
  private ink(t: number) {
    const fall = (this.kind === "gather" ? 230 : 280) * this.pace;
    const b = this.base;
    const size =
      Math.min(clamp(t / 90), clamp((this.wetEnd - t) / fall)) *
      (this.han
        ? Math.min(b * 0.026, 0.5 + b * 0.0155)
        : Math.min(b * 0.04, 1 + b * 0.0205));
    if (size < 0.12) {
      this.wet.style.filter = "";
      return;
    }
    const K = Math.max(1, size * 2.3 * devicePixelRatio);
    const [paper, ink] = this.tone;
    const light = paper > ink;
    const up = clamp((K - 1) / 3);
    // Han strokes are thin: a lower threshold keeps them.
    const mid = 0.5 / lerp(paper, ink, this.han ? 0.44 : 0.48);
    const lift = light ? Math.max(mid, 0.5 + 0.5 / K) : lerp(1, mid, up);
    const L = lerp(1, lift, light ? 1 : up);
    const hit = (value: number) => clamp((clamp(value * L) - 0.5) * K + 0.5);
    // Paper and ink keep their own tones after the contrast.
    const m = (paper - ink) / (hit(paper) - hit(ink));
    // White a hair brighter: Safari rounds it down to 254 on the way.
    const B = (2 * (ink - m * hit(ink)) + m) * (light ? 1.005 : 1);
    this.wet.style.filter = `blur(${size.toFixed(2)}px) brightness(${L.toFixed(4)}) contrast(${K.toFixed(3)}) contrast(${((m / B) * (light ? 1.005 : 1)).toFixed(4)}) brightness(${B.toFixed(4)})`;
  }

  /** While held, the caret follows a made-up voice. */
  private hum() {
    this.caret = this.glyphs.find((g) => g.key === "caret");
    if (this.caret) run(this);
    else active.delete(this);
  }
  private voice(now: number) {
    if (!this.caret) return;
    const t = now / 1000;
    const level =
      0.55 * Math.sin(t * 11.3) +
      0.35 * Math.sin(t * 4.1 + 1.3) +
      0.2 * Math.sin(t * 19.7);
    this.caret.k = lerp(this.caret.k, 0.86 + Math.max(0, level) * 0.42, 0.35);
    this.paint(this.caret);
  }

  end() {
    active.delete(this);
    this.stage?.remove();
    this.stage = null;
    this.glyphs = [];
    this.moving = false;
    this.state = "written";
    this.el.classList.remove("is-staged");
  }

  /** Another sentence: words in both slide over, the others go or grow. */
  morph(html: string) {
    const words = () =>
      this.writtenSpots()
        .filter((g) => g.key !== "caret")
        .map((g) => g.text);
    const old = words();
    this.begin();
    this.written.innerHTML = html;
    this.han = HAN.test(this.written.textContent!);
    this.spots = {};
    const map = new Map(match(old, words()).map((from, to) => [from, to]));
    for (const g of this.glyphs)
      if (typeof g.key === "number")
        // Punctuation never stays: a full stop would cross the line alone.
        g.key = /^\p{P}$/u.test(g.text) ? null : (map.get(g.key) ?? null);
    this.go("written", { kind: "morph" });
  }

  /** Written from nothing. */
  grow() {
    if (still.matches) return;
    this.begin();
    for (const g of this.glyphs) g.el.remove();
    this.glyphs = [];
    this.go("written", { kind: "morph" });
  }
}

// ---- The page ----

const hold = document.querySelector<HTMLElement>(".hold")!;
const blocks = all("[data-said]").map(blockOf);
type By = "" | "auto" | "pointer" | "button" | "keys" | "click";
let held: By = "";

const inView = (el: Element) => {
  const r = el.getBoundingClientRect();
  return r.width > 0 && r.bottom > 0 && r.top < innerHeight;
};
const near = new Set<Block>();
const watch = new IntersectionObserver(
  (entries) => {
    for (const { target, isIntersecting } of entries) {
      const block = blockOf(target as HTMLElement);
      if (isIntersecting) {
        near.add(block);
        // Scrolled while held: ready before it comes into view.
        if (held) block.go("said", { instant: true });
      } else {
        near.delete(block);
        if (!held && !block.busy && block.state === "said") block.end();
      }
    }
  },
  { rootMargin: "25% 0px" },
);
for (const block of blocks) watch.observe(block.el);

/** Lays the spoken lines out in idle time, so that a press never waits. */
function prepare() {
  const idle: (work: (deadline?: IdleDeadline) => void) => void =
    "requestIdleCallback" in window
      ? (work) => requestIdleCallback(work)
      : (work) => setTimeout(work, 60);
  let i = 0;
  const work = (deadline?: IdleDeadline) => {
    do blocks[i++]?.saidSpots();
    while (i < blocks.length && (deadline?.timeRemaining() ?? 0) > 4);
    if (i < blocks.length) idle(work);
  };
  idle(work);
}

function press(by: By) {
  if (held) {
    if (by !== "auto") held = by;
    return;
  }
  held = by;
  const caret = all(".written .caret").find(inView) ?? hold;
  const r = caret.getBoundingClientRect();
  const origin = { x: r.left + r.width / 2, y: r.top + r.height / 2 };
  const list = blocks
    .filter((block) => !block.busy)
    .map((block) => ({ block, seen: inView(block.el) }))
    .filter(({ block, seen }) => seen || near.has(block));
  for (const { block, seen } of list)
    block.go("said", {
      origin,
      instant: !seen,
      pace: by === "auto" ? 0.72 : 1,
    });
  root.classList.add("is-said");
  hold.setAttribute("aria-pressed", "true");
}
function release() {
  if (!held) return;
  const pace = held === "auto" ? 0.9 : 1;
  held = "";
  for (const block of blocks)
    if (block.state === "said" && !block.busy)
      block.go("written", { instant: !inView(block.el), pace });
  root.classList.remove("is-said");
  root.classList.add("was-said");
  hold.setAttribute("aria-pressed", "false");
}

// Shows itself once, only when the page loaded fast enough that the headline
// is clean again within two seconds. A visitor's first move takes over.
let demo = 0;
const stop = () => clearTimeout(demo);
if (
  !still.matches &&
  !document.hidden &&
  scrollY < innerHeight * 0.4 &&
  new URLSearchParams(location.search).get("play") !== "none"
)
  demo = window.setTimeout(
    () => {
      if (performance.now() > 1000) return;
      press("auto");
      demo = window.setTimeout(() => {
        if (held === "auto") release();
      }, 1000);
    },
    Math.max(40, 380 - performance.now()),
  );

// The real ⌃⌥, while the pointer is over the page or the key has focus. A
// third key lets go, so VoiceOver's ⌃⌥ commands never set it off.
const down = new Set<string>();
let arm = 0;
addEventListener("keydown", (event) => {
  if (event.repeat) return;
  down.add(event.key);
  clearTimeout(arm);
  if ([...down].some((key) => key !== "Control" && key !== "Alt")) {
    if (held === "keys") release();
    return;
  }
  if (
    event.ctrlKey &&
    event.altKey &&
    !event.metaKey &&
    !event.shiftKey &&
    (root.matches(":hover") || document.activeElement === hold)
  )
    arm = window.setTimeout(() => {
      stop();
      press("keys");
    }, 90);
});
const letGo = () => {
  down.clear();
  clearTimeout(arm);
};
addEventListener("keyup", (event) => {
  down.delete(event.key);
  if (event.key !== "Control" && event.key !== "Alt") return;
  letGo();
  if (held === "keys") release();
});
addEventListener("blur", () => {
  letGo();
  if (held !== "auto") release();
});
document.addEventListener("visibilitychange", () => {
  if (!document.hidden) return;
  stop();
  release();
});

// The key on the page: pointer, touch, Space or Return.
let touched = -Infinity;
const mark = () => (touched = performance.now());
hold.addEventListener("pointerdown", (event) => {
  if (event.button) return;
  event.preventDefault();
  mark();
  hold.setPointerCapture(event.pointerId);
  stop();
  press("pointer");
});
for (const name of ["pointerup", "pointercancel", "lostpointercapture"])
  hold.addEventListener(name, () => {
    if (held !== "pointer") return;
    mark();
    release();
  });
hold.addEventListener("contextmenu", (event) => event.preventDefault());
const presses = (event: KeyboardEvent) =>
  event.key === " " || event.key === "Enter";
hold.addEventListener("keydown", (event) => {
  if (!presses(event)) return;
  event.preventDefault();
  if (event.repeat) return;
  mark();
  stop();
  press("button");
});
hold.addEventListener("keyup", (event) => {
  if (!presses(event) || held !== "button") return;
  event.preventDefault();
  mark();
  release();
});
hold.addEventListener("blur", () => {
  if (held === "button") release();
});
// Assistive technology clicks without holding.
hold.addEventListener("click", () => {
  if (performance.now() - touched < 700) return;
  stop();
  press("click");
  setTimeout(() => {
    if (held === "click") release();
  }, 1400);
});

// Where each step runs: another choice, another sentence.
for (const group of all("[data-choice]"))
  group.addEventListener("change", (event) => {
    release();
    const block = blockOf(document.getElementById(group.dataset.choice!)!);
    block.end();
    block.morph((event.target as HTMLInputElement).dataset.text!);
  });

const wait = (ms: number) => new Promise((done) => setTimeout(done, ms));

// The agent's caret goes down the files on its own, writing each one.
for (const list of all("[data-agent]")) {
  if (still.matches) break;
  const rows = all("li", list);
  const walker = document.createElement("li");
  walker.className = "walker";
  walker.setAttribute("aria-hidden", "true");
  list.append(walker);
  list.classList.add("is-waiting");
  const walk = (cell: HTMLElement) => {
    const [a, b] = [list, cell].map((el) => el.getBoundingClientRect());
    const line = parseFloat(getComputedStyle(cell).lineHeight);
    walker.style.height = `${line * 0.72}px`;
    walker.style.transform = `translate(${b.left - a.left - 12}px,${b.top - a.top + line * 0.14}px)`;
  };
  const play = async () => {
    const cells = rows.map((row) =>
      row.querySelector<HTMLElement>("[data-said]")!,
    );
    walk(cells[0]);
    await wait(300);
    list.classList.add("is-running");
    for (const [i, cell] of cells.entries()) {
      walk(cell);
      await wait(330);
      rows[i].classList.add("is-done");
      if (!held) blockOf(cell).grow();
      await wait(260);
    }
    list.classList.remove("is-waiting", "is-running");
  };
  new IntersectionObserver(
    ([entry], observer) => {
      if (!entry.isIntersecting) return;
      observer.disconnect();
      void play();
    },
    { threshold: 0.35 },
  ).observe(list);
}

// One thought, three apps: as spoken on arrival, then each written its way.
for (const group of all("[data-arrive]")) {
  if (still.matches) break;
  const list = all("[data-said]", group).map(blockOf);
  for (const block of list) block.busy = true;
  new IntersectionObserver(
    ([entry], observer) => {
      if (!entry.isIntersecting) return;
      observer.disconnect();
      for (const block of list) block.go("said", { instant: true });
    },
    { rootMargin: "30% 0px" },
  ).observe(group);
  new IntersectionObserver(
    ([entry], observer) => {
      if (!entry.isIntersecting) return;
      observer.disconnect();
      list.forEach((block, i) =>
        setTimeout(
          () => {
            block.busy = false;
            if (!held && block.state === "said") block.go("written");
          },
          900 + i * 150,
        ),
      );
    },
    { rootMargin: "0px 0px -12% 0px", threshold: 0.35 },
  ).observe(group);
}

const finish = () => {
  stop();
  release();
  for (const block of blocks) if (!block.busy) block.end();
};
addEventListener("glyvox:theme", finish);

// The key's label steps aside once the first screen is behind.
const deep = () =>
  root.classList.toggle("is-down", scrollY > innerHeight * 0.6);
addEventListener("scroll", deep, { passive: true });
deep();

let width = innerWidth;
addEventListener("resize", () => {
  if (innerWidth === width) return;
  width = innerWidth;
  finish();
  for (const block of blocks) {
    const waiting = block.busy && block.state === "said";
    block.reset();
    if (waiting) block.go("said", { instant: true });
  }
  prepare();
});
prepare();

export {};
