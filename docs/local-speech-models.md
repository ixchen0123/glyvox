# Local speech model catalogue

`WhisperModelVariant` owns the seven v3 / distilled Core ML choices. `GGUFModelCatalog`
owns 76 GGUF choices for transcribe.cpp v0.6.0. One of them, Oruk Fourier 2B, is
an optional English-only Q8_0 download from
[Oruk](https://huggingface.co/oruk/oruk-fourier-2b) for noncommercial use under
[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/). The bundled resource includes one quantization per variant, exact file
bytes, immutable Hugging Face revision, SHA-256, languages, creator and license.
Models, Profiles and Transcribe resolve the same exact entry; unavailable stored
IDs require setup rather than substituting a different model. Rows show the runtime
and quantization, and profile choices include their creator/runtime.

GGUF models load from `LocalModels.root/gguf/<catalogue-id>/`. Installation is an
explicit `ModelDownloader` action. The transaction keeps an incomplete marker
until every byte and digest is verified. A same-size corrupt cache is replaced
only after its replacement is verified. Native inference never accesses the Hub.
Pinned Qwen3-ASR and WhisperKit choices download file by file in manifest order;
besides the same incomplete marker, they count as installed only when every
pinned file is a nonempty regular file, so a download interrupted after the
loader's key files (for example before `generation_config.json`) is not installed.
The runtime is the official, checksum-pinned XCFramework in
`Packages/TranscribeCppKit`, with its embedded Metal backend.
No remote Swift package mirror or build-time native source compilation is needed.

The actor loads on a worker, retains its model across cancellation/unload, and
serializes native compute per model. Every session copies borrowed results before
freeing itself. The abort callback bridges task cancellation; an aborted prefix
is rejected. Audio is cut at quiet points to at most 25 seconds, or the
artifact's smaller hard cap. Exact digital silence skips decode.

Decoders can stop before the end of a window; see Output caps below. The runtime
reports `OUTPUT_TRUNCATED` or `OUTPUT_REPETITION`. Engine messages are English and
go to the log only.

Language coverage comes from the exact model, not the runtime family. Canary,
Cohere Transcribe 03-2026 and Arabic, and multilingual Granite require explicit
source language; Cohere Transcribe 2 and 2 Nano also accept Auto. Monolingual
models accept Auto as their fixed language; joint decoders validate the preference
without sending an ineffective forcing flag. Mandarin, Cantonese and script stay
separate. No competitor scores are presented as Glyvox measurements.

Transcribe uses measured segment timing for GGUF and the existing SpeakerKit path
for optional speaker identification. Streaming/diarization/translation in an
upstream model name does not advertise those tasks in dictation.

Source contracts: [transcribe.cpp v0.6.0](https://github.com/handy-computer/transcribe.cpp/tree/v0.6.0),
[official Swift distribution](https://github.com/handy-computer/transcribe.cpp/blob/v0.6.0/bindings/swift/README.md).
Research and verification records belong to the Glyvox vault, under AD-051.

`CoreMLSpeechModelCatalog` adds eight FluidAudio variants: Parakeet v2, v3 INT8,
v3 INT4, Ultra, Redux, Phonon-2, 110M and Japanese. Every required component,
including metadata/vocabulary, is pinned and SHA-256 verified. `AsrModels.loadLocal`
loads only that directory; automatic SDK download/recovery is never invoked.
Redux's encoder uses the upstream CPU/GPU path to avoid its lengthy first ANE
compile; other variants keep the SDK's default compute units.
Decoding uses silence-bound 15-second windows. Cancellation rejects the result
and unloading retains any model still borrowed by an active decoder.

Distil-Whisper variants are English-only, including Auto (resolved to English).
Their `distil-whisper_` folders differ from OpenAI's; all share the v3 tokenizer
and native word timing. Orukeet uses its upstream INT8 archive at a fixed revision through the
existing sherpa-onnx transducer, retaining the same European-language limitation.

Haas-ja v1.0 (Japanese, int8) needs sherpa-onnx v2.0.4 or
later: older versions exit the process on this model.

FluidAudio 0.18.7 is built with `traits: []` in `Packages/GlyvoxCore/Package.swift`
(AD-175), which leaves out its text to speech, speaker diarization and
NemoTextProcessing engine. Its text to speech bundles pronunciation files made
with GPL-3.0-or-later eSpeak NG; `acknowledgements.py check-app --app <Glyvox.app>`
refuses an app that contains them, and CI and release preparation run it.

## Output caps

A decoder that gets stuck repeating one phrase, or meets speech too dense for its
output cap, stops before the end of its window. What was said after that is never
decoded, so cutting the loop to one copy would hide missing speech. Whether the
decoder reached its cap decides, never the text: people repeat themselves too, and a
cap can cut speech that repeats nothing.

`LocalASRRecovery` serves every local engine. Decoding the same audio again gives the
same result, so it halves that window at the quietest point of its middle third, and
halves again while a part of 6 seconds or more still stops early, or comes back without
words although it holds sound: Whisper can judge a half full of speech to be silence. Other windows are
decoded once, as before, and the model and language stay the same. A shorter part that
still stops early fails the transcription with a localized message and keeps the
recording; Transcribe marks it and goes on instead (`media-transcription.md`). Recovery may add 30 seconds of decoding per transcription, or twice what
the stopped windows took on slower models (once in Transcribe, whose windows have a deadline).

| Engine | Cap for one decode | How Glyvox knows |
| --- | --- | --- |
| GGUF | Set by the runtime | Its status code |
| Qwen3-ASR (MLX) | 16 tokens per second plus 48, at most 1,024 | The runtime returns only text. Text long enough to have filled the cap is counted with the model's tokenizer; 90% of the cap counts as reached |
| Cohere Transcribe 2B (MLX) | 512 tokens | The runtime returns only text. Text that long is decoded once more with a cap of 504; a different result was cut |
| Whisper (Core ML) | 224 tokens with prompt and time marks | Tokens per decode. A decode stopped at a time mark goes on from there by itself |
| FireRedASR2 | 8 tokens per second | The result's token count |
| Parakeet (Core ML) | 150 tokens per 15 seconds | The result's token timings |

SenseVoice, Parakeet, Orukeet and Haas-ja on sherpa-onnx read every audio frame and
have no such cap, so live text that becomes the transcript is not affected. The
estimate that spares ordinary speech the extra Qwen and Cohere checks was compared
with both tokenizers on the reference texts and transcripts of `eval/mixed-asr`,
`eval/eja-asr` and `eval/intl-asr`. Check the caps against the runtime's source when
a pin moves.

## Repeated words

People say the same thing many times in a row, and most models then end normally and
write it about as often as it was said. Models that write word after word also invent
repeats and still end normally, so neither the text nor the normal end shows whether a
person said it (AD-271; measurements in `eval/mixed-asr/README.md`).

`LocalASRRecovery` listens again instead. When a finished window repeats one block often
enough (one character or word 8 times, two 6 times, longer blocks 4 times), it is halved at a
quiet point and both halves are decoded once more with the same model and language, only to
count the repeats. The first text stays exactly as it is when at least half of the repeats are
heard again and a person could say them in that time (13 characters or words a second).
Otherwise it keeps as many copies as were heard, and at least one. Listening again counts
toward the 30 seconds of extra decoding above and uses at most half of them, so a later window
that stops early can still be recovered. A ten-minute recording that repeats in every window
took at most 16 seconds longer on the measured Mac. Cancelling stops before the next decode. If the second hearing fails or its time is up, only a
repeat faster than a person can speak is cut to one copy. A cut is recorded on the transcript
(`repetitionTrimmed`) and logged without text.

| Engine | Long repeats |
| --- | --- |
| Qwen3-ASR, Cohere Transcribe, GGUF, FireRedASR2, Whisper in dictation | Heard again as above |
| SenseVoice, Parakeet, Orukeet, Haas-ja, Apple Speech | Kept as written, since they follow the audio frame by frame. Only a repeat above 20 characters or words a second, which nobody can say, is cut to one copy, without a second hearing |
| Whisper in Transcribe | Kept as written, because each word keeps its own time |

Speech without a long repeat costs nothing extra. With one, recognition takes about two to
three times as long. The check looks at the longest repeat of a window only. FireRedASR2,
Orukeet and Haas-ja were not installed when this was measured and follow the engines built
like them; Apple Speech was measured in English only.

## Pinned Qwen3-ASR and Whisper downloads

`PinnedHubModelCatalog` reads `local-pinned-models.json`: Qwen3-ASR 1.7B MLX 5-bit
and 0.6B MLX 4-bit, all seven WhisperKit variants, and the shared
`openai/whisper-large-v3` tokenizer files. Each entry has an immutable revision and
every file's byte size and SHA-256. `ModelDownloader` installs them file by file
through `ModelDownloadTransfer`, which checks size and digest before a file enters
the model folder. Loading Qwen calls speech-swift's
`fromPretrained(offlineMode: true)`, never its downloader. An ID without a pin is
refused.

Existing installs remain valid. `LocalModels` still judges completeness by required
files, without hashing gigabytes at every check. A repeated download keeps each
file that already matches its size and digest. A file with different bytes is
replaced only after verified bytes arrive. Download size labels come from the
manifest bytes (decimal units).

`scripts/pin-hub-models.py` regenerates the manifest. LFS digests come from the
Hub's LFS pointers. Small Git files are downloaded at the pinned revision, checked
against their Git blob IDs and then hashed. `--installed <Models folder>` compares
an existing installation read-only. The 2026-10-22 pins equal Hub `main` on that
date and match the installed copies measured in `eval/mixed-asr/`: Qwen 1.7B
`1645ca9`, Qwen 0.6B `bc441bd`, WhisperKit `0f63a78` (Turbo and tokenizer
compared byte for byte), tokenizer `06f233f`. Other Whisper variants were pinned
from Hub metadata and have not been downloaded. Moving a pin is deliberate:
rerun the script, review the diff and repeat the Qwen3/Whisper self-tests.

## Pinned sherpa-onnx, Cohere and SpeakerKit downloads

`PinnedModelArtifacts.swift` holds the other file-by-file downloads in the same form:
Parakeet, both SenseVoice models, FireRedASR2, Haas-ja, Cohere Transcribe 2B MLX and
the SpeakerKit bundles. Orukeet is the only archive left, also at a fixed revision
(`SherpaTranscriber.Model.source`). No model's main source is a GitHub release or a Hub
branch: the k2-fsa `asr-models` release replaces assets in place, and on 2026-12-14
that broke every new Parakeet download (AD-234). `PinnedHubModelTests` checks every
download address of every catalogue.

The ONNX files are the ones in the release archives used before, compared by SHA-256
on 2026-12-23, except Parakeet's. They download uncompressed, so a download is larger
than the archive was and equals the installed size.

Parakeet moved to the files upstream published on 2026-12-14, which keep 29
convolution layers of the encoder in full precision because the first INT8 export
dropped words (k2-fsa/sherpa-onnx issue 4509, pull request 4510). The decoder and
joiner were exported again; the tokens are unchanged. On 100 FLEURS test sentences
in each of six languages (sherpa-onnx 2.0.4, CPU), word error rate fell from 6.94%
to 5.35%: English 7.22 to 5.74, French 7.66 to 5.84, German 6.79 to 5.13, Spanish
4.30 to 3.89, Portuguese 5.78 to 4.99, Russian 10.68 to 6.91. Decoding was no slower.
An installed copy of the older files stays installed and keeps working: installation
checks look for the files, not their digests. Models offers the new ones instead (see
Newer files for an installed model).

Networks that block Hugging Face could still reach GitHub, so SenseVoice, SenseVoice
Cantonese, FireRedASR2 and Haas-ja keep their old release archive as a backup
(`fallbackArchive`). It is used only when Hugging Face cannot be reached, times out or
answers with a server error; a cancelled download, a full disk or a failed check stays
an error. A source that never answered is left at once; one that answered gets its
retries first (see Interrupted downloads). The archive passes the same size and SHA-256 checks before unpacking, so one
that upstream replaces installs nothing. Progress carries on from the bytes already
received, with the total adjusted. If both sources fail, the message says so and offers
a retry. A model without a backup also offers SenseVoice with its download size
(`ModelDownloadAlternative`): in setup and in Models, only after `DownloadError.unreachable`
and only when SenseVoice recognizes the chosen speech language, or the Mac's first language
under automatic detection. The user presses the button; nothing switches by itself, and the
unfinished download stays. The button downloads the release archive at once, without asking
Hugging Face again; Retry after that starts with Hugging Face as usual. Parakeet has no backup because its archive was already replaced, and no
third-party mirror is used.

A complete file that differs from its pin fails with `checksumMismatch` and is not
installed. That failure repeats, so its message, first-run setup and the `glyvox`
command point to another model or an update instead of a retry
(`DownloadError.retryCanHelp`). An interrupted transfer still offers one.

### Newer files for an installed model

A line under an installed model offers its newer files with their size (AD-402). Only the
person's press downloads them, and Home, setup and `glyvox doctor` say nothing: the older
files keep working, so nothing needs repair.

- `SherpaTranscriber.Model.olderFile` names one file and its exact older size. Only Parakeet
  has one: `encoder.int8.onnx` with 652,184,281 bytes; the pinned one has 653,312,901.
  `ModelFileUpdate(of:)` reads that size once, off the main actor, with the installed state.
  Any other size, or a file that cannot be read, offers nothing.
- Add an `olderFile` only when a pin moves to files that Glyvox measured to make fewer
  mistakes, with the source of that measurement. Models downloaded before their source was
  pinned at all (Qwen3-ASR, Whisper, Cohere Transcribe 2B MLX and SpeakerKit) may differ too,
  but nothing measured says the pinned files are better.
- `ModelDownloader.downloadNewerFiles` never marks the installed folder as unfinished. The new
  files stay among the partials until all have passed their checks, so the disk holds both
  versions for a while. Cancelling, a failure or a full disk leaves the installed copy as it
  was, and the next attempt continues.
- `AppContainer.downloadNewerFiles(of:)` waits until no dictation, recording, transcription or
  cleanup runs. `EngineFactory.exchangeFiles` then unloads the model inside its lease and swaps
  the two folders in one step (`renamex_np`, `RENAME_SWAP`), so no load finds files of both
  versions. A model that was in memory and is still the chosen one is loaded again.
- `ModelDownloadStore.Job.isUpdate` keeps a stopped update apart from a model that is missing:
  no failed state on Home, in setup or in the sidebar, and no other model suggested.
- In the command, `models list` has `updateAvailable` and `models download <id> --update` asks
  for the files.

`GLYVOX_RENDER_NEWER_FILES=offer|offline|refused` renders the line in Models.

### Interrupted downloads

`ModelDownloadTransfer` writes each file to `Models/.downloads/<SHA-256>.partial` and moves
it into the model folder only after its size and digest match, so an unfinished file never
counts as installed. The name is the digest of the finished file: bytes from Hugging Face
and from a release archive have different names and are never joined.

- A dropped connection, a timeout, HTTP 408, 429 and 5xx are tried again after 2, 5, 15 and
  30 seconds. Four retries without new data end the download; new data starts the count
  over. A source that never answered gets two, so a blocked host without a backup fails
  within a minute. The wait for an answer is 15 seconds, and for the next data 30.
- A retry, or a later download after quitting, asks for the rest with `Range`. A server that
  ignores it, or answers for another place or size, makes the file start over. A joined file
  with a wrong digest is downloaded once more as a whole before `checksumMismatch`.
- An answer that is not the pinned file, such as the page of a network that blocks the source,
  fails with `unexpectedContent` before a byte is written: another size, no size while a
  partial exists, or an HTML page. The partial stays and Retry continues it. Only bytes that
  were written and fail their digest are deleted.
- Before any request, the bytes still missing plus 500 MB have to fit on the disk. An
  archive also counts 1.5 times its size for the unpacked files.
- Partials go when the model is installed or deleted, at reset, and at launch after seven
  days without new data. Nothing continues by itself after a relaunch.
- Paused and failed rows on Mac and iPhone delete what is on disk (`ModelDownloadStore.discard`),
  and so does `glyvox models delete`.

`ModelDownloadStore.Job` reports a gap (`isStalled`) after ten seconds and the time left from
the speed of the last ten. Tests script the server with `FakeDownloadSource` and inject the
pauses, the clock and the free space, so none of them waits or downloads.

`ModelDownloadState` decides what a page says: on its way, failed with a reason, or paused
with the part already on disk (`ModelDownloader.savedFraction(of:)`, also after a relaunch).
Models shows it in place of the rating and size columns, setup above its footer buttons, and
Home on the Speech row, which stays a setup step until the model is installed. A failed
download of a model dictation does not use only shows Model Not Downloaded in the sidebar
until Models has been opened. Retry appears only where it can help. Renders take
`GLYVOX_RENDER_DOWNLOAD=stalled|paused|offline|unreachable|busy|space|refused|intercepted|preparing|unpacking`
for Models and the `onboarding-*-downloading` pages.

## Switching, stopping and deleting

At most one speech model is in memory. Native code can ignore a request to stop, so a load that
was cancelled or passed its 120 seconds is retired: its files stay protected until it returns,
and other models can load meanwhile. Choosing that same model again waits outside the lease for
the old load to return, at most 120 seconds more, and then loads a fresh copy (AD-323). Only
after that wait does it fail, and that reason goes as soon as the old load returns.

- On a Mac, a request to an online service neither waits for the model in memory nor unloads it,
  so a dictation runs while such a request waits for its answer (AD-423). The model goes when it
  is idle, when the chosen model changes, or under memory pressure, also while Transcribe works. A
  custom server on this Mac takes turns with the models, since it needs the same memory. iPhone
  unloads the model at the first online request, because only the idle limit would do so there.
- An unfinished download never counts as a model: every engine checks the marker as well as the
  files, and a finished model is never downloaded again or marked unfinished.
- A model that arrives while dictation or Transcribe is busy loads when that work ends, if it is
  still the chosen one. A finished download also clears an earlier failure of that model.
- The idle check does nothing while a model loads or transcribes; queueing it would cancel the
  live text being decoded.
- Models and `glyvox models delete` share `AppContainer.deleteSpeechModel`. It refuses a model in
  use, downloading, loading or needed by a transcription, takes a loaded one out of memory first
  and checks again before it deletes. The last Whisper model takes the shared tokenizer with it.

`ModelSequenceTests` runs random orders of downloads, network failures, loads, switches,
dictations, deletions, idle and memory-pressure unloads, resets and relaunches through the app's
own stores, over tiny files and fake engines. `GLYVOX_LONG_TESTS=1` runs 500 of them, and
`GLYVOX_SEQUENCE_SEEDS=<first>-<last>` repeats some. After each step it asks the engine
factory whether a request is still on its way: a load changes nothing that people see until it
reaches its model, and on a busy Mac a wait that only looks for changes ends before that.

## Time limits for Apple Speech

macOS runs Apple Speech, and it can stop answering, even when cancelled. `AppleSpeechDeadline`
bounds every wait for it (AD-407):

| Wait | Limit | When it passes |
|---|---|---|
| Finishing live text after release | 10 s plus a tenth of the recording | The whole recording is transcribed again |
| A whole transcription | 60 s plus the length of the recording | It fails, and the audio is kept for retry |
| Whether the language is installed | 10 s; 2 s before the microphone opens | It counts as installed; transcribing checks again and gives the reason |
| Which languages there are | 5 s | The transcription setup keeps the list it has; a command gives the reason |

`OperationDeadline` lets go at once and drops a late answer, so the engine lease is free for a
retry or another model. Loading or using another model asks Apple Speech nothing: the system
keeps its model, so there is nothing to unload. Every transcription has an analyzer of its
own, so nothing has to be retired as a stopped model load is. Time asleep does not count, and
neither does the time iOS keeps the app stopped in the background, except for up to five seconds
each time (AD-419).

On a Mac these install a missing language:

- Choosing Apple Speech or another language for it, Load Model on Home, Download in the
  transcription setup, Install Language for live text, and `glyvox models load` or `download`.
- Starting a dictation, before the microphone opens, when macOS says that the language is
  missing. An app rule or a profile shortcut can choose a language that nobody loaded. The
  recording window shows Loading; if the installation fails or is cancelled, nothing is recorded.
- Retrying a kept recording.

Speech that was just recorded never waits for a download. When its language turns out to be
missing, dictation keeps the audio and says to connect to the internet and retry. On a Mac, Transcribe
installs only in its setup, and otherwise fails with the message for a model that is not
downloaded. None of the limits above applies to a download; where it runs as a model load, the
120 seconds of a load do. iPhone also installs the language when a dictation or a transcript in
Transcribe needs it.

The numbers are estimates from one Mac, not measurements of a slow one: finishing took 0.04 to
0.12 s for a few seconds of speech and 0.76 s for 85 s. Carried on in a straight line, ten
minutes would take about 5.4 s, against a limit of 70 s. A whole transcription may take as long as
the recording itself. Both stay below the limits Transcribe sets for a section and a window.

## SenseVoice artifacts

Two sherpa-onnx SenseVoice models exist, each pinned by revision, bytes and SHA-256:

- **SenseVoice** (`senseVoiceMultilingual`, catalogue `sherpa:senseVoiceMultilingual`,
  engine `sherpa-onnx:senseVoiceMultilingual`): the original FunAudioLLM
  SenseVoiceSmall, `sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17`,
  239,549,735 bytes. Mandarin, Cantonese, English, Japanese and Korean.
- **SenseVoice Cantonese** (`senseVoice`, catalogue `sherpa:senseVoice`, engine
  `sherpa-onnx:senseVoice`): `…-int8-2025-09-09`, converted from ASLP-lab WSYue-ASR
  `sensevoice_small_yue`, a Cantonese fine-tune, 237,431,441 bytes. Through 0.11.0
  this was the only SenseVoice, so its raw values, engine ID, folder and Transcribe
  `LocalModel` raw value are unchanged: existing app defaults, profile bindings,
  history engine IDs and saved documents keep the same model and files. Its
  language policy offers Cantonese, Mandarin and English; Japanese and Korean are
  rejected with a Models recovery message (AD-083: no kana, CER 76% and 77%).
  It is retired: Models, Profiles, onboarding and Transcribe list it only while it
  is in use (app default, profile binding, installed or downloading).

The AD-083 follow-up (`eval/eja-asr/` and `eval/mixed-asr/`, 2026-10-24) measured
both through the app. The fine-tune was under one point better on FLEURS
Cantonese and worse on Mandarin, English, Japanese and Korean. Preparation builds
the SenseVoice recognizer for the language the recording will use
(`SherpaTranscriber.anticipate`), so an explicit language does not rebuild it on
the first dictation and live preview finds it warm; a later language change
still rebuilds it.

Offline decoders split long audio with `AudioChunker`: windows never exceed the
engine's limit, the last window keeps at least 3 s (the previous cut moves
earlier instead), and `TranscriptJoin` puts the texts back together. It
decides only the space at each seam and changes no word or mark. Chinese, Japanese, Thai,
Lao, Khmer and Myanmar meet without one, nothing goes beside full-width marks, and a closing
mark stays with the word before it. Between those scripts and Latin letters or digits, the
seam follows the spacing the same recording already shows, since models differ
(`eval/chunk-joins`). Everything else, Korean included, keeps one space. Live text, cloud
messages and Transcribe segments use the same rule. The casing and final mark that
SenseVoice and FireRedASR2 output needs are added once, after joining. Live text
that becomes the transcript is joined in that one step too, from all its windows
and only if they hold the same samples as the finished recording cut again;
otherwise the whole recording is transcribed (AD-421).

On real speech a cut adds 0.3 to 0.9 errors, mostly away from the seam. Searching further for a
pause, windows of 30 to 90 seconds and overlapping windows were each measured and did not do
better overall, so both stay as they are (`eval/chunk-joins`, Real speech).

## Recommendations and tiers in Models

New setups preselect Cohere Transcribe 2 Nano (GGUF, about 528 MB) when it
supports the primary system language (`ASRConfig.firstRunModel`). Otherwise, and
for the alternatives in onboarding and the ranking in Models,
`LocalSpeechRecommendation` (Core) picks a model from the primary system language
and physical memory (AD-074). The choice is data:
`LocalSpeechRecommendation.rules` holds one measured rule per language (the
choice above the memory threshold, the choice at or below it, each alternative's
Models label, curated shortlist extras, whether the recommendation measured as
the most accurate, and its evidence); `unmeasuredRule(for:)` is the default for
every other language. Chinese gets Qwen3-ASR 1.7B, with
SenseVoice as the smaller alternative. On 8 GB or less the order reverses.
English gets Parakeet TDT v2 (Core ML) on every Mac, with Qwen3-ASR 1.7B as the
multilingual alternative. Japanese and Korean get Qwen3-ASR 1.7B with Whisper
Large v3 Turbo as the lower-memory alternative; on 8 GB or less the order
reverses. These come from AD-083 (`eval/eja-asr/`, FLEURS read speech).
AD-098 (`eval/intl-asr/`, FLEURS) gives Spanish, French, Portuguese, Russian,
Arabic, Hindi and Indonesian Qwen3-ASR 1.7B. On 8 GB or less, Spanish, French and
Portuguese get Parakeet TDT v3 (Core ML), Russian GigaAM v3 E2E RNN-T (GGUF) and
Arabic and Indonesian Whisper Large v3 Turbo, each with Qwen3-ASR as the
alternative; Hindi keeps Qwen3-ASR on every Mac because every Whisper model
doubled its errors. Models that need an explicit speech language (Canary,
Cohere Transcribe 2B MLX and Arabic) are never first-run choices. Other languages
get Whisper Large v3 Turbo, with Parakeet TDT v3 (European languages) and Whisper
Large v3 in Models. Qwen3-ASR 0.6B is
never the lighter default because it can loop until its token cap and spike
memory. Each onboarding choice shows its download size and a one-line trade-off that depends
on the label its rule gives it; "Most accurate for <language> in Glyvox's tests"
appears only where the rule records that measurement.

By default the local table shows a compact set (AD-071): "Recommended for your
language" lists `LocalModelShortlist` for the system language and memory (the
`LocalSpeechRecommendation` model first, then at most two curated Verified
alternatives that differ by size, speed or language reach), followed by "Your
models": the app default, the active profile's speech model, installed models and
running downloads the set does not already show. "Show All Models (N)" below the
table reveals the full list with the provider filter and is remembered in
`AppSettings.showsAllLocalModels` (key `models.showsAllLocalModels`, outside the
`settings.` keys). The compact set shows all of its rows without an inner scroll
unless it exceeds six rows. Searching always searches the whole catalogue,
including language names.
The full list opens with the same "Recommended for your language" rows, then
Verified and built-in models, then a collapsed "Experimental models (N)"
disclosure. Searching includes Experimental rows without a click. While collapsed,
the group still lists the Experimental models the user relies on, so a selected
or downloaded model never disappears behind the disclosure. Each row shows one
strength label (the recommendation reason or the alternative's role, such as
"Smaller and faster", "Uses less memory" or "More accurate, uses more memory";
Qwen3-ASR 1.7B elsewhere shows "Best for mixed Chinese and English" to users with
a Chinese language), then an Experimental tag where it applies, runtime tags and a
language tag such as "30 languages" or "English only". The tag's tooltip lists every supported
language (the user's language and English first). The row's info button shows the
model's details on hover and, on click, opens a sheet with those details, the
user's languages first and then every language A to Z. Clicking anywhere else in
the row chooses an installed model. `ModelCatalogue.verificationEvidence` lists the Verified
IDs with their sources: the 18 choices that were actually downloaded, loaded and
used for transcription in the 2026-10-12 local coverage verification, plus
SenseVoice Cantonese, FireRedASR2, Qwen3-ASR 1.7B/0.6B and Whisper Large v3 Turbo from
`eval/mixed-asr/`, and the seven models added on 2026-12-16 (AD-170). Parakeet TDT
v2, Parakeet Japanese and Whisper Large v3 cite `eval/eja-asr/`, the multilingual
SenseVoice the 2026-10-24 follow-up in both studies, and GigaAM v3 E2E RNN-T
`eval/intl-asr/`. Promote a model only with the same kind of evidence. The
`models-performance` fixture rejects IDs that are not in the catalogue and
shortlist models that are not Verified. Renders accept
`GLYVOX_RENDER_SYSTEM_LANGUAGE`, `GLYVOX_RENDER_MEMORY_GB`,
`GLYVOX_RENDER_SHOW_ALL_MODELS=1` and `GLYVOX_RENDER_SHOW_EXPERIMENTAL=1`
(which also shows all models).
