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
