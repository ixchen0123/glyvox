# Parakeet TDT v3

Glyvox supports NVIDIA Parakeet TDT 0.6B v3 through its existing sherpa-onnx CPU runtime. Select **Parakeet TDT v3** on Models and download it explicitly. The app and `glyvox-cli transcribe <audio> --parakeet` then load the installed files without downloading during inference.

The model recognizes **25 European languages**, including English, with automatic language detection. It does **not** support Mandarin or Cantonese. Language hints do not force its decoder. With Settings > Behavior > Vocabulary in speech recognition on (the default) and at least one Vocabulary spelling its tokens can encode, Glyvox passes the preferred spellings as per-stream sherpa-onnx hotwords (AD-081; measurements in `eval/vocab-bias/results/summary.json`). It is a whole-utterance recognizer; Glyvox splits long recordings near silence. Live preview, when enabled, uses Apple Speech with an independently selected language, or Parakeet itself when Settings > Live preview > Preview source is Selected speech model. Speed and accuracy remain unrated until Glyvox has comparative measurements.

## Installation and runtime

- Runtime: existing sherpa-onnx **v2.0.4**, ONNX Runtime **1.28.2**; no new dependency. The C API uses `nemo_transducer`, encoder/decoder/joiner and CPU, with greedy decoding, or `modified_beam_search` (4 active paths, hotword score 1.5) when vocabulary biasing applies. Hotword text is encoded by sherpa-onnx (`modeling_unit` `bpe`) from a scored list written from `tokens.txt` to a temporary file, outside the verified model folder, and deleted after the recognizer is created; terms its pieces cannot spell are skipped. NeMo feature settings are read from model metadata.
- Source: the converter's [Hugging Face repository](https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/tree/47ae16ffe8296c615b38407145d645adf5f9e8c0) at commit `47ae16ff`, **671,607,391 bytes** in four files, each verified by size and SHA-256 (`PinnedModelArtifacts.swift`). The files equal those in the sherpa-onnx release archive of 2026-12-14. That archive is replaced in place, so Glyvox does not use it (AD-234).
- Copies installed before that change use the older export (commit `2bda32ec`). They keep working. Models offers the newer files, and only a press downloads them; see [local speech models](local-speech-models.md) for what changed and how they are replaced.
- Required files: `encoder.int8.onnx`, `decoder.int8.onnx`, `joiner.int8.onnx`, `tokens.txt`, all nonempty regular files.
- Location: `~/Library/Application Support/Glyvox/Models/sherpa-onnx/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/`. An incomplete-download marker blocks loading until installation finishes.

The provider ID is `parakeet`; its engine/history ID is `sherpa-onnx:parakeet`. Models, menu selection, saved settings, factory caching and the CLI share this identity. No app preferences or model directories are changed by the test fixture initializer.

## Attribution and primary references

**Model:** [NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3), licensed under [Creative Commons Attribution 4.0](https://creativecommons.org/licenses/by/4.0/legalcode.en). NVIDIA created the original model; the [sherpa-onnx project](https://k2-fsa.github.io/sherpa/onnx/pretrained_models/offline-transducer/nemo-transducer-models.html#sherpa-onnx-nemo-parakeet-tdt-0-6b-v3-int8-25-european-languages) supplies the ONNX conversion and INT8 quantization used here. Glyvox uses that conversion without further model modification. These credits do not imply endorsement.

**Runtime:** sherpa-onnx uses [Apache License 2.0](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/LICENSE). Integration follows its [pinned C example](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/c-api-examples/nemo-parakeet-c-api.c) and [NeMo feature-metadata handling](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/sherpa-onnx/csrc/offline-recognizer-transducer-nemo-impl.h#L227-L250). File sizes and digests come from the pinned commit, checked December 23, 2026.

## Validation

`ParakeetTests` covers saved-config round trips, factory identity and caching, all required assets, interrupted installs and failure without implicit download; `PinnedHubModelTests` covers the pinned files. The native test is opt-in: set `GLYVOX_PARAKEET_TEST_MODEL_DIR` to an explicitly downloaded, verified model folder. With Xcode, pass it as `TEST_RUNNER_GLYVOX_PARAKEET_TEST_MODEL_DIR` if needed to propagate it to the test process.

The native test needs the repository's `test_wavs/en.wav` in that folder (the app does not download it). It resamples the 24 kHz file to 16 kHz, checks the official reference sentence, unloads and reloads, and checks nine repetitions in a 45-second recording across chunk boundaries. It never installs model files or changes user settings. These checks validate integration and lifecycle, not a multilingual accuracy benchmark.
