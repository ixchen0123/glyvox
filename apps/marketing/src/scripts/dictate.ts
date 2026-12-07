// The hero's waveform card does what the app's first-run line says (kept for
// assistive technology). Hold ⌃⌥, or press and hold the waveform: the
// recording pill rises under the card and a live bar grows at the caret. Let go: the pill shows Refining, the bar
// settles at a height from the dictation's length (the app's 0.26 + 0.74 ×
// √share), the oldest bar slides out, and the caret lifts as it does in the
// app when a dictation lands (HomeHero's flare).
//
// Nothing is recorded: the level is a synthetic speech envelope. The card is
// decorative (aria-hidden visuals); a hidden line carries the instruction. Any
// third key cancels a keyboard hold, so VoiceOver's ⌃⌥ commands never add a
// bar. With reduced motion the live bar holds one level and nothing animates.
//
// The card also tells the story unasked: the first time it is on screen it
// plays one pretend dictation by itself, and the line under it shows the
// spoken words appear, fillers and all, then give way to the clean sentence
// that lands at the cursor, which stays. Only the visitor's own holds count
// as a demo in analytics. With reduced motion it never plays by itself and
// the clean sentence simply stays.

import { captureWebsiteEvent } from "./analytics";

type State = "idle" | "recording" | "refining";

const card = document.querySelector<HTMLElement>("[data-dictate]");
if (card) setup(card);

function setup(card: HTMLElement) {
  const wave = card.querySelector<HTMLElement>(".wave")!;
  const caret = wave.querySelector<HTMLElement>(".wave-caret")!;
  const label = card.querySelector<HTMLElement>("[data-hud-label]")!;
  const said = card.querySelector<HTMLElement>("[data-said]");
  const saidText = said?.querySelector<HTMLElement>(".hero-said-text");
  const clean = saidText?.textContent ?? "";
  // The spoken words, revealed one word at a time (CJK by the browser's own
  // word breaks), as live text arrives while someone speaks.
  const words = (() => {
    const spoken = said?.dataset.spoken ?? "";
    const lang = document.documentElement.lang || "en";
    // Punctuation joins the word before it rather than taking a step.
    const parts: { text: string; word: boolean }[] =
      "Segmenter" in Intl
        ? [
            ...new Intl.Segmenter(lang, { granularity: "word" }).segment(
              spoken,
            ),
          ].map((part) => ({ text: part.segment, word: !!part.isWordLike }))
        : spoken
            .split(/(?<=\s)/)
            .map((text) => ({ text, word: !!text.trim() }));
    const steps: string[] = [];
    let text = "";
    for (const part of parts) {
      if (part.word && text.trim()) steps.push(text.trimEnd());
      text += part.text;
    }
    if (text.trim()) steps.push(text);
    if (steps.length) steps[steps.length - 1] = spoken;
    return steps;
  })();
  const autoSeconds = 3.2; // the pretend dictation that plays by itself
  const wordSeconds = 0.22; // pace of the spoken words in a visitor's hold
  let auto = false;
  let played = false;
  let shown = -1;
  // The app's Refining state in the page's language (Hud.astro).
  const refining =
    card.querySelector<HTMLElement>("[data-hud]")?.dataset.refining ??
    "Refining";
  const meter = [...card.querySelectorAll<HTMLElement>(".hud-bars span")];
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  const longest = 6; // seconds that make a full-height bar
  let state: State = "idle";
  let live: HTMLElement | null = null;
  let leaving: HTMLElement | null = null;
  let started = 0;
  let frame = 0;
  let lastMeter = 0;
  let autoStop = 0;
  let visible = false;
  let autoTimer = 0;

  // The line under the card: the spoken words while recording and refining,
  // then the clean sentence.
  const showSaid = (state: "spoken" | "refining" | "done") => {
    if (!said || !saidText) return;
    said.dataset.saidState = state;
    if (state === "done") {
      saidText.textContent = clean;
      shown = -1;
    }
  };
  const revealWords = (count: number) => {
    if (!saidText || count === shown) return;
    shown = count;
    saidText.textContent =
      count > 0 ? words[Math.min(count, words.length) - 1] : "";
  };
  if (still.matches) showSaid("done");

  // Plays by itself once, after the hero's own entrance has settled, the
  // first time the card is on screen in a visible tab.
  const ready = () =>
    visible &&
    !played &&
    !still.matches &&
    !document.hidden &&
    state === "idle";
  const scheduleAuto = () => {
    clearTimeout(autoTimer);
    if (!ready()) return;
    autoTimer = window.setTimeout(() => {
      if (ready()) start(true);
    }, 1400);
  };
  document.addEventListener("visibilitychange", scheduleAuto);

  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    if (!visible) {
      clearTimeout(autoTimer);
      cancel();
    } else {
      scheduleAuto();
    }
  }).observe(card);

  // Syllable-like bursts inside slower phrases, between 0.15 and 1.
  const envelope = (t: number) => {
    const syllable = Math.max(
      0,
      0.5 * Math.sin(t * 11.3) +
        0.35 * Math.sin(t * 4.1 + 1.3) +
        0.15 * Math.sin(t * 23.7),
    );
    const phrase = 0.55 + 0.45 * Math.sin(t * 1.7);
    return Math.min(1, 0.15 + syllable * phrase * 1.15 + Math.random() * 0.06);
  };

  const format = (seconds: number) =>
    `${Math.floor(seconds / 60)}:${(seconds % 60).toFixed(1).padStart(4, "0")}`;

  const resetMeter = () => {
    for (const bar of meter) bar.style.setProperty("--level", "0.14");
  };

  function start(byItself = false) {
    if (state !== "idle") return;
    played = true;
    clearTimeout(autoTimer);
    auto = byItself;
    if (!byItself) {
      captureWebsiteEvent("demo_started", {
        demo: "waveform",
        placement: "hero",
      });
    }
    state = "recording";
    started = performance.now();
    lastMeter = 0;
    card.classList.add("is-recording");
    label.textContent = "0:00.0";
    resetMeter();
    revealWords(0);
    showSaid("spoken");

    live = document.createElement("span");
    live.className = "wave-bar is-live";
    live.style.setProperty("--h", "1");
    live.style.setProperty("--cap", "1.25");
    live.append(document.createElement("i"));
    wave.insertBefore(live, caret);
    // The oldest bar makes room for the new one.
    leaving = wave.querySelector<HTMLElement>(
      ".wave-bar:not(.is-live):not(.is-leaving)",
    );
    leaving?.classList.add("is-leaving");

    frame = requestAnimationFrame(tick);
    autoStop = window.setTimeout(stop, byItself ? autoSeconds * 1000 : 8000);
  }

  function tick(now: number) {
    if (state !== "recording" || !live) return;
    const seconds = (now - started) / 1000;
    const level = still.matches ? 0.6 : envelope(seconds);
    live.style.setProperty("--live", level.toFixed(3));
    // The pill's meter advances like the app's: newest sample on the right.
    if (now - lastMeter > 70) {
      lastMeter = now;
      for (let index = 0; index < meter.length - 1; index++) {
        meter[index].style.setProperty(
          "--level",
          meter[index + 1].style.getPropertyValue("--level") || "0.14",
        );
      }
      meter.at(-1)?.style.setProperty("--level", level.toFixed(3));
      label.textContent = format(seconds);
      revealWords(
        auto
          ? Math.ceil((seconds / (autoSeconds * 0.85)) * words.length)
          : Math.ceil(seconds / wordSeconds),
      );
    }
    frame = requestAnimationFrame(tick);
  }

  function stop() {
    if (state !== "recording" || !live) return;
    const seconds = (performance.now() - started) / 1000;
    if (seconds < 0.3) return cancel();
    clearTimeout(autoStop);
    cancelAnimationFrame(frame);
    state = "refining";
    card.classList.replace("is-recording", "is-refining");
    label.textContent = refining;
    revealWords(words.length);
    showSaid("refining");

    const settled = live;
    const gone = leaving;
    const height = 0.26 + 0.74 * Math.sqrt(Math.min(1, seconds / longest));
    window.setTimeout(
      () => {
        settled.classList.add("is-settling");
        settled.classList.remove("is-live");
        settled.style.setProperty("--h", height.toFixed(3));
        settled.style.setProperty("--cap", (40 / (32 * height)).toFixed(3));
        settled.style.removeProperty("--live");
        settled.dataset.bar = "";
        window.setTimeout(() => settled.classList.remove("is-settling"), 520);
        gone?.remove();
        caret.classList.remove("is-flare");
        void caret.offsetWidth;
        caret.classList.add("is-flare");
        card.classList.remove("is-refining");
        live = null;
        leaving = null;
        state = "idle";
        resetMeter();
        showSaid("done");
      },
      still.matches ? 0 : 650,
    );
  }

  function cancel() {
    if (state !== "recording") return;
    clearTimeout(autoStop);
    cancelAnimationFrame(frame);
    live?.remove();
    leaving?.classList.remove("is-leaving");
    live = null;
    leaving = null;
    card.classList.remove("is-recording");
    state = "idle";
    resetMeter();
    showSaid("done");
  }

  // Keyboard: ⌃⌥ alone, while the card is on screen and the visitor is at
  // it (the pointer over it or focus inside), so VoiceOver's ⌃⌥ commands
  // elsewhere on the page never start a pretend dictation.
  const engaged = () =>
    card.matches(":hover") || card.contains(document.activeElement);
  const held = new Set<string>();
  const shortcutOnly = () =>
    [...held].every((key) => key === "Control" || key === "Alt");
  window.addEventListener("keydown", (event) => {
    held.add(event.key);
    if (state === "recording" && !shortcutOnly()) return cancel();
    if (
      event.ctrlKey &&
      event.altKey &&
      !event.metaKey &&
      !event.shiftKey &&
      shortcutOnly() &&
      visible &&
      engaged()
    ) {
      start();
    }
  });
  window.addEventListener("keyup", (event) => {
    held.delete(event.key);
    if (event.key === "Control" || event.key === "Alt") stop();
  });
  window.addEventListener("blur", () => {
    held.clear();
    cancel();
  });

  // Pointer: press and hold the waveform.
  for (const target of [wave]) {
    target.addEventListener("pointerdown", (event) => {
      if (event.button !== 0) return;
      // Keep receiving the release even if the pointer leaves the target.
      try {
        target.setPointerCapture(event.pointerId);
      } catch {
        // Synthetic pointers cannot be captured; the release still arrives.
      }
      start();
    });
    target.addEventListener("pointerup", stop);
    // A touch that turns into a scroll is not a dictation.
    target.addEventListener("pointercancel", cancel);
  }
}

export {};
