---
name: Glyvox website
description: A manuscript with line drawings. Ink on paper, one blue caret, no material effects.
colors:
  paper: "#ffffff"
  ink: "#0b0b0c"
  muted: "#5d5d5f"
  filler: "#767678"
  line: "#dededf"
  line-strong: "#c5c5c7"
  edge: "#868688"
  track: "#ececee"
  thumb: "#ffffff"
  caret: "#007aff"
  dark-paper: "#0e0e0f"
  dark-ink: "#f4f4f5"
  dark-muted: "#a3a3a5"
  dark-filler: "#8c8c8e"
  dark-line: "#2c2c2e"
  dark-line-strong: "#49494b"
  dark-edge: "#6a6a6c"
  dark-track: "#1f1f21"
  dark-thumb: "#3b3b3d"
  dark-caret: "#0a84ff"
rounded:
  card: "18px"
  control: "8px"
  thumb: "6px"
---

# Design System: Glyvox website

## Overview

The site is a manuscript (AD-230): large ink type on clean paper, hairlines,
white space and one blue caret. What Glyvox does is shown, not described
(AD-434): a voice drawn as bars becomes text in the window it lands in, and
holding the key turns every line into how it was spoken. A section is a title,
one picture and at most one sentence. Every other page follows the same idea
(AD-436): a step, a choice or a comparison is seen first, and the words add only
what the picture can't say.

- **Flat.** Solid colours only. No shadow, gradient, glow, bevel, blur, texture
  or 3D anywhere, except the ink filter while letters move (Motion).
- **One hue.** Blue belongs to the caret: at the end of the promise and the
  three letters, and on the current page, section or release.
  Never text, fills, links or focus rings. `scripts/check-neutral.mjs` fails on
  any other hue.
- **The app's Flat style is its sibling.** The same corners, segmented choice
  and system face, so the Settings window looks at home on the page.

`src/styles/global.css` holds the tokens and shared parts and is the only
source for their values; `home.css`, `guides.css`, `changelog.css`,
`feedback.css` and `languages.css` hold one area each, `pictures.css` the
drawings every page shares and `figures.css` those of the guides, Support, the
changelog and Feedback. `/design/` shows every
part on one unlinked page.

## Colors

| Token           | Light     | Dark      | Use                                  |
| --------------- | --------- | --------- | ------------------------------------ |
| `--paper`       | `#ffffff` | `#0e0e0f` | The page, cards, menus, the header   |
| `--ink`         | `#0b0b0c` | `#f4f4f5` | Text, the primary key, focus rings   |
| `--muted`       | `#5d5d5f` | `#a3a3a5` | Secondary text, labels               |
| `--filler`      | `#767678` | `#8c8c8e` | Words cleanup removes, placeholders  |
| `--line`        | `#dededf` | `#2c2c2e` | Hairlines, card edges                |
| `--line-strong` | `#c5c5c7` | `#49494b` | Menus, tags, table heads, the window |
| `--edge`        | `#868688` | `#6a6a6c` | Edges of keys and fields             |
| `--track`       | `#ececee` | `#1f1f21` | Segmented tracks, code, hovered rows |
| `--accent`      | `#007aff` | `#0a84ff` | The caret                            |

All text meets 4.5:1. `--edge` meets 3:1 on paper and on a track, because it is
what shows where to press or type; lines that only divide stay light. The page
follows the system appearance until the visitor uses the light/dark key in the
header; the choice stays in the browser and is applied before the first paint.

## Typography

DM Sans with its optical sizes, with the system's Chinese and
Japanese faces. Sizes and spacing are set per script through `lang`, so a
quoted language sets itself: Latin titles are tight (`-0.02em`, line height
`0.98`), Chinese and Japanese ones a little smaller and looser. Weights are 600
for titles and keys, 500 for `.big`, 400 for everything else.

| Class or token                      | Latin size                      | Use                                   |
| ----------------------------------- | ------------------------------- | ------------------------------------- |
| `.display`                          | 72 to 340 px; smaller on phones | The promise, homepage only            |
| `.page-title`, `.is-long`           | 44 to 162, 38 to 116            | A subpage's one `h1`                  |
| `.title`                            | 40 to 104                       | Homepage section titles               |
| `h2`                                | 28 to 42                        | Sections of a text page               |
| `.big`                              | 24 to 40                        | A line that shows rather than tells   |
| `.lead`                             | 20 (17 on phones)               | One sentence under a title            |
| `--step-1`, `--step-0`, `--step--1` | 17, 15, 14                      | Body; labels and controls; fine print |

14 px is the floor outside key caps. No small heading sits above a title.

`.display` is as large as its longest line and the window's height allow, per
language, so the promise breaks only where `|` says. On phones 700 px high or
less it gives way to the download, the source link and the requirements.

Every Chinese and Japanese heading, and the line under it, breaks between words:
homepage titles carry `<wbr>`, all others go through `components/Phrases.astro`
(`src/lib/phrases.ts`, which also handles the `h3` and questions in guide bodies
and the homepage's `.lede` and `.lead`). Numbers follow the page's language: Spanish
pages take measured values through `src/locales/es/numbers.ts`.

## Layout

- `--pad` is the one side margin; content stops at 1760 px. Everything starts
  on it or on the second column.
- The label column (`--side`, 200 px, 130 at 1000 px and below) plus `--gap`
  carries through rows, guides, the changelog and the footer, so labels line up
  from page to page. Below 700 px labels stand above their content.
- Two breakpoints only: 1000 and 700 px. Nothing scrolls sideways at 320 px.
- Reading text keeps to 40rem. Sections are `--section` apart (96 to 150 px with
  the window's height, 84 on phones), and a homepage section's content starts
  48 px under its title or lead (32 on phones), so that a title and what it is
  about share a screen.
- Rows (`.rows`) between hairlines are the default for anything listed. A card
  (`Surface`) is for something that is one object, such as a transcript, and a
  drawn window (`pictures/Window.astro`) for a sample inside an app. Never a card
  inside a card.
- Radii: cards and menus 18, controls 8, the thumb inside a track 6. A row in a
  menu is 8 inside 10 px of padding, so corners stay concentric.

## Components

- **Wordmark (`ui/Brand.astro`)** draws `src/assets/wordmark.svg`, the mark and
  the lettering as one SVG, in the header (38 px) and the footer.
  Every stroke is equally wide with round ends. The g's bowl is the same circle
  as the o, on the same line, and y and v share their top. The bars stand apart
  from the letters. Replace that one file to change it on every page:
  `currentColor` for the ink, no other colour, cropped to the ink and at most
  144 px wide (120 on phones), which sets the height in `global.css`. The social
  cards and the README banner draw the same letters without the bars.
- **Keys (`ui/Button.astro`)**: `primary` is solid ink, one per screen, and only
  for the download or a form's send; `secondary` has a hairline edge; `quiet` is
  an underlined link. 40 px tall, 52 for `lg`; icon keys have a 44 px target and
  no edge. Hover darkens the edge, pressing fills with `--track`.
- **Header** is solid paper and stays in place: the wordmark, Guides, Support,
  Changelog, Get Glyvox, then language and light/dark. The current page's link
  ends in the caret, which slides to the new link between pages (a view
  transition). On phones everything but light/dark folds into a full sheet
  under the header, a native `popover` that works without JavaScript.
- **Language menu (`LanguageMenu.astro`)**: a native `popover`, one row per
  language in its own name, leading to this page in that language.
- **Segmented choice (`.segmented`)**: radio inputs on a `--track`, a hairline
  thumb that slides (`segmented.ts`), complete without JavaScript.
- **Questions (`ui/Disclosure.astro`)**: native `details` between hairlines; the
  plus lies down into a minus. A link to one opens it (`site.ts`).
- **Text pages** open with the title alone. `GuideToc` ("On this page") stands in
  the label column and the caret marks the section being read. Steps, choices
  and guide lists are rows; lists use a short stroke; commands sit on `--track`
  and scroll on their own. A table too wide for its space becomes one block of
  labelled lines per row, never a sideways scroll.
- **Guide steps**: the picture of the place on the left, the number, title and
  what the picture can't say on the right; on phones the picture stands above.
  Never repeat in words the path or control the picture shows.
- **Guide hub**: guides by what the reader wants to do
  (`src/data/guide-groups.ts`), each its drawing, title and one line, the whole
  block its link. Under a guide, the others are rows (`GuideLinks.astro`). The
  guide opens with the same drawing.
- **Support** opens with the way a dictation goes, keys to text, and the
  questions that begin at each place (`src/data/support-map.ts`).
- **Changelog**: one row per version, with version, date and the caret in the
  label column. Feature releases have a large title; patches show none (it stays
  for screen readers). A feature release shows its main point with a guide's own
  picture (`figures/ReleasePicture.astro`), or none when its title says it. Every
  change is a row that opens its details, open from the start in the newest
  release. The Versions menu is a native `popover`. Never add a second list of
  versions.
- **Feedback form**: hairline fields 44 px tall with a label above and an
  optional hint, no card around the form. The outcome replaces it (`:target`
  without JavaScript). A picture over each of the page's two ways shows who reads
  the message: one person, or everyone.

## The homepage

One gesture, seven sections: the promise, one thought written three ways, mixed
languages and names, where each step runs, AI agents, recordings, Get Glyvox
with the real Settings window, then questions. The download, the source link
and the requirements are in the first screen at every size. On a Mac, pressing
the download puts the next step in the requirements' place, which always holds
the taller of the two lines, so nothing moves. Nothing is said
twice, in words or in a picture and words: the questions answer only what the sections above leave open, and no two
samples share a sentence. A word of the app's own (profile, refinement) is
explained in the line where it first appears.

`Said.astro` takes a line as `[written, spoken]`; `{…}` marks words cleanup
removes and `|` a line break. **The written line is always the page's real
text**: search engines, screen readers, copying and pages without JavaScript or
with Reduce Motion never meet the spoken one. Without its `{…}` the spoken line
must read as the written one, and a word appears in both spellings only where
recognition really hears it wrong ("cooper tino").

The key (⌃⌥, the app's own shortcut) starts the line at the foot of the first
screen: the key, a voice, the sentence it becomes. Once the page scrolls it shrinks into the empty margin beside the content, so it
never covers text; at 1000 px and below, where the margin is too narrow, it is a
bar across the bottom that leaves with the last sample, before Get Glyvox.
Holding it, on the keyboard or the screen, shows the spoken page; a third key,
scrolling away or changing the appearance lets go. Assistive technology gets one
named button whose name says that only the look changes. Three profiles, two
languages in one sentence, an agent's four files and a transcript are examples
written by us, not measurements.

Get Glyvox says only what a visitor needs before pressing: the open disk image,
the download, Notarized by Apple and a link to installing. What setup asks for is
three small pictures with one line each: the size of the speech model, the two
permissions as switches that are on, refinement as a switch that is off.

## Motion

`src/scripts/hero-motion.ts` runs all of it, loaded after the page is readable
and kept under 15 KB (`size-budget.json`).

- **Words keep their identity.** A copy of the line, hidden from assistive
  technology, lies over it: words that stay travel to their place, filler grows
  out of its neighbour and sinks back into it, and the caret follows the last
  word. The line's box never changes, so nothing below moves.
- **Ink.** While they move, that copy is blurred and its contrast raised again,
  so edges round off and neighbouring letters flow together. This roundness is
  the site's signature: never trade it for speed. Use CSS `blur()`,
  `contrast()` and `brightness()` only; Safari draws SVG filters on the CPU.
  Never put `will-change: filter` on that copy: Safari then drops its paper, and
  the line turns black with jagged edges. The
  paper and ink come from `:root`, and the filtered paper must match the page
  exactly in both appearances.
- The promise plays once by itself as the page opens, never when loading took
  over a second. The three profiles and the agent's files come into view as
  they were spoken and are then written, the files one by one behind the
  agent's caret; nothing on screen is ever blank while it waits. Everything
  else waits for the visitor.
- Small changes use `--ease-select`, the app's selection curve, for 160 to
  360 ms. Nothing follows the pointer, loops, parallaxes or fades in on scroll.
- Reduce Motion never moves anything: the button swaps the two texts, choices
  change at once. If the script cannot load, the page falls back to its
  no-JavaScript content.

Check a change to the ink in Safari's engine as well as Chrome, at desktop and
phone width, light and dark: frames over 25 ms, paper that differs from the
page, letters left behind after letting go.

## Languages

Five languages share one layout, so every part has to hold the longest one
(usually Spanish) and the tallest (Chinese, Japanese). `lang` on a quoted line
selects its face. Styles use logical properties, ready for a right-to-left
language; key caps, the wordmark and the app's window stay left to right.

## Pictures

- Drawings live in `src/components/pictures/` and are inline SVG or plain boxes
  in the page's own colours, so they follow light and dark: `Wave` (a voice),
  `Window`, `FileIcon`, `Install`, `GuidePicture`. Lines are 1.5 px, ends round.
  Ink is the subject, `--line-strong` the rest, and blue is still only the caret.
- `src/components/figures/` draws what the other pages explain, from those same
  parts: a place in the app or in macOS (`Setting`, `MenuPicture`, by name through
  `Figure` from `src/data/figures.ts`), where audio and text go (`Leaves`,
  `Choices`), what stops a paste (`Cases`, `Review`), where text lands
  (`Arrival`), a measurement (`Bars`) and products against facts (`Products`).
  A control carries the app's or macOS's own label in the page's language; gray
  lines stand for the rest. It is never a screenshot and shows no setting the
  words don't ask for.
- A choice between two tools draws where each one's words land (`Places`), then
  lists up to five cases for each; the full table waits in a disclosure. What
  other apps do better is drawn too (`Strength`). A limit's title says the limit
  itself, so the closed list can be read alone.
- `Bars` are horizontal, start at zero, use one ink and carry their values; the
  full table and its method stay on the page. `Products` restates cells of the
  sourced tables below it, so `src/data/comparison-marks.ts` and those tables
  change together, and an unchecked cell stays a question mark.
- A voice is always the same bars (`src/lib/wave.ts`), fixed by a seed. It is
  drawn, not measured; never call it a recording.
- A drawing shows a step, a place or a result. Never one that only fills space,
  and no icon beside a title. It is hidden from assistive technology when the
  words beside it say the same; otherwise it has a name.
- On phones where each step runs is drawn from top to bottom, the Mac above the
  cloud, so its shapes keep their proportions.
- The Settings window is a real render of the app in the page's language and
  appearance (`scripts/render-app-window.sh`, empty data, grayscale), cut by the
  section's end. Never a mock-up, never with personal data.
- Social cards: `public/social-card*.png` per language, 1200×630, from
  `scripts/render-social-card.swift`, which also draws the GitHub preview.
- The app icon and favicon come from `scripts/render-app-icon.swift` at the
  repository root and follow the app, not this page.

## Do and don't

- Do show it before you say it. Cut a line that changes no decision, restates a
  title or a picture, or describes the page.
- Do extend a shared part before writing a new one; `/design/` shows them.
- Do keep one primary key and one focal point in view.
- Don't add a shadow, gradient, badge, icon tile, small heading above a title,
  second accent or a card around plain text.
- Don't publish prices, measurements without their source, or claims to be the
  only or the first.
