# Output, errors and exit codes

## JSON

With `--json`, stdout holds exactly one object:

```json
{"schema":1,"command":"profiles create","data":{"profile":{"id":"…","name":"Interviews"}}}
{"schema":1,"command":"profiles show","error":{"code":"not_found","message":"…","details":{"next":"glyvox profiles list"}}}
```

- Field names are stable inside schema 1. New fields can appear; ignore the ones you
  don't know.
- Dates are ISO 8601 in UTC and durations are seconds.
- Notices and progress go to stderr. `--progress json` writes one event per line
  there, for long jobs.
- `glyvox commands <words> --json` describes each command's `result` fields.

- A `notice` in `data` or in a job's item says the result differs from what was
  asked, for example the recognized words because refinement failed. Pass it on.
- `history retranscribe` waits by itself, up to a minute at a time, for a dictation or
  recording that begins meanwhile, so give it time instead of starting it again. If that
  takes longer or happens again and again, it returns the recognized words with a `notice`
  (refine them with `glyvox refine`, not with another transcription) or, without any words
  yet, answers `busy`: wait for `activity` to be `idle`, then run it once more. When an
  online service may already have the audio, it ends with exit code 1 instead: sending it
  again could be charged again, so ask the user first.
- `activity` from `status` says what keeps Glyvox busy, for example `dictating`,
  `transcribing-file` or `downloading-model`. New values can appear; anything but `idle`
  is busy. A job that runs shows in `glyvox jobs list`, not here.
- `delivered` is also true for a paste that could not be confirmed; `deliveryStatus` is
  then `sentUnverified`. Say so instead of promising that the text is there.
- `scriptMayHaveRun: true` and `fileMayHaveText: true` after a dictation mean that its
  script or its file may already have the text. Never run the script or add the text again
  yourself: pass on `issue` and let the user look first. With `fileMayHaveText: false` and
  `notDelivered`, the file has none of it.
- `issue` says what went wrong with a dictation. After a lost connection, read it with
  `glyvox dictate last` before you do anything with the text, and check `createdAt`: the
  dictation may still be on its way.
- `countsAvailable: false` from `cleanup preview` means that the counts are unknown, not zero.
  Its `history` item counts dictations and transcripts together; name them apart with
  `dictations` and `transcripts`.
- `waiting` in a job says why its files do not start: `reason`, `message`, `needsPerson` and,
  when Glyvox tries again by itself, `nextTry`. The files are still `queued` or `paused`,
  not failed. New reasons can appear; go by `needsPerson`.
- `gaps` in a job's item or a transcript lists speech the model could not transcribe,
  as `start` and `end` in seconds; it is absent when there is none. One that starts where
  the recording ends (`durationSeconds` of a job's item) is missing from the file itself,
  which was cut off: ask for a complete copy. A gap inside an MP3 joined from several files
  can also be a part that could not be read. The text and the
  txt and JSON files mark those places, VTT names them in a comment and SRT leaves
  them out. The exit code stays 0. Tell the user what is missing, and never fill it in.

Keep output small: `--limit`, `--offset` and `--since` on lists, `--output-dir` or
`--output` for long text.

## Exit codes and error codes

| Exit | `error.code` | Meaning | What to do |
| --- | --- | --- | --- |
| 0 | | Done | |
| 1 | `internal`, `unsupported` | It failed, or this version or model can't do it | Report the message; don't retry in a loop |
| 1 | `user_away` | The Mac is locked, asleep or shows another user, so it starts no dictation or recording | Tell the user; don't wait for them to come back and start it then |
| 2 | `invalid_argument`, `ambiguous` | Wrong usage, or a name matches several items | Check `--help`; for `ambiguous`, use an ID from `details.candidates` |
| 3 | `cli_disabled`, `recording_disabled` | The user has not allowed this | Ask them to turn the switch on in Settings > Command line and AI agents |
| 4 | `not_found` | No such item | List the items; don't guess a name |
| 5 | `setup_required` | A model, key or permission is missing, or the account of a service is empty | Follow `details.next`; keys, accounts and permissions need the user. With `details.job.waiting`, see Files that wait |
| 6 | `busy` | Dictation, a recording or cleanup is running, or the user is editing that transcript | Wait, then try again a few times at most. If the message names unsaved changes, ask the user to save or discard them. With `details.job.waiting`, see Files that wait |
| 7 | | Some files of a job have no result | Read `items[].error`; see Files without a result |
| 8 | `confirmation_required`, `confirm_in_app` | A person has to agree | Show what would happen; add `--yes` only after they agree, or let them confirm in the app |
| 9 | `app_unavailable`, `version_mismatch` | The app could not be reached, or tool and app differ | With `details.mayHaveRun`, see below. Otherwise nothing ran: in a sandbox, run the command outside it, or check that Glyvox is installed and can open; after an update, reopen it. Never switch to another tool |
| 130 | `cancelled` | Interrupted | |

`details.next` names the command or page that solves the problem, when there is one.

## When a command ends early

- `details.mayHaveRun: true` means that the connection was lost after the app had the
  command. It may have run, so don't repeat it. Look first: `details.next` says where.
  Without the field, nothing ran.
- `transcribe` names its job as soon as there is one: `Job <id>` on stderr, and
  `details.job.id` in the error, whether the app quit, the connection was lost or the
  command was interrupted. Collect it with `glyvox jobs wait <id>`.
- Control-C cancels the job of `transcribe`; `glyvox jobs resume <id>` continues it.
  It starts from the beginning when the job had `--keep none`.
  Control-C on `jobs wait` only stops waiting.
- Exit code 1 with "could not be written to stdout" means that the command finished and only
  its answer is lost. Make room or fix the redirection, then run the `Next:` command, never
  the same one again.
- When a result file cannot be written, the transcription itself is finished.
  `details.written` and `details.unwritten` list the files, and `details.next` writes
  them again without another transcription. If a file of the user's has the same name,
  choose another folder; add `--overwrite` only if they agree. When the folder takes no files
  (full, read-only or disconnected disk, no permission), `details.next` prints the results
  instead. To get files, solve what the message names, then add `--output-dir`. If the message
  also names `--overwrite`, some files were written already and the same folder needs it; it
  replaces only those. If it does not, never add it without asking.

## Files that wait

`transcribe`, `transcripts transcribe` and `jobs wait` end with 5 or 6 and
`details.job.waiting` when a service or the setup refuses the files that are left. Nothing
has to be transcribed again:

- `details.job.items` has every file with its state, and the finished ones with their
  text. `details.files` lists what was written, or the texts without `--output-dir`.
- `needsPerson` is true: tell the user `waiting.message`. When the reason is dealt with,
  run `glyvox jobs resume <id>`, then the command that the message names to collect all
  results. `jobs resume` tries at once, so don't run it in a loop.
- `reason` is `offline`: the job goes on by itself when the network is back, so only
  `jobs wait` is needed.
- An item that is `failed` may have been charged by the service. It is sent again only
  with `jobs retry`; ask the user first.

## Files without a result

Exit code 7 comes with an `error` on each item that has no result.

| Item | Meaning | What to do |
| --- | --- | --- |
| `state` is `failed` | It was not transcribed | Offer `glyvox jobs retry <id>` |
| `reason` is `expired` | Its text was kept for only 24 hours after the job ended (`--keep none`) | Transcribe the file again only if the user agrees |
| `reason` is `deleted` | Its transcript was deleted in the app | The same |
| `reason` is `unreadable` | The saved text is damaged | Report it |

`jobs retry` and `jobs resume` return `requeued`, the number of files that start again,
those that were waiting included.
When files failed but none can start, because their audio was kept for only 24 hours after the job ended,
they answer `not_found`. `files` is empty when no file was written.

## Names and IDs

Profiles, models, providers, microphones and transcripts accept a name or an ID, and
jobs the first characters of their ID. IDs are safer in scripts: names can change
and can repeat. Built-in profiles may have translated names in the app; the English
names and the IDs always work.

## Deleting

A deleting command without `--yes` changes nothing, prints what it would remove and
exits with 8. `--dry-run` prints the same and exits with 0.

- One ID that does not exist stops the command before anything is deleted;
  `details.missing` lists every such ID.
- A deletion that fails partway stops there. `details.removed` is gone, `failed` is the
  one it stopped at and `remaining` is still there, the failed one included. Tell the
  user; `details.next` names only what remains and asks for confirmation again.
- `jobs remove` lists what goes with the job: `results`, texts that only the job holds,
  and `retryFiles`, audio kept for a retry. `kept.transcripts` stay in the app.

## Stopping a dictation or recording

- `dictate stop` waits for a dictation that is already being processed. `not_found`
  means none is in progress: its text may already be pasted, so look with
  `glyvox dictate last`. Never start another one to replace it.
- `record stop` waits for a recording that is being saved. If it ended by itself
  earlier, `details.lastRecording` names the saved one. `issue` says what went wrong
  with a recording that was saved. With `--transcribe`, `transcribeError` means that the
  recording is safe but was not queued; follow its `next`, then use `transcripts transcribe`.
- `dictate cancel` returns `keptInHistory`: `true` when words were already recognized.
  They are then in History as not delivered; tell a user who wanted them gone.
  `state` is `sendCancelled` when the text was already pasted and only Return was stopped:
  the text is still in the user's app, unsent.
- `scriptMayHaveRun` is `true` when the user's script failed after it could have started.
  Never dictate or run it again without asking: it may already have acted.
- `dictate start` answers `busy` while a large speech model loads. Loading goes on, so
  try again in a moment.

## Text input

Long text can come from a file or from stdin with `-`, such as
`--instructions-file -`. Text is limited to 200,000 characters. `keys set` reads the
key from stdin only.
