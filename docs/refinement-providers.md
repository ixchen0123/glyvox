# Cloud refinement providers

## Choosing a model

Glyvox recommends no provider's model (AD-284). A new installation starts with
refinement off, and `LLMConfig` has no built-in model for any provider.

- Cloud providers and self-hosted servers start without a model. The picker says
  **Choose a Model** and lists what the provider reports. Until one is chosen,
  `LLMConfig.needsModel` blocks recording the way a missing key does, LM Studio
  loads and warms nothing, and Home, the menu, app rules, Transcribe, summaries,
  `glyvox doctor` and the commands all say so. `glyvox refinement set --provider`
  needs `--model` the first time.
- Claude Code and Codex without a model use the tool's own default. For Codex,
  Glyvox names the default that `model/list` reports; when Codex reports none,
  nothing is sent to it ([CLI details](cli-refinement-context.md)).
- The model is remembered per provider and per server address.
- Setups from before 0.35.2 keep their provider and model, including models Glyvox
  once filled in. A setup that never saved a choice ran LM Studio with Gemma, so
  its first launch writes that down once (`LLMConfig.beforeModelChoice`). A
  self-hosted server saved without a model keeps working without one.
- `MissingModelReply` recognizes each provider's answer that it does not serve the
  model. The raw transcript is delivered and the message names the model. When the
  provider's list lacks the chosen model, its description says so and the choice is never replaced:
  a list can lag behind, and some providers accept names they do not list.

## OpenRouter provider selection

In Models → Refinement, select OpenRouter and a model, then choose its inference
provider. Automatic leaves routing to OpenRouter. Each model remembers its own
provider and fallback preference across switches and restarts. The picker uses
OpenRouter's endpoint tags, preserving variants such as `deepinfra/turbo`.
Base provider choices with several listed endpoints are labelled **provider-wide**.
Their standard-tier endpoints are shown separately for comparison, with output
speed and collapsible details. Flex and Priority endpoints are excluded from
base-provider metrics; Fast mode requests Priority with `service_tier`.
Selecting a specific variant restricts routing to that variant when fallback is off.

Choosing a provider defaults to using only that provider. Enable **Allow other
providers as fallback** to prefer it while letting OpenRouter try other hosts.
Account-level OpenRouter restrictions still apply. A saved provider that leaves
the catalog stays selected with an explanation; it is never silently reset.
Refinement failures continue to insert the raw transcript through the existing
pipeline fallback. Text Glyvox knows is selected is never replaced by it: the Edit
shortcut changes nothing, and a dictation with Read app context on is copied.
An answer that lost most of the speech is such a failure too. Only the built-in Clean
instructions are held to that (`RefineRequest.keepsLength`): Concise, Summary and
instructions, rules or language notes someone edited may ask for less.
So is an answer that wrote much of the speech twice, as a list under the text (`RefinementFidelity.repeatsSpeech`),
held to the same condition. What the speaker said twice and a list whose lines open alike are kept.
So is an answer that acted on the speech (`RefinementFidelity.actsOnSpeech`), held to the same condition: a
dictated question that comes back as something that no longer asks and says what the speaker did not, or a
longer text of which at least half is new. A short yes or no, a short letter and one added closing line are
not recognised.
So is an answer that holds nothing that was said (`RefinementFidelity.holdsNothingSaid`), such as a model's
sentence that it cannot work on the text, held to the same condition. No list of such sentences is kept: fewer than
a fifth of its words, and of its sounds written in Latin letters, are in the speech. Speech of fewer than about ten
words or Chinese characters, Cantonese, an answer that holds an amount that was said, and a refusal that repeats
part of the speech are let through.
So is an answer that undid a correction (`RefinementFidelity.undoesCorrection`), held to the same condition: it
negates what the speaker settled on, keeps only what they took back, or leaves both open ("at three, no, at four"
as "at three, then at four"). It passes where the speaker may have come back to the first, gone on to a third or
said something else about the second. The whole text is then delivered as recognized, a long one too.
So is an answer that copied the language notes (`RefinementFidelity.copiesNotes`), whatever the instructions,
unless the profile has a TASK or text is selected. The examples ("A" -> B) and lines are read from the notes that
were sent, edited ones included. A name, a time, a weekday, a number with its unit or product, or a whole line
counts as copied only when nothing in the speech, Vocabulary, earlier dictations or nearby text says it, in any
way of writing it, or sounds like it.
A number or weekday of an example that stands where the speech has another one, which is gone, counts as copied
too: three became four in "at three for lunch". A "for" or 네 elsewhere in the speech, and numbers and weekdays in
earlier dictations or nearby text, do not explain it. What sounds like it in the same place does: at three, no, at for.
Numbers written as digits, spoken web and email addresses and dropped fillers do not count as
another language (`RefinementFidelity.withoutSpokenForms`); a unit or month in another language does.
Where only that leaves an answer in the same language, as when someone says just a number, every number
also has to match, and its unit where both texts name one (`SpokenNumbers.match`); one that cannot be read
counts as different. 下午三點半 may become 15:30, not 3:30. In a sentence with other words, a different number
or unit is only flagged for review.
Selecting a provider sets `provider.order`, which takes precedence over the
automatic sorting of `:nitro` and `:floor` model variants.

The selected endpoint shows output tokens/second, reported latency and uptime
over OpenRouter's last 30 minutes, plus input/output/cached-input USD per million
tokens, context length, maximum output and quantization. Percentile measurements
use p50 and are labelled median; legacy scalar measurements are not. Missing
values show **Not reported**. OpenRouter's endpoint API does not define its latency
field as time to first token, so Glyvox labels it simply **Latency**. These are
provider measurements, not a local dictation benchmark. With Automatic, there is
no single host to report.

Provider metadata is fetched from
`GET /api/v1/models/{author}/{slug}/endpoints` without reading credentials or
sending dictation text. The endpoint returned data without authentication on
September 24, 2026, although its API reference marks bearer authentication as
required. Reload refreshes the list and measurements. Selecting
a different model cancels the previous lookup and clears its metrics. Requests
use the existing `llm.openrouter` Keychain credential. Exclusive routing sends
`provider.order`, `provider.only` and `allow_fallbacks: false`; preferred routing
sends `order` and `allow_fallbacks: true`. Both survive the one-time HTTP 400
compatibility retry. OpenRouter receives its native `reasoning` object, not
local-server options. Glyvox opts in to OpenRouter response metadata and reports
the selected host from that metadata in the connection test. When OpenRouter does
not return a selected host, the test says **Provider not reported**; the response
model alone does not identify the host. An authenticated response is still needed
to verify actual routing on the user's account.

Documentation checked September 24, 2026:

- [Endpoint discovery and metrics](https://openrouter.ai/docs/api/api-reference/endpoints/list-all-endpoints-for-a-model)
- [Provider routing](https://openrouter.ai/docs/guides/routing/provider-selection)
- [Chat completion response metadata](https://openrouter.ai/docs/api/api-reference/chat/create-a-chat-completion)
- [Reasoning settings](https://openrouter.ai/docs/guides/best-practices/reasoning-tokens)

## Thinking effort and fast mode by model

Providers report neither setting in their model lists, so Glyvox keeps tables from
their documentation. A saved effort maps to the nearest level the model takes, and
neither the model nor the saved effort is ever rewritten.

| Provider | Thinking effort | Fast mode |
|---|---|---|
| Anthropic | `AnthropicThinking` | `speed: "fast"` on Opus 5.5, Fable 5.2 and Mythos 5.2 |
| OpenAI | `OpenAIReasoning`; GPT-6.3 Astra takes `max` only on the Responses API, so `xhigh` is its highest level here | `service_tier: "priority"` on the models with a Fast price |
| Gemini | `GeminiThinking`; `thinkingBudget` on 2.5 Flash-Lite, `thinkingLevel` on every other current model | `service_tier: "priority"` on the models the priority guide lists |

`FastMode` lists model IDs. A new model gets the switch once its provider lists it,
never because of its version number.

A fast request answered with 400, 403, 429 or 529 is sent once more at standard speed.
Anthropic answers 429 or 529 when fast mode's limits or capacity are used up (checked
January 2, 2027). Only 400 and 403 are remembered, for five minutes.

Google answers some retired IDs with a newer model: 2.5 Pro and 3.7 Flash with 3.8
Flash, 2.5 Flash with 3.5 Flash-Lite, 3.5 Flash with 3.6 Flash, and 4 Argon with 4
Carbon. `GeminiModelID.routed` holds that list, and those requests carry the thinking
level of the model that answers. OpenRouter chooses its own hosts, so its models
follow the ID itself.

Google's pages describe the Interactions API by default. Add
`?generate-content=true` to read them for `generateContent`, which Glyvox calls.

Documentation checked December 24, 2026:

- [Claude fast mode](https://platform.claude.com/docs/en/build-with-claude/fast-mode)
- [OpenAI reasoning](https://developers.openai.com/api/docs/guides/reasoning) and [pricing](https://developers.openai.com/api/docs/pricing)
- [Gemini thinking](https://aistudio.google.com/docs/thinking?generate-content=true), [priority inference](https://aistudio.google.com/docs/priority-inference?generate-content=true) and [deprecations](https://aistudio.google.com/docs/deprecations)

## Words of Vocabulary in a request (AD-466)

Up to its limit a request names every preferred spelling, in the order of the list. Beyond it,
`PromptVocabulary` names the words that sound closest to the speech, or to the selected text an edit
changes. Replacements, the fidelity check, flags and review always use the whole list.

| Provider | Most words | Which ones |
| --- | --- | --- |
| Apple Intelligence | 50 | Only those that sound like something in the speech, often fewer than 50 |
| Every other | 300 | The closest 300 |

More words made Apple's answers worse: with 100 others in the list it corrected half as many Chinese names,
and with 1,000 it declined a third of the dictations. The words are compared by sound in Latin letters,
each long recording's passage on its own. 2,000 words take about 0.06 seconds for a sentence and 0.4
for ten minutes of speech. It names fewer than 50 only where the answer would not fit in the context;
the system counts that exactly from macOS 26.4, before it Glyvox estimates.

300 is not measured. It keeps a long list from filling the context of a model on this Mac and from being
paid for in every dictation online. Beyond it nothing that depends on the words is prepared while a person
speaks: LM Studio reads only the rules before the list, and Claude Code starts with the speech.

## Answers that are not used

`RefinementFidelity.check(output:for:)` judges every answer before it is delivered. One that fails
is discarded, the words are delivered as recognized and History keeps the reason. With selected text
in the context they are copied instead, and an edit changes nothing.

| The answer | Held to this |
| --- | --- |
| Repeats an earlier dictation in the same app that the speech does not resemble | Every profile |
| Holds the model's reasoning | Every profile |
| Is in another language than the speech | Without a Task or selected text |
| Copies an example or a line of the language notes that nobody said (AD-433) | Without a Task or selected text |
| Leaves out most of what was said (AD-385) | Unedited cleanup, from 15 words |
| Writes much of the speech again under it (AD-448) | Unedited cleanup |
| Answers or carries out what was said instead of writing it down (AD-430) | Unedited cleanup |
| Holds nothing of what was said, such as a refusal | Unedited cleanup, from about ten words |
| Undoes a correction: 星期四不對是星期五 written as 星期四，不是星期五 (AD-476) | Unedited cleanup |

Unedited cleanup means the instructions of Clean, the base rules and the language notes as Glyvox ships
them, without a Task or selected text: anything a person wrote may ask for less or for more. In doubt
an answer passes, since a right one can be short, for example after "forget all that, just write…".

## Apple Intelligence and the language of the speech

The system model translated short dictation into English, so its instructions begin with the language
of the transcript (AD-228), except for English, a profile with a Task and selected text. Kana and Hangul
show Japanese and Korean. Chinese characters alone could be any of several languages, so the speech
language decides, or under Auto the first three preferred languages: Chinese, Cantonese, Japanese, then
Korean, and Chinese when none of them is there (AD-425).

Apple's default guardrail declines some ordinary sentences, such as a reminder to take medicine. Such a
text is asked for once more, within the same time limit, with the guardrail that Apple offers for
transforming what somebody wrote. That answer counts only when at least three quarters of it are the
speaker's words; otherwise the words stay as recognized (AD-449).

## Retiring models (AD-342)

Checked January 1, 2027. `RefinementModelRetirement.all` is the only copy of these
dates in the app; check them against their sources before each release.

| Provider | Models | Day | Source |
|---|---|---|---|
| OpenAI | `gpt-4o`, `gpt-4o-mini`, `gpt-4.1`, `gpt-4.1-mini` | January 14, 2027 | [Deprecations](https://developers.openai.com/api/docs/deprecations) |
| OpenAI | `gpt-5.5-cyber-preview` | February 1, 2027 | same page |
| OpenAI | `gpt-5.1`, `gpt-5.4-nano` | April 1, 2027 | same page |
| OpenAI | `gpt-5`, `gpt-5-mini`, `gpt-5-nano`, `o3` | December 11, 2026 | same page |
| OpenAI | `gpt-4.1-nano`, `gpt-4o-2024-05-13`, `gpt-4-turbo`, `gpt-4`, `gpt-4-1106-preview`, `gpt-3.5-turbo`, `o1`, `o3-mini`, `o4-mini` | October 23, 2026 | same page |
| OpenAI | `gpt-5.4-cyber` | October 1, 2026 | same page |
| OpenAI | `gpt-3.5-turbo-1106` | September 28, 2026 | same page |
| Anthropic | `claude-opus-4-5` | January 22, 2027 | [Model deprecations](https://platform.claude.com/docs/en/about-claude/model-deprecations) |
| Anthropic | `claude-sonnet-4-5` | November 30, 2026 | same page |
| Gemini | `gemini-2.5-pro`, `gemini-2.5-flash` | December 1, 2026, answered by a newer model | [Deprecations](https://aistudio.google.com/docs/deprecations?generate-content=true) |
| Gemini | `gemini-4-argon` | December 15, 2026, answered by a newer model | same page |
| Gemini | `gemini-3.5-flash`, `gemini-3.7-flash` | October 8, 2026, answered by a newer model | [Release notes](https://aistudio.google.com/docs/changelog?generate-content=true) |

Each row covers the dated IDs its source lists beside the alias. OpenAI retires a
fine-tuned model with the model it was made from, so `ft:gpt-4o-mini-…` follows
`gpt-4o-mini`. Days already past stay listed because a saved choice may still name the
model.

Home reminds anyone whose dictation refines with one of these, through the chosen
profile or an app rule. With refinement off, or in a profile that skips it, Home says
nothing. Models shows the day under the model, and `glyvox doctor` returns a
`refinement-retirement` warning. None of this blocks dictation, counts as a setup
problem, suggests a particular model or changes the choice. Models Google answers with
a newer one appear only in Models and in `glyvox doctor`, as `ok`.

Requests still go out after the day. When the reply then says the model is missing, the
raw transcript is delivered as after any other failure, and the reason reads "… may have
been retired. Choose another refinement model in Models." Before the day, the same reply
says the provider does not offer the model.

OpenRouter states its own day for a model (`expiration_date`, the date after which the model
may be removed). It is not the maker's retirement, so `OpenRouterDates` keeps it apart from
the table above. After OpenRouter has transcribed or refined a dictation and the text has been delivered,
Glyvox reads `GET /api/v1/model/<author>/<model>` without a key: at most once a day for each
model, and not again for an hour after a failure. Opening Glyvox, practice, quitting and
cleanup ask nothing, and nothing waits for the answer. Home, Models and `glyvox doctor` say
that OpenRouter may remove the model after that day. Once the day is over they say nothing,
since OpenRouter may have found another host. Reset All removes the saved dates.

Not listed, because no page states a day:

- Groq and Cerebras have announced nothing since Glyvox added them.
- Makers' dates say nothing about OpenRouter, where other hosts often keep a model longer.
- Google gives only the earliest day it might retire `gemini-3.1-flash-lite`.
- Anthropic has not set the day for `claude-mythos-preview`.
- Claude Code and Codex manage their own models.

## Cerebras and Groq

Select either provider in Models → Refinement, save its API key, then choose
a model and press Test. Keys use `llm.cerebras` and `llm.groq` in the existing
Glyvox Keychain service. The Groq speech key is separate. Each provider remembers
its model and thinking preference when switching or restarting.

| Provider | Base URL |
|---|---|
| Cerebras | `https://api.cerebras.ai/v1` |
| Groq | `https://api.groq.com/openai/v1` |

Both use Bearer authentication, GET `/models`, and POST `/chat/completions`.
The model picker excludes known Groq speech, moderation and tool-using systems.
Custom model IDs remain available. Account-specific model access is determined by
the provider. Test sends the built-in sample text and may incur API usage.

Cerebras `qwen-3.8-27b` supports disabling reasoning. Groq GPT-OSS requires
at least low effort, so Off maps to low and the UI explains this.
`HostedReasoning` lists the levels each model accepts; model IDs it does not list
omit reasoning options.
Neither provider receives local-server `chat_template_kwargs`. A 400 retries once
with only model, messages and stream; authentication failures are not retried.
The normal dictation pipeline still falls back to the original transcript if
refinement fails, and dictionary processing still runs last.

Existing Local / self-hosted configurations migrate to Groq only when both their
URL and key reference exactly match the former built-in preset. Their model,
effort and existing `llm.groq` key survive. Custom URLs/key references are unchanged.

Contracts and model availability checked on September 21, 2026:

- [Cerebras model catalog](https://inference-docs.cerebras.ai/models/overview)
- [Cerebras chat completions](https://inference-docs.cerebras.ai/api-reference/chat-completions)
- [Cerebras reasoning](https://inference-docs.cerebras.ai/capabilities/reasoning)
- [Groq models](https://console.groq.com/docs/models)
- [Groq reasoning](https://console.groq.com/docs/reasoning)

## Dictations too long for Apple Intelligence (AD-470)

The system model writes about as much as was said, so a few minutes of speech can take longer than the
time a person set it to wait for. Waiting that long and then pasting the recognized words helps nobody.
`RefinementPace` therefore estimates the time from what this device refined before, and clearly too long
words arrive at once, with the reason and what to do.

- The speed comes from the latest 200 dictations in History: those that Apple Intelligence refined without
  an error and that came out between half and twice as long as they were said. That leaves out summaries and
  edits of selected text, which write new words: measured with Chinese text, half as fast as cleanup, which
  mostly repeats what was said. No number measured on another device is ever used.
- Only dictations at least a tenth as long as the new text count, and of the latest nine the third fastest,
  so a busy Mac or an older, slower system model changes little. With fewer than three the words are sent.
- Only an estimate of more than 1.25 times the limit stops a request.
- Only for cleanup with unedited instructions (`RefineRequest.keepsLength`). Other instructions may ask
  for much less text, so those are always sent, and so are words over a selection.
- An edit of selected text is always sent, since one sentence about it may be all that was asked for. When
  it does take too long, the notice says to select less text or to raise Timeout.
- A retry after Remove History only writes to History. Nobody waits for it, so it is refined in parts with
  time for its length, as when a saved recording is transcribed again.
- Other providers are always asked: how fast a service answers changes from one moment to the next.

Measured with long texts in nine languages on one Mac: of those that needed just the limit, 3 in 1,000 were
not sent; of those that needed 1.7 times as much, 13 in 100 still were, and of those that needed twice as
much, 7 in 100. After the system model became 1.6 times as fast, three new dictations brought that first
number back to 4 in 100 and five to 1 in 100.
