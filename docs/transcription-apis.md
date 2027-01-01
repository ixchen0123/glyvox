# Cloud transcription in Glyvox

Every provider's models, prices, languages and published figures were checked December 24, 2026 (AD-340);
the five models added in AD-344 on December 25, 2026.
The request contracts of the six additional direct APIs were last checked October 7, 2026.
These are file-transcription APIs: Glyvox sends the captured audio after
recording stops, unless [live text](#live-text-ad-123) already produced the
transcript. Streaming first-token latency is not dictation completion latency.

Glyvox recommends no provider's model (AD-289). A provider used for the first time
waits for the user's own choice; only one with a single model needs none. Without a
model nothing is recorded, read from the Keychain or sent, as with a missing key. A
saved model Glyvox does not list, in settings or a profile, is sent exactly as saved
and marked as not in the list; it is never replaced. The first launch of a version
with this rule writes down the model an earlier version was using, once
(`ASRConfig.keepModelsBeforeChoice`), so an update changes nothing. The custom speech
server remembers its own model. Soniox, Mistral and Gemini had a single model until
AD-344, which ran without being named; the first launch with a second one writes that
older model down too, once (`ASRConfig.nameSoleModels`, `speech.soleModelsNamed`).
Profile bindings, queued files and Transcribe setups that name none read as the same
older model. The table describes one model of each provider.

| Provider / model | Why it is included | Published USD per audio hour | Important tradeoff |
|---|---|---|---|
| Soniox / `stt-async-v6` | Value and Chinese/English code-switching, with vocabulary context | About $0.10 | Token-based estimate; context adds cost. Upload, job creation and polling add network round trips. |
| Groq / `whisper-large-v3-turbo` | Speed and the lowest listed base price in this selection | $0.04 | Older Whisper architecture, with lower reported accuracy than Groq's full Whisper model. Each request bills at least 10 seconds. |
| ElevenLabs / `scribe_v3` | Quality-focused option covering 90+ languages and varied accents | $0.20 | No claim of universal best accuracy. Paid keyterms, diarization and audio-event tags are omitted. |
| OpenAI / `gpt-transcribe` | Current general transcription model with native keyword and language hints | $0.27 | More expensive than Soniox/Groq. Dictionary terms are recognition hints, not guaranteed output. |
| Deepgram / `nova-3` | Noise robustness and smart formatting for dates, numbers and punctuation | $0.258 | Uses the pre-recorded monolingual rate. Automatic detection chooses the dominant language; it is not multilingual code-switching mode. |
| OpenRouter / `openai/whisper-large-v3-turbo` | One speech-to-text endpoint with a live catalog of transcription-capable models | Varies by model | OpenRouter chooses the upstream host; transcription does not accept chat's provider pinning or fallback controls. Duration and token billing differ by model. |

These roles are a product selection based on current provider documentation, not an
Glyvox accuracy/latency benchmark. Prices exclude taxes, account-specific discounts
and optional add-ons. Network time, clip length, accent and language affect results.

## Retiring models (AD-269)

Checked January 1, 2027. `SpeechModelRetirement.all` is the only copy of these
dates in the app; check them against their sources before each release.

| Provider | Model | Due to stop working | Source |
|---|---|---|---|
| OpenAI | `gpt-4o-transcribe`, `gpt-4o-mini-transcribe` | February 26, 2027 | [OpenAI deprecations](https://developers.openai.com/api/docs/deprecations) |
| OpenRouter | `openai/whisper-1`, `openai/gpt-4o-transcribe`, `openai/gpt-4o-mini-transcribe` | February 26, 2027, expected: OpenAI announced it, OpenRouter has not | [OpenAI deprecations](https://developers.openai.com/api/docs/deprecations) |
| OpenRouter | `mistralai/voxtral-mini-transcribe` | April 30, 2027, expected: Mistral announced it, OpenRouter has not | [Mistral models](https://docs.mistral.ai/models/) |
| Mistral | `voxtral-mini-latest` | April 30, 2027 | [Mistral models](https://docs.mistral.ai/models/) |
| Soniox | `stt-async-v5`, and `stt-rt-v5` for live text | February 1, 2027, replaced by `stt-async-v6` and `stt-rt-v6` | [Soniox models](https://docs.soniox.com/stt/models) |
| AssemblyAI | `universal-3-5-pro` | March 1, 2027, tentative, replaced by `assemblyai-stt-3-7`; its real-time model February 1, 2027 | [AssemblyAI model versions](https://www.assemblyai.com/docs/getting-started/model-versions-and-deprecations) |

Models shows the date on the model's row. Home reminds anyone whose app default or
any profile uses one, and `glyvox doctor` returns a `speech-retirement` warning.
None of this blocks dictation, counts as a setup problem or changes the selected
model: a provider may postpone the date. Requests still go out after it. When the
reply then says the model is missing (HTTP 404 or 410, or a 400, 403 or 422 naming
it, `model_not_found` or `invalid_model`), the error reads "… may have been retired. Choose another model." and the
recording is kept as after any other failure. Custom servers are not covered.

A retiring model stays in the catalogue: once removed, it would read as a model
Glyvox does not know, without its title or languages. Its successor stands above it in
the list as a choice of its own, which nobody is moved to. The reminders say that it can be
chosen now: the row's details and `glyvox doctor` for Soniox and AssemblyAI, and Home as well
for OpenAI and Mistral, which name the replacement (`successor`) themselves. OpenAI moves nobody.
Mistral [says](https://docs.mistral.ai/inference/model-lifecycle) that a retired model either fails
or goes to its replacement at the replacement's price, without saying which one applies here
(checked January 2, 2027); its replacement is a public preview. OpenAI names `gpt-transcribe` and `gpt-live-transcribe`; only the
first takes a finished recording, so it is the one Glyvox mentions (checked December 25, 2026).
OpenRouter has named none, so those entries have no `successor`.

Soniox and AssemblyAI answer requests for the retired model with its replacement, so
dictation keeps working and there is nothing to choose. Models says so on the row, and
`glyvox doctor` lists it as `ok`; Home stays quiet. Glyvox accepts AssemblyAI's
announced replacement (`speech_model_used`), and from the retirement day whichever model
takes over, and History's engine names the one that answered. A saved model Glyvox does
not list may also answer under another name. Any other switch still fails. Requests set `disfluencies` to false, 3.5 Pro's own default, because 3.7 keeps
filler words unless told otherwise.

OpenRouter also states days of its own (`expiration_date`), for speech as for refinement
models (AD-391). They never enter the table above: `OpenRouterDates` holds them, with the rules
in `docs/refinement-providers.md`. A day OpenRouter states replaces the maker's for that model,
so no model shows two dates. Models and setup read the speech catalogue anyway. Glyvox keeps the
days it states in memory until it quits, and does not ask about those models again within a day. A
model without a day in the catalogue is still asked about after a dictation. Home, the Models row and its details,
and `glyvox doctor` (`speech-retirement`) say that OpenRouter may remove the model; the app default
and every profile's own model count, which covers app rules. There is no raw text to fall back on:
once the day is over and the model is missing, the failure reads "… may have been retired. Choose
another model." and the recording is kept for a retry with the model chosen then. On December 25,
2026 one of its 45 speech models had a day, `fish-audio/transcribe-1`: December 31, 2026. The iPhone
app asks nothing and shows only the table's dates.

## Model selection and evidence

The comparison table shows every supported file-transcription choice for the selected
provider at once. It uses the same row layout, selection control and Speed/Accuracy
meters as the local model table, with Pricing replacing Storage.
Each selection changes the actual request and engine identity and is saved per
provider. Prices below are USD per audio hour; `≈` means a token-based estimate.
`SpeechModelInfo.lastChecked` is the one check date the app shows, December 24, 2026: move
it only after comparing every row with the provider's pages. A model those pages no longer
name keeps the day it was last found (`checkedOn`), and a model Glyvox does not list has none.
A price is stated per hour only when the provider publishes one that converts to an hour of
audio without a guess; otherwise the row reads **See pricing** and the billing note says why.

| Provider | Model / mode | Price | Quality / intended use | Published speed evidence |
|---|---|---|---|---|
| [OpenAI](https://developers.openai.com/api/docs/models/gpt-transcribe) | `gpt-transcribe` | $0.27 | High accuracy, keyword and language hints | Comparable file latency not published |
| [OpenAI](https://developers.openai.com/api/docs/models/gpt-4o-mini-transcribe) | `gpt-4o-mini-transcribe` | ≈$0.18 | Improved recognition over original Whisper; lower cost | Comparable file latency not published |
| [OpenAI](https://developers.openai.com/api/docs/models/gpt-4o-transcribe) | `gpt-4o-transcribe` | ≈$0.36 | Improved recognition over original Whisper | Comparable file latency not published |
| [Groq](https://console.groq.com/docs/speech-to-text) | `whisper-large-v3-turbo` | $0.04 | 12% word error rate in Groq's benchmark | 216× real time in Groq's benchmark |
| [Groq](https://console.groq.com/docs/speech-to-text) | `whisper-large-v3` | $0.111 | 10.3% word error rate in Groq's benchmark | 189× real time in Groq's benchmark |
| [ElevenLabs](https://elevenlabs.io/docs/overview/models) | `scribe_v3` | $0.20 | General recognition across 90+ languages | Comparable file latency not published |
| [ElevenLabs](https://elevenlabs.io/docs/overview/models) | `scribe_v2` | $0.20 | General recognition across 90+ languages | Comparable file latency not published |
| [ElevenLabs](https://elevenlabs.io/docs/overview/models) | `scribe_v2_medical` | $0.20 | Specialized clinical vocabulary | Comparable file latency not published |
| [Deepgram](https://developers.deepgram.com/docs/models-languages-overview) | `nova-3` · single language | $0.258 | 100 languages; noisy/far-field speech | Faster than Deepgram Whisper, per provider |
| [Deepgram](https://developers.deepgram.com/docs/models-languages-overview) | Nova-3 · multilingual mode | $0.312 | Code-switching between 54 languages, including Mandarin and Cantonese | Faster than Deepgram Whisper, per provider |
| [Deepgram](https://developers.deepgram.com/docs/deepgram-whisper-cloud) | `whisper-large` | $0.288 | Hosted Whisper Large v2; alternative recognition to compare against Nova | Slower than Nova, per provider |
| [Soniox](https://docs.soniox.com/stt/models) | `stt-async-v6` | ≈$0.10 | Mixed-language speech, including Chinese/English; [63 languages](https://docs.soniox.com/stt/concepts/supported-languages), without Cantonese | Comparable file latency not published; asynchronous job processing |
| [Soniox](https://docs.soniox.com/stt/models) | `stt-async-v5` | ≈$0.10 | Mixed-language speech, including Chinese/English; the same 63 languages | Comparable file latency not published; asynchronous job processing |
| [AssemblyAI](https://www.assemblyai.com/docs/getting-started/models) | `assemblyai-stt-3-7` | $0.21, or $0.26 with vocabulary | 32 languages | Comparable file latency not published |
| [AssemblyAI](https://www.assemblyai.com/docs/getting-started/models) | `universal-3-5-pro` | See pricing | 18 languages. It was $0.21 [at launch](https://www.assemblyai.com/blog/universal-3-5-pro-async). The price list people see leaves it out; [its Markdown version](https://www.assemblyai.com/pricing.md) still has that price, as deprecated (both checked January 2, 2027) | Comparable file latency not published |
| [AssemblyAI](https://www.assemblyai.com/docs/getting-started/models) | `universal-3-6-pro-preview` | See pricing | Not found on any AssemblyAI page on December 24, 2026; listed only where it is in use | Comparable file latency not published |
| [Cartesia](https://docs.cartesia.ai/pricing) | `ink-whisper` | See pricing | 100 languages. One credit per two seconds of audio; a credit's price depends on the plan | Comparable file latency not published |
| [Speechmatics](https://www.speechmatics.com/pricing) | `enhanced` | $0.75 | 56 languages. $0.50 only after opting in to model training | Comparable file latency not published |
| [xAI](https://docs.grok.com/developers/pricing) | `grok-voice-transcribe-2.0` | $0.10 | The rate for recorded audio; streaming is $0.20 | Comparable file latency not published |
| [Mistral](https://docs.mistral.ai/models/voxtral-mini-transcribe-3-0) | `voxtral-mini-transcribe-3-0` | $0.21 | 54 languages. A public preview; $0.0035 a minute | Comparable file latency not published |
| [Mistral](https://docs.mistral.ai/models/voxtral-mini-transcribe-26-02) | `voxtral-mini-latest` | See pricing | 13 languages. The price list no longer has it; it was $0.18 [at launch](https://mistral.ai/news/voxtral-transcribe-2/) | Comparable file latency not published |
| [Gemini](https://aistudio.google.com/docs/pricing) | `gemini-transcribe-1` | ≈$0.19 | Google's own estimate of about $0.0032 a minute; billed by token | Comparable file latency not published |
| [Gemini](https://aistudio.google.com/docs/pricing) | `gemini-3.5-transcribe` | ≈$0.30 | Google's own estimate of $0.005 a minute; billed by token | Comparable file latency not published |
| [OpenRouter](https://openrouter.ai/openai/gpt-transcribe) | `openai/gpt-transcribe` | $0.27 | $0.000075 a second | Live speed of each host on the model page |
| [OpenRouter](https://openrouter.ai/openai/whisper-1) | `openai/whisper-1` | $0.36 | $0.0001 a second | Live speed of each host on the model page |
| [OpenRouter](https://openrouter.ai/qwen/qwen3-asr-1.7b) | `qwen/qwen3-asr-1.7b` | $0.0288 | $0.000008 a second | Live speed of each host on the model page |
| [OpenRouter](https://openrouter.ai/docs/guides/overview/multimodal/stt) | `openai/whisper-large-v3-turbo` and the live STT catalog | See pricing | Turbo's hosts charge from $0.000003 to $0.000011 a second and OpenRouter picks one. Models must report `transcription` as an output modality | Live speed of each host on the model page |

Prices: [OpenAI](https://developers.openai.com/api/docs/pricing),
[Groq](https://console.groq.com/docs/speech-to-text),
[ElevenLabs](https://elevenlabs.io/pricing/api),
[Deepgram](https://deepgram.com/pricing), [Soniox](https://soniox.com/pricing);
the other rows link the page that states theirs.
Deepgram prices use the pre-recorded pay-as-you-go column, not streaming rates.
Groq bills a minimum of ten seconds per request. Soniox context can add cost.
The only paid add-on Glyvox uses is vocabulary with AssemblyAI-STT-3.7 (Additional native speech providers, below).

Nova-3 multilingual is a mode of `nova-3`, sent as `language=multi`, not a separate
upstream model ID. It overrides the Language setting and supports 54 languages
(`SpeechLanguagePolicy.novaMultilingualLanguages`); Deepgram counts Flemish as one more.
Single-language Nova-3 supports 100, but its automatic detection covers only 33 of them. The
selected model details explain this before use. Deepgram Whisper is included as an alternative recognition
family with different coverage, despite its slower processing; local model choices
are unchanged. Retired aliases are not offered, and realtime models are not
selectable as speech models.

Quality/speed descriptions are provider-reported and are not a shared cross-provider
benchmark. Glyvox does not turn unavailable measurements into invented ratings.
The UI includes these limits, the verification date, billing notes and official links.

Both tables use five-segment bars, with the value or **Not rated** printed beneath.
Local values retain Glyvox's relative 1–5 guidance. Cloud bars require published
numeric evidence: Groq speed is scaled to the fastest supported Groq model (216×),
and accuracy fill is `1 − WER / 100` with the original WER percentage alongside.
All other cloud meters are unfilled and labeled **Not rated**, not treated as zero.
Tooltips and the Pricing and performance disclosure explain that local ratings and
provider benchmarks are different scales. No cross-provider ranking is implied. Model descriptions still
show the provider's documented language coverage, quality and processing tradeoffs.

### OpenRouter speech model discovery

OpenRouter speech uses `POST /api/v1/audio/transcriptions`, separate from the
Chat Completions endpoint used for refinement. Glyvox loads models from
`GET /api/v1/models?output_modalities=transcription`; the default models query
does not include them. Only entries declaring transcription output are selectable.
The live list can be refreshed, and four documented choices remain shown if
catalog loading fails: `openai/whisper-large-v3-turbo`,
`openai/gpt-transcribe`, `qwen/qwen3-asr-1.7b`, and `openai/whisper-1`, which was
the default through 0.35 and stays selected for everyone who already uses it. A selected model ID
survives a catalog refresh or app restart even if it is temporarily absent.

OpenRouter prices some models by audio second and others by tokens. Glyvox shows an
hourly price only for the three listed models whose page states one price per second for
every host, and links to the current price of the others rather than converting catalog
fields into an unjustified common hourly estimate. The response's `usage.cost` is the actual USD
cost of a successful request. OpenRouter balances eligible upstream hosts; its
transcription endpoint currently ignores chat `provider.order`, `only`,
`allow_fallbacks`, `data_collection`, and `sort` controls. Therefore the speech UI
does not offer host pinning or imply that refinement's routing settings apply.
Both stages can use the same `llm.openrouter` Keychain key while retaining their
own provider and model selections.

## Live text (AD-123)

With Live preview's Selected speech model source, a cloud model whose provider has
a real-time API streams the recording to it while you speak
(`Packages/GlyvoxCore/Sources/GlyvoxCore/ASR/Streaming/`). When the real-time
model is the batch model with the same options, its final text is the transcript
and nothing is uploaded again, unless live text is interrupted: then the whole
recording is sent once more and billed again. Release waits 10 seconds for the final
words, plus 0.45 seconds for each second of audio not sent yet, at most 30 in all
(AD-415). Text counts only when all audio and the end of the input were sent.
Otherwise live text is display only and the batch
request runs after release, so the provider bills both. Groq, OpenRouter and custom
endpoints have no real-time API in Glyvox. Each adapter cites the provider page
and check date it follows.

A provider that keeps an unended session open declares `stopFrames` (AD-411). They are sent
once on every path that closes the connection, in the background for at most two seconds,
and not when the end frames were sent. Only AssemblyAI needs one, `Terminate`: it bills the
time a session is open, for up to three hours. Its `inactivity_timeout` is 30 seconds, for
when that message cannot reach it.

Live text runs the model beside the one that transcribes the recording:

| Recording's model | Live text | Becomes the transcript |
|---|---|---|
| `stt-async-v6` / `stt-async-v5` | `stt-rt-v6` / `stt-rt-v5` | Yes: each pair is one model |
| `assemblyai-stt-3-7` / `universal-3-5-pro` | `assemblyai-stt-3-7-realtime`, $0.30 an hour; the version for note taking, not voice agents | No |
| `scribe_v3` / `scribe_v2` | `scribe_v3_live` / `scribe_v2_realtime`; v3 $0.22 an hour | No |
| `voxtral-mini-transcribe-3-0` / `voxtral-mini-latest` | `voxtral-mini-transcribe-realtime-3-0` / `voxtral-mini-transcribe-realtime-3`; $0.48 an hour | No |
| `gemini-transcribe-1` / `gemini-3.5-transcribe` | `gemini-transcribe-live-1` / `gemini-3.5-transcribe-live`; the new one about $0.38 an hour | No |

Universal-3.5 Pro's own real-time model [retires on February 1, 2027](https://www.assemblyai.com/docs/getting-started/model-versions-and-deprecations)
and AssemblyAI then answers with its voice agent model. Both cost $0.45 an hour, so Glyvox no longer asks for it;
STT-3.7-Realtime takes all of its languages (checked January 2, 2027).

Mistral counts 46 real-time languages but names none of them. Glyvox sends it only the
languages of its earlier model and Cantonese, and leaves the others to detection.

## Connection testing

A Connection row with Test sits below the API-key row for every provider, matching
refinement. It tests the saved key, so Save first; without one it asks for a key.
Pending tests can be cancelled, and changing the key/model/provider invalidates
old results. Only Keychain stores saved credentials. Raw response
bodies and account details are never displayed or logged by the checker.

| Provider | Authenticated check | What success confirms |
|---|---|---|
| [OpenAI](https://developers.openai.com/api/reference/ruby/resources/models) | `GET /v1/models`, Bearer key | API access and selected model present |
| [Groq](https://console.groq.com/docs/models) | `GET /openai/v1/models`, Bearer key | API access and selected model present |
| [ElevenLabs](https://elevenlabs.io/docs/api-reference/user/get) | `GET /v1/user`, `xi-api-key` | Account access; key needs User Read permission |
| [Deepgram](https://developers.deepgram.com/guides/fundamentals/authenticating) | `GET /v1/auth/token`, Token key | Key accepted by the documented authentication check |
| [Soniox](https://docs.soniox.com/api-reference/stt/get_models) | `GET /v1/models`, Bearer key | API access and selected model present |
| [OpenRouter](https://openrouter.ai/docs/api/api-reference/api-keys/get-current-api-key) | `GET /api/v1/key` with Bearer key, then filtered STT catalog | Key accepted and selected model listed; neither proves a paid transcription will succeed |

These checks do not upload audio or run billable transcription. They do not prove
speech permissions, credit balance, model quality, or dictation latency. A restricted
key can allow transcription but deny account/model reads; the UI explains that
permission failures are separate from speech access. Requests use a ten-second
network deadline and distinguish auth, permissions, rate/quota limits, network failure,
malformed responses, unavailable models and cancellation.
OpenRouter's model catalog is public: it returns HTTP 200 even with an invalid
Bearer token. The key check must succeed separately before reporting Connected.

`GLYVOX_SELFTEST=connections` runs the same read-only checker for saved keys and
logs only provider names and sanitized outcomes; absent keys are skipped. It and
`GLYVOX_SELFTEST=llm` are the only Debug tools that open your own data (`docs/local-e2e.md`).
`GLYVOX_RENDER_ASR` and `GLYVOX_RENDER_ASR_MODEL` render each choice without
changing saved settings. `GLYVOX_RENDER_CONNECTION=testing|success|error` supplies
visual fixtures only during `--render-window`; no credentials or network calls.
`GLYVOX_RENDER_FILTER=cloud` opens Models on its cloud list, and
`GLYVOX_RENDER_CLOUD_PROVIDER=<kind>` on one provider.

## Provider integration notes

- OpenAI offers GPT-Transcribe and both GPT-4o transcription variants.
  GPT-Transcribe uses `languages[]` and `keywords[]`; GPT-4o uses `language`
  and `prompt`. Filipino is sent as `tl`, since OpenAI lists no `fil` (AD-465).
  Both GPT-4o variants write at most 2,000 tokens per request and
  return a cut-off transcript without saying so (AD-267), so `CloudOutputCap`
  sends recordings over four minutes in even parts, cut at quiet points, at the same
  time and joins them in order. An answer of 1,900 output tokens or more counts as
  incomplete: that part is halved and sent again, down to about a minute, then the
  transcription fails and dictation keeps the recording. A failed or cancelled part
  fails the whole recording; a part without speech is not sent. The same applies to both models on OpenRouter.
  GPT-Transcribe stays one request; OpenAI documents no output limit for it, so its
  reported token use is logged as numbers only. The separate compatible adapter serves Groq and custom endpoints.
  Groq Whisper asks for `verbose_json` and keeps only segments Whisper does not
  rate as non-speech (AD-143), dropping an opening segment that restates the
  script prompt; on silence Whisper otherwise returned subtitle lines. Custom
  endpoints keep `response_format=json`.
- Scribe v1 is not offered; Scribe v1 configurations saved before AD-289 use Scribe v2.
- OpenRouter speech uses its native JSON transcription request: WAV bytes as plain
  base64 in `input_audio.data`, `input_audio.format = "wav"`, and a transcription
  model slug. Its Keychain key is shared with OpenRouter refinement. Speech never
  sends refinement's `provider` routing block. The upstream processing timeout is
  about 60 seconds; long recordings may need segmentation, which Glyvox adds only
  for the two GPT-4o models.
- Exact old OpenAI/Groq presets migrate with their existing Keychain accounts.
  Custom endpoints and custom credential references are preserved.
- Local engines and refinement profiles remain independent of the speech provider.
  Chinese script conversion and final dictionary replacement retain their existing order.

A provider is selected from `EndpointPreset.asr`; direct-provider model IDs live
in `ModelCatalog`, and OpenRouter uses its filtered live catalog with a documented
fallback. Models asks for that catalog only when OpenRouter is chosen in the
provider picker or is the speech provider in use; All lists the built-in models
otherwise (AD-361). The request carries no key and keeps no cookies. Direct providers use separate `asr.<provider>` Keychain accounts;
OpenRouter shares `llm.openrouter` across speech and refinement. The UI links to each
provider's key console and pricing page and explains why each choice exists.

## Additional native speech providers

The six providers below use direct BYOK speech APIs. They appear in the same model
picker, retain independent credentials and model selections, and work with profile
speech bindings. They do not require OpenRouter.

| Provider | Model and request | Language and dictionary contract |
|---|---|---|
| [AssemblyAI](https://www.assemblyai.com/docs/api-reference/transcripts/submit) | `assemblyai-stt-3-7`, `universal-3-5-pro` and `universal-3-6-pro-preview`; binary upload → JSON batch job → poll → delete | STT-3.7: see below. 3.5 Pro supports 18 languages. 3.6 Pro is a pre-recorded preview with unverified language coverage. Automatic detection and code-switching are requested. An explicit language narrows expected languages to it plus English; native keyterms are sent. |
| [Cartesia](https://docs.cartesia.ai/api-reference/stt/transcribe) | `ink-whisper`; multipart `POST /stt`, `Cartesia-Version: 2026-08-14` | An explicit language is required; Auto Detect is blocked before upload. Dictionary substitutions apply after transcription. Ink-2 is streaming-only and is not offered by this file adapter. |
| [Speechmatics](https://docs.speechmatics.com/speech-to-text/batch/quickstart) | `enhanced`; EU batch `POST /v2/jobs`, multipart `config` and `data_file` → poll → text → delete | Mandarin maps to `cmn`; dictionary terms use `additional_vocab`. Auto Detect chooses one predominant language and works best with at least 60 seconds of speech. |
| [xAI](https://docs.grok.com/developers/model-capabilities/audio/speech-to-text) | `grok-voice-transcribe-2.0`; multipart `POST /v1/stt` | Language is optional; omitted means automatic detection, and then `format` is left out too, since xAI answers it with a 400. Native `keyterm` fields precede the audio file: at most 100, and none longer than 50 characters (checked 2027-01-02). |
| [Mistral](https://docs.mistral.ai/models/voxtral-mini-transcribe-26-02) | `voxtral-mini-transcribe-3-0` and `voxtral-mini-latest`; multipart `POST /v1/audio/transcriptions` | [54 languages](https://docs.mistral.ai/studio/audio/specs-and-limits/languages) including Cantonese, or 13 including Mandarin; language is an optional hint. Dictionary substitutions apply after transcription. |
| [Gemini](https://aistudio.google.com/docs/transcribe) | `gemini-transcribe-1` and `gemini-3.5-transcribe`; resumable WAV upload → Interactions → delete file | Verbatim mode preserves fillers and repetitions. Language hints and `custom_vocabulary` are native transcription fields; the adapter never asks a chat model to rewrite speech. |

AssemblyAI uses the batch API across Glyvox's ten-minute recording range.
AssemblyAI-STT-3.7 (`assemblyai-stt-3-7`) has no `expected_languages` or
`code_switching`; it follows language switches by itself. Automatic detection sends
`language_detection` alone. A chosen language sends `language_codes` with it and English
instead, since the two fields exclude each other. A language it does not support is
refused before the upload, because AssemblyAI would otherwise answer with Universal-2.
`disfluencies` is off, as the older model's default was. Sending `keyterms_prompt` adds
$0.05 an hour, so the field is left out when there are no terms, and Settings > Behavior >
Vocabulary in speech recognition turns it off for this model. That setting does not
change what other online models receive.
The iPhone has no such switch, so its model page says that any words in Vocabulary cost the
higher rate. AssemblyAI's pages (read December 25, 2026) do not say whether a request for
`universal-3-5-pro` that STT-3.7 answers after the retirement pays for its terms.
Glyvox keeps sending them there, whatever the switch says, as that model always has.

Universal-3.6 Pro (Preview) uses the pre-recorded ID `universal-3-6-pro-preview`. It is
no longer offered: only a setup, profile or queued file already on it lists it, and it
is sent as before. AssemblyAI's
[roadmap](https://www.assemblyai.com/roadmap) listed it in October 2026; on December 24,
2026 neither the roadmap nor the model pages did. The stable streaming ID
`universal-3-6-pro` belongs to the WebSocket API and is not sent to the batch
endpoint. The batch API reference still enumerates only 3.5 Pro and Universal-2;
preview availability requires a real request with the user's account. Glyvox
preselects neither model: the first use asks for one, and a saved selection stays as it
is (AD-289). It sends only the selected model, without a fallback, and accepts no other model's answer. The preview does not inherit
3.5 Pro's 18-language Auto restriction or the streaming model's 32-language claim.
The 120-second Sync API is not the adapter used here. AssemblyAI, Speechmatics and
Gemini share one deadline per operation, 180 seconds or more (see below). Polling and cancellation are
bounded, and only a validated job or file created by that operation is deleted
(see Deleting copies at providers).

Gemini uses the `steps` response schema with `Api-Revision: 2026-05-20`, accepts
only completed text output, and sets `store: false` for the interaction. The Files
API supports the full WAV recording range without inline-base64 request limits.
Its `asr.gemini` credential is independent of refinement's `llm.gemini` key.

These models display **Not rated** rather than inferred benchmark scores, and **See
pricing** where no published price converts to an hour of audio. Their billing notes and links remain visible in details.
Their connection checks upload no audio: AssemblyAI lists transcripts; Cartesia
lists voices; Speechmatics lists jobs; xAI checks key metadata; Mistral and Gemini
list models. These confirm key access only; alias/model listing is not proof of
speech permissions, balance or transcription quality.

## API behavior and validation

All providers reject empty input and missing required keys before uploading audio.
Requests have finite timeouts and propagate HTTP/authentication/rate-limit errors.
`CloudSpeechTime` is the one place that makes them follow the recording (AD-415): 0.45
seconds for each recorded second, and never less than the provider's own limit (30 to 180
seconds). A recording of about a minute keeps that limit everywhere, and ten minutes get
270 seconds. 16 kHz PCM16 needs 0.26 seconds of upload per recorded second at 1 Mbit/s,
0.34 as OpenRouter's base64; the rest is for the provider's work. Parts of a divided
recording are sent together and each get the time of the whole. When time runs out after
the recording was sent, the message says that the provider may have charged for it and
that trying again uploads it again; `UploadWatch` tells whether it was.
Soniox, AssemblyAI and Gemini first store the recording and transcribe it with a second
request, so a dictation says this only from that request on. An upload to AssemblyAI or
Gemini whose answer is lost costs nothing (AD-431): AssemblyAI deducts credits
[only after a transcription succeeds](https://www.assemblyai.com/docs/billing-and-pricing),
and Gemini's [Files API](https://ai.google.dev/gemini-api/docs/files) is free. Soniox logs a
cost for [each completed transcription request](https://docs.soniox.com/guides/usage-logs)
but does not say that storing a file is free, so there such an upload counts as possibly
charged (checked 2026-12-26).
Soniox has a single deadline spanning upload, creation, polling and result retrieval.
It deletes only the job and file created by that dictation, including on failure or
cancellation.

### Deleting copies at providers

Soniox, AssemblyAI, Speechmatics and Gemini keep what a dictation sends them until it is
deleted. `CloudCopies` (AD-324) lists a job or file as soon as the provider returns its ID,
and removes it once the provider confirms the deletion or answers 404 or 410. A crash, a
lost connection or a job that still runs (Soniox answers 409) therefore only delays the
deletion, and a failed deletion never discards a transcript.

A dictation that has its text, fails or is cancelled hands its copies to the list and ends
at once (AD-325). One background task then deletes what is due, one copy after another with
two seconds for each, so neither the text, the speech timings nor the next dictation waits.
Quitting does not wait either: the copies are already listed as due for the next launch.
A finished Soniox transcript in Transcribe hands over its copies the same way
(`takeOver`, AD-353; `docs/media-transcription.md`).

- `cloud-copies.json` in the data folder holds the kind and ID of each copy, its date, the
  number of refusals and the next try: no text, audio, address or key. The kind decides the
  address and the key. Entries a newer version added are kept.
- After a refusal the next try comes 1, 5 and 30 minutes, 2 and 6 hours, and then every 24
  hours later; the twelfth refusal ends it. Without an answer, or without a key that can be read
  silently, it is tried again after 15 minutes and does not count. Nothing is tried after
  the provider's own limit below. Launch goes on with the list.
- The key saved now is used. After a change to another account's key, that account answers
  that it has no such copy, or refuses; the provider's limit then applies.
- Remove History and Remove Audio Files try the whole list at once and keep what is left.
  Reset tries once more before it removes the keys, including copies whose background
  deletion has no answer yet, and its last screen names each provider that may still hold a
  copy.
- Only the copy of the app that owns the data folder reads or writes the list. Without a
  list on disk (another copy of the app, a list that could not be saved, or after Reset) a
  dictation deletes its copies before it returns, since nobody would know their IDs after a
  crash. Custom
  servers and the other providers return no ID for what they receive, so nothing is listed.

| Provider | Deleted by itself (checked 2026-12-24) | What Glyvox deletes |
|---|---|---|
| Soniox | [30 days](https://docs.soniox.com/stt/async/limits-and-quotas), files and transcriptions | The transcription, [refused while it runs](https://docs.soniox.com/api-reference/stt/transcriptions/delete_transcription), then the [file](https://docs.soniox.com/api-reference/stt/files/delete_file) |
| AssemblyAI | [Audio within 48 hours, transcripts after 30 days](https://www.assemblyai.com/docs/data-retention-and-model-training) | The transcript, [with its uploaded audio](https://www.assemblyai.com/docs/api-reference/transcripts/delete) |
| Speechmatics | [7 days](https://docs.speechmatics.com/speech-to-text/batch/limits) | The job with everything it holds; [`force=true`](https://docs.speechmatics.com/api-ref/batch/delete-a-job) also ends one that runs |
| Gemini | [48 hours](https://ai.google.dev/gemini-api/docs/files) | The file; the interaction is not stored |

What cannot be deleted later is a copy whose ID never arrived: the connection or the app
ended between the provider saving it and its answer, or an AssemblyAI upload had no job
yet. AssemblyAI does not say how long it keeps such an upload; the other providers' limits
above apply. Finding one would mean listing everything in the person's account.

AssemblyAI, Gemini, Speechmatics and Soniox, in dictation and in Transcribe, read a
job's status and its result through one `CloudSpeechReader` (AD-290), because a failed
read also deletes the job the provider is still working on. It repeats HTTP 408, 429
and 5xx, timeouts and lost connections, up to four in a row, after 1, 2, 4 and 8
seconds or the provider's `Retry-After` (seconds or a date). A wait that would pass the
deadline ends at once with the provider's reason. Other statuses, such as 401 or 404,
fail at once. It sends only GET: uploads and job creation are never repeated, since a
repeat could be billed twice. One read may take 20 seconds (120 in Transcribe), so a
silently dropped connection leaves time for another.

When a read fails after the deadline and no answer came for more than 10 seconds, the job is
asked about once more, with one more read's time for the network to come back, and a
finished result is fetched (AD-410). That is meant for a Mac that slept, but a network that
stalled while it was awake looks the same and may lead to the same extra question. It only
reads: nothing is uploaded or created again. A job still running then has run out of time, and
a dictation says that the provider may have charged for it (AD-415).

Checks start 0.5 seconds apart, then 1 second after ten checks and 2 seconds after
twenty. Repeated checks follow the same spacing, so no minute holds more than 43;
AssemblyAI refuses more than
[60 a minute for one transcript](https://www.assemblyai.com/docs/pre-recorded-audio/rate-limits)
(checked 2026-12-23). Any speech request that still ends in 429 says that the provider's
rate or quota limit was reached, and dictation keeps the recording for a retry.

Paid Deepgram/ElevenLabs keyterm add-ons are not enabled automatically. The local
dictionary still applies after refinement for every provider. Soniox and OpenAI
receive bounded dictionary hints through their native request fields.

`TranscriberWireTests` and `CloudOutputCapTests` cover native request formats, WAV upload, response decoding,
missing keys, empty audio, malformed replies, HTTP failures, Soniox lifecycle,
deadline/cancellation cleanup, and cleanup failure. `CloudPollingTests` cover repeated
status checks, `Retry-After`, the rate of checks, deadlines and cancellation on an
injected clock. `SpeechPresetTests` cover preset
selection, migrations, custom endpoint preservation, factory routing and identities.
These use an isolated URLSession transport and do not spend API credits or upload
user recordings. Live quality and latency comparisons require provider credentials
and a common set of recordings; they are not claimed by these tests.

## Primary sources

- [OpenAI GPT-Transcribe model and pricing](https://developers.openai.com/api/docs/models/gpt-transcribe)
- [OpenAI file transcription and new array fields](https://developers.openai.com/api/docs/guides/speech-to-text)
- [Groq transcription models, speed figures, pricing and minimum billing](https://console.groq.com/docs/speech-to-text)
- [ElevenLabs API pricing](https://elevenlabs.io/pricing/api)
- [ElevenLabs file transcription contract](https://elevenlabs.io/docs/api-reference/speech-to-text/convert)
- [Soniox model lifecycle and v5](https://docs.soniox.com/stt/models)
- [Soniox pricing](https://soniox.com/pricing)
- [Soniox async API](https://docs.soniox.com/stt/async/async-transcription)
- [Soniox request and response schema](https://docs.soniox.com/openapi.yaml)
- [Deepgram pre-recorded API](https://developers.deepgram.com/reference/speech-to-text/listen-pre-recorded)
- [Deepgram pricing](https://deepgram.com/pricing)
- [Deepgram Traditional Chinese support](https://developers.deepgram.com/changelog/2026/3/31)
- [Mistral Voxtral Transcribe 2](https://mistral.ai/news/voxtral-transcribe-2/)
- [AssemblyAI Universal-3 Pro languages and pricing](https://www.assemblyai.com/blog/universal-3-pro-prompt-engineering)
- [OpenRouter speech-to-text guide, model discovery, request, usage and pricing](https://openrouter.ai/docs/guides/overview/multimodal/stt)
- [OpenRouter transcription API schema](https://openrouter.ai/docs/api/api-reference/stt/create-transcription)
- [OpenRouter current-key endpoint](https://openrouter.ai/docs/api/api-reference/api-keys/get-current-api-key)
- [OpenRouter transcription routing limits](https://openrouter.ai/blog/tutorials/transcription-on-openrouter/)
