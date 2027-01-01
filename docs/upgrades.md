# Upgrades and saved data

People update from any earlier version straight to the newest one, and some go back
and forward again. An update never loses their text, audio or choices (AD-318).
`UpgradePathTests` opens data written the way earlier tagged versions wrote it, and
`TranscriptionQueueTests` and `CloudCopiesTests` do the same for the lists they cover.

The first release under the current name is 0.28.0, with database changes v1 to v10.
Older databases are tested too, because data from before the rename was carried over.

## What is saved, and who guards it

| Data | Changes since 0.28.0 | When it cannot be read |
|---|---|---|
| `history.sqlite`, `Recordings/` | v11 recording titles, v12 typed characters | History reports the error; the file is untouched. A change that fails is rolled back and runs again at the next launch |
| `settings.*` preferences | New keys; three one-time conversions (`refinement.startsOff`, `speech.modelsKept`, `speech.soleModelsNamed`) | The default applies; the saved value stays until the user changes that setting, then moves to `unreadable.settings.<key>`. An unreadable recording retention keeps all recordings |
| `profiles.json` | Optional fields | Damaged: renamed to `profiles.unreadable-…`, which the page explains until the user dismisses it, also after a relaunch while no new file was saved. Not openable: left alone, and saving is blocked |
| `dictionary.json` | Optional `imported`, since AD-471: the word came with a list, and nobody has changed it since. It is left out for every other word, and no page or command shows it | The same as profiles |
| `models.*`, `transcribe.withTimestamps` preferences | `transcribe.withTimestamps` since 0.37.0 | The default applies |
| `transcription-queue.json`, since 0.33.0 | One optional field (`importedID`), and optional `holds` beside the jobs: why files wait. A reason that this version does not know is left out, and its files are tried again | Damaged: renamed to `transcription-queue.unreadable-…`, and Transcribe says so. Not openable: left alone and read again before new work. A single job that cannot be read is kept, not run, and written back unchanged |
| `cloud-copies.json`, since 0.37.4 | None | Damaged: set aside. Not openable: left alone and read again at the next use. An entry that cannot be read is written back unchanged |
| `muted-outputs.json`, since AD-457 | New; exists only while Glyvox has muted an output | Ignored: nothing is unmuted, and the next mute replaces it. Entries older than an hour are dropped |
| `speed-metrics.json` | None | Damaged: set aside, counting starts again. Not openable: counted in memory only |

What a newer version wrote also survives being saved by an older one, from the first
release that contains AD-318:

- Unknown fields of the profiles file, a profile, an app rule or a vocabulary entry are
  kept and written back (`NewerFields`). A field set here meanwhile wins; resetting or
  deleting a profile drops its fields, and Reset All drops them all.
- The mark of an imported word (`imported`) therefore survives versions from 0.37.3 on that do not know
  it. They do not take it away from a word that is changed there. Earlier ones drop every mark when they save.
- A profile bound to an unknown speech engine shows an unavailable model and asks for
  another one. The binding is written back unchanged until the user picks a model.
- Unknown columns, tables and migrations in the database are ignored and kept.

From the first release that contains AD-413, a transcript also keeps the unknown fields at
its top level (`TranscriptDocument.newerFields`), not those inside a passage, a word or its
setup. Earlier versions drop them when they save that transcript. One of them, `unrefinedTurn`,
marks words that still wait for refinement. Dropping it loses no text: Resume keeps the
recognized words and does not refine that passage.

From the first release that contains AD-469, `settings.asr` and `settings.llm` remember which
Keychain account belongs to which server of one's own (`keyRefByServer`). Earlier versions drop
that list when they save a setting, so a server may need its key again after returning. They also
keep one account when the address changes: a server typed there stays with the account it had.
One case is accepted: the refinement key of an own server saved in the older account
`llm.lmstudio` goes to LM Studio on this Mac when the person moved to another server, went back
to an earlier version that saved a setting, upgraded again and then chose LM Studio.

## Changing something that is saved

- **Database**: add a migration, never edit a released one. A migration reads only the
  columns that exist at that point, with SQL, not today's record types. New columns are
  nullable or have a default, so an older version can still insert rows. Add what the new
  version saves to `UpgradePathTests.history`; the test fails while an entry is missing.
- **JSON**: new fields are optional when decoding. Never reuse a name for another meaning.
  A default is not enough: for `var retries = 0` the generated decoder still requires the
  field, so everything saved earlier becomes unreadable. Declare it optional, or decode it
  with `decodeIfPresent`, and keep a test that reads the older text, written out by hand
  (`testTheListEarlierVersionsSavedIsKept`).
  `TranscriptDocument` is encoded by hand: a new field needs its key and a line in both
  directions (`testEveryFieldOfATranscriptIsSaved`).
- **A default**: nothing is saved for a setting the user never changed, so a new default
  changes it for everyone. If people rely on the old one, write it down once at the first
  launch (AD-284, AD-289). `testDefaultsPeopleRelyOnWithoutSavingThemStayTheSame` lists
  the defaults this covers.
- **A one-time conversion**: save the converted data first and its flag last, so a launch
  that ends halfway converts again. Converting twice must give the same result.

## Going back to an older version

An older version is not promised to work with newer data, but it does not damage History.
Two limits cannot be fixed in versions already released: before AD-318 they drop fields
they do not know when they save profiles or vocabulary, and a one-time conversion that has
already run does not run again after returning.
