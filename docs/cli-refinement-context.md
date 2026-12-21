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
  fixed items under "Cannot be switched off".
- Keep the subscription login. Never set `HOME`, `CLAUDE_CONFIG_DIR` or
  `CODEX_HOME` to another directory and never copy or link the login files: Codex
  rewrites `auth.json` by renaming a new file into place when it refreshes a token,
  so a copy would rotate the user's real refresh token away and sign them out.
  `--bare` and `CLAUDE_CODE_SIMPLE` refuse the claude.ai login.
- An option the installed version does not list in its help (`claude --help`,
  `codex exec --help`, read once per executable file by `CLIFlagSupport`) is left
  out, so an older CLI still refines. Codex refuses an unknown `-c` key outright
  ("unknown configuration field"), so its overrides are first tried on `codex
  features list`, which only loads the configuration, and each key it names is
  dropped. A failed help run passes every option and is retried after 30 seconds.

## Claude Code

Arguments: `-p --system-prompt <Glyvox rules> --tools "" --restricted
--strict-mcp-config --disable-slash-commands --no-session-persistence --safe-mode`,
plus model, effort and the fast-mode setting. The warm session adds
`--input-format stream-json --verbose`.

Environment, set for every run:

| Variable | Removes |
| --- | --- |
| `CLAUDE_CODE_ATTRIBUTION_HEADER=0` | The first system block (CLI version, entry point and a prompt fingerprint) |
| `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1` | `context_management` and the experimental beta headers; the one-hour cache write a one-off request never reads |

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
login lives and how the user signs in.

Fast mode (`speed`) and effort (`output_config.effort`) still reach the request
with the betas disabled.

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

Tried without effect: `CLAUDE_CODE_SIMPLE_SYSTEM_PROMPT`,
`CLAUDE_CODE_SYSTEM_PROMPT_FEATURE_FLAG`, `CLAUDE_CODE_ENVIRONMENT_KIND`,
`CLAUDE_CODE_BLANK_LAUNCH_ENV`, `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`,
`CLAUDE_CODE_USER_EMAIL`, `--exclude-dynamic-system-prompt-sections`,
`includeGitInstructions: false`, the telemetry and nonessential-traffic switches.

## Codex

Arguments: `exec --sandbox read-only --skip-git-repo-check -o <file> --ephemeral
--ignore-user-config --ignore-rules`, then `-c` overrides: no developer
instructions, personality, project docs, skills, app, collaboration, permission or
environment instructions, no tools, web search or the features listed in
`codexDisabledFeatures`, `analytics.enabled=false`, and a per-run model catalogue
whose `base_instructions` are Glyvox's rules with direct, tool-free inference.

`analytics.enabled=false` stops the CLI's own usage events, which otherwise go to
`/backend-api/codex/analytics-events/events` beside every request.

### Cannot be switched off (codex-cli 0.178.0)

- **Global instructions.** Codex always reads `$CODEX_HOME/AGENTS.override.md`,
  or failing that `$CODEX_HOME/AGENTS.md` (by default `~/.codex/`), and sends it
  as a user message headed `# AGENTS.md instructions`. No option, `-c` key or
  `--ignore-user-config` and `project_doc_max_bytes=0` do not skip it, and moving
  `CODEX_HOME` would move the login. Glyvox's rules go in the developer message,
  which takes precedence where they say something: a global file asking for
  replies in Traditional Chinese left English, Japanese and Spanish dictations in
  their languages. Where Glyvox's rules are silent it does show: with Chinese
  script on Auto (no CHINESE SCRIPT rule), Codex wrote both Simplified samples in
  Traditional Chinese while Claude Code kept them Simplified. A saved script
  choice sends the rule and decides. A large file costs subscription usage on
  every dictation (most of it served from the provider's prompt cache after the
  first).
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

| | Before AD-227 | After |
| --- | --- | --- |
| Claude Code request | attribution block, `context_management`, 688 tokens written to a one-hour cache + 2 input | neither; 690 input tokens, no cache write |
| Codex request | 2,872 input tokens, 2 analytics requests | 2,872 input tokens (2,688 cached on a repeat), no analytics requests |

Codex's total is almost all the global `AGENTS.md` (about 4,000 characters on the
measured Mac); Glyvox's own text is under 200 tokens.

## Reading the answer

Only the final answer becomes the refined text, and `PromptBuilder.sanitize` and
`RefinementFidelity` still check it:

- Claude Code, cold: `--output-format json` prints one object; Glyvox reads its
  `result`, the final text alone.
- Claude Code, warm: stream-json prints `system`, `assistant` and
  `rate_limit_event` events, then `result`. With thinking on, the first assistant
  message is a thinking block (its text withheld, an empty string) and the next
  one the answer. Glyvox reads only the `result` event's `result`.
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
