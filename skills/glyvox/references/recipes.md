# Recipes

Replace names, paths and IDs with the user's own. Run `glyvox status --json` first.

## One recording to text

```sh
glyvox transcribe ~/Desktop/memo.m4a                       # prints the text
glyvox transcribe memo.m4a --no-refine                     # exact words
glyvox transcribe entrevista.mp4 --language es             # known language
```

Video works too; its sound is used.

## Action items from many meetings

```sh
glyvox profiles create "Action items" \
  --task "List the action items in the recording." \
  --instructions "One bullet per action with its owner and date if they were said. Write None if there are none." --json
glyvox transcribe ~/Meetings --profile "Action items" --language auto --detach --json
glyvox jobs wait JOB --format txt --output-dir ~/ActionItems --json
```

For transcripts already in the app, use `glyvox transcripts summarize TITLE
--template action-items` instead.

## Clean text and subtitles of the same files

```sh
glyvox transcribe ~/Videos/Course --profile Clean --format txt --output-dir out/text
glyvox transcribe ~/Videos/Course --format srt,vtt --output-dir out/subtitles --keep none
```

## An interview with named speakers

Telling speakers apart is an experimental feature with its own model. Ask before you
turn it on or download the model.

```sh
glyvox transcribe interview.wav --speakers --speaker-count 2 --json
glyvox transcripts speakers interview --json
glyvox transcripts speakers interview --rename "Speaker 1=Ana,Speaker 2=Ben"
glyvox transcripts export interview --timestamps --output-dir .
```

Check who is who from the text, or ask; never guess names.

## Watch a job that takes hours

```sh
glyvox jobs list --state queued,running,paused --json
glyvox jobs show JOB --json
glyvox jobs cancel JOB      # finished files keep their results
glyvox jobs resume JOB      # continues a cancelled job, from the start with --keep none
glyvox jobs retry JOB       # failed and cancelled files again
```

Jobs survive quitting the app. `paused` is normal while the user dictates; the job
continues by itself. A job with `waiting` was refused by a service: with `needsPerson` it
goes on only after `glyvox jobs resume JOB`, otherwise by itself.

## Process new files automatically

Run a script on a schedule the user chose. It skips a file that already has output,
and does nothing while Glyvox still has work: a run that was cut off leaves its job in
the app, and starting again would transcribe the same file a second time.

```sh
#!/bin/sh
in="$HOME/Recordings"; out="$HOME/Transcripts"; mkdir -p "$out"
jobs=$(glyvox jobs list --state queued,running,paused --json) || exit
printf '%s' "$jobs" | jq -r '.data.jobs[] | select(.waiting.needsPerson) | "\(.id) waits: \(.waiting.message)"' >&2
[ "$(printf '%s' "$jobs" | jq '.data.jobs | length')" = 0 ] || exit 0
for file in "$in"/*.m4a; do
  [ -e "$file" ] || continue
  name=$(basename "$file" .m4a)
  [ -e "$out/$name.txt" ] && continue
  glyvox transcribe "$file" --profile "Voice memos" --format txt --output-dir "$out" --keep none
  case $? in 5|6) exit 1 ;; esac   # the service or the setup refuses files: the next one would fail too
done
```

One file that fails for a reason of its own does not stop the others. Each job's ID is on stderr (`Job …`).
When a run was cut off, collect the finished job before the next one with
`glyvox jobs export JOB --format txt --output-dir ~/Transcripts`: its text stays for 24
hours, and a file without output is transcribed again.

## Use Glyvox as one step in a pipeline

```sh
glyvox transcribe call.m4a --json | jq -r '.data.job.items[0].text' | your-tool
pbpaste | glyvox refine --profile Concise | pbcopy
```

## Write a good profile

- Describe the result, not the process: "Short paragraphs, one topic each", "A bullet
  list of decisions".
- Say what must survive: numbers, names, questions.
- Put the one thing that matters most in `--task`, and always a new format. Leave it
  out when the result is just the cleaned transcript.
- Use `--no-refine` for exact words.
- Bind a speech model with `--speech-model` when this material needs a different one;
  `default` removes it.
- Where dictated text goes (`--send-to`) and `--send-automatically` affect dictation,
  never `transcribe`.

Compare two versions on the same text before changing a profile the user relies on:

```sh
glyvox refine --profile Clean --json < sample.txt
glyvox refine --profile "Clean draft" --json < sample.txt
```

## Set up a model

```sh
glyvox models list --location local --json     # recommended, sizes, languages
glyvox models download MODEL --use             # tell the user the size first
glyvox models show MODEL --json
```

For a cloud model the user saves the key in their own terminal with
`glyvox keys set PROVIDER`, and `glyvox models test` or `glyvox refinement test`
checks it. Tell them audio or text then goes to that provider.

## Back up and move profiles and vocabulary

```sh
glyvox profiles export --output profiles.json
glyvox dictionary export --output dictionary.json
glyvox profiles import profiles.json --on-conflict rename
glyvox dictionary import dictionary.json --on-conflict merge
```

`dictionary import` also takes words from another dictation app, a spreadsheet or the
user's notes: a CSV file, or text with one word or `misheard → correct` on each line.

```sh
glyvox dictionary import words.csv --json
```

Lines it leaves out have the action `skipped` and a `reason`. Every line of a list
becomes a term, so never import prose: take the names out of it first.

## Record and transcribe, when the user asks for it

```sh
glyvox record start --title "Weekly" --json
glyvox record status --json
glyvox record stop --transcribe --json
```

Recording needs the second switch, Allow starting recordings, and a microphone
permission the user has already given. `record sources` lists apps whose sound can be
added with `--app`.
