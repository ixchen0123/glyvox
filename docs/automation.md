# Automation

Scripts and AI agents can also use the whole app through the `glyvox` command, off by default: see [Command line and agent skill](cli.md). This page covers Shortcuts and what happens to a dictation's final text.

Configure output in **Settings → Output and automation**. The default remains **Insert at cursor**. **Send to script** runs the executable you choose after refinement, Chinese conversion and vocabulary replacement. The destination, script path and insertion method are fixed when recording starts, including any later retry of failed speech recognition. History records script completion separately from cursor insertion. Reviewing old audio never sends text to a script.

## Shortcuts

Glyvox exposes **Start Dictation**, **Stop Dictation** and **Cancel Dictation** in Apple Shortcuts. Start returns after recording begins; Stop begins transcription and returns while processing continues. Repeated Start does not toggle recording off. Cancel discards the recording at once, without the hold that Esc needs; words that are already recognized stay in History, marked as not delivered. It cannot undo delivery once it has started; while Return is still pending after a paste, it keeps the text and presses nothing, as one press of Esc does. A recording also ends when the Mac is locked, goes to sleep or switches to another user; its words are processed as usual. A start in the moment after a stop, while the last syllable is still captured, is refused instead of joining the recording that is ending.

Stop and Cancel return what they did, never an error for having nothing to do, so a shortcut may always stop first. Stop returns **Recording Stopped**, **Not Recording** or **Cancelled Before Recording**; Cancel returns **Dictation Cancelled**, **Nothing to Cancel** or **Pasted, Not Sent**.

Until someone is back after a lock, sleep or a switch of user, Start Dictation, `glyvox dictate start` and `glyvox record start` are refused and say why (`user_away` for the commands).

The actions run in the background and reuse normal permissions, model readiness, recovery and focus checks. Keep the intended editor focused when using cursor output. If Shortcuts or another app changes focus, Glyvox cannot infer the previous target. Script output does not require Accessibility for insertion, though app context and modifier-only hotkeys still use it. Early actions wait up to ten seconds for app startup; recording startup has a fifteen-second deadline. A speech model that needs longer goes on loading without opening the microphone; the action says so, and the next start finds the model ready. Actions are rejected once approved shutdown begins.

These are main-app [AudioRecordingIntent](https://developer.apple.com/documentation/appintents/audiorecordingintent) actions with an [AppShortcutsProvider](https://developer.apple.com/documentation/appintents/appshortcutsprovider), supporting macOS 15+. macOS 26+ uses explicit [background execution](https://developer.apple.com/documentation/appintents/appintent/supportedmodes).

## Script delivery

`ScriptDelivery.send(text:to:timeout:)` sends final text once to an absolute, executable, regular file selected by the user. The executable receives **exact UTF-8 text on stdin**, with no added newline and no arguments. Glyvox invokes the file directly through `Process.executableURL`; it does not construct a shell command or interpolate the text. A script needs its own shebang. Its working directory is its parent folder, and it inherits the app's environment.

Successful delivery means all input was written and the process exited with status zero. It does not prove that a downstream app or service accepted the text. Stdout is ignored; a nonzero exit returns at most 300 characters of stderr. Missing files, execute permission errors and nonregular files fail before launch. `unavailableReason(path:)` provides the same check for configuration and recording prerequisites.

The default deadline is **10 seconds**. Cancellation or timeout closes Glyvox's pipes, requests termination, and kills the selected process after one second if it remains running. Quitting Glyvox gives a running script up to five seconds, then ends it together with what it started, unless that has detached. Glyvox never retries delivery automatically: a script may already have performed external actions before an error. Scripts should finish their work before exiting and handle duplicate requests themselves when appropriate. The script's own exit decides the result, at most 0.5 seconds later: something it leaves running in the background goes on and may still write output, which Glyvox drops. Send stderr elsewhere (`long-task 2>/dev/null &`) if the program should also outlive Glyvox, since writing to it after Glyvox has quit can end the program. Glyvox cannot undo script effects or guarantee termination of descendants that detach from the selected process.

The shared `CLIProcess` runner drains stdout and stderr while writing stdin, retains at most **1 MiB per output stream**, and reports capture truncation. Its nonblocking poll loop checks cancellation and a monotonic deadline even when the parent has exited but a descendant still holds pipes; script delivery passes an `outputGrace` that ends that wait early, sends stdout to `/dev/null` and keeps draining stderr until its last writer closes it. Incomplete stdin delivery cannot report success. Per-descriptor `F_SETNOSIGPIPE` handles an early reader exit without changing the app's global signal behavior. Existing warm-session and line-reader interfaces remain unchanged.

## Example script

Save this as `dictation.sh`, make it executable with `chmod +x dictation.sh`, then select it in Settings. It appends each result to a text file in the same directory.

```sh
#!/bin/sh
set -eu
/bin/cat >> dictations.txt
/usr/bin/printf '\n' >> dictations.txt
```

Script failures leave the final text available in History and show an error. They never trigger a paste or an automatic second execution.

## Profile destinations (AD-104)

Each profile can choose its own **Send to** in Profiles → Output: **Use App Default** (the setting above), **Insert at Cursor**, **Copy Only** or **Add to File**. The choice is captured with the rest of the recording when it starts. **Copy Only** puts the final text on the clipboard and pastes nothing. **Add to File** appends the final text as its own line to the file you chose, creating it when needed. Its path may contain `{date}` (`yyyy-MM-dd`), `{time}` (`HH-mm`) and `{app}` (the name of the app in front when recording started, with `/` and `:` replaced); nothing else is filled in and a model never chooses the path. Writes use `NSFileCoordinator`, so a file in an iCloud folder such as an Obsidian vault is safe. A missing folder blocks recording before the microphone opens. When `{app}` is part of a folder, Settings and Home check only the folders before it. A failed write keeps the text in History without a paste and takes back a half-written line. Another program, such as iCloud, can hold the file: Glyvox waits up to **10 seconds**, or until it quits, and then never adds the text later. If writing had already begun, the message says that the text may be in the file. History stores these outputs as `copy` and `file`.

## Sending after the paste (AD-104)

Return is pressed only after a paste that the original field confirmed, and only once:

- **Review before pasting** (an option of each profile, off by default) pauses a cursor dictation before any clipboard write or paste only when it has something to check (AD-190): a number, unit, day, negation or name refinement changed (a name from Vocabulary or recent dictations excepted), an unknown identifier, a speech-guard correction, or words the speech model was unsure of (low word confidence from engines with a measured threshold: Parakeet, WhisperKit Large v3 Turbo and Qwen3-ASR 1.7B, whose extra scoring pass runs only when review is on; adjacent unsure words form one place). Ordinary cleanup pastes as before. Each place offers its answer: Now or Original (1 and 2), or an editable field with the doubtful words selected. When WhisperKit places a known closing phrase beyond the recording, review marks the last few seconds as an estimate and preserves the words. These signals cannot detect every misrecognition. No additional model call is made. A clip uses up to four seconds around a measured location or six seconds around a marked estimate. The recording retention preference is unchanged.
  Return pastes. The reviewed text can only go to the original destination and never triggers Return. macOS gives the keyboard back to that field a moment after the panel closes, so Glyvox waits up to one second for it (AD-445). If Glyvox cannot validate the original field before pasting, it keeps the draft in History and the recording window opens again to say so. Esc keeps the draft without changing the clipboard. Wait for the History receipt. If saving fails, the draft remains in memory. Quit retries pending writes once. Practice, selection edits, retries, copy-only, file and script destinations do not open this review.
- **Shift to send** (Settings → Send after pasting, off by default): press Shift while recording; the recording window shows **Send ↩**. Each press toggles the lock. It is unavailable when the shortcut itself uses Shift, for edits, and for destinations other than the cursor.
- **Send automatically** (per profile) presses Return only in these apps (AD-360), and never without read-back confirmation:
  - AI apps, code editors and terminals on the list in `SpeedMetricsSnapshot.aiDestinationPrefixes`.
  - An app with its own rule for this profile in **Profile by app**, while **Choose profile by app** is on. This is how to allow an AI app that is not listed, or a web app such as ChatGPT installed from Safari or Chrome. A rule for a whole family, such as Documents, does not count.

  It never applies in browsers or known email, work chat and personal messaging apps, even with a rule. Any other app gets the paste without Return, and the recording window says **Pasted, not sent.** once per app until Glyvox quits.
- **Copy Last Dictation** in the menu bar recovers the current completed text to the clipboard only. It waits for any pending paste receiver and checks that the dictation is still current. Starting another dictation, deleting the entry or restarting retires the shortcut. For older text use History.
- **Flags** hold a send: numbers, units or negations that refinement changed, days it replaced with another (明天 written as 昨天, "last week" as "next week"; AD-432), parts of the day it replaced (早上 written as 晚上, "this morning" as "this evening"; AD-437), names refinement introduced, code-like words not in Vocabulary (optional) and speech-guard corrections. Digit runs are compared in order and by count. A negation moving between retained actions can also be flagged. Days, weeks, months and years relative to today are read in Chinese, English, Japanese, Korean and Spanish; one left out, two swapped or one written as a date is not flagged. A part of the day is read in the same languages by the hours people mean by it, so 傍晚 for 下午 or 晚上 and "tonight" for "this evening" are no change; beside an hour the time decides, and 晚上兩點 is 凌晨兩點. Chinese characters without kana are read as Japanese where the speech language is Japanese, or under Auto where Japanese is among the preferred languages and Chinese is not: 二百五 is 205 there and 250 in Chinese (AD-428). Up to 20 flags are saved. Flags that hold the send take priority over advisory identifiers. This comparison cannot catch an original mishearing carried through unchanged. The text stays pasted; by default the recording window lists up to three flagged phrases, each number with its whole unit, and you press Return yourself, or choose **Paste Without Sending**.
- The cancel window counts from the release and overlaps processing: 1 second for a Shift-locked send, 0.5 seconds for an automatic one. Return then waits up to one more second for held keys such as Shift to be let go. One press of Esc keeps the paste and sends nothing until the moment Return is pressed, and so does Cancel Dictation in the menu. Return also waits for an Esc that is still held from the recording: held long enough it stops the send (AD-384); locking the Mac does the same (AD-360).
- Editors that draw their own text (Warp, Zed, Ghostty and similar) cannot confirm a paste, and Terminal and iTerm2 cannot when the program inside shows it differently, as Claude Code does with long text. The terminal inside VS Code, Cursor and other apps built on xterm.js never can, while their editors do. A Shift-locked send presses Return there only with **Send in terminals that can't confirm**; automatic sends never do, and the recording window says so once per app until Glyvox quits.
- Email apps never send with Return, and neither does a paste into a web area without a caret, such as an editable page that is one document, or into Google Docs, Slides or Sheets, where Return adds a line or leaves the cell. Return is posted with no modifier flags after waiting briefly for held keys, and only while focus is still in the original field.
- A recording that stopped by itself at its limit is pasted and never sent, since the speech may break off mid-sentence.

The flags and review before pasting compare amounts by what they mean, not how they are written (`SpokenNumbers`): 百分之五十 is 50%, 三點半 is 3:30, 十二月二十五號 is 12/25. A percentage is not a plain number, 5/12 is not 12/5, and morning is not afternoon. An amount Glyvox cannot read, such as an approximate one or a number in Thai words, is flagged when refinement writes it in digits. A small number in words is flagged when another takes its place (打八折 to 打九折), not when it only goes or comes. $3.5M is not $3.5B, 二十幾 is not 20, and Wednesday is not Thursday. Half is 50%, 90 minutes are an hour and a half, and quarter to five is 4:45. The same number in another unit is flagged too: 35 GB is not 35 MB, and 90 公分 is not 90 公尺. Units are worked out first, so 1,000 m is 1 km and 500 g is half a kilo. A unit that refinement adds or leaves out is not flagged. Unit words are compared in Chinese, English, Japanese and Korean, elsewhere mostly symbols such as GB and cm.

A correction is judged by what the speaker settled on (`SpokenCorrections`, AD-427), in Chinese, English, Japanese and Korean. "Thursday, no wait, Friday" written as "Thursday, not Friday" is flagged, and so is a text that keeps only Thursday, says "Thursday or Friday" or swaps the two (AD-476). "Friday" alone is not flagged when the rest of the text is what was said, apart from fillers, marks and case. An apology in the middle of a sentence, another word that changed or a third amount is not sure enough, so the send still stops. Many corrections are still missed, more in Korean than elsewhere. A unit or half of the day that was said may be written short: thirty-five gigabytes as 35 GB, three thirty in the afternoon as 3:30 PM. 35 Gb, 35 MB and a PM that nobody said are flagged (AD-426).

History stores the flags (`flags`, JSON), the request (`sendRequest`: `shift` or `auto`) and whether Return was pressed (`submitted`).

## Profile and Edit shortcuts (AD-104)

Settings → Keyboard shortcuts holds up to two profile shortcuts and an **Edit selection** shortcut, all unset by default. They follow the dictation shortcut's Hold or Toggle behavior and Trigger Delay. A profile shortcut dictates with its profile in any app, ignoring app rules. The Edit shortcut reads the current selection once, when pressed; with nothing selected, or more than 4,000 characters (`AppContext.maximumSelectionCharacters`, the most a refinement request carries), the microphone never opens. The spoken instruction rewrites the selection through the refinement provider (a profile without refinement edits with Clean's instructions) and the result replaces the selection at the cursor. The result is plain text, so any images, links and formatting in the selection are lost. If refinement fails, times out, is rejected or is off, nothing is pasted or copied: the selection stays, the recording window gives the reason and History keeps the instruction as not delivered. With Read app context on, a dictation over a longer selection sends refinement only the spoken words, never part of the selection, and the result is copied instead of pasted. Edits never send, use profile destinations or flag words. Read app context stays independent: the Edit shortcut is the explicit consent to read that one selection. With it off, refinement receives the selection and the instruction, not the app's name or kind (AD-361); History still names the app from the captured destination.

## Sending to an agent in tmux

A script destination can paste into a terminal pane without switching windows. Save, `chmod +x` and choose this script; set `PANE` to the target (`session:window.pane`) and the absolute tmux path:

```sh
#!/bin/sh
# Paste Glyvox's final text into a tmux pane.
set -eu
TMUX_BIN=/opt/homebrew/bin/tmux   # absolute path: scripts inherit the app's environment
PANE="agent:1.0"
SEND_ENTER=1                      # 0 only pastes

text=$(/bin/cat)
# Join lines: a pane without bracketed paste would run each line on its own.
text=$(printf '%s' "$text" | /usr/bin/tr '\n' ' ')
printf '%s' "$text" | "$TMUX_BIN" load-buffer -b glyvox -
"$TMUX_BIN" paste-buffer -d -p -b glyvox -t "$PANE"
if [ "$SEND_ENTER" = 1 ]; then
  "$TMUX_BIN" send-keys -t "$PANE" Enter
fi
```

`paste-buffer` turns LF into CR, and `-p` adds bracketed-paste markers only when the pane asked for them; without them every line break acts as Enter, and `-r` does not help because shells treat LF as Enter too. The named buffer is deleted after pasting (`-d`), so your own tmux buffers are untouched. Exit status 0 means tmux accepted the text, not that the agent read it. Add `-S <socket>` when your tmux server uses another socket.

## Measurements (AD-104)

Settings → Send after pasting → Measurements shows local counts: flagged dictations, sends, read-back confirmations for AI apps and shortcut presses ignored while a dictation was processing. They come from History and `speed-metrics.json` in the data folder (counts per destination bundle ID and capture timing by input type, never text) and are never sent. `python3 scripts/speed-metrics.py` prints the full report from a temporary read-only copy; `eval/speed/` exports retained recordings for labeling and scores flag precision, residual errors and whether errors change an AI's answer (see its README).

## Validation and references

Shortcuts invocation, cold launch and insertion into a real focused editor are manual checks. Tests use temporary executable fixtures only. They cover literal Unicode, newlines and shell metacharacters; path validation; nonzero status and bounded errors; output beyond both capture limits; blocked stdin; early reader exit; cancellation; timeout after parent exit; and no automatic retries. No user-selected script is run by the test suite.

The process contract follows Apple's [Process documentation](https://developer.apple.com/documentation/foundation/process), including [Pipe handling for standard output](https://developer.apple.com/documentation/foundation/process/standardoutput), and the Darwin [poll](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/poll.2.html) and [write](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/write.2.html) contracts.
