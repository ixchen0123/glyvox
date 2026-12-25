# Recording storage

`HistoryStore` owns `history.sqlite` and the private `Recordings` directory.
`recordingAsset` owns audio independently of `dictation`; `recordingID` is an
optional foreign key. Assets contain only an ID, creation time, filename, duration
and source. Transcript text, app context and speaker labels must not be copied
into audio metadata.

Migration `v4-recording-assets` adopts valid existing WAV files in place. Missing
or unsafe files lose their old reference without losing transcript text. The
legacy `audioFilename` field remains a mirrored compatibility field. New saves
create the WAV, asset and dictation under one SQLite writer lease; failed inserts
remove their new sidecar.

A dictation whose save fails stays in memory with its audio, and every later save tries
the whole queue again. The recording window says so once; it says it again only after a
save has worked in between (AD-299). A text that also reached no destination and is not
on the clipboard is mentioned every time, and a failed file or script waits for the save
before it says where the text is. Text and audio still share one save, so a `Recordings`
folder that cannot be written keeps the text in memory too.

| Operation | Text | Managed audio |
|---|---|---|
| `deleteHistoryKeepingAudio` | Remove all | Preserve assets and files |
| `deleteRecording` | Preserve | Remove selected asset and clear its links |
| `deleteAllAudio` | Preserve | Remove all assets, files and recognized orphan writes |
| `deleteDocumentAndRecording` (iPhone) | Remove selected transcript | Remove its audio unless another transcript or a dictation references it |
| `deleteUnusedRecordings` (iPhone) | Preserve | Remove the listed assets that nothing references |
| `delete(id:)` | Remove selected dictation | Remove its audio unless another dictation references it |
| `deleteAll` | Remove all | Remove all, including detached assets |

`pruneAudio` applies retention and reconciles every asset with its file,
including missing references and unfinished or orphaned writes. It examines the
whole `Recordings` directory, so the app runs it at launch, hourly and after a
retention change, never after each dictation save. A save failure removes its
own new sidecar; anything left behind is reconciled by the next pass. The pass
reports how many assets it removed or detached, and audio views reload (stopping
playback) only when that is nonzero or an earlier failure cleared.

The pass never settles a mismatch by deleting recordings (AD-319):

| What it finds | What it does |
|---|---|
| `Recordings` cannot be read | Fails and changes nothing |
| `Recordings` is gone | Keeps every link except those past retention, since the folder may come back |
| One recording's file is gone | Clears its link |
| A file it would not play, such as one a backup tool hard-linked | Keeps the file and the link |
| A finished WAV that no asset names, marked as not saved yet | Removes it: the save was interrupted |
| A finished WAV that no asset names, without that mark | Keeps it, because the database was lost or restored from an older copy |

The mark is the extended attribute `com.ixchen.glyvox.unsaved`. Every writer sets it before the
rename that gives a file its `.wav` name and clears it after the database commit; the pass
clears it from files an asset names. A volume or copy that drops it only makes Glyvox keep a file.
A Transcribe recording saved again replaces its own unnamed copy.

Removing audio in Settings still removes every file.

Age deletes recordings only under a choice someone saved. Callers pass
`AppSettings.savedAudioCutoff()`, never `audioRetention.cutoff()`: without a saved choice
the setting reads Off, but recordings that exist then belong to preferences that were lost,
so none expires. A saved Off still deletes them all.

Choosing a retention asks first when it deletes audio kept until now. Windows call
`AppSettings.asksBeforeChoosing(_:history:)`: shortening a saved choice always asks, a
first choice asks only when `HistoryStore.dictationAudio(olderThan:)` finds recordings
that would go, and a count that fails asks too. The command line uses the same count and
needs `--yes`.

Dictation retention applies to detached dictation assets too. Imported and meeting
assets are independent of dictation retention. Orphan cleanup retains every
surviving asset filename, even after transcript deletion. Unknown files, directories
and symlinks are not recursively deleted. A file removal failure leaves database
metadata available for retry; bulk failures can have already removed some files,
so the UI must refresh availability and report failure rather than claim rollback.

The iPhone app lists no detached recordings, so when either the file or the rows cannot be
deleted, both stay and the transcript is still listed (AD-320). The file is renamed to
`<UUID>.pending` inside the transaction, renamed back if the database does not save it, and
removed afterwards; orphan cleanup takes one a crash leaves. A draft that outlived its saved
recording goes first (`MeetingAudioStore.removeDraft`), since recovery would bring the recording
back. Settings counts the recordings nothing references (`unusedRecordings`) and deletes
them only when asked. It applies the saved dictation retention at launch, on return to the app
and after a change, with no hourly pass, and asks before a choice as the Mac app does
(`MobileContainer.chooseRetention`).

Recording queries filter in SQLite before paging. Their continuation offset counts
scanned rows, including missing files. Prepare availability on a background task,
not in SwiftUI row bodies. A recording detached from history cannot match deleted
transcript or app-name searches.

### Saving audio to a file

`openForExport` returns a `RecordingExport`, which copies the existing bytes, with no
playback or re-encoding (AD-406). Only opening the file takes the SQLite writer lease that
deletion takes. The copy itself holds no lock, so a slow disk never keeps a dictation from
being saved. It reads the open file, so deleting the recording meanwhile neither stops nor
damages it, and no second file is left in the managed directory.

- On the same APFS volume the copy shares its blocks (`fclonefileat` from the open file).
  Elsewhere it is written in 1 MiB pieces past the system's cache, so stopping it takes one
  piece and not the whole file.
- It goes to a hidden `.Glyvox-<UUID>.pending` beside the destination, is synchronized and
  then gets its name. Stopping or failing removes that file and leaves an existing
  destination unchanged. Explicit replacement is required for an existing destination.
- Never export into the managed app-data directory. The exported copy belongs to the user
  and survives cleanup.

`AudioExports` in the app owns every copy, from History, Transcribe and `glyvox history
audio` alike, so it outlives the page:

- Quitting names the files. The audio stays in Glyvox, so stopping loses nothing, unless the
  recording was deleted meanwhile, which the question then says. After the answer the copies
  are stopped, and quitting waits at most three seconds for them to remove their files. Only
  a disk that does not answer, or a crash, can leave a `.pending` file behind.
- Removing audio and Reset are refused while a copy runs, since the recording would be gone
  if the copy then failed. Remove History keeps audio and does not wait. No copy begins while
  a cleanup runs.
- A stopped command answers `cancelled` and hands no file over.

History uses one timeline with All and Recordings filters. Audio-only entries keep
their own date and duration without retaining deleted text. A single injected
playback controller owns pause/resume and seeking; only its active progress view
observes the clock. Native Save Audio and Show in Finder expose the managed WAV.
Retranscription remains review-only even for detached assets. Missing files never
produce playable rows, and changing the filter, starting dictation, cleanup or
leaving History stops playback.

Destructive fixtures must use temporary stores. All tests for this work remain
silent: read files or inject samples, and use fake playback transports. Debug
render fixtures use a silent transport even when their Play control is activated.

References: [GRDB migrations](https://swiftpackageindex.com/groue/GRDB.swift/documentation/grdb/migrations),
[SQLite foreign keys](https://www.sqlite.org/foreignkeys.html).

Settings cleanup and reset coordination are defined in `data-cleanup.md`.
Opening data from another version is defined in `upgrades.md`.

## Word totals

`dictation.wordCount` stores `approximateWordCount(finalText)` when a row is
saved (migration `v7-word-count` backfills existing rows). `stats` and
`totalWords` sum it in SQL instead of decoding every transcript; the sidebar
total refreshes after each save and deletion without scaling with history. The
column is nullable so an older app version can still insert rows: totals count
those rows from their text through the partial `dictation_uncounted` index, and
opening the store backfills them. Measurements are in `history-performance.md`.

Home's time saved estimates how long typing the same text would take (AD-293):
Chinese at 60 characters a minute, Japanese at 90, everything else at 40 words.
`chineseCharacters` and `japaneseCharacters` store how many of `wordCount` are
such characters. Each sentence or line decides for itself: with kana its kanji
count as Japanese (`ChineseScriptConverter.containsKana`), otherwise as Chinese,
so a Japanese sentence without any kana counts as Chinese. Store counts, never
seconds: a better speed then changes one constant in `HistoryStore.Stats`.

Migration `v12-typed-characters` only adds the columns. After launch
`countTypedCharacters` fills older rows, and rows written by an older app version,
in small batches from newest to oldest. Until every row in a period is counted,
its `minutesSaved` is nil and Home leaves that column blank, so the number never
appears too high and then shrinks.
