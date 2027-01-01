# What subscription CLIs send when they refine

Claude Code and Codex can refine dictations on the user's own subscription
(`CLIRefiner`). Both are coding agents: by default each request would also carry
the agent's identity, its tools, MCP servers, skills, memory, hooks, the user's
settings and a description of the machine. Glyvox switches off everything either
CLI lets it switch off without leaving the subscription login (AD-227). This page
records what that leaves and how to check it.

The switches live in Swift (`CLIRefiner.Tool`, `CLIRefiner.codexIsolationOverrides`)
and in `scripts/cli-refiner-isolation.json`, which `CLIRefinerIsolationTests` keeps
equal to them and the request check below reads.

## The rule

- Only Glyvox's own system prompt and user message may reach the model, plus the
  fixed items under "Cannot be switched off". Where a CLI still adds text of its
  own, Glyvox's rules end with `CLIRefiner.hostTextGuard`, which says that text is
  not part of the task and that the rules win.
- Keep the subscription login. Never move `HOME` or `CLAUDE_CONFIG_DIR`, and
  never copy a login file: Codex rewrites `auth.json` by renaming a new file into
  place when it refreshes a token, so a copy would rotate the user's real refresh
  token away and sign them out. Codex's own home moves only as described under
  "Codex", with links to the login. `--bare` and `CLAUDE_CODE_SIMPLE` refuse the
  claude.ai login ("Not logged in · Please run /login").
- An option the installed version does not list in its help (`claude --help`,
  `codex exec --help`, read once per executable file by `CLIFlagSupport`) is left
  out, so an older CLI still refines. Codex refuses an unknown `-c` key outright
  ("unknown configuration field"), so its overrides are first tried on `codex
  features list`, which only loads the configuration, and each key it names is
  dropped. A failed help run passes every option and is retried after 30 seconds.

## Is anyone signed in?

Guided setup sends one sample when the user chooses a tool, and saves the choice
only after a good answer (AD-244). If that request fails, Glyvox asks the tool once
whether a login is stored: `claude auth status` or `codex login status`, in the same
environment as the request. It reads only the exit code (1 means signed out) and
discards the output, which can name the account. Any other code, a slow answer or a
Claude Code version whose help lists no `auth` command counts as unknown: such a
version could take the words as a prompt. Nothing asks in the background.

A tool that ends without an answer reports `RefinerError.toolFailed`, never its exit
code as an HTTP status.

## Claude Code

Arguments: `-p --output-format stream-json --verbose --system-prompt <Glyvox
rules and hostTextGuard> --tools "" --restricted --strict-mcp-config
--disable-slash-commands --no-session-persistence --safe-mode`, plus model, effort
and the fast-mode setting. The warm session adds `--input-format stream-json`.

Environment, set for every run:

| Variable | Removes |
| --- | --- |
| `CLAUDE_CODE_ATTRIBUTION_HEADER=0` | The first system block (CLI version, entry point and a prompt fingerprint) |
| `CLAUDE_CODE_DISABLE_ARTIFACT=1` | The Artifact tool, which publishes a web page. `-p` and `--tools ""` already leave it out; this keeps it out if either changes ([Artifacts](https://code.claude.com/docs/en/artifacts), checked January 2, 2027) |
| `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1` | `context_management` and the experimental beta headers; the one-hour cache write a one-off request never reads |
| `DISABLE_TELEMETRY=1` | Claude Code's own usage statistics, which otherwise go to Anthropic and its service providers (AD-361) |
| `DISABLE_ERROR_REPORTING=1` | Its error reports |

The last two are also set when Glyvox only reads the options or the model list
(`Tool.launchEnvironment`).

Removed when inherited: every variable whose name starts with `CLAUDE`, plus
`MAX_THINKING_TOKENS`, `ANTHROPIC_BETAS` and `ANTHROPIC_CUSTOM_HEADERS`. A Glyvox
started from a Claude Code or Claude desktop session, or from a shell that exports
them, would otherwise pass on dozens: the host's session ID, entry point, account
email and scratchpad (the environment message then lists the host's folders and
scratchpad instructions, and an SDK entry point adds a session-title request, a
second model call per dictation), effort, thinking and fast-mode overrides, and
`CLAUDE_CODE_SIMPLE`, which is `--bare` and refuses the subscription login. Kept:
`CLAUDE_CONFIG_DIR`, the `CLAUDE_CODE_OAUTH_*` login variables, the client
certificate variables, `CLAUDE_CODE_API_KEY_HELPER_TTL_MS` and the
`CLAUDE_CODE_USE_*` / `CLAUDE_CODE_SKIP_*` provider switches: they say where the
login lives and how the user signs in. `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` is
kept as the user's own choice; Glyvox does not set it.

Fast mode (`speed`) and effort (`output_config.effort`) still reach the request
with the betas, usage statistics and nonessential traffic disabled, in cold and warm
runs, and the model list still says which models have fast mode (`--models`; checked
with 2.1.348 on 2026-12-25). `opus`, `claude-opus-5-5` and `claude-fable-5-2` send `speed`;
`claude-opus-5-6` never does (same version, 2027-01-02), so Glyvox shows no fast mode for a name
that means Opus 5.6, nor without a chosen model (AD-465). `DISABLE_TELEMETRY` also stops Claude Code from fetching
feature flags, so repeat both checks when it updates.

### Cannot be switched off (Claude Code 2.1.348)

- **Identity sentence.** A system block "You are a Claude agent, built on
  Anthropic's Claude Agent SDK." is added beside `--system-prompt`; no option or
  variable removes it.
- **Account context.** The first user message starts with a `<system-reminder>`
  holding a `# userEmail` section: the signed-in account's email address and an
  instruction to treat it as private. It comes from the login, not from settings.
- **Environment message.** A second message with role `system` describes the
  working directory (Glyvox's empty temporary directory, "not a git repository"),
  platform, shell, OS version, model name, knowledge cutoff and date.
- Request metadata: `metadata.user_id` (device, account and session IDs) and the
  OAuth headers. These identify the account to Anthropic, which it knows anyway;
  they are not prompt text.

The request is laid out as `system[0]` the identity sentence (fixed text in the
executable, before its static-prompt breakpoint), `system[1]` Glyvox's rules,
`messages[0]` the user message (the account reminder, then Glyvox's text with the
transcript inside `<transcript>`), `messages[1]` the environment message.
`--show` prints this layout. What Glyvox does about the three items:
`hostTextGuard` at the end of its rules names an identity line, an account email
and an environment description as text that is not part of the task, to be
ignored and never mentioned, and says its rules win; the user message already
frames the speech as `<transcript>`.

Tried without effect (the three items stay, checked through the proxy):
`CLAUDE_CODE_SIMPLE_SYSTEM_PROMPT`, `CLAUDE_CODE_SYSTEM_PROMPT_FEATURE_FLAG`,
`CLAUDE_CODE_ENVIRONMENT_KIND`, `CLAUDE_CODE_BLANK_LAUNCH_ENV`,
`CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`, `CLAUDE_CODE_USER_EMAIL` and
`CCR_SESSION_ACCOUNT_EMAIL` (set or empty), `--system-prompt-snapshot off`,
`--input-format stream-json`, `--exclude-dynamic-system-prompt-sections` (its help
says it is ignored with `--system-prompt`), `includeGitInstructions: false`, the
telemetry and nonessential-traffic switches. `CLAUDE_CODE_SIMPLE=1` without
`--bare` signs the run out.

## Codex

Arguments: `exec --sandbox read-only --skip-git-repo-check -o <file> --ephemeral
--ignore-user-config --ignore-rules`, then `-c` overrides: no developer
instructions, personality, project docs, skills, app, collaboration, permission or
environment instructions, no tools, web search or the features listed in
`codexDisabledFeatures`, `analytics.enabled=false`, and a per-run model catalogue
whose `base_instructions` are Glyvox's rules with direct, tool-free inference.

`analytics.enabled=false` stops the CLI's own usage events, which otherwise go to
`/backend-api/codex/analytics-events/events` beside every request.

### A home of Glyvox's own

Codex always reads `$CODEX_HOME/AGENTS.override.md`, or failing that
`$CODEX_HOME/AGENTS.md`, and sends it as a user message headed `# AGENTS.md
instructions` (`CodexHomeUserInstructionsProvider` in 0.178.0); no option or `-c`
key skips it, and `--ignore-user-config` and `project_doc_max_bytes=0` do not.
Its home also holds the user's `config.toml`, skills, rules, memories and plugins.
So Codex runs with `CODEX_HOME` set to `$TMPDIR/glyvox-codex-home-<hash of the
source home>` (`CodexPrivateHome`), a 0700 folder holding only symbolic links to
the user's `auth.json` and `auth.lock` in their own home (`$CODEX_HOME` when the
app inherited one, else `~/.codex`). Instruction files found there are removed
before every run. The login is linked, never copied: Codex resolves the link
before it writes (`storage_file.rs`), writes the refreshed file beside the target
and renames it into place, so a new token lands in the user's own `auth.json`,
under the same `auth.json.lock` their own Codex takes, and the link stays.
`--ephemeral` keeps session files out of the folder.

When `auth.json` is not a readable file (a keyring or `CODEX_API_KEY` login),
Codex keeps the user's own home and may send their global `AGENTS.md`. Glyvox's
rules then end with `hostTextGuard`, which names instructions written for coding
work as not part of the task. Before the private home, a global file asking for
replies in Traditional Chinese left English, Japanese and Spanish dictations in
their languages but wrote both Simplified samples in Traditional Chinese with
Chinese script on Auto.

### Always a named model

Only the per-run catalogue keeps Codex's own tools and multi-agent instructions out,
and it describes one named model. So every request passes both `--model` and
`model_catalog_json`. When the user has not chosen a model, Glyvox names the default
that `model/list` reports. It asks when recording starts, waits for the answer within
the refinement deadline and remembers it until that installation changes. When Codex
does not report a default, Glyvox never starts `codex exec`: the raw transcript is
delivered and the message asks for a model. Checked with a fake reply on codex-cli
0.178.0: without a name it added `<multi_agent_role>` and `<multi_agent_mode>`.

Claude Code needs no name: without `--model` every isolation option stays the same.

### Cannot be switched off (codex-cli 0.178.0)

- Request metadata: `client_metadata` (installation, session, thread and turn IDs)
  and the account headers.

## Checking the requests

`scripts/verify-cli-refiner-context.py` runs each installed CLI once with Glyvox's
arguments and environment against a local capture proxy and fails when the model
request carries anything beyond Glyvox's text and the items above:

```bash
python3 scripts/verify-cli-refiner-context.py
```

The default answers with a canned reply and uses no subscription. `--mode live`
forwards the model request and prints its token usage (at most `--max-calls`
runs). `--variant previous` reproduces the arguments before AD-227. `--inherit`
passes the script's own environment on, as the app does, instead of a minimal
one; run from a Claude Code session it fails when the host's folders or
scratchpad reach the environment message. Codex accepts
only an HTTPS backend, so its run trusts a throwaway certificate authority through
`CODEX_CA_CERTIFICATE` for that one process; nothing touches the Keychain. Header
values are never stored and email addresses are masked in the output. Run it
after updating either CLI or changing the switches.

Measured on 2026-12-21 (Claude Code 2.1.348 with `sonnet`, codex-cli 0.178.0 with
`gpt-6-astra`, low effort, a one-line dictation):

| | Before AD-227 | Switches only | With the private Codex home and `hostTextGuard` |
| --- | --- | --- | --- |
| Claude Code request | attribution block, `context_management`, 688 tokens written to a one-hour cache + 2 input | neither; 690 input tokens, no cache write | 787 input tokens, no cache write |
| Codex request | 2,872 input tokens, 2 analytics requests | 2,872 input tokens (2,688 cached on a repeat), no analytics requests | 72 input tokens, no analytics requests |

Codex's earlier total was almost all the global `AGENTS.md` (about 4,000
characters on the measured Mac). The guard adds about 100 tokens to Claude Code's
request. The user's `~/.codex/auth.json` kept its size, date and mode through the
live runs.

## A refused request ends the run

A CLI whose request is refused for a used-up rate or usage limit retries on its
own: against a local server answering HTTP 429, Claude Code made 11 attempts over
178 seconds, and Codex reconnected until Glyvox's deadline. Refinement is best
effort, so `CLIRefiner.limitFailure` ends the run at the first sign and the raw
transcript is delivered (`CLIProcess.run` and the warm session watch every output
line as it arrives):

- Claude Code: a stream-json `system` event with subtype `api_retry` and
  `error_status` 429. Other retries (an overloaded server, 529) continue, since a
  retry may still answer. A used-up plan already ends its run at once with an
  error `result` ("You've hit your 5-hour limit"); its `api_error_status` becomes
  the error's status.
- Codex: an `ERROR` line on stderr (`ERROR: …` or a `<timestamp> ERROR` log line)
  or a `Reconnecting... 1/5 (…)` notice naming 429, too many requests, a usage
  limit, a rate limit or a quota, or the same message as a JSON `error` event on
  stdout. Only those lines count: Codex echoes the prompt on stderr. A live run
  that met a 429 on connecting answered after about 45 seconds; ending it delivers
  the raw transcript within seconds instead.

`--fake-status 429` (with `--fake-header` and `--fake-error-type`) makes the
request check answer every model request that way; `CLIRefinerOutputTests` covers
the shapes it printed.

## No network ends the run

Without a network Claude Code keeps retrying past the 60-second limit and Codex for about
13 seconds, and dictation waited for them before it delivered the raw transcript (AD-264).
`CLIRefiner.refine` therefore follows the system's own network state (`NetworkPath`, which
sends nothing): with no network the tool is not started, and a loss that lasts one second
while waiting stops it. Both throw `RefinerError.offline`. A shorter loss, such as changing
Wi-Fi networks, an unstable network and an unknown state all wait as before. Asking Codex
for its default model (`CLIModelCatalog`) stops the same way; an answer it gave before stands.

The tools' output is not used for this. Claude Code prints nothing while a service does not
answer, and Codex can print `waiting for network` while the Mac has one. Claude Code pointed
at a server on this Mac (`ANTHROPIC_BASE_URL`) skips the check.

## Nothing outlives its request

A tool may start processes of its own, and ending the tool alone leaves them
running: one that ignores the first signal, or one whose tool has already ended.
Each tool runs in a process group that `Process` creates for it, and what it
starts joins that group, so `CLIToolProcesses` ends the group (AD-279): SIGTERM,
then SIGKILL after one second for whatever is left. This happens after an answer,
a cancellation, a deadline, a reset and on quitting, for cold runs, the warm
Claude Code process, model lists and sign-in checks. Quitting and resetting wait
until the group is empty, within their own time limits.

Glyvox signals only groups it started and has not finished with, so a Claude Code
or Codex the user started is never touched. A process that moves to a session or
group of its own is out of reach, and force quitting Glyvox stops nothing. Output
scripts keep their own rule (`docs/automation.md`).

## Reading the answer

Only the final answer becomes the refined text, and `PromptBuilder.sanitize` and
`RefinementFidelity` still check it:

- Claude Code, cold and warm: stream-json prints `system`, `assistant` and
  `rate_limit_event` events, then `result`. With thinking on, the first assistant
  message is a thinking block (its text withheld, an empty string) and the next
  one the answer. Glyvox reads only the `result` event's `result`, the final text
  alone.
- Codex: `-o` writes the last agent message to a file, which Glyvox reads; its
  stdout (thread, turn, reasoning and message events, or plain progress) is never
  read. A run that writes no message is an empty refinement, not its stdout.

`CLIRefinerOutputTests` covers these shapes with fake CLIs.

## Measuring reasoning in the answer

`CLIRefinerLiveLeakTests` runs the real CLIs through `CLIRefiner`, the way
dictation does, behind shims that only copy their output, and writes one JSON line
per run. It is off unless `TEST_RUNNER_GLYVOX_CLI_LEAK_OUT=<empty directory>` is
set, because it spends subscription usage; `TEST_RUNNER_GLYVOX_CLI_LEAK_RUNS`
picks tools, models, efforts and sample counts.

On 2026-12-21, with the reported dictation and ten short, unclear dictations in
Chinese, English, Japanese, Korean and Spanish, none of 37 answers contained
reasoning, notes, labels or a second version: Claude Code `haiku` (thinking off
and high, 22 runs) and `sonnet` (high, 3), Codex `gpt-6-astra` (off and medium,
12 of 17; five hit the provider's rate limit and timed out). Replayed through
`RefinementFidelity`'s reasoning check, none was flagged.

Repeated with the private Codex home and `hostTextGuard` (Claude Code `haiku`
off, Codex `gpt-6-astra` off, 11 each): all 22 answered with the dictation alone,
none mentioned an identity, email, environment or instructions, and Codex now
kept both Simplified Chinese samples Simplified. Two Codex runs met a 429 on
connecting and answered after about 50 seconds; the leak shim adds `--json`, so
those notices reached stdout as events, which the limit check now reads too.
