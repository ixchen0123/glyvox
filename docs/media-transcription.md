# Media transcription

Imported audio and video become `TranscriptDocument` records in Transcribe.
`MediaJobRunner` owns their processing independently of dictation: it never
inserts text at the cursor or adds to dictation statistics. The import sheet
captures the output type and processing choices for that job.
Its immutable presentation payload contains the chosen file or recording, so the
first opening cannot race an empty selection. Further transcriptions create versions
without replacing text. An active-job card remains visible even when search or
pagination hides its row.

Transcribe on a recording starts at once with what the sheet preselects: Text only,
the active profile's speech model and no refinement (`AppContainer.startTranscription`).
The sheet opens instead when it has something to ask: the model would upload audio,
is not downloaded or cannot run as set up, or the sheet last started With timestamps
(`AppSettings.transcribesWithTimestamps`, which also preselects it). When that is known
without reading the disk, the button reads Transcribe…. Transcription Options… in the
actions menu, named New Transcription… once the recording has a transcript, always opens
the sheet, and so do imports. A finished recording offers
Copy beside Open Transcript. Its card shows the playback position only after the
recording was started; until then the duration is in the metadata line.

## Progress and time left

Local models report each finished window through `DecodeProgress`, a task-local value
that `AudioChunker` calls (Apple Speech: the end time of each result). `MediaJobRunner`
binds it around every decode, so files shorter than one section show progress too.
Reports only move the display: checkpoints, section bounds and Resume are unchanged.
The bar never moves back when audio is decoded twice, starts at the checkpoint on
Resume, and shows no percentage before the first window. Cloud requests report nothing
until a section is saved.

The time left (`TranscriptionPace`) appears once at least six seconds of decoding are
measured and follows the last minute's speed. Loading the model, skipped silence and the
part finished before Resume never count as speed. It stays hidden while refinement or
speaker detection still follows, whose length is unknown. There is no elapsed time. The
wording is the model downloads' own (`DownloadText`), and `transcribe` queue cards and
the transcript editor show the same line.

## Input and storage

- Import one file through Transcribe → Import or file
  drop. Record Audio opens audio capture from that page. AVFoundation
  must decode exactly one audio track. Multiple-track files are rejected with an
  instruction to export the desired track separately.
- Both source duration and decoded audio must be positive and at most two hours.
  Glyvox reads the file once for its exact length, since AVFoundation otherwise guesses
  it for an MP3 or AAC file that does not state one (AD-397). An MP4, M4A or MOV file cut
  off before the end of its audio is refused as incomplete. A cut-off MP3, WAV or FLAC
  file is imported up to where it ends, and the transcript marks the missing end.
- `StatedLength` reads what a file says about its own size: the `Xing` or `Info` header of
  an MP3, the `data` size of a WAV, the sample count of a FLAC. A file counts as cut off
  only when it is shorter than that size (FLAC states no size) and its decoded sound ends
  at least one second before the stated length. A whole file must never be called
  incomplete, so everything else says nothing: an MP3 without that header, a WAV size of
  zero or near 2 or 4 GB, RF64, compressed WAV, AAC, AIFF and CAF. An editor that cuts an
  MP3 without renewing its header leaves a wrong length, which Glyvox believes.
- Several MP3 files joined into one are decoded one after the other, each with its own
  rate and channels, since the system stops after the first. Tags and padding after the
  sound are no further file. Where one of them cannot be read, the others stay: silence as
  long as it states keeps their times, and the transcript marks the place. One that states
  no length leaves nothing to mark. Only when none can be read is the file read like any other.
  The decoder writes a managed 16 kHz mono, 16-bit PCM WAV through bounded buffers.
  It does not play the source or modify the original file.
- `RecordingAsset.source == .imported` keeps this WAV independent of dictation's
  Keep recordings setting. It remains until explicit audio removal. Deleting a
  transcript keeps its recording; deleting audio clears the document's recording
  reference while retaining its text. External originals and exported copies stay.
  On iPhone, which lists no recordings of their own, deleting a transcript deletes
  its recording too (`deleteDocumentAndRecording`, AD-320). While it is being deleted,
  which can wait for an online service, it cannot be resumed or played; a deletion
  that fails gives everything back with the reason.
- The `mediaDocument` table stores indexed title/text plus a versioned document
  payload. Updates require the current revision, so a stale editor or callback
  cannot overwrite a newer document or recreate a deleted one.

Saved [audio recordings](meeting-recording.md) reuse the import sheet after
capture stops. New and recovered recordings retain a 16 kHz stereo WAV with
the same microphone-plus-app mix in both channels; older saved WAVs retain their
original channel layout. Local processing averages the channels when reading
samples, so it accepts both formats without inferring speaker identity from a
channel. The existing whole-session SpeakerKit memory check still applies.
Audio capture itself performs no transcription or upload.

See [recording storage](recording-storage.md) and [data cleanup](data-cleanup.md)
for shared storage and deletion contracts.

## Text only (default on Mac)

Text only snapshots the active dictation profile, its speech override, language,
vocabulary and Chinese script. A separate review-only worker calls the shortcut's
`DictationPipeline.process` with the shared engine factory. It receives samples
directly, without live capture, streaming reuse, an app target, context, delivery,
recovery UI or dictation history. It follows dictation's silence policy. Refinement
starts off and is offered when the active profile and provider support it.
Original keeps recognition output and Edited starts with the processed result.
The sheet distinguishes local processing from provider uploads, identifies the
selected model and explains the time cost of loading, speaker analysis and refinement.
Model examples are indicative. The active job shows its stage, progress and, once
measured, the time left.

The worker receives one recording up to ten minutes. Longer inputs use bounded
reads and quiet cuts, checkpointing each completed section with its exact frame
offset. The speech of a section may take 120 seconds plus one and a half times its
length, and at least five minutes, with loading (AD-396). Apple Speech has a shorter
limit of its own (AD-407, `docs/local-speech-models.md`). Resume requires
matching profile ID, speech engine, language, script and refinement selection.
The profile contents and dictionary are read anew on resume. Uploads and
refinement require confirmation again.

The recognized words of a section are saved, with the Chinese script and Vocabulary
applied, before they are refined (AD-413). `unrefinedTurn` names them until refinement
ends. Paused, quit or cut off in between, Resume refines those words and never sends
their audio again; only a section whose speech was not finished is sent again.
One that fails or takes too long has ended: the recognized words stay, the notice says
why and Resume does not try again.

Refining a section has more time than a dictation, where someone waits to paste: the
chosen limit plus a second for every 15 estimated tokens, at most 300 seconds unless the
person chose more (AD-440, `RefinementParts.timeLimit`). Apple Intelligence also gets a long
section in parts, since ten minutes of speech fill its room and take it minutes to write.
`RefinementParts` cuts them in equal shares where a sentence ends, else after a comma or another
pause, else after a word, never inside a number, and joins the answers with `TranscriptJoin`. A part is at most about 830 estimated tokens, measured with the real
model in nine languages: parts of 300 condensed an English meeting into a list and lost
almost half of it, while larger ones would not fit macOS 26 with the rules. Measure every
language again before changing it. Each finished part is saved in `refinedPart`, which Resume goes on
from; it is never shown or exported, and goes when `unrefinedTurn` does. A part that fails
keeps its own recognized words, and the others are still refined. `refinementOutcome` remembers
across parts, sections and pauses whether some words were refined and why others were not, and the
finished transcript says that part of the text, or all of it, is as recognized. Only plain cleanup is
divided: a profile with a task or instructions of the person's own gets all of the words
at once, as every other provider does. History's Retranscribe and `glyvox refine` follow the
same rule, since nobody waits to paste there either; the command returns refined text or an
error, never a mix. Claude gets room for an answer as long as the words
(`AnthropicRefiner.answerTokens`): with the cap of a short dictation it stopped in the middle,
and the whole answer was discarded.

Meanwhile the page, Copy, exports and the `glyvox` command show the recognized words
of a paused transcript. Editing that passage with `glyvox transcripts edit` settles it,
so Resume does not replace the edit.

When a dictation or a recording begins, the queue stops at its last checkpoint. A section
that an online service already has in full is finished first (AD-423): `SpeechUploads`
follows its uploads, the words are saved beside the dictation, and the file then pauses
before it refines them or sends the next section. A section still being uploaded, a custom
server and an upload whose service asks for more audio stop as before, and their audio is
sent again later. A timed transcript stops as well, but Soniox keeps its file and job:
Resume reads that job, and only a recording that was still being uploaded is sent again. A service that fails meanwhile has failed: nothing is
sent again without the person. Quitting, a cleanup, Reset, cancelling the job and work in
the Transcribe window end the wait at once.

## A service that refuses the queue

When a file fails for a reason that the next one would meet as well, the queue stops there
instead of marking every file as failed (AD-431). `TranscriptionHold.cause` decides, and in
doubt the file simply fails: a damaged file, one without sound or a language the model lacks
says nothing about the others, and neither does a job that the service no longer has. The files keep `queued` or `paused`, and the hold is saved in
the queue's list with its reason, the time of the next try and how often it has tried.

| Reason | What happens |
| --- | --- |
| Rate limit, connection lost, a service that is down, a model still being unloaded | Tries again by itself after 1, 2, 5, 15 and 30 minutes, or later if the service names a time in `Retry-After`; at most two hours of waiting in all, then a person continues |
| Missing or refused key, empty account, missing model or refinement provider, full disk | Waits until a person continues. A key saved meanwhile starts nothing: Glyvox does not watch the Keychain, and the card says to press Continue |
| No network on this Mac | Goes on by itself when the network is back, however long that takes, and counts no try |

The next try is another file's when one with the same setup waits, so a file whose upload always
breaks off keeps no other waiting.

A hold covers only the files that would meet the same problem: the same service, server
address and key, for a rate limit also the same model. Files that use a model on this Mac or
another service go on.

Audio that a service may already have charged for is never sent again by itself. That file
fails with its reason, and only Retry sends it again. The files after it have not been sent, so the queue tries
the next one after 5 minutes and one more after 30, then waits for a person. A Soniox job
whose number is saved is only read again.

A file that gets through ends the hold and its count. One section that gets through starts the waits
from the beginning, but failures that may have cost still count: otherwise a service that fails in
the middle of every long file would be paid for a part of each. Continue in Transcribe, `jobs resume`
and `jobs retry` end it at once, and so does a change of the model or server the files use.
Adding files ends one that waits for a person, unless a try could cost money. The times are dates,
so a wait that ended while the Mac slept or Glyvox was closed is over at once, and a clock set
back never makes a wait longer. While files only wait, the Mac may sleep.

## What is stored

No credentials, prompts or dictionary entries are stored in the selection.
Older documents with no dictation selection continue on their timed path.

Copy and TXT contain only text. JSON includes the original and edited sections
with their processing bounds. There are no inferred word times, subtitle formats
or speaker controls. Meeting summaries omit the speaker prefix for this path.

## With timestamps · local processing

The job captures one of 100 local model choices: Whisper Large v3, standard and compressed Turbo,
Qwen3-ASR 1.7B (5-bit) or 0.6B (4-bit), Cohere Transcribe 2B (5-bit),
SenseVoice Small, SenseVoice Cantonese (retired: offered only while selected), FireRedASR2, Parakeet TDT v3, Apple Speech, or one of the
76 pinned GGUF models from `GGUFModelCatalog`, eight Parakeet/Ultra/Redux/Phonon
Core ML choices, four English-only Distil-Whisper choices, Orukeet or Haas-ja. These share their exact
Models/Profiles artifact, language policy and download transaction. GGUF inference
uses transcribe.cpp; native diarization is disabled and word timestamps are not
implied by a model name. No selection follows later dictation-setting changes.
Legacy payloads without the added selection retain Whisper Turbo. Exact model
IDs and language capabilities come from `MediaConfiguration` and
`SpeechLanguagePolicy`; Cohere requires a language and Apple uses its displayed
locale. Parakeet does not support Chinese.

Speech and SpeakerKit downloads are explicit actions inside transcription setup;
the selected source and options remain in the sheet. Apple checks actual language
asset readiness, and media inference refuses to install missing assets implicitly.
Switching to Apple maps the current language to its displayed locale and clears
the old language hint.

The active job shows the local model name and loading state during preparation.
On macOS a cold media load of standard Whisper Turbo uses CPU/GPU for its audio
encoder to avoid lengthy Neural Engine compilation. A loaded model stays in use.
Each local window, including a language-lock retry, has a 180-second deadline
including queueing and the existing 120-second model load limit. A timeout leaves
the last complete checkpoint available for Resume and discards late results.

While an import, a transcription, a summary or the queue works, Glyvox holds off idle
system sleep, on battery too (AD-410). Displays still go dark, and closing the lid or
choosing Sleep still works. The queue lets go while it waits for a dictation, once a section that a service
still has is saved. The limits
on speech recognized on this Mac do not count time asleep, so it goes on after the Mac
wakes. An HTTP request for refinement or a summary does count it, to a server on this Mac
too: such a passage keeps its recognized words, and such a summary its finished sections.

On iPhone, Transcribe asks for no background time, so iOS stops it soon after the app leaves
the screen, and it goes on when the app is open again. Time stopped takes at most five seconds
from a limit on this iPhone's own work (AD-419). Soniox goes by the clock: its two hours pass
meanwhile, its job is then asked about once more, and Resume reads the same job. Only an upload
that was cut off starts again.

Settings → Experimental features → Identify speakers is off by default.
It exposes a separate, initially off choice on timed imports and recordings
(local and Soniox). Off suppresses speaker downloads and new speaker analysis.
In-flight work keeps its configuration. A paused speaker job offers Resume
Without Speakers when the experiment is off. A Soniox job already submitted
keeps its server-side options when its result is retrieved. Existing labels,
edits, transcripts and exports remain accessible in both states.

Local speaker identification defaults to Auto. An optional count (1–12)
belongs to this timed version alone and guides clustering. It cannot guarantee
that a brief or overlapping voice is recognized. It does not configure Text only
or a cloud provider. Existing documents without a count retain Auto.

For 30–300 seconds of audio, Auto can recheck a single cluster if separate
windows show sustained evidence of multiple voices. A forced pair must
have two seconds of activity each and both must be supported in separate
windows. A brief A–B–A or edge change can split existing speech only when
multiple local predictions agree before and after level adjustment. Sparse
evidence can instead trigger one level-adjusted Auto retry for a single
cluster or a dominant pair with evidence of a third speaker. Each original
speaker needs a distinct match and the extra voice needs independent solo
speech. These checks never alter the recording or the ASR input.

On Apple silicon, Auto can recheck a single remaining cluster in 30–90
seconds of audio with the installed embedder. It looks for one short change
supported by both two- and three-second windows relative to the rest of the
clip. It uses only existing speech intervals. Features remain in memory
and the last input is aligned to the recording end to exclude padding.

When a session is dominated by one speaker, a persistent change inside
that label can prompt a check with one additional cluster. Auto requires
local predictions to agree, a long turn on each side, distinct speaker
centroids in the retry and a matching timeline for every other speaker.
An unsupported count increase leaves the original labels intact.

A one-second duplicate at the last chunk boundary requires local continuity and a second pass with a shifted
boundary before joining the labels. If the duplicate moves with the model
chunk on the second pass, a third offset must confirm both joins and preserve
all other speakers. For a returning speaker, a duplicate
onset near the boundary also requires the intervening speaker to remain
distinct in the second pass. The checks reuse the downloaded models,
do not store voice features, and leave the first result intact on an optional
check failure. Intervals are clipped to the document, excluding model padding.

Whisper reads at most 31 seconds to select a quiet boundary and decodes at most
25 seconds, retaining native word timestamps. Optional SpeakerKit runs afterwards,
unloading speech models and clustering the whole session. Other engines identify
speakers first and checkpoint those intervals before ASR. `MediaSegmentPlan`
builds whole speech turns with integer-frame offsets. The worker cuts them, or the
whole recording without speakers, like Whisper's windows: it reads up to 31 seconds,
never past the turn, and cuts at the quietest point of the last six seconds before 25
(AD-392). The last window of a turn over 25 seconds keeps at least one second. The plan keeps
the longest active utterance as the estimated primary speaker, retains an overlap
warning, and joins same-speaker pauses up to 0.5 seconds without crossing another
speaker turn. Tiny overlap edges therefore stay in their utterance context.
When a long turn spans several decode windows, only windows containing
simultaneous speech carry the overlap warning.
Unassigned speech activity is transcribed as Unknown. Uncovered regions are not
decoded separately; no detected regions offers Without Speakers recovery instead
of a false empty success. This does not separate simultaneous voices. Without
speaker identification, engines use bounded unlabelled windows and require no SpeakerKit.
Only exact digital silence is skipped by the ASR adapter; quiet nonzero speech is preserved.
The editor offers detected speakers even if they were heard only during
overlap. This lets the user correct attribution without duplicating words.
In the Edited view, a passage's speaker menu can reassign all passages
currently using that speaker ID, including other pages. Original IDs,
words, times and edited text are preserved. Undo affects only the latest
batch, excludes subsequent manual assignments and expires on successful
save. It does not update a previously generated summary.
When different speaker IDs in the chosen version share a name, copy, TXT,
SRT, VTT and summary input distinguish them by ID. JSON retains the IDs
and the names people gave.
An empty speech plan cannot count as completed speaker detection. Resume
also re-runs detection for an old empty or entirely unassigned checkpoint.
If word recognition finished before speaker detection failed, retry keeps
the words. A sequential change within a word is not simultaneous speech.

Under Auto each segment identifies its own language, except segments shorter
than four seconds: once longer segments show the recording's language
(`MediaLanguageLock`), shorter ones use it and the short ones decoded before it
was known are decoded again, so a short reply is not written in another
language. Segments are separated by the same rule as decode windows
(`TranscriptJoin`, `docs/local-speech-models.md`), decided once the next segment is known.
A new timed transcription also captures the Chinese script setting
(`MediaConfiguration.chineseScript`), on the Transcribe page and from the command
line alike. `TranscriptDocument.rebuildTurns` converts each whole turn to
`ASRConfig.effectiveChineseScript` and stores the result as the turn's edited
text, so the Edited view, Copy, TXT, SRT, VTT, summaries and commands all use the
chosen script; Original, `originalWords` and every time stay as recognized.
Mandarin, Cantonese and Auto are converted, other speech languages are not. Text
with kana is never converted, and under Auto a recording that is mostly Japanese
keeps its kanji-only turns too. Resume uses the script saved in the document, so
one transcript never mixes two settings. Documents without a saved script,
including unfinished ones from earlier versions, keep the script they were recognized in.

`ChineseScriptConverter.written` converts everything a person receives, here and in dictation,
live text and `glyvox refine` (AD-404). It judges each sentence alone: one that is already in the
chosen script keeps the characters both scripts write (范老師, 干貝, 相片, 大阪), and one with a
character that only the other script writes is converted as before. A Vocabulary spelling written
in the chosen script keeps its characters wherever it occurs; one written in the other script is
converted with its sentence. `convert` remains for comparing two texts.

Vocabulary comes last, as in dictation (AD-394): `rebuildTurns(vocabulary:)` applies
`DictionaryPostProcessor` to each whole turn after the script, for local models and
Soniox alike, and stores the result as the edited text. Words, times and Original stay as
recognized. Vocabulary is read the moment a transcription or Resume is asked for, before a
file is imported, and for a queued file when its turn comes. Later changes belong to the next
one. It is not saved in the document, so Resume uses the entries of that moment for the whole
transcript. A finished transcript never changes with Vocabulary; transcribe the recording
again for new entries. Because a running transcription writes every turn again, only finished
ones can be edited, in the app and with `transcripts edit`. Vocabulary is not sent to the
speech model here.

Core ML (FluidAudio) windows shorter than 0.3 seconds get trailing silence.

These additional engines return **segment timing**, not measured word timing.
Each decoded segment retains its full text and audio bounds; JSON marks its
`timing` as `segment` and the editor identifies segment timestamps. Partial
segments are never checkpointed after cancellation. Each completed slice saves
text plus the next offset atomically; Resume reuses the saved model, language,
speaker intervals and offset. It neither renumbers speakers nor changes engines.
The segment also stores the pauses of at least 0.2 seconds found in the same
decoded samples (`TranscriptWord.pauses`, in recording time). They are measured
from the audio level only, relative to that segment's own noise floor and speech
level. Only subtitle export reads them; JSON export leaves them out. Documents
saved before 0.33.0 have none and stay valid, and Resume adds them only to the
segments it decodes.

SpeakerKit's whole-session memory preflight requires available free plus inactive
memory above `duration × 16,000 × 4 × 4 + 1,500,000,000` bytes. Workers are bounded;
this remains an estimate, not a guarantee that every two-hour file fits every Mac.
Speaker IDs are estimates, never inferred personal names. Failed speaker detection
has Resume and Without Speakers actions, including before any text exists. If ASR
already finished, Keep Transcript completes the existing text without detection.
The editor and History check that managed audio is available before
offering Resume or Without Speakers. Refresh checks a restored file.
The runner checks again before changing the saved configuration. Keep
Transcript remains available for finished recognition even if the audio
has gone away. Cancelling an import before document creation leaves no
resumable checkpoint and shows no pause notice.

## Passages the model could not finish

A local model that reaches its output cap leaves speech undecoded; see Output caps in
`local-speech-models.md`. Dictation fails there and keeps the recording. A long file
would stop at the same place on every Resume, so Transcribe marks the passage and goes
on. `TranscriptionHints.marksGaps` asks for it, on both the text-only and the timed path.

- Only an unfinished passage is marked. Cancellation, a model that will not load,
  timeouts, storage and network errors stop the job as before.
- `TranscriptDocument.gaps` keeps each start and end in recording time. It is optional:
  documents without gaps are written as before, and older ones open unchanged. A turn
  never spans a gap.
- A transcript of nothing but gaps fails. Its progress is cleared, so Resume starts over.
- A job that stopped at such a passage before gaps existed finishes on Resume.
- `TranscriptDocument.passages` gives turns and gaps in reading order. The editor lists
  a gap as its own row that plays the audio there. Copy, TXT and the `glyvox` command
  write a mark with its times; JSON adds `gaps`. `text` and `originalText` stay the
  words alone, so search and previews never read a mark.
- What an imported file itself lacks is a gap from the start (AD-397): the end of a cut-off
  file, from the end of its audio to the length it states, and a part of a joined MP3 that
  cannot be read. `TranscriptDocument.missingFromFile` names those gaps too. They are saved
  with the new document, stay apart from failed passages, survive Resume, a queued file that starts over and further transcripts of the
  same recording, and do not make a transcript without words fail. The editor does not
  play them. Once the last transcript that held them is deleted, a new one cannot know.
- Subtitles never show a mark as speech: VTT lists gaps in a `NOTE` comment, and SRT has
  no comments, so there only the app and the command report them.
- A summary request marks the place and forbids guessing, and the saved summary ends
  with a line saying that it may be incomplete.
- Saved audio transcribed for a single text (`history retranscribe`) has no place for a
  mark and still fails.

`GLYVOX_RENDER_MEDIA_GAP=1` shows a gap in the transcript renders.

## With timestamps · Soniox processing

Timed cloud processing requires choosing Soniox and confirming Upload and Transcribe. The sheet
states that audio leaves the Mac, the user's API key is used, charges may apply,
and a local WAV remains. A Model row offers Soniox v6 and v5: the one last chosen for
Soniox, or none until the person chooses. A transcript saved without a model
(`MediaConfiguration.sonioxModel` is nil) used v5 and is resumed with it. The long-file adapter uploads from a staged multipart
file, then creates an asynchronous job with the captured language and optional
speaker identification.

The document saves returned file and job IDs before the next request. Resume
reuses those IDs instead of uploading again. A job that Soniox reports as failed, no longer
has, or whose text it has removed is replaced by one new job on the same upload (AD-412):
once for each Resume, and only after `cloud-copies.json` names the old job or Soniox
deleted it. The recording is uploaded again only when Soniox no longer has it or could not
read it. A timeout, a lost connection, a rate limit or a refused key keeps the job. Soniox returns the whole text at once, and
one save stores it as a completed transcript. Only then does `CloudCopies` take over the
IDs, and they leave the document once `cloud-copies.json` names them, so a crash in between
deletes a copy twice at worst. Nothing that happens to the copy changes the transcript
(AD-353): not a refusal, a lost connection, a provider that never answers or a
cancellation. Without a list on disk, Glyvox tries the deletion once for up to 10 seconds
and otherwise leaves the IDs in the document. `MediaJobRunner.settleFinished()` hands them
over once per launch, as soon as History is open and no cleanup is pending. It also completes what earlier versions called failed or paused
although all its words were saved; a local transcript that still lacks its speakers stays
as it is.
Document deletion and app cleanup delete a copy that the document still names first; when
that fails they stop, and keep its IDs and error for retry. An upload or job whose ID cannot
be saved is deleted at once. Soniox refuses that while it still processes the job, so
`CloudCopies` tries again later (`docs/transcription-apis.md`, Deleting copies at
providers). Cancellation preserves the
job for Resume; it does not assert that provider-side processing stopped.

`TranscriptionQueue` removes nothing before its saved list says that a file is finished:
its working copy, and the recording or transcript a job was asked not to keep, go only
after `transcription-queue.json` is written, and launch repeats a removal that a crash cut off. A list
that could not be saved is saved again before Glyvox quits. A file that
starts over uses the recording it already imported (`importedID`), or its working copy
when that recording is gone. Launch empties `MediaStaging`, which holds only copies of
work that was running. A finished transcript the job was not to keep stays, and Transcribe
says so, while it alone names a provider's copy. Its job stays listed until then, and launch removes the
transcript once the list took over. A queued recording has no working copy: while its audio is missing,
every try fails on the same transcript, which continues once the audio is back.

## Editing, exports and summary

In timed documents, original word text and timestamps remain alongside turns with optional edited
text and speaker assignments. A turn converted to the chosen Chinese script starts
with that text as its edited text. Completed documents support title edits, speaker
renaming, reassignment, adding a speaker and Unknown Speaker. Edited/Original
selects the displayed text and the version used by Copy and Export. Speaker
display names are shared between versions. Turns store a speaker ID, so one name
renames every passage of that speaker without editing the original words or
`originalSpeaker`; a cleared name shows the default label. `SpeakerLabel` owns that label
(AD-321): the interface, Copy, TXT, SRT and VTT show it in the interface language, while
summary requests and the command's JSON always say Speaker 1 and Unknown speaker. Add Speaker
saves an empty name, never the label. A label saved as a name by an earlier version, in any
interface language, counts as no name when it is shown; the transcript is not rewritten.
The editor shows 100 turns per page; timestamp buttons play the retained recording from
that point when available.

### Remembered speaker names

Each Speakers row has a Recent menu with names saved in earlier transcripts,
most recent first, omitting names another speaker in this document already
uses. Choosing one only fills that speaker's name; it is saved with Save Changes
like a typed name. After a successful save, typed single-line names of at most
60 characters are remembered; default labels such as Speaker 2 and Unknown
speaker are not, in any interface language. `SpeakerNameLibrary` keeps them in the
`speakerName` table of `history.sqlite`: name, case/width/diacritic-insensitive key and last use only,
bounded to 100 names. It stores no transcript text, document, recording or
speaker IDs and no voice data. SpeakerKit exposes per-speaker centroid
embeddings, but they are deliberately not persisted: they identify other
people's voices and SpeakerKit defines no cross-session match threshold, so
suggestions come from recent names only. Forget Recent Names clears the
library without changing saved transcripts. Remove History, Remove History and
Audio Files and Reset App delete it; audio-only cleanup keeps it. A failed
library write after a successful save is reported without undoing the save.

Changes that are not saved wait in `EditingDrafts` as a `TranscriptDraft` for each version,
not in the editor's window (AD-363): a blocked dictation, a menu command or another page
closes the editor and keeps them. Opening that version again shows them, its card reads
Unsaved changes, and quitting asks first. Closing the editor with its button asks before
discarding them. They stay in memory only, and deleting the transcript, removing History or
a reset drops them.

A draft remembers each changed place (title, a speaker's name, a passage's text or speaker)
with the saved value it replaced. When the saved version changes meanwhile, as by a command or
a finished summary, the editor shows the new version with the changes on top. Save Changes
reads the version saved now, writes only those places and uses its revision. A place that both
sides changed is named in a notice with Load Saved Version, and saving never replaces such a
change before the notice was shown. Editing remains unavailable until a job is complete.

Exports use a native save panel, with SRT and VTT offered only for timed documents. JSON includes original
words, turns, speaker names and the optional summary; it excludes internal remote
IDs. Subtitle files keep the speaker labels and cut each turn into short cues
(see Subtitle cues below). Original export
removes per-turn edits and reassignment and omits the summary. Export cannot write
inside the managed app-data directory.

### Subtitle cues

`SubtitleCues` cuts turns for SRT and VTT only. The editor, Copy, TXT, JSON,
decode windows and saved turns keep whole turns. The app and the `glyvox` command
share this export.

- A cue aims for 1 to 7 seconds and at most 84 Latin or 32 Chinese, Japanese or
  Korean characters (mixed text adds up). It can be shorter when the turn is, and
  longer only when one word alone exceeds a limit.
- Cuts prefer the end of a sentence, then a comma, then a space or a pause, then a
  word boundary in text without spaces. Words, numbers such as 3.5, 1,000 or
  10:30, combined characters and emoji are never cut, and punctuation stays with
  the text before it. Text without punctuation is cut too.
- Cues increase, never overlap and stay inside their turn; each one carries the
  speaker label. Where turns of two speakers overlap, the earlier cue ends when the
  next one starts. A turn with only punctuation gets no cue.

Where cue times come from:

| Transcript | Cue times |
| --- | --- |
| Whisper and Soniox | The engine's own word times. A cut inside one returned word is estimated, and so are the one or two that Whisper timed far behind the words that follow (`TranscriptWord.inOrder`, AD-439) |
| Segment timing with pauses | **Estimated.** The text is spread over the speech between the pauses by its length, and punctuation and word boundaries are matched to the pauses |
| Segment timing in documents saved before 0.33.0 | **Estimated** from text length alone across the whole segment; later cuts can be off by a second or more |
| Edited or converted text | Unchanged beginnings, endings and longer passages (about ten Latin or four wide characters) and one-for-one script conversion keep the times above; each replaced part is **estimated** in proportion |

Estimated times are never stored or labelled as word times: `originalWords` keeps
the `segment` mark.

Summarize is an explicit menu in the editor footer using the selected
refinement provider. It offers four built-in `MeetingSummaryTemplate`s: Brief
Summary (the original bullet format), Action Items, Decisions & Follow-ups and
Meeting Minutes. Choosing one stores it in `AppSettings.meetingSummaryTemplate`
(checked in the menu next time, across transcripts and launches) and opens a
confirmation about text transfer and cost, which also says when it replaces the
current summary. It requires saved edits. Template titles are localized; their
prompts are English, assembled in `MeetingSummaryPrompt` with its own base rules
and PromptBuilder's TASK line, and ask for plain-text output in the transcript's
own language or languages, without invented owners, dates or names. Requests use
sections of at most 8,000 characters, including splitting a long edited turn.
Results remain ordered section summaries, with no unbounded final merge request.
`MeetingSummaryPrompt.tidied` removes what small models add in spite of the rules: a doubled bullet,
Markdown emphasis and heading marks, and quotation marks around a whole bullet.

Apple Intelligence gets instructions of its own (`AppleIntelligenceSummarizer`, AD-438) instead of
PromptBuilder's request, which is framed as a dictation to clean up. In that frame this small model
copied the transcript: on real transcripts cut at different places, whole sections came back word for
word, whatever the template's rules said. Its own instructions say that it writes a summary for people
who were not there, name the language, leave out the label of an unknown speaker, and put what to write
after the transcript. They were measured with the real model, every template, at twelve cuts of Chinese
and English transcripts. Measure them like that again after changing a word, and read the results: one
wording that stopped the copying made follow-ups up instead. Other providers keep the shared request.

A summary has its own time limits (AD-405), since dictation's default of 20 seconds is far too
short for a section. Before the first request, the selected model is loaded the way a dictation
loads it while it records, for at most 300 seconds. Each section then has 120 seconds, or 240
for Apple Intelligence and a server of the user's own. These limits are chosen, not measured.
Cancel ends either wait at once. Dictation waits for the whole summary, so the message for a
shortcut pressed meanwhile also says that it can be cancelled in Transcribe.

Apple Intelligence holds a fixed number of tokens for the rules, the transcript and the answer
together (4,096 on macOS 26). Its sections follow `AppleIntelligenceRefiner.contextSize`: a
third of the room is kept for the answer, and the length is estimated at three characters of
English or one of Chinese, Japanese or Korean per token, so a Chinese transcript gets more and
shorter parts. A section the model still refuses as too long is divided in two and asked again,
down to 300 characters. So is one whose answer passes `AppleIntelligenceSummarizer.longestAnswer`
(5,000 bytes; the longest good one measured took 3,500): it is copying or repeating itself, and is
read as it is written to end it early.

Summaries use Apple's guardrail for content that an app only transforms
(`permissiveContentTransformations`), since the default one refused a whole transcript over a museum's
history (AD-438). Refinement begins with the default one and asks with the other only for a text that
was declined (AD-449, `AppleIntelligenceRefiner.isMostlySaid`). The model can still decline a section, and would every time it is
asked. That section is divided the same way until only the passage it declines is left out, and the
summary ends by saying so. A transcript of which nothing can be summarized fails with that reason.

A summary is written in the Chinese script of its transcript, whatever the setting says by then: the
one a timed transcript captured, or the one a text-only transcript used. A transcript saved without a
script takes the current setting. The rules are the transcript's own: other speech languages, a
recording that is mostly Japanese, and Auto leave the summary as the model wrote it. Each section goes
through `ChineseScriptConverter.written` before the parts are joined, so headings in the interface
language are never converted. Vocabulary's spellings and the names given to speakers keep their
characters when they are written in that script.

A summary that fails, is cancelled or cannot be saved keeps its finished sections (AD-414), and
asking for the same summary again sends only the rest. `UnfinishedSummary` holds them in memory, for one
transcript at a time, and never on disk. They count only for the same transcript text, template,
provider, model, thinking effort and prompt; a longer time limit changes nothing. A section whose
answer failed a check is never kept. A saved summary, deleting the transcript, any cleanup, Reset and
quitting remove them.

The document records `summaryTemplate`, shown beside the Summary heading; older
summaries have none. Transcribe labels this operation Summarizing and offers
Cancel. Cancellation, failure or an empty response leaves the transcript and any
earlier summary unchanged.

## Ownership and validation

`MediaAudioDecoder` normalizes files; `MediaJobRunner` checkpoints stages;
`LocalSpeakerDiarizer` owns global speaker inference; `SonioxMediaTranscriber`
owns remote jobs. `MediaDocumentStore` owns persistence; `MeetingLibrary` queries non-dictation audio
with every attached document version and transcript-only records,
and `TranscriptExport` owns export formats. `AppContainer` makes media processing
mutually exclusive with dictation and data maintenance.

A saved transcript this version cannot read never hides the others (AD-319). Lists leave
it out and `MeetingLibraryEntry.unreadableDocumentIDs` names it (on iPhone,
`HistoryStore.documentPage` counts it); Transcribe says how many there are, and its row
stays as it is until it or history is removed. Deleting a recording keeps it like every
other version, on a card of its own; that card's menu deletes it. Reading one by its ID
still fails.

Cleanup finds documents with provider files by their stored keys, not by decoding. For one
it cannot read, `unreadableRemote` reads only the file and job IDs and the provider, deletes
that copy and takes the IDs out. A refusal stops the cleanup and can be retried, as for any
other transcript. When the IDs cannot be used or belong to a provider this version does not
know, the cleanup goes on and `remoteCopyMayRemain` tells the person where to look. Soniox
deletes stored files and transcriptions after 30 days
([limits](https://docs.soniox.com/stt/async/limits-and-quotas), checked 2026-12-24).

Tests use disposable roots, injected decoders, mocked HTTP and silent playback
transports. They must never play sound or use daily data or credentials. Synthetic
30-, 60- and 120-minute fixtures test window bounds, offsets and stage persistence;
they do not establish ASR accuracy, speaker quality or real long-file performance.
Recorded-speech inference is a separate opt-in test. Release and acceptance
results belong in the vault, not this implementation contract.
