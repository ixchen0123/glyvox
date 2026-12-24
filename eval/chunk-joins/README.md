# Spacing where decoded pieces meet (AD-307)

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
