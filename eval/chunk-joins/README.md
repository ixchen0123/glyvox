# Where long recordings are cut and joined (AD-307, AD-311)

A recording longer than a model's window is decoded in pieces. `TranscriptJoin` decides
whether a space belongs between two of them. This folder holds what that rule is based on.

## How models space mixed text

`measure.py` counts the spaces in the outputs committed by `eval/mixed-asr` and
`eval/eja-asr`. It loads no model. Counts are in `results/summary.json`.

Chinese or Japanese before a Latin letter, main mixed-language run (joined / spaced):

| Model | Before Latin | After Latin | Texts using one way | Both ways |
|---|---|---|---|---|
| Whisper Large v3 Turbo | 404 / 38 | 300 / 38 | 231 | 23 |
| Qwen3-ASR 1.7B | 120 / 308 | 98 / 230 | 231 | 0 |
| Qwen3-ASR 0.6B | 312 / 80 | 242 / 44 | 223 | 4 |
| SenseVoice Cantonese | 8 / 404 | 58 / 295 | 222 | 42 |
| FireRedASR2 | 0 / 223 | 193 / 0 | 0 | 134 |

- Models differ, and Qwen3-ASR differs between recordings, but one text mostly keeps one
  way. So the seam follows the text around it, not a fixed rule.
- FireRedASR2 always writes a space before English and never after it, so each direction is
  counted by itself first.
- Digits follow letters in all 38 cases where one text shows both.
- Next to full-width marks a space is rare for every model except Whisper on a few Japanese clips.

Older studies count again in the follow-up folders, so do not add the tables together.

## Words around the seams

`prepare.py` writes eight synthetic dictations of 39 to 65 seconds with macOS `say`: Chinese,
Japanese, English and mixed, each once with pauses and once faster without punctuation.
`seams.swift` runs one installed model over them, and `score.py` compares the words within five
units of each seam with the script. Synthetic voices are not people: this can show words lost
or repeated by the cut, not how accurate a model is.

```bash
python3 eval/chunk-joins/prepare.py <work>
# build seams.swift as its header says, then for each engine:
<binary> gguf:<model> 25 <work> <work>/<name>.jsonl
python3 eval/chunk-joins/score.py <work> <work>/*.jsonl --write eval/chunk-joins/results/seams.json
```

Measured on 2026-12-24 with SenseVoice, Cohere Transcribe 2 Nano (GGUF) and Qwen3-ASR 1.7B (MLX).
`results/seams-before.json` is the old cut, `results/seams.json` the new one.

- No words were repeated at a seam. The old cut lost some: Qwen3-ASR and SenseVoice wrote
  大きな問題が三つあります as 問題が見。あります, because the cut fell in the silence inside 三つ.
- With the new cut that sentence is right in all three models. Not every seam improved: missing
  words beside seams went from 6 to 4, and edits over whole texts from 337 to 348 (SenseVoice),
  295 to 300 (Cohere) and 283 to 278 (Qwen3-ASR). About 13 seams a model are too few to compare
  rules, so the next section does that.
- The join itself lost nothing: the joined windows equal the whole result in every clip, and the
  SenseVoice live transcript equals the final one in all eight.

## Where to cut

`cuts.swift` decodes 24 seconds whole and again cut in two, at the point each rule picks from the
same six seconds, with and without quiet steady noise. `score_cuts.py` counts the edits a cut
adds to the whole decode. The old rule took the quietest 20 ms frame (`frame20`), which can be the
stop inside a word. The new one (`fade220`) also weighs the frames up to 0.1 s away, less the
farther they are.

| Model | Seams | Old edits | New edits | Seams better / worse |
|---|---|---|---|---|
| SenseVoice | 242 | 827 | 770 | 71 / 52 |
| Cohere Transcribe 2 Nano | 124 | 103 | 77 | 31 / 15 |
| Qwen3-ASR 1.7B | 124 | 138 | 108 | 29 / 13 |

The rule was chosen from the first two models; Qwen3-ASR ran afterwards as the check. Neighbouring
seams share audio, so the sign tests in `results/cuts.json` look firmer than they are. Qwen3-ASR's
Chinese clips got slightly worse (13 to 17 edits). A cut still costs words sometimes; this only
makes it rarer.

## Real speech (AD-311)

The sections above use synthetic voices. `prepare_real.py` joins what one person says in the
meetings, calls and speeches of `eval/qa-sets` (AISHELL-4, AMI, CallHome and Sakura from TalkBank,
VoxPopuli; sources and licences in its README) into 21 recordings of 25 to 90 seconds, in
Chinese, English, Japanese and Spanish. The nine from the `small` clips (363 s) choose settings, the
twelve from the `group` clips and one talk (512 s) check them. The audio and texts stay out of the
repository; `results/real.json` holds totals only.

`real.py` separates two things. *Spans* decode 24 seconds whole and cut in two, so an error the
model makes anyway is not blamed on the cut. *Whole recordings* go through each way of cutting,
starting 0, 4, 8 and 12 seconds in. Every way is scored on the same words of the reference, and a
recording a model does not understand without a cut is left out for that model.

```bash
uv run --with numpy python -I eval/chunk-joins/prepare_real.py <qa-sets> <work> --talk <ted_60.m4a>
# build decode.swift as its header says, then for each model:
uv run --with numpy python -I eval/chunk-joins/real.py jobs <work> 25 <work>/jobs.jsonl
<binary> gguf:<model> <work>/jobs.jsonl <work>/<name>.jsonl
uv run --with numpy python -I eval/chunk-joins/real.py score <work> 25 <work>/<name>.jsonl --group check
```

Measured on 2026-12-24. SenseVoice uses its 30-second windows, the others 25.

**What a cut costs** (spans, check recordings):

| Model | Cuts | Words | Errors uncut | Errors cut | Added by each cut |
|---|---|---|---|---|---|
| SenseVoice | 68 | 4,418 | 293 | 334 | 0.6 |
| Cohere Transcribe 2 Nano | 87 | 5,767 | 517 | 598 | 0.9 |
| Qwen3-ASR 1.7B | 43 | 2,804 | 173 | 186 | 0.3 |

- 88% of the errors in the cut decodes are there without the cut.
- Over all 299 cuts, 443 words were right only uncut and 244 only cut. Of the 443, 69 (16%) lie
  within five words of the seam. The rest change elsewhere, because each piece is heard with
  different speech around it.
- Cuts in a pause over 0.5 s add 0.4 errors each, in one of 0.2 to 0.5 s 0.5, and in a shorter
  one 1.3, but only 23 of the 299 are that short.

**Other ways to cut** (whole check recordings, errors against the current 6-second search):

| Way | SenseVoice | Cohere 2 Nano | Qwen3-ASR 1.7B |
|---|---|---|---|
| Now | 213 | 415 | 304 |
| 6 s, weighing 0.3 s each side | 215 | 409 | 321 |
| 9 s, weighing 0.3 s each side | 218 | 420 | 310 |
| 2 s overlap each side, joined at the longest shared run | 213 | 443 | 357 |

Searching 9 or 12 seconds with today's weights, and searching 12 only when 6 hold no pause of
0.3 s, ran on the first two models and made no clear difference or did worse (`other_cuts`).

**Longer windows** (whole check recordings, with the app's recovery):

| Window | Cohere 2 Nano | Qwen3-ASR 1.7B |
|---|---|---|
| 25 s (now) | 415 | 402 |
| 30 s | 431 | 429 |
| 35 s | 409 | |
| 40 s | | 446 |
| 60 s | | 446 |
| 90 s, no cut at all | | 541 |

Errors are counted over 2,491 to 3,949 words, and the two tables cover slightly different
recordings, so compare inside a column only. At 90 seconds Qwen3-ASR left out about 100 words.
Without recovery, 30 and 35 second windows also sent Cohere into endless repetition on one call.

**Result: the cut stays as it is.** No way beat it on the check recordings in all three models.
Overlap also decodes 11 to 17% longer and needs the two texts aligned, which failed at 1 of 143
seams there. These recordings can show a difference of about half an error a cut, not a smaller one,
and they are meetings, calls and speeches, not dictation. Do not judge a new rule by words beside the
seam alone, nor let the reference be trimmed at the ends: that hid the words Qwen3-ASR left out.

## Cutting at a fixed time (AD-392)

Until 0.38.8 timed transcripts of every local model but Whisper were cut every 25 seconds, whatever
was said there. `fixed` in `real.py` cuts that way. `real.py pauses` says where the cuts fall and loads
no model:

```bash
uv run --with numpy python -I eval/chunk-joins/real.py pauses <work> 25 --rules now,fixed
```

Measured on 2026-12-25 over the recordings above without the talk (815 s), each started 0, 4, 8 and
12 seconds in, so the same speech counts more than once (`results/fixed-pauses.json`):

| Way | Cuts | In speech | Pause under 0.2 s | 0.2 to 0.5 s | 0.5 s or more |
|---|---|---|---|---|---|
| Quietest point (now) | 76 | 0 | 9 | 26 | 41 |
| Every 25 seconds | 71 | 49 | 3 | 6 | 13 |

Where other people spoke, `prepare_real.py` puts a pause of its own, so real recordings of one person
may offer fewer long ones.

**What a fixed cut costs in words.** The cutting rule itself was measured above, so this only checks
that timed transcripts did not get worse, with a fixed sample: the check recordings alone (452 s without
the talk), both ways on the same stretches, 525 decodes and 8,127 s of audio, one model after the other:

```bash
uv run --with numpy python -I eval/chunk-joins/real.py jobs <work> 25 <work>/fixed.jsonl --rules now,fixed --group check
<binary> sherpa:parakeet <work>/fixed.jsonl <work>/parakeet.jsonl
<binary> sherpa:senseVoiceMultilingual <work>/fixed.jsonl <work>/sensevoice.jsonl
uv run --with numpy python -I eval/chunk-joins/real.py score <work> 25 <work>/parakeet.jsonl <work>/sensevoice.jsonl --rules now,fixed --group check
```

`--step 6` on `jobs` and `score` leaves 345 decodes and 5,535 s, should a model need over 20 minutes.
`per_seam` is the difference in errors against `now`, with its 95% interval.

Measured on 2026-12-25 (`results/fixed-words.json`). Parakeet v3 is scored on English and Spanish,
SenseVoice on English and Chinese, six recordings each. The Parakeet numbers come from its files of
2025-08, not from the ones Glyvox downloads now (`docs/local-speech-models.md`):

| Model | Compared | Words | Every 25 seconds | Quietest point (now) | Fixed adds per seam |
|---|---|---|---|---|---|
| Parakeet v3 | Whole recordings | 1,907 | 182 (9.5%) | 132 (6.9%) | 2.08 (0.12 to 4.61) |
| Parakeet v3 | 24 s cut in two | 2,146 | 388 (18.1%) | 298 (13.9%) | 2.31 (-2.0 to 7.54) |
| SenseVoice | Whole recordings | 2,751 | 255 (9.3%) | 237 (8.6%) | 0.53 (0.43 to 0.65) |
| SenseVoice | 24 s cut in two | 3,490 | 309 (8.9%) | 306 (8.8%) | 0.05 (-0.2 to 0.19) |

- Timed transcripts did not get worse. Whole recordings, which are what the app cuts, came out better in
  both models.
- Six recordings a model are few, and starts 4 seconds apart share their sound, so the gain itself is
  uncertain. Its direction is what this shows.
- Parakeet decides its totals in a few pieces: with either cut it sometimes drops the start of a piece,
  or all of it, or writes Spanish as English. One whole recording got clearly worse with the new cut that
  way (8 to 16 errors in 92 words). The fixed cut lost more words: 120 against 73 in whole recordings.
