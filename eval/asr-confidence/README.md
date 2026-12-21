# Word confidence thresholds (AD-190)

Review before pasting marks words the recognizer was unsure of
(`Transcript.Cue.uncertain`). This directory measures, on real recordings, where
each engine's word confidence (`Transcript.Cue.confidence`) should be cut so that
correctly recognised words are rarely marked. `WordConfidence.thresholds` holds
only cuts measured here; an engine without one reports confidence and marks
nothing.

## Method

1. `prepare_corpus.py` rebuilds the 300 recordings eval/mixed-asr uses
   (ASCEND Mandarin–English test 100, FLEURS en_us 60 and cmn_hans_cn 60, the
   Taiwan synthetic sets 40 + 40) into a temporary directory, checking every
   downloaded audio hash. The Taiwan sets are synthesized again with `say`,
   whose output differs between macOS versions; the voice names in
   eval/mixed-asr/manifest.json are matched to the installed zh_TW voices.
2. `run.py` decodes them with the production transcribers through
   `WordConfidenceTests.testDumpCuesForEvaluation` (Debug test bundle) and writes
   one JSON line per recording: text and word cues with confidence. Models come
   from a model root of `cp -c` clones of installed models; nothing downloads.
   `-plain` engine kinds run the same transcriber without reading word
   confidence, to show the text is unchanged. A `-rerun` dump is a second run
   of an engine whose decoding is unchanged by reading confidence; it measures
   how much its text varies from run to run by itself.
3. `score.py` tokenizes reference and cues like eval/mixed-asr (Han characters
   one by one, Latin words, numbers; case, punctuation and fillers ignored, both
   converted to Traditional), aligns the hypothesis to the reference by edit
   distance, and labels a cue right when all its tokens match. It picks the
   highest cut that marks at most 2% of the right words, and adopts it only when
   the engine made at least 30 wrong words and the cut catches at least 15% of
   them. It also reports a 95% interval for both rates (2,000 bootstrap
   resamples of whole recordings), and counts cues the review panel could not
   place in the transcript (it searches each cue after the previous one).

A word's confidence is the lowest probability among its tokens, so one unsure
piece marks the whole word.

```sh
python3 eval/asr-confidence/prepare_corpus.py --work "$TMPDIR/asr-confidence"
python3 eval/asr-confidence/run.py --work "$TMPDIR/asr-confidence" \
    --models "$TMPDIR/asr-confidence/models" --engine sherpa:parakeet --corpora en_us
python3 eval/asr-confidence/score.py --work "$TMPDIR/asr-confidence"
```

For a `-rerun` dump, run the engine again and rename the second file to
`dumps/<kind>-rerun__<model>.jsonl`.

## Results

Measured 2026-12-22 on macOS 27.3 (Apple silicon), Debug build of this
branch. `results/summary.json` holds every number.

| Engine | Recordings | Right / wrong words | AUC | Threshold | Right words marked (95%) | Wrong words caught (95%) | Adopted |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `fluidaudio:parakeet-v2` (Core ML) | en_us 60 | 1,290 / 40 | 0.878 | 0.8687 | 1.9% (1.2–3.0%) | 50% (31–68%) | yes |
| `fluidaudio:parakeet-v3` (Core ML) | en_us 60 | 1,274 / 52 | 0.909 | 0.7607 | 2.0% (1.2–2.8%) | 44% (32–56%) | yes |
| `sherpa-onnx:parakeet` | en_us 60 | 1,269 / 67 | 0.916 | 0.7052 | 2.0% (1.2–3.1%) | 40% (22–56%) | yes |
| `whisperkit:large-v3-v20240930_turbo` | all 300 | 5,721 / 567 | 0.806 | 0.2152 | 2.0% (1.2–3.0%) | 16% (12–21%) | yes |
| `sherpa-onnx:senseVoiceMultilingual` | all 300 | no confidence | | | | | no |
| `transcribe-cpp:cohere-transcribe-2.0-nano` | all 300 | no confidence | | | | | no |
| `transcribe-cpp:fun-asr-nano-2512` | all 300 | no confidence | | | | | no |
| `transcribe-cpp:moonshine-tiny-zh` | Chinese 240 | no confidence | | | | | no |

Parakeet's thresholds are measured on English only (FLEURS en_us). Parakeet v3
also recognises other European languages, where the cut is unmeasured. Every
Parakeet cue is found in its transcript in order (0 unplaced cues), and its
words and the transcript tokenize identically in all 60 recordings.

WhisperKit separates right from wrong words less well (AUC 0.73 on ASCEND
code-switching, 0.83 on FLEURS Mandarin, 0.87 on English). At 2% of right
words marked it catches 16% of wrong ones, just over the 15% bar, and the
interval reaches below it; at 5% it would catch 29%. Only the
`large-v3-v20240930_turbo` variant is measured; other Whisper variants report
confidence and mark nothing. A segment that is a known subtitle phrase stays
one cue (review checks the last cue for a caption decoded from padding), and is
scored as one item.

### Text unchanged

- Parakeet (Core ML and sherpa-onnx), SenseVoice: the decoder call is the one
  dictation already made; confidence is read from the result afterwards
  (`AudioChunker.transcribe` is `transcribeChunks` without a callback).
- WhisperKit: confidence comes from the token log probabilities every decode
  already returns, with no decoding option changed. Turning on
  `wordTimestamps` instead changed the text of 49 of 300 recordings, so it is
  not used. Two runs agree on 280 of 300 recordings (`runToRun`):
  WhisperKit's own text varies by that much between runs.
- transcribe.cpp (GGUF): its token probabilities are NaN for all three installed
  models; enabling timestamps to read them left the text identical (300/300,
  300/300, 232/232). Dictation keeps timestamps off
  (`GGUFTranscriber.wordConfidenceModels` is empty).
- Apple Speech: no language was installed on the measuring Mac and the
  evaluation never downloads one. Reading its confidence stays off in
  dictation until it is measured here.
- Cloud providers (Soniox, ElevenLabs, AssemblyAI, Deepgram, OpenRouter): only
  the reply's existing word list is read; no request changes. A word list the
  app cannot read is skipped without failing the transcript. They report
  confidence but have no threshold: measuring them needs paid requests.

### Not yet measured

| Engine | Why |
| --- | --- |
| Apple Speech | `.transcriptionConfidence` is wired in but off; needs an installed language |
| SenseVoice | sherpa-onnx reports token times but no `ys_log_probs` for it |
| FireRedASR2, Orukeet | not installed on the measuring Mac (same sherpa-onnx path as Parakeet) |
| Qwen3-ASR, Cohere (MLX) | speech-swift returns only the argmax text, no logits |
| GGUF Whisper and Parakeet | probabilities may exist but the models were not installed |
| OpenAI GPT-Transcribe | `include[]=logprobs` gives tokens without times and changes the request |
| Speechmatics | word confidence needs a second `json-v2` request |
| Groq, Mistral, whisper-1 | segment-level only |
| Gemini, Cartesia, xAI | no confidence in the reply |
