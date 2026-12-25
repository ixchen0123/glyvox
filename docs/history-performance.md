# History scrolling

History keeps a lazy stack with stable record IDs. Record preparation runs once
per database page, off the main actor. Scrolling only tracks visible IDs and
updates the timeline. Collapsed transcripts use bounded native text layout.

## Investigation

The previous renderer was already lazy, but every timeline selection change
invalidated the page. Both columns rebuilt their grouping arrays, repeatedly
formatted dates and scanned all records to find the first visible entry. Each
card also laid out a hidden, unlimited transcript and fed measured heights back
into SwiftUI state. Saved-audio checks acquired a filesystem lock from row
construction.

Apple documents these as separate performance concerns:

- Cache collection transformations and use cheap, stable IDs with one row per
  element. [Demystify SwiftUI performance, WWDC23](https://developer.apple.com/videos/play/wwdc2023/10160/).
- Narrow observation dependencies and cache formatted values.
  [Optimize SwiftUI performance with Instruments, WWDC25](https://developer.apple.com/videos/play/wwdc2025/306/).
- Lazy stacks prefetch custom scrolling content. Changing row height after
  appearance discards that work and can disturb programmatic scrolling.
  [Dive into lazy stacks and scrolling, WWDC26](https://developer.apple.com/videos/play/wwdc2026/321/).
- Expensive bodies and excessive short updates both cause hitches. Move work
  out of rendering and isolate frequently changing state.
  [SwiftUI performance guidance](https://developer.apple.com/documentation/xcode/understanding-and-improving-swiftui-performance).

`List` and `NSTableView` were considered. Apple improved large macOS lists in
[SwiftUI for macOS 26](https://developer.apple.com/videos/play/wwdc2025/256/),
and AppKit supports [reusable table views](https://developer.apple.com/documentation/appkit/nstableviewdelegate/tableview(_:viewfor:row:)).
Neither container removes expensive application work. Keeping the existing
custom card layout avoids replacing its timeline navigation and native actions;
measurements below confirm that scrolling no longer scales with loaded records.

## Implementation

`HistorySnapshot` prepares day headings, timestamps, metadata, trimmed text,
audio availability and the ID index outside view rendering. Appending a database
page reuses previously prepared entries. Search is debounced and stale loads
cannot replace newer results. Day, locale and time-zone changes refresh labels.

Timeline position lives separately from page data. Visibility lookup examines
only reported visible IDs. Row expansion and transcript-version state survive
lazy view eviction.

Timeline visibility is removed when a lazy row disappears as well as when its
visibility callback changes. On macOS, a programmatic jump can evict a row without
delivering its final offscreen callback; keeping that ID exposes stale timestamps
to VoiceOver after returning to the top. The navigation fixture now asserts that
lower timestamps disappear from the accessibility data after a return to the top,
including when the first record was already active. A live accessibility check
also verifies the actual exposed children.

The compact timeline tracks visibility per rendered row. On macOS 27, its
aggregate target callback can become empty after a programmatic jump, exposing
the first timestamp to accessibility even though the visual timeline is correct.
The row callbacks keep the replacement accessibility tree current without scanning
all loaded records. Live verification must inspect `history.timeline.<id>` after
Scroll to Last Dictation and after returning to the first record; visual position
alone does not verify those accessibility children.

`HistoryTranscript` uses a selectable `NSTextField`. Collapsed text is limited
to 2,048 graphemes and six lines; a seven-line probe determines whether to offer
expansion. Copy and expansion retain the complete transcript. Width-dependent
measurements are cached and returned in the first SwiftUI size proposal, without
geometry-driven state updates. The text field explicitly clips drawing and native
selection to its measured bounds, keeping long paragraphs out of Show More and
the card's version picker and actions. A line limit alone does not establish that
drawing boundary. These use documented
[wrapping line limits](https://developer.apple.com/documentation/appkit/nstextfield/maximumnumberoflines)
and [native view sizing](https://developer.apple.com/documentation/swiftui/nsviewrepresentable/sizethatfits(_:nsview:context:)).

## Timeline following and card creation

Scrolling lagged again after the neumorphic card surfaces landed. A Time
Profiler trace of the scroll fixture and per-step attribution showed that the
remaining cost was not snapshot work but two kinds of steps:

- Each current-record change re-evaluated the whole timeline body and called
  `scrollTo(id:)` on its lazy stack. Moving the timeline at all is a second
  lazy scroll update; an arithmetic `scrollTo(y:)` was only slightly cheaper,
  and lazy stacks estimate unmaterialized rows, so fixed row heights cannot
  predict their offsets. Disabling this step alone halved the work per step.
- Each newly visible card created a native transcript field, a hidden probe
  field and a Show More button, measured twice, and rasterized its gradient face
  and edge strokes as separate CPU bitmaps.

The timeline now scrolls only when the highlighted row reaches its first or last
visible row, then places that row a quarter of the viewport from the edge it is
travelling toward, so the following records need no scroll. Selection lives in
per-row observable marks updated by a small follower view; a change invalidates
the old and new rows instead of the timeline body. `HistoryTranscript` measures
with one shared field, skips the seven-line probe when the text is shorter than
six lines, caches results by text, expansion and width across lazy-row
recreation, and creates Show More only when needed. `SoftRaisedSurface` renders
its face and edges in one `drawingGroup`, with cast shadows outside the group so
they are not clipped. Compositor captures of the live window and saved renders
match the previous surfaces except a one-pixel antialiasing ring at most 15/255
lighter.

With Full Keyboard Access enabled, SwiftUI adds a key-view proxy and a focus-ring
view for each button. Removing them from timeline and card buttons saved under
0.4 ms per step, so keyboard access is unchanged.

Interleaved runs of the committed and changed Debug builds, three each per
appearance, on the fixture below:

| Loaded entries | Build | Mean main-thread work per step | Steps over 16.7 ms (of 180) | p95 step |
| --- | --- | --- | --- | --- |
| 200 | Before | 5.65 ms | 45 | 27.5 ms |
| 200 | After | 2.93 ms | 12.5 | 17.5 ms |
| 2,000 | Before | 6.36 ms | 53 | 30.9 ms |
| 2,000 | After | 3.00 ms | 12 | 17.6 ms |

Mean work subtracts the fixed 1/120-second run-loop allowance from each step.
The fixture now also requires the current record to stay visible in the
timeline, and allows timeline offset changes for at most a quarter of the
current-record changes; restoring the per-record `scrollTo(id:)` fails it.

## Verification

Measured on macOS 27.0 with Xcode 27.0, in the Debug app, at 784 points wide.
The same 180 direct scroll-wheel steps ran in light and dark appearances with
isolated English, Chinese and emoji fixtures, including long transcripts.

| Loaded entries | Before p95 | After p95 | Grouping passes before / after | Card bodies before / after |
| --- | --- | --- | --- | --- |
| 200 | 55.8–60.3 ms | 30.9–33.4 ms | 360–364 / 0 | 1,039–1,041 / 59 |
| 2,000 | 84.3–89.6 ms | 32.9–33.4 ms | 364 / 0 | 1,030–1,045 / 58 |

These are end-to-end step timings including a 1/120-second run-loop allowance,
not display frame times or a Release-build FPS measurement. The reliable
regression checks assert zero grouping during scrolling and bounded row updates.
A separate sticky-header fix landed during this work, so timing differences are
comparative observations rather than an isolated microbenchmark.

Run the Debug executable with `GLYVOX_RENDER_HISTORY_COUNT=2000` and
`GLYVOX_RENDER_VERIFY_NAVIGATION=1`, followed by
`--e2e-local /tmp/glyvox-history-data --render-window history /tmp/glyvox-history-check`. Fixtures use temporary
databases. Checks cover pagination across day boundaries, search, deletion,
visible-ID lookup, multilingual text, six-line truncation, expansion and cache
invalidation, real native selection and expansion after view recreation.
Drawing-boundary checks cover initial display, expansion/collapse, transcript
version changes and native selection at three widths in both appearances. The
unclipped implementation fails this check because its visible drawing rectangle
extends beyond the text field into the surrounding controls.
The live window check covers both scroll columns, bottom-to-top synchronization
and pointer focus.

## Per-dictation history maintenance (AD-072)

Each delivered dictation used to run a full saved-audio reconciliation inside
the save's write transaction (fetching every asset and checking its file), and
the sidebar's word total decoded every transcript. Both now avoid scanning the
history: reconciliation runs at launch, hourly and after retention changes (see
`recording-storage.md`), and totals sum the stored `wordCount` column.

`HistoryMaintenanceBenchmarkTests` (opt-in with
`TEST_RUNNER_GLYVOX_BENCHMARK=1`, size via
`TEST_RUNNER_GLYVOX_BENCHMARK_HISTORY_COUNT`) measures the pipeline's own save
path with saved audio and the word total. Debug build, Apple silicon,
2026-10-22, medians of 15 runs:

| Rows | Save before | Save after | Word total before | Word total after |
|---|---|---|---|---|
| 2,015 | 203 ms | 1.8 ms | 47 ms | 0.24 ms |
| 10,015 | 1,342 ms | 1.7 ms | 232 ms | 2.6 ms |

The full reconciliation itself still takes about 0.1 ms per asset (209 ms at
2,000 assets, 1,096 ms at 10,000); it now runs off the dictation path.

## Counting older dictations for the time saved (AD-293)

Migration `v12-typed-characters` only adds two columns, and older rows are counted
in small batches after launch (`recording-storage.md`). The same benchmark class
measures this with 50,000 dictations of 160 Chinese characters that a version
before the migration left behind. Debug build, Apple silicon, 2026-12-24, one run:

| Step | Time |
|---|---|
| First open, with the migration | 46 ms |
| Later open | 0.5 ms |
| Counting every older row in the background | 3.1 s |
| Slowest of 15 saves made while it counted | 1.4 ms |

## Searching (AD-395)

Every search compares words through `TextSearch`: case, accents and full or half width
make no difference, and every other character stands for itself. `HistoryStore` registers
it with SQLite as `textMatches(text, query)` when it opens the database, so a search still
filters before it pages, and neither the schema nor a migration changes. SQLite's `LIKE`,
used before, ignores case only for English letters and treats `%` and `_` as wildcards.

The system's own comparison took 110 to 590 ms for 10,000 dictations of 1,000 characters,
where `LIKE` took 32 to 63 ms. `TextSearch` therefore scans the UTF-8 bytes itself wherever
each scalar is one letter, and asks the system only for text with combining marks, ß,
ligatures, joined emoji or similar.

A search that finds nothing reads every text and is the slowest case. Ten thousand
dictations, a standalone optimized program with an in-memory database, Apple silicon,
2026-12-25, the better of two runs:

| Text | 160 characters, before | 160 characters, after | 1,000 characters, before | 1,000 characters, after |
|---|---|---|---|---|
| English | 13 ms | 18 ms | 31 ms | 63 ms |
| Spanish | 13 ms | 21 ms | 34 ms | 76 ms |
| Chinese | 15 ms | 25 ms | 55 ms | 102 ms |
| Japanese | 15 ms | 29 ms | 53 ms | 126 ms |
| Russian | 16 ms | 22 ms | 52 ms | 82 ms |
| German with ß | 13 ms | 70 ms | 37 ms | 357 ms |
| Hindi | 16 ms | 156 ms | 49 ms | 1,012 ms |

A word that occurs often stops after one page and takes under 1 ms either way. The first
search builds the letter table once, in about 6 ms.
`HistoryMaintenanceBenchmarkTests.testSearchWithLargeHistory` measures the same through
`HistoryStore`.
