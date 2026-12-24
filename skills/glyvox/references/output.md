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
- `gaps` in a job's item or a transcript lists speech the model could not transcribe,
  as `start` and `end` in seconds; it is absent when there is none. The text and the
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
| 5 | `setup_required` | A model, key or permission is missing | Follow `details.next`; keys and permissions need the user |
| 6 | `busy` | Dictation, a recording or cleanup is running | Wait, then try again a few times at most |
| 7 | | Some files of a job failed | Read `items[].error`; offer `jobs retry` |
| 8 | `confirmation_required`, `confirm_in_app` | A person has to agree | Show what would happen; add `--yes` only after they agree, or let them confirm in the app |
| 9 | `app_unavailable`, `version_mismatch` | The app could not be reached, or tool and app differ | In a sandbox, run the command outside it. Otherwise check that Glyvox is installed and can open; after an update, reopen it. Never switch to another tool |
| 130 | `cancelled` | Interrupted | |

`details.next` names the command or page that solves the problem, when there is one.

## Names and IDs

Profiles, models, providers, microphones and transcripts accept a name or an ID, and
jobs the first characters of their ID. IDs are safer in scripts: names can change
and can repeat. Built-in profiles may have translated names in the app; the English
names and the IDs always work.

## Deleting

A deleting command without `--yes` changes nothing, prints what it would remove and
exits with 8. `--dry-run` prints the same and exits with 0.

## Text input

Long text can come from a file or from stdin with `-`, such as
`--instructions-file -`. Text is limited to 200,000 characters. `keys set` reads the
key from stdin only.
