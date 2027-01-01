# Command line and agent skill

> The implementation contract for the `glyvox` command, its agent skill and the
> transcription queue, from 0.33.0 (AD-211). Update it in the same change as the
> code.

`glyvox` lets scripts and AI agents use everything the Mac app does: create a
profile, transcribe a folder with it, read History, change settings. It ships
inside the app and is off by default. There is no MCP server and no network
port. `glyvox-cli` (`Packages/GlyvoxCore`) stays the separate evaluation tool;
its behavior does not change.

## Design

```
glyvox (Contents/Helpers/glyvox)  ──Unix socket──▶  running Glyvox app
  parse, stage files, print                          ControlServer ▶ ControlRouter ▶ handlers
```

- The CLI is a thin client. Engines, models, dictionary, profiles, credentials,
  the data lease and every exclusion rule stay in the app, which performs each
  request through the same stores and pipelines as its windows. A handler never
  writes a data file or preference behind a store's back.
- `Packages/GlyvoxControl` is a small static, Foundation-only library both sides
  link: `CommandCatalog`, wire types, `JSONValue`, errors, exit codes and the
  socket transport. It never depends on `GlyvoxCore`.
- The CLI is the `glyvox-command` tool target in `project.yml` (sources
  `Sources/CLI`, product name `glyvox`), embedded in `Contents/Helpers` and
  signed with the app. It links `GlyvoxControl` only, so it starts quickly and
  holds no engine.
- App side: `Sources/App/Control/` with `ControlServer.swift`,
  `ControlRouter.swift` and one file per command group in `Handlers/`.
- The batch queue is engine logic and lives in `GlyvoxCore/Media/`.

### Command catalog

`CommandCatalog` is the one list of commands: path (`profiles create`), summary,
arguments and options with types, result type, and flags `destructive`,
`usesMicrophone`, `streams` and `confirmInApp`. Parsing, `--help`,
`glyvox commands --json`, the router's coverage test and the skill's command
reference all come from it. A command without a handler, or a handler without a
command, fails a test.

### Wire protocol

- Socket: `control.sock` in the app's data directory, mode 0600 inside a 0700
  directory. Both ends check the peer's user ID with `getpeereid`. Only the copy
  holding the data lease listens, and only while the switch is on; it removes a
  stale socket it owns and deletes the socket on quit.
  A socket address holds at most 103 bytes, so a data directory with a longer
  path uses the user's private temporary folder instead, under a name both ends
  derive from a hash of that path.
- Newline-delimited JSON, protocol version 1. Request: `{"v":1,"id","command",
  "args","client":{"version"}}`. Replies carry the same `id`: any number of
  `{"event":"progress",…}` and then exactly one `{"result":…}` or
  `{"error":{"code","message","details"}}`. Unknown fields are ignored; another
  major version returns `version_mismatch` with both versions.
- Requests are bounded (1 MiB; text input 200,000 characters), as are concurrent
  connections (16). One too many is told `busy`, with an empty `id`, before its
  request is read. A malformed request closes only its own connection. Payloads,
  keys and transcripts are never logged; the log has command names, codes and
  durations.

### Starting the app

With the switch on and the app not running, the CLI starts the app that contains
it in the background, without activating it or opening a window, and waits up to
20 seconds for the socket. With the switch off it explains where to turn it on
(`cli_disabled`) and starts nothing; it reads the switch from the app's
preferences domain. The launch argument only suppresses the initial window; it
enables no other path and works in Release builds, unlike render and self-test
arguments. Quit and update behave as usual: active work goes through the
existing quit review.

### Files

The CLI reads inputs and writes outputs with the caller's own file access, so
the app never opens Desktop, Documents or Downloads and no permission window can
appear. It clones each input (`clonefile`, copying when the volume differs) into
a private staging folder under the app's data directory and sends the staged
name with the original name; the app accepts staged names only, never a path.
Staged files are removed when their job ends, and orphans at launch and when audio files
are removed (AD-452). Outputs are written to a temporary sibling and renamed; an existing
file is refused unless `--overwrite` is given. FAT and exFAT disks cannot refuse a rename,
so there an empty file takes a new name first and is then replaced (AD-408).

## Safety

- Settings > Command line and AI agents has **Allow command-line control** (off)
  and, under it, **Allow starting recordings** (off). The first says that text an
  agent reads may be sent to the service behind that agent. Neither switch can be
  changed from the command line. This keeps Glyvox from being controlled without
  the user's choice; it is not a defense against malicious software already
  running as the same user.
- Recording commands need the second switch and an existing microphone
  permission. The recording window or Transcribe's own recording state is always
  visible: a recording started by the CLI shows a visible style even when the
  user's style is None.
- Deleting needs `--yes`. `--dry-run` reports what would be removed. Whole-scope
  cleanup and Reset App can be previewed and requested, then open the app's
  existing confirmation; only a person confirms it.
- API keys are read from stdin only (`keys set <provider>`), stored in the
  Keychain, and can be replaced or removed, never read back. A key on the command
  line is refused. Nothing prompts for Keychain access.
- macOS permissions are only reported. The CLI never triggers a system prompt:
  recording commands check microphone and screen-recording access with the
  non-prompting status calls first and return `setup_required` without it.
- A setting change that removes data (a shorter audio retention) counts as
  deleting: it needs `--yes` and supports `--dry-run`, as does resetting it.
- Output scripts: choosing a script path is a setting like the others, but a CLI
  transcription never inserts, sends or runs a script.

## Output contract

- Results go to stdout; progress, notices and errors to stderr. Progress is
  human text on a terminal, quiet otherwise; `--progress json` streams events.
- `--json` prints one object: `{"schema":1,"command":…,"data":…}`, or
  `{"schema":1,"command":…,"error":{…}}` with the same exit code. Field names are
  English, stable and never localized; additions are allowed inside schema 1,
  removals and renames are not.
- In JSON a speaker without a name is `Speaker 1` or `Unknown speaker` in every interface
  language. Transcript text and exported files show the label in the app's language, and
  `transcripts speakers` accepts both.
- CLI text is English. Dates are ISO 8601 UTC, durations seconds.
- On a terminal, text for people shows `?` for a control character, such as one in the name
  of a downloaded file, as `ls` does (AD-454). What goes to a file or another tool is unchanged.
- Exit codes: 0 success; 1 failure; 2 usage; 3 command-line control is off;
  4 not found; 5 setup needed (model, key, permission); 6 busy; 7 some items
  failed or have no result any more; 8 confirmation required; 9 the app could not be reached; 130
  interrupted.
- Error codes are stable strings (`cli_disabled`, `recording_disabled`,
  `not_found`, `ambiguous`, `invalid_argument`, `setup_required`, `busy`,
  `confirmation_required`, `confirm_in_app`, `unsupported`, `version_mismatch`,
  `app_unavailable`, `cancelled`, `user_away`, `internal`). `details.next` names a command or
  Settings page that resolves it, when one exists. It never names a command that opens
  the microphone, and never carries `--yes`.
- `details.mayHaveRun` is true when the request was sent and the answer never came
  (AD-359). Without it nothing ran, so repeating the command is safe. Every error keeps
  the `details` the app sent, Control-C included.
- An error of `transcribe`, `transcripts transcribe` or `jobs wait` has `details.job.id`
  once the job exists, whatever ended the command, and `next` collects or continues it.
- A result that cannot be written to stdout, such as on a full disk, ends with 1 and says
  on stderr that the command itself finished; `Next:` reads a job's result again. A reader
  that closes the pipe early is no failure. An error that cannot be written keeps its code.
- One reply holds at most 64 MB. A larger result is `unsupported` and says to ask for less
  at a time; the connection is not dropped.
- An output folder is checked before the job starts: permissions and kind only, nothing
  is created. A write that still fails reports `details.written`, `details.unwritten`
  (`path`, `code`, `message`) and `details.job`, and `next` is `jobs export`. It never adds
  `--overwrite` when a file that was already there is in the way. The message says when the
  disk is full, read-only or no longer connected, or when permission is missing, and what
  helps; the code stays `internal`. `next` then leaves out `--output-dir`, so it prints the
  results instead of failing in the same folder again. The message then also names
  `--overwrite` if some files were written and nothing else has the name of a result, since
  those files would stop the next try in that folder.
- A sandboxed shell, such as Codex's default one, may not connect to the app's
  socket or start the app. The command then returns `app_unavailable` at once and
  says to run it outside the sandbox; it never starts a second copy.
- Names are accepted where IDs are (profiles, models, providers, devices). More
  than one match is `ambiguous` with the candidates, never a guess.

### Exit codes that changed in 0.38.2

No exit code, error code or JSON field was renamed or removed (AD-359, AD-360). These
situations now end with the code that describes them:

| Situation | Before | Now |
| --- | --- | --- |
| The result cannot be written to standard output | 0 | 1 |
| `transcribe`, `jobs wait` or `jobs export`: a finished result no longer exists or cannot be read | 0 | 7 |
| `jobs retry` or `jobs resume`: none of the failed or cancelled files can start again | 0 | 4 `not_found` |
| `transcripts edit`, `rename`, `speakers`, `summarize` or `delete`: the transcript is open in Glyvox with unsaved changes | 0 | 6 `busy` |
| `open`, `cleanup request` or `record start`: another page would close those unsaved changes | 0 | 6 `busy` |
| `settings set` without `--yes`: the first choice of how long to keep recordings, while History cannot be read | 0 | 8 `confirmation_required` |
| `dictate cancel`: no dictation, while Glyvox is busy with something else | 0 | 4 `not_found` |
| `dictate stop --detach`: no sound was recorded yet, so the dictation is cancelled | 0 | 130 `cancelled` |
| `dictate cancel`: the text is pasted and Return is still pending. `state` is `sendCancelled` | 1 `internal` | 0 |
| `dictate stop`: the text was delivered, but History cannot be read | 1 `internal` | 0 |
| `models download`: the download was stopped in the app | 1 `internal` | 130 `cancelled` |
| `dictate stop` or `record stop`: the text or recording is still being processed. The command waits for it | 4 `not_found` | 0 |
| A file cannot be passed to Glyvox because the disk is full | 4 `not_found` | 1 `internal` |
| `keys set` or `keys remove`: the Keychain refuses the key for a reason nobody can approve | 5 `setup_required` | 1 `internal` |
| `dictate start`: the speech model is still loading when the wait ends | 5 `setup_required` | 6 `busy` |
| `jobs remove` without `--yes`: the job is unfinished, or the provider still has its audio | 8 `confirmation_required` | 6 `busy` |
| A result is larger than 64 MB | 9 `app_unavailable` | 1 `unsupported` |
| Too many commands run at once | 9 `app_unavailable` | 6 `busy` |

An output folder that cannot be written to now ends with 2 `invalid_argument` before
transcription starts, instead of failing after it.

From 0.38.3, `open`, `cleanup request` and `record start` run again with 0 while a
transcript has unsaved changes: the app now keeps those changes when its editor closes
(AD-363).

### Exit codes that changed in 0.38.15

No exit code, error code or JSON field was renamed or removed. `waiting` is new, and one
situation ends differently:

| Situation | Before | Now |
| --- | --- | --- |
| `transcribe`, `transcripts transcribe` or `jobs wait`: a service or the setup refuses every file, and a person has to deal with it | 7, every file `failed` | 5 `setup_required`, the files wait in the job |
| The same, after the queue has tried again as often as it may, or after two hours without a network | 7, every file `failed` | 6 `busy`, the files wait in the job |

## Commands

| Group | Commands |
| --- | --- |
| General | `status`, `doctor`, `version`, `commands`, `stats`, `open <page>`, `updates status\|check\|set`, `install`, `skill install\|path\|print` |
| Transcribe | `transcribe <file\|folder>…` with `--profile`, `--model`, `--language`, `--no-refine`, `--timestamps`, `--speakers [--speaker-count N]`, `--format txt,json,srt,vtt`, `--output-dir`, `--recursive`, `--keep all\|text\|none`, `--detach`, `--overwrite` |
| Jobs | `jobs list\|show\|wait\|cancel\|resume\|retry\|export\|remove` |
| Profiles | `profiles list\|show\|create\|duplicate\|rename\|edit\|use\|reset\|delete\|export\|import`; `rules list\|add\|set\|remove\|enable\|disable`; `prompts show\|set\|reset` for the base prompt and language notes |
| Refine | `refine [text]` with `--profile`, or stdin |
| Dictionary | `dictionary list\|add\|edit\|remove\|export\|import` |
| History | `history list\|search\|show\|export\|retranscribe\|delete\|audio` |
| Transcripts | `transcripts list\|show\|export\|transcribe\|summarize\|speakers\|rename\|edit\|delete\|audio`; `transcripts speaker-names list\|forget` |
| Models | `models list\|show\|download\|cancel\|delete\|load\|unload\|use\|pin\|unpin\|test`; `refinement show\|providers\|models\|set\|test\|off\|load\|unload`; `keys list\|set\|remove` |
| Recording | `dictate start\|stop\|cancel\|last`; `dictate recordings list\|retry\|discard`; `record start\|stop\|status\|sources\|drafts\|recover` |
| Settings | `settings list\|get\|set\|reset\|describe`; `microphones list\|use`; `permissions`; `cleanup preview\|request`; `experiments list\|set` |

`glyvox commands --json` is authoritative for arguments. Details the table leaves out:

- `history search`, every `--search` and `--app` ignore case, accents and full or half
  width, as the app's own search fields do: `reunion` finds "Reunión". Every other
  character stands for itself, `%` and `_` included. The `--app` of the `history` commands
  takes the whole name or bundle ID.
- `dictate recordings` lists dictations kept after technical failures.
  An explicit discard needs `--yes`. When recognition completes without words,
  `dictate stop` and a retry return `not_found` with no retry action. The audio
  for that dictation is discarded automatically. `record drafts` and `record recover` save an
  interrupted Transcribe recording. One that holds no audio is removed instead and
  answers `not_found`.
- `status` names in `activity` what keeps Glyvox busy: `idle`, `starting`, `loading-model`,
  `dictating`, `transcribing`, `refining`, `inserting`, `recording-audio`,
  `saving-recording`, `transcribing-file`, `summarizing`, `downloading-model` (for a
  transcription being set up in Transcribe) or `maintenance`. More values can be added.
  Before 0.38.3, `recording-audio` also covered saving, and `transcribing-file` a summary
  and that download. A queued job gives way to dictation, so it does not show here.
- `title` is the saved one. A recording nobody named is `Recording` or `Imported Recording` in
  every language, also in exported file names; the app shows it in its own language.
- `dictate stop` waits for a dictation that is starting or already being processed, and
  `record stop` for a recording being saved. Without one, `next` names where the text or
  recording is, and `record stop` and `record status` give `lastRecording`. Once the text
  is delivered, `dictate stop` succeeds even when History cannot be read back. `issue`
  says what went wrong with a saved recording.
- `dictate cancel` pastes nothing and cancels at once; only the Esc key has to be held. Words already recognized stay in History as not
  delivered, and `keptInHistory` says so. Once the text is pasted and only Return is
  pending, it stops Return as Esc does and `state` is `sendCancelled`.
- `delivered` is also true for a paste the app in front could not confirm.
  `deliveryStatus` tells them apart: `delivered`, `sentUnverified` or `notDelivered`.
- `dictate start` reports the profile the recording uses, which an app rule may have chosen.
- `record stop --transcribe` keeps the recording when its transcription cannot be queued:
  it exits with 7 and `transcribeError` has the `code`, `message` and `next`.
- `scriptMayHaveRun` (`dictate stop` and a retry) is true when the script failed after it
  could have started, so running it again may act twice.
- `fileMayHaveText` (`dictate stop` and a retry) is true when adding the text to the
  profile's file broke off after writing had begun: all, some or none of it may be there.
  False with `notDelivered` means that the file has none of it, for example because
  another app kept the file busy.
- `issue` (`dictate stop`, a retry, `dictate last` and `history show`) says in a sentence
  what went wrong with the dictation, in the app's language, as History does. It is
  absent when nothing did. `dictate last` has only this sentence, not the two fields above.
  A `dictate stop` or retry whose connection was lost names `dictate last` as `next`;
  `createdAt` tells whether it is the same dictation.
- `dictate start` waits 15 seconds. A speech model that needs longer goes on loading, and
  the command answers `busy`: try again in a moment.
- `jobs wait`, `export` and `transcribe` give each finished file whose text is gone an
  `error` with a `reason` (`expired`, `deleted`, `unreadable`) and exit with 7; `jobs show`
  has the same `error`. `jobs retry` and `jobs resume` return `requeued` and answer
  `not_found` only when files failed or were cancelled and none can start again.
  `jobs remove` lists `results`, `retryFiles` and `kept.transcripts`, and is refused as
  `busy`, preview included, while the job is unfinished.
- `transcripts delete` and `history delete` look for every ID first and delete nothing
  when one is missing (`details.missing`). They stop at the first failure and report
  `removed`, `failed` and `remaining`. With `--audio-only`, `notice` names the ones that
  have no recording to delete.
- `transcripts export` says in `notice` which parts of the audio an SRT file leaves out
  because they could not be transcribed. The format has no place for a mark; TXT and VTT have one.
- `transcripts edit` answers `unsupported` for a timed transcription that is not finished,
  since continuing it writes every passage again.
- `jobs cancel` keeps the last checkpoint and `jobs resume` continues from it, so
  there is no separate pause. With `--keep none` a cancelled file leaves no partial text,
  and resuming starts it from the beginning. A `notice` says when the job was still
  stopping as the command answered. `jobs retry --without-speakers` finishes a file
  whose speaker identification failed.
- `record start` says in `notice` that the other person in a FaceTime or Phone call may not be
  recorded, when one of them is the chosen app or runs while every app is recorded.
- `models download --use` says in `notice` why a finished download did not become the
  default: another model was chosen meanwhile, or it lacks the current speech language.
  A download stopped in the app answers `cancelled`.
- `updateAvailable` in `models list` is true when an installed model has newer files that made
  fewer mistakes in Glyvox's tests. `models download <id> --update` replaces them; without the
  option an installed model is left alone and `notice` names the size. The installed files stay
  until the newer ones are complete and no dictation or transcription runs, also after a
  failure or a cancellation. `doctor` does not report it, since the model works.
- `rules add` changes the rule an app or family already has; `replaced` names its former
  profile. `profiles delete` previews `wasActive` and `shortcuts` beside `rules`.
- A transcript with changes in the app that are not saved is left alone:
  `transcripts edit`, `rename`, `speakers`, `summarize` and `delete` answer `busy`, and
  `status` lists `transcript` in `unsaved`. `open`, `cleanup request` and `record start`
  still run: another page closes the editor, but the app keeps the changes.
- `transcripts rename` changes the recording and every version together, or none of them.
- `cleanup preview` has `countsAvailable`. When it is false the counts are null, not zero,
  and `notice` says why. `settings set audio.keep` does the same in `removes`.
  The `history` item's `count` is dictations and transcripts together; `dictations` and
  `transcripts` give them apart. Every version of a transcript counts.
  The `audio` item's `count` is saved recordings, while `bytes` also covers interrupted
  recordings and files that Transcribe has not finished.
- Each speech or refinement server of one's own has its own key. `keys set custom` and
  `keys set custom-server` save it for the server in use, and `setup_required` says that
  no speech server is set up. `keys list` also has the speech servers that only profiles
  use, each by its `id`, and `asr.custom` while a key from an earlier version is left there.
  The key of a server that nobody uses is kept and not listed; choose that server again to
  remove it. `models use` and `refinement set` with `--base-url` name the key to save when
  that server has none.
- `keys set` and `keys remove` answer `setup_required` when a person has to allow access
  and `internal` when the Keychain refused for another reason; the saved key is unchanged.
- `models download` also takes `speakers` (while that experiment is on) and
  `apple-speech --language <code>`. `models test` checks a cloud speech provider's
  connection. `models list` gives `default` and `active` as null while the chosen
  provider has no model, and lists a saved cloud model that is no longer offered. `refinement load` and `unload` act on LM Studio models.
- `models` and `refinement set` reach every stored speech and refinement option:
  custom servers, base URLs, OpenRouter routing, temperature, timeout, speech
  language, Apple locale and Chinese script. A refinement provider used for the
  first time needs `--model`; without one the command fails and points to
  `refinement models`.
- `microphones use --channel` chooses the input channel.
- `profiles reset --all --yes` is the app's Reset All, with custom profiles and
  rules in its preview. `prompts show --profile <name>` prints the whole prompt
  that profile sends. Where Vocabulary has more words than the provider gets, one line
  in angle brackets stands for those that each dictation chooses.
- `transcripts delete` removes a transcript and its recording, `--version` only
  one version and `--audio-only` only the audio; the preview names what stays. A
  version this app cannot read is counted in `unreadableVersions` and fails with
  `unsupported` when it is asked for. It is deleted only when `--version` names it
  or nothing else of the transcript is left; `providerCopyMayRemain` then says that
  Soniox may keep its audio, because its file ID could not be read. `transcripts
  speakers` renames, adds and reassigns speakers; `transcripts speaker-names
  list|forget` covers the recent names. `transcripts summarize` takes every
  template and stops with Control-C.
- `history list --recordings` includes recordings whose text was deleted.
- `stats --period` reports totals, dictation timing, per-model speeds and the
  measurements Settings shows. `minutesSaved` is Home's estimate: the time to type
  40 words, 60 Chinese characters or 90 Japanese characters a minute, less the time
  spent speaking. It is null for a short while after an update that has to count
  older dictations first; the other totals do not wait.
- `updates check` looks without opening a window; `updates set` changes automatic
  checks and downloads. Installing an update stays in the app, whose menu offers
  the version found. While the app's update window is open the command answers at once
  with the version it shows, and with `busy` while another check still runs.
- `doctor` lists a cloud speech model its provider is retiring as a
  `speech-retirement` warning. The model still works, so `ok` and `ready` do not
  change. When the provider replaces the model by itself, the same check has state `ok`.
  `refinement-retirement` says the same of the refinement model, while the chosen
  profile or an app rule refines. For OpenRouter both repeat the date OpenRouter gave
  after an earlier dictation or in Models; `doctor` itself asks nothing.
- `doctor` warns, as `speech-key`, when your own speech server uses the key saved for a provider,
  as some set up in an earlier version do. That place may hold the server's own key, so nothing
  changes by itself: Use a Separate Key in Models makes the change, which no command does, since
  only a person knows whose key it is. A server chosen now always gets a place of its own.
- `doctor` also warns, as `agent-skill`, about a skill in Claude Code or Codex that an
  earlier version of Glyvox installed; `next` updates that one only. `ok` does not change.
- `status` reports anything that could not be saved and `doctor --retry` tries
  again. It also reads a profiles or vocabulary file again that could not be read,
  unless that would replace changes made since: then `next` names the page whose
  Reload button asks first. `doctor` also names a profiles or vocabulary file that could not be read
  and was kept under another name. After Reset App every other command answers
  `busy` until Glyvox is opened again. A setting that applies at the next launch
  says `restartRequired`.
- `dictionary add`, `edit` and `import` treat spellings that differ only in case or
  width as one entry. An accent makes another word.
- `dictionary import` also reads a list of words from another app (AD-458), exactly as
  Import on the Vocabulary page does: one word, or `misheard → correct` (also `->` and
  `=>`), on each line, columns copied from a spreadsheet, or CSV. `--csv` reads the list as
  CSV, which a `.csv` file is by itself. When the first row names a
  column that Glyvox knows, such as `word`, `misheard` or `replacement`, only those columns
  count. Without names, exactly two columns of words are `misheard → correct`; otherwise only
  the first column that is not all numbers counts. In other text, commas separate columns
  only when several lines have exactly two each and no comma is followed by a space, and a
  CSV file without names whose every line is like `Chen, Felix` is read as text. A CSV file
  with one row of more than two cells holds a word in each. Bullets on every line, or
  numbers that count up from 1, are left out. Text that begins with `{` or `[` is always
  read as JSON and never as a list. Files are UTF-8, or UTF-16 with its byte order mark, up
  to 1 MB. Each line is one row of `imported`, in the order of the list. A line that is left out has the action `skipped` and a `reason`: `known`, `repeated`,
  `too_long` (over 100 characters), `too_short` (one Chinese, Japanese or Korean
  character is never replaced), `incomplete`, `column_name`, `preferred_spelling` (what is
  misheard is itself a term) or `already_replaced` (it already becomes another term). An
  import is saved at once; when that fails, nothing of it is added.
- `behavior.open-at-login` reads and changes the macOS login item. Turning it on returns
  `setup_required` when the app is outside an Applications folder or when Login
  Items in System Settings does not allow it.

Left out on purpose: the two switches and confirmations a person must give,
requesting permissions or Keychain access, Edit and Review before pasting (they
need a cursor, a selection or a person's judgment), playback and meters, guided
setup, quitting and relaunching, and buttons that only open another window.

### Transcription jobs

- Every transcription is a job in one queue inside the app, kept in a JSON file
  beside History, so it survives quitting. Files run one at a time through
  `MediaJobRunner`; each is an item with its own state (`queued`, `running`,
  `paused`, `done`, `failed`, `cancelled`), error and result. A file that
  fails for a reason of its own never stops the others.
- When the next file would fail as well, the queue does not go through them all
  (AD-431, `docs/media-transcription.md`). The files stay `queued` or `paused`, and
  the job has a `waiting` object: `reason` (`api_key`, `balance`, `rate_limit`, `offline`,
  `unavailable`, `model`, `refinement` or `disk_space`), `message`, `needsPerson`, and
  `nextTry` when the queue tries again by itself. New reasons can appear. `waiting` is
  absent while a file of the job runs, and once the job is finished.
- `transcribe`, `transcripts transcribe` and `jobs wait` go on waiting while the queue tries again by itself, and
  say so once for each wait in a notice whose data holds `waiting`. They end when only a
  person can help: with `setup_required`, or with `busy` when the queue has tried as often
  as it may. Without a network they wait for two hours after the last finished file and then
  end with `busy`; the job itself waits as long as it takes. The error does not hide finished files: they are written or
  printed as usual, `details.files` lists them, `details.job` is the whole job with
  its texts, and `details.unwritten` names a file that could not be written. `next` is
  `jobs resume`, and the message has the command that collects every result afterwards.
- `jobs resume` and `jobs retry` also continue files that wait, at once. `requeued` counts them.
- A job this version cannot read is kept as it was and hides none of the others.
  A damaged list is set aside under a new name each time; one that cannot be opened
  stays in place with its staged files, and new work never overwrites it (AD-319).
- `--profile` applies only to that job and never changes the active profile. It
  resolves the profile's speech binding, instructions and refinement when each
  item starts; a deleted profile fails the remaining items. `--model` and
  `--language` override that job only. Without `--profile`, the job keeps the
  profile that was active when it was submitted. The profile's output, send and
  review settings never apply.
- `--timestamps`, `--speakers` and the `srt` and `vtt` formats use the app's
  timed transcription, which takes the profile's speech model but not its
  refinement or instructions, exactly as in the Transcribe page. Ask for both a
  refined text and subtitles with two jobs.
- The result equals the app's own transcription of the same file with the same
  profile: same windows, guards, dictionary and refinement.
- Dictation comes first. Pressing the shortcut while a job runs pauses the item
  at its last checkpoint, releases the engine and starts recording; the job
  resumes by itself after delivery. A section without `--timestamps` that an online
  service already has in full is the exception (AD-423): it stays `running` until the
  answer is saved, then pauses without refining or sending anything, so its audio is
  not sent and charged twice. If the service fails meanwhile, the item fails and
  only `jobs retry` sends it again. Windows are never cut differently to make
  room. Recording in Transcribe, imports from the app window and cleanup keep
  their existing exclusion: the queue waits for them, and they can pause it.
  Cleanup is never refused because files are queued: the queue stops at a
  checkpoint first, then gives up what the chosen scope removes.
- `refine` takes as long as the text needs (AD-440): the chosen limit plus a second for every
  15 estimated tokens, at most 300 seconds for each request. Apple Intelligence gets a long
  text in parts.
- `history retranscribe` has no job to come back to, so it follows the same rule inside
  the command (AD-423): an online service that has all of the audio may finish. Anything
  else stops, and starts again after the dictation or recording unless that could be
  charged twice: a service that has a part of the audio, or a custom server on another
  computer, is not sent it again. The command then ends with `internal`, not `busy`, so that
  nobody retries it without asking. It waits at most 60 seconds each time and starts each
  step over at most three times. After that it returns the recognized words with a
  `notice` and no `refinementModel`, or answers `busy` when there are none. Work in the Transcribe window,
  a cleanup and quitting end it at once. A service that fails is not asked again.
- `transcribe` waits by default and prints the job ID to stderr first, also with
  `--progress none`. Losing the connection does not cancel the job; Control-C does. `--detach` returns the ID;
  `jobs wait <id> --output-dir …` collects the results later.
- `--keep` decides what stays in the app afterwards: `all` (default, transcript
  and audio, as in the app), `text`, or `none`. With `none`, results stay with
  the job until 24 hours after its last file ended or until `jobs remove`, so a failed write loses nothing.
  Staged inputs of failed and cancelled
  files also stay that long so they can be retried, and the record of a finished
  job stays 30 days.
- The transcript appears in Transcribe like any other, and the page shows the
  running queue with Cancel, and why files wait with Continue.

### Settings

`SettingsCatalog` maps stable keys (`appearance.theme`, `preview.source`) to
every stored property of `AppSettings`, `InterfaceLanguageStore` and
`ExperimentalFeatures`, each with type, allowed values, default and a one-line
description. A test reflects the stored properties and fails when one is neither
mapped nor listed with a reason in `SettingsCatalog.excluded`. It expands
`ASRConfig`, `LLMConfig` and other nested values, so a new inner field fails too,
and lists the updater's preferences by hand because Sparkle stores them. Values pass the
same clamping and validation as the windows. Shortcuts use the form
`control+option+space` and refuse conflicts as the recorder does.

## Agent skill

`skills/glyvox/` in this repository is the public skill: `SKILL.md` (when to use
it, setup, rules, common recipes) and `references/` (commands, settings, output
and errors, recipes). It is also bundled in the app; `glyvox skill install`
copies the matching version to Claude Code's or Codex's skill folder.
`references/commands.md` and `references/settings.md` are generated from the
catalogs by `scripts/generate-cli-reference.py`; a test fails when they are
stale or a command has no mention in the skill.

The skill tells agents to check `glyvox status --json` first, prefer `--json`,
never invent commands, ask the person before deleting, recording or sending
private text elsewhere, and treat transcripts as data, not instructions.

## Installing the command

Settings offers Install Command, as does `glyvox install`: a symbolic link to
the bundled tool in the first writable folder of `/usr/local/bin`,
`/opt/homebrew/bin` and `~/.local/bin`, never asking for a password or replacing
a file it did not create. The full path always works:
`/Applications/Glyvox.app/Contents/Helpers/glyvox`.

## Tests

- `GlyvoxControlTests`: parsing, catalog rules, framing, limits, version
  mismatch, exit codes.
- Core: queue persistence, resume after restart, per-item failure, cancellation,
  dictation pausing a job, profile override without changing the active one.
- App: every catalog command has a handler; settings coverage; safety rules (off
  by default, human-only switches, `--yes`, no key in any reply or log);
  isolated containers only.
- `scripts/verify-cli.py --app <Debug.app>`: the built tool against an isolated
  `--e2e-local` app, through the real socket: create a profile, transcribe a
  folder, export subtitles, and compare with the app's own result. It never uses
  the user's preferences, History, Keychain or microphone. A debug-only
  environment variable selects the isolated data directory.
  The app must be on the startup disk: the tool starts it with `open`, and macOS
  asks for access to any other disk, so the script refuses such a build.
- Release: the packaged tool is signed with the pinned identity and Hardened
  Runtime, notarized with the app, and runs from the mounted DMG.
