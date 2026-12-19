# AD-114: internal QA speech sets

A fixed, small set of real recordings per interface language for checking
dictation and Transcribe quality by ear and by score. It complements the
measurement corpora in `eval/mixed-asr`, `eval/eja-asr` and `eval/intl-asr`,
which answer one model question each; these sets stay the same between
releases so results can be compared over time.

## Contents

One SET per language: Chinese (`zh`, Mandarin), English (`en`), Japanese (`ja`)
and Spanish (`es`). Each SET has six clips:

| Clip | Speakers | Length | Use |
| --- | --- | --- | --- |
| `single-1`…`3` | 1 | short, medium, long (about 5–25 s) | dictation |
| `small-1` | exactly 2 | 45–120 s | conversation, diarization |
| `small-2` | exactly 3 | 45–120 s | conversation, diarization |
| `group-1` | 4 or more, each speaking at least 3 s | 120–240 s | meetings, diarization |

| SET | Single speaker | 2–3 speakers | 4+ speakers |
| --- | --- | --- | --- |
| zh | AISHELL-1 test | AISHELL-4 test meetings | AISHELL-4 test meeting |
| en | LibriSpeech test-clean | AMI meetings (Mix-Headset) | AMI meeting |
| ja | FLEURS ja_jp test | CallHome Japanese phone calls | Sakura 4-person conversation |
| es | Multilingual LibriSpeech test | VoxPopuli plenary (stitched) | VoxPopuli plenary (stitched) |

These are the corpora speech papers report most for each language and
condition: LibriSpeech, AISHELL-1 and MLS for read speech; FLEURS for
multilingual read speech; AMI and AISHELL-4 for meetings; CallHome for
telephone conversation. Every clip uses a held-out test split where the corpus
has one.

## Where the data lives

Audio and transcripts are not in this repository: several licences forbid it
(see Licences), and the repository is public. Build the sets into the
maintainer's Project Files folder:

```bash
uv run --with pyarrow,soundfile,numpy python -I eval/qa-sets/build_sets.py \
  --cache ~/Library/Caches/glyvox-qa-sets \
  --out "/Users/lightiichen/Desktop/Project Files/Production Projects/Glyvox/qa-sets"
```

The cache needs about 4 GB; the built sets are about 50 MB. `ffmpeg` must be on
PATH. Every downloaded file and every built clip is pinned in `digests.json`;
a build that differs fails. `--update-digests` rewrites the pins after a
deliberate change to the rules or sources, which then needs a new Work log row.

Output, under `--out`:

- `<lang>/<clip>.wav`: 16 kHz mono 16-bit PCM.
- `<lang>/<clip>.json`: the reference. `text` is the whole transcript in time
  order (no separator for zh/ja, a space otherwise). `segments` lists
  `speaker`, `start`, `end` (seconds from the clip start) and `text`.
  `speakers`/`speaker_labels` count real people only. `source` names the corpus,
  licence, attribution and the exact item or window.
- `manifest.json`: every clip with its digests; `README.md`: this file.

## Selection rules

No clip was chosen by looking at model output.

**Single speaker.** Items are ordered by SHA-256 of their corpus ID. For each
duration band (short, medium, long; per corpus in `BANDS`), take the first item
whose speaker was not already used. AISHELL-1 has no utterance over 15 s and
MLS none under 10 s, so their bands differ. The AISHELL-1 test audio comes from
a parquet mirror without IDs; IDs come from matching the official transcript,
and sentences read by more than one speaker are skipped. FLEURS publishes no
speaker IDs, so the three Japanese clips are three different sentences that
may share a reader.

**Conversations** (zh, en, ja). Windows start and end in a silence of at least
0.2 s between annotated segments, with at most 0.5 s of padding, so no segment
is cut. The first window, after skipping the opening minute of meetings, that
meets the clip's rule is taken: exactly N people (each speaking at least 3 s and
nobody else), or at least four people each speaking at least 3 s; in both,
speech must cover half the window. Recordings: AMI ES2004c, IS1009b and TS3003c;
AISHELL-4 S_R004S01C01, M_R003S01C01 and L_R003S01C02 (first array channel, far
field); CallHome 0696 and the first call in SHA-256 order with a third speaker;
Sakura 05. Overlapping speech stays in the audio; its text is listed in start
order.

**Spanish conversations.** No freely licensed Spanish multi-party recording
with speaker-attributed transcripts was found (CallHome Spanish needs a
TalkBank login; Fisher Spanish is LDC-only). The Spanish group clips therefore
join consecutive VoxPopuli segments from one European Parliament session, two
per speaker (three in `group-1`), in session order with 0.6 s of silence
between them. The voices and words are real; the turn-taking is not a
conversation. One segment whose gender label contradicts the rest of its
speech is skipped.

## Reference conventions

References are the corpora's own transcripts with markup removed; nothing was
retranscribed.

- LibriSpeech: upper case, no punctuation. MLS: lower case, no punctuation.
  Normalize case and punctuation before scoring.
- AMI: cased and punctuated; spelled letters (`L_C_D_`) are joined (`LCD`);
  word fragments such as `b buttons` are kept as annotated.
- AISHELL-4: fillers kept (`呃`), noise and markup tags removed.
- CallHome Japanese: spoken forms kept (the CHAT `[: …]` standard form is
  dropped), events, unintelligible marks and intonation arrows removed.
- Sakura: the orthographic `%ort` tier, with transcriber notes and `(笑)`
  removed. Speaker `ALL` (everyone at once) is kept in `segments` but not
  counted as a speaker.
- Numbers are written as each corpus writes them (`500` or `quinientos`).

Telephone audio (CallHome, 8 kHz) is upsampled to 16 kHz; it still has
telephone bandwidth.

## Sanity check

On 2026-10-26, Whisper small (MLX) transcribed every built clip and the
transcript was compared with the reference at several timestamps: every
clip's audio and reference line up. Its error rates are a quick check, not
a measurement.

## Running the sets through Glyvox

`run_eval.py` sends every clip through the Debug app's production routes, one
process per clip with isolated data and the installed models cloned into
`<work>/models` (`cp -cR`); it never downloads. `score.py` scores the results.

```bash
python3 -I eval/qa-sets/run_eval.py --app "<DerivedData>/Glyvox Debug.app" \
  --sets "<qa-sets dir>" --work dist/qa-eval/<date>
uv run --with opencc-python-reimplemented python -I eval/qa-sets/score.py \
  --sets "<qa-sets dir>" --work dist/qa-eval/<date> --out dist/qa-eval/<date>/summary.json
```

- `dictation`: `--e2e-action transcribe`, refinement off, Auto language, each
  language's first-run recommendation and its alternative.
- `refine`: the same with Apple Intelligence and the Clean profile.
- `media`: `--e2e-action media`, Transcribe's file import with speaker
  identification and the recommended model.

Text error rates are pooled (CER for zh/ja, WER for en/es, numbers not normalized).
Keep the detailed report private. Only aggregates without transcript text go to
`results/<date>.json`.

## Speaker evaluation (AD-198)

Score existing `runs/media/<model>/<clip>.json` files without opening audio,
running the app or installing text normalization tools:

```bash
python3 -IB eval/qa-sets/score.py --speakers-only \
  --sets "<qa-sets dir>" --work "<work dir>" --out "<work dir>/speakers.json"
python3 -IB eval/qa-sets/test_score.py
```

The full scorer includes the same speaker results. Use a fresh work directory
for each new app run. The runner skips existing files, including older reports
that lack interval data.

To check whether an improved average conceals a lost speaker, pass
`--compare-speakers <previous-speakers.json>` and a different `--out` path.
Use the same verified reference files and speaker-count mode for both runs.
The optional `turn_recall_comparison` pairs media rows by model and clip,
then compares each reference speaker’s share of correctly attributed time.
It lists every drop in percentage points, largest first. Inspect `unpaired`
too. Missing, failed or unscored clips, changed durations and different
reference IDs cannot establish a pass. Duplicate model/clip rows are rejected.
A change in the best anonymous mapping can shift recall between speakers.

Compare three views of the same clip:

| Output | Source | Question |
| --- | --- | --- |
| `interval_metrics` | `speakerIntervals` | Did the diarizer find each voice, including simultaneous ones? |
| `turn_metrics` | `turns` | Which voices made it into the labeled transcript? A primary speaker can hide an overlapping voice. |
| `editable_speakers` | distinct `editableSpeakerIDs` | How many labels can someone choose for corrections? Count alone cannot establish correct attribution. |

The original top-level `der` and `speaker_count_exact` stay comparable with
older runs. Legacy DER uses one label per 10 ms frame, a greedy mapping and
accepts any active reference speaker. On a 10 s clip with A throughout and B
speaking for 4 s over A, returning only A gets legacy DER 0. The new
`speaker_time_der` is 4/14 and `overlap_miss_rate` is 4/8. B has zero recall.

For each timing view, round boundaries to the nearest 10 ms, clip to the
recording and count each active ID once per frame. No boundary tolerance is
applied. Ignore empty and unassigned IDs and the reference markers ALL, UNI
and INV. Find the one-to-one ID assignment maximizing shared speaker time
over the clip. The exact subset search is for these small reference sets
(at most five people). Equal optima prefer more matched pairs, then stable
ID order. The two views are matched independently.

- `speaker_time_der` divides missed, extra and confused speaker time by total
  reference speaker time. Each frame contributes the shortfall or excess in
  head count plus the smaller head count minus correctly matched voices.
  False alarms can push the rate above 1.
- `overlap_miss_rate` counts unmatched reference speaker time, including
  misattribution, only where at least two people speak, divided by all
  reference speaker time there. No overlap gives `null`.
- `speaker_recall` is the fraction of each person's speaking time correctly
  attributed. `macro_recall` weights people equally. `missed_speakers` counts
  people with no correctly matched time, even if the total head count matches.
- `merge_candidates` counts excess reference IDs sharing the same strongest
  output ID by duration. `split_candidates` reverses the direction. Both use
  only frames with one ID on each side and ignore ties. Inspect these
  candidates manually before estimating the number of edits needed.

Group rates average clips with defined values. Check `clips`, `overlap_clips`,
`editable_clips` and `failed` alongside the rates. Missed people and candidate
counts are sums across clips. The new metrics exclude failed runs and absent
fields. An explicit empty array on a successful run means zero detections.
Avoid comparing groups with different coverage. Report stitched Spanish
segments separately from conversations. Single-speaker DER largely reflects
silence boundaries. Keep the fixed clips for regression checks and validate
changes on separate recordings without supplying the reference speaker count.

### Who said which words?

The full scorer adds `speaker_text` for the **actual media transcript**. Call
`speaker_text_metrics(ref["segments"], report["turns"], ref["language"])`
directly with the AD-114 annotations and completed media turns. Each item has
`speaker` and `text`. Preserve transcript order within each speaker. Raw
`speakerIntervals` and the `diarize` action's planned segments cannot establish
who received the final words. The text-free `--speakers-only` mode skips this
metric. Keep automatic and count-assisted runs in separate work directories.

Use the same `tokens` normalization as the whole transcript, including NFKC,
case, apostrophes and punctuation. Pool words for English and Spanish
(`cpWER`), characters for Japanese and Chinese (`cpCER`, with the existing
OpenCC conversion on both Chinese texts). Concatenate each speaker's tokens
in order. Compute the edit cost of each reference/output pair. Starting from
all deletions and insertions, the same subset search as above maximizes edits
saved by matching anonymous IDs one-to-one for the entire clip. Names and
timestamps play no role. The search uses at most 32 reference subsets for
AD-114, even with many output IDs.

- If A says “we agree” and B says “not today”, moving “not” to A keeps the
  full text intact. It costs one deletion and one insertion, or 2/4 cpWER.
- During overlap, keep each person's words once in their own stream. Different
  interleavings across speakers cost nothing. Use timing metrics alongside this
  score to check boundaries. A consistent renaming of speakers costs nothing.
- An unmatched reference stream costs deletions and an extra output stream
  costs insertions. As a strict attribution policy, words with missing, empty
  or `__unassigned__` output IDs count as insertions (`unassigned_tokens`).
  They cannot match a speaker. If “yes” is expected from A but unlabeled, it
  also leaves A's “yes” missing. Rates can exceed 1.
- Ignore reference markers ALL, UNI, INV and unknown speakers. With no usable
  reference tokens, missing turns, missing text fields or a failed run the
  clip's `speaker_text` is `null`. A successful explicit empty turn list counts
  as full deletion. Group results pool `edits / ref_tokens` across scored clips
  and include their count. Groups with no scored clips omit this metric.

This score includes recognition errors as well as attribution errors. Compare
it with whole-transcript WER/CER on the same clips. Their difference cannot
isolate speaker mistakes because the two scores handle overlap differently.

### Synthetic speaker handoffs

`handoffs.py` reproduces the 24 original speaker switches and provides a
separate 24-case holdout. Both use the same nine single-speaker recordings
from LibriSpeech, MLS and AISHELL-1. Japanese FLEURS has no confirmed speaker
IDs and is excluded. Before decoding, the generator checks each WAV against
the repository's `digests.json` and requires distinct source IDs for different
voices. It reads no transcript, launches no app and returns WAV bytes in
memory. Run the synthetic checks with `python3 -IB eval/qa-sets/test_handoffs.py`.

Each digit selects that language's `single-N` source. For each language and
final switch at 25 or 46 seconds, the original layouts are 12, 21, 123 and
121. The holdout uses 13, 31, 231 and 313. In three-block cases the earlier
switch is at 12 or 23 seconds respectively. The last block lasts 11 seconds.
At each block restart the source at sample zero, repeat and crop to length,
with no added silence. For example, `en25-121` contains A from 0–12 s, B from
12–25 s and A from 25–36 s. The holdout tests order changes with familiar
voices. Freeze the method before evaluating it and report each split separately.

From Python with `eval/qa-sets` on the import path:

```python
import handoffs

plans = handoffs.cases("original")
wav_bytes = handoffs.synthesize(sets_directory, "en25-121")
result = handoffs.score("en25-121", speaker_intervals)
summary = handoffs.evaluate(reports_by_case_id, "original")
```

For saved reports, pass a JSON object keyed by case ID to
`python3 -IB eval/qa-sets/handoffs.py --reports <reports.json> --split original`
or use `--split holdout`. Supply raw automatic Debug diarization reports
(`evaluationStage: segmentation`, `speakerCountHint: 0`, `status: passed`,
nonempty `speakerIntervals`, successful exit if recorded). Missing and
ineligible cases stay in the denominator as failures. A prior summary of
winning labels lacks the intervals required for rescoring.

- For each block, clip the intervals to its sample boundaries and take the
  union per speaker. The unique longest duration wins. `coverage` gives that
  duration divided by the block length. Check coverage alongside identity
  results since even a short detection can win. Ties, absent speech or any
  explicit unassigned interval in a block leave its ID unresolved.
- `turnCorrect` checks each block against **all** earlier blocks, allowing
  anonymous label permutations. `changes` lists adjacent switches. The legacy
  `changed` checks just the last switch. A→B→C has two switches but fails an
  A→B→A case. `allCorrect` also requires the exact distinct detected ID count,
  including IDs that never won a block. `returnCorrect` applies that check to
  return cases only (six per split), otherwise it is null.
- These are synthetic identity checks. They cannot measure natural overlap,
  robustness to unseen voices, or attribution of the final transcript.

### Brief voices and single-speaker controls (AD-119)

`brief_voices.py` synthesizes short speaker changes from the same pinned
English, Spanish and Mandarin sources as the handoffs. It uses the handoff
WAV reader and checks distinct speaker identities from `digests.json`. It
never plays audio, writes a WAV or launches the app. From the repository root:

```python
import runpy

brief = runpy.run_path("eval/qa-sets/brief_voices.py")
plans = brief["cases"]("original")
wav_bytes = brief["synthesize"](sets_directory, "enreply")
summary = brief["evaluate"](reports_by_case_id, "original")
```

Run `python3 -IB eval/qa-sets/test_brief_voices.py` for synthetic regressions.
Each split has 24 cases. In eighteen, one speaker talks for just 2–6 seconds.
The other six test whether a pause or a drop in volume creates a false
speaker. Original IDs concatenate language and layout, such as `zhbrief`.
Holdout IDs include `holdout-`, such as `zhholdout-brief`. Hold out these
orders and timings until the method is fixed. Both splits reuse the same
voices. Report the two sets separately from each other and from conversations.

| Layout | Original blocks | Holdout blocks |
| --- | --- | --- |
| early | B4 A41 | C3 B42 |
| late | A41 B4 | B39 C6 |
| reply | A19 B4 A22 | B15 C5 B25 |
| brief | A13 C2 A30 | C23 A3 C19 |
| pause | A19 silence4 A22 | B16 silence6 B23 |
| quiet | A19 quietA10 A16 | C22 quietC7 C16 |
| shortlate | B41 C2 | C38 A5 |
| returnlate | C30 B5 C10 | A27 C6 A12 |

A, B and C select single-speaker sources 1, 2 and 3. Numbers are seconds.
Each block restarts its source, repeating and cropping to length. Quiet
blocks divide signed PCM16 samples by five with floor rounding. Silence
contains zero samples throughout. A plan lists voice, start, end and divisor
for each block, with voice `"0"` reserved for silence.

Supply the same automatic Debug segmentation reports as for handoffs.
Missing, failed, count-assisted and wrong-stage cases cannot pass. For
each non-silent block, a unique ID must cover **more than half** the
block. Durations use the union of each ID's intervals at 16 kHz. Duplicate
spans cannot add votes. Ties and explicit unknown labels fail. Every pair
of assigned IDs must preserve the expected same/different relationship.
The distinct ID count must also match, including IDs seen only in a pause.

Inspect `short_correct / short_cases` and `control_correct / control_cases`
along with each case's coverage and `metrics`. The 10 ms timing metrics
use the scheduled blocks, including any silence within a source recording.
Use these diagnostics only for comparisons within this synthetic test.

### Single-voice holdout with changing backgrounds (AD-119)

`voice_controls.py` adds 36 separate cases. Each of en, es, zh and ja has
six one-voice controls (38–54 s) and three A→B→A changes with a 3, 5 or 7 s
reply. Each single-speaker source supplies two controls. They vary the
starting point within a repeated recording, add one-second pauses, reduce
level to a third, add seeded noise or apply a low-pass filter to one block.
All synthesis is in memory. Freeze the method before using this holdout.

The English, Spanish and Mandarin changes use distinct pinned speaker IDs.
Japanese FLEURS clips are used individually for controls only. For changes,
three distinct speakers come from exclusive intervals in the pinned Sakura
annotations. Both audio and reference hashes are checked. Keep all Sakura
material internal under its original licence. This split reuses sources and
tests synthetic conditions only.

```python
import runpy

controls = runpy.run_path("eval/qa-sets/voice_controls.py")
plans = controls["cases"]()
wav_bytes = controls["synthesize"](sets_directory, "zh-noise")
summary = controls["evaluate"](reports_by_case_id)
```

Use the same raw automatic segmentation reports and strict majority rule as
for brief voices. Report `control_correct` out of 24 and `short_correct` out
of 12. A control can fail because of extra IDs (`overSplit`), insufficient
coverage (`uncovered`), a tie above half (`tied`), or unknown labels. Flags
can coexist. Missing or ineligible reports fail separately. Run
`python3 -IB eval/qa-sets/test_voice_controls.py` for synthetic checks.

### Six-minute speaker consistency (AD-119)

Use `controls["extended_cases"]()` separately. For each of en, zh, es and ja,
`synthesize` repeats three verified solo sources from their start to fill
360 seconds. The `en-360-return` layout is A35 B27 C35 B54 A44 C33 A55 B77.
The `en-360-short` layout is A85 B6 A101 C4 A164. The other languages use
the same timings. This probes long-range consistency and brief interruptions
beyond the five-minute recheck limit. It is synthetic, includes pauses
within the sources and does not estimate natural meeting accuracy.

Run the isolated diarize action with Auto and separately with
`--e2e-speaker-count 3`. Call `controls["evaluate_extended"](reports, hint=0)`
or use `hint=3` for the latter. Report `count_correct` and `correct` out of
eight for each run. The latter also requires a strict majority per block
and consistent anonymous identities across all returns. Missing, failed
and wrong-mode runs earn no credit. Keep source audio and reports local.


## Licences

| Corpus | Licence |
| --- | --- |
| LibriSpeech, MLS, FLEURS, AMI | CC BY 4.0 |
| AISHELL-1 | Apache 2.0 |
| AISHELL-4 | CC BY-SA 4.0 (Apache 2.0 on its Hub mirror) |
| VoxPopuli | CC0 1.0 |
| CallHome Japanese, Sakura (TalkBank) | CC BY-NC-SA 3.0 |

The TalkBank clips (`ja-small-*`, `ja-group-1`) are for internal evaluation
only: never ship them, publish them or quote them on the website. Any published
result citing a clip must carry its `source.attribution`.
