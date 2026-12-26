# Glyvox for iPhone: product

Dictation on iPhone that writes clean text: speak in Glyvox or with the
Glyvox keyboard in any app, choose an on-device model or your own online
service, and keep everything on the phone unless you choose otherwise.

## Goals

1. **Dictate anywhere.** The keyboard's microphone works in any app during a
   keyboard session, and the text lands where the user was typing.
2. **Private by default.** On-device speech first; online providers only with
   the user's own key and a clear note of what they receive.
3. **Same quality rules as the Mac.** Profiles, vocabulary and refinement follow
   the Mac's contracts: refinement never loses speech, the dictionary has the
   last word.
4. **Honest about the phone.** Only models that fit an iPhone, no claims that
   were not measured on one.
5. **The Mac's material.** The same neutral neumorphism in the content, with
   the system's navigation around it.

## Status

Implemented behavior only; release and verification status live in the vault.

| Area | Behavior |
| --- | --- |
| Home | Record key with a level well; Cancel during any recording, wherever it began, discards it at once: nothing is transcribed, sent, copied or saved, the keyboard session goes on and an earlier recording still waits for its retry. Once the recording has ended it can no longer be cancelled; status and setup problems, with a button that opens the page a problem is fixed on; last dictation with Copy and Share; keyboard session card |
| Recording limit | 1, 2, 5 or 10 minutes (default 10). Home, the keyboard and the Live Activity count down before a recording stops by itself, by the Mac's rules: the last 30 seconds, or a quarter of a shorter limit. What was recorded is processed as usual, and the reason it stopped follows with the result, whole in Home and in one short sentence on the keyboard, below where the text is, or stays with the recording when it failed |
| Interruptions | A call, Siri or another app that takes the microphone, or a microphone that fails, ends a recording. What was said until then is processed as usual, and Home and the keyboard say why it stopped, below what became of the words. In standby it ends the keyboard session, which says so too. A headset that disconnects ends nothing: the recording goes on with the input iOS offers |
| Kept recording | A dictation that failed, or gave no words after three seconds of sound, waits in memory with its reason: retry with the current settings, change the speech model, or discard after a confirmation. One waits at a time; only another failed recording replaces it, and Home says so. It is not saved: Home says that it is lost if Glyvox closes, and no failure asks to close Glyvox while one waits |
| Leaving the app | Finishing a dictation, a retry or saving a Transcribe recording asks iOS for background time, about half a minute, and gives it back when done, failed or cancelled. When it runs out first, the dictation stops and waits as a kept recording. The microphone never stays open for this. Transcribe asks for none: iOS stops it soon after the app leaves the screen, and it goes on when the app is open again |
| Keyboard | Microphone key driven by the session, the language's comma and period, space, delete (repeats), return, globe; `123` shows digits and more punctuation in the same height, `#+=` the next row. All of these work without Full Access, and email, web and number fields get half-width marks; inserts its own delivery, only in the field that asked, and confirms it; when the keyboard goes away, its recording ends and is processed as usual, and the text is copied and saved in History; ending the session during a recording processes it too; during a recording Cancel, pressed twice, discards it; a Retry key while a recording waits. Without a session or Full Access the key is dimmed and the next step stands above it, and the same follows about 20 seconds after iOS closed the app while it recorded or wrote |
| Keyboard session | Standby input for 2–60 minutes (default 5), Live Activity that also says when a recording waits for a retry, model preloaded, ends on time or by the user |
| Controls and shortcuts | Control Center / Action Button controls and App Shortcuts: Dictate, Keyboard Session |
| Speech | Apple Speech, Core ML Parakeet (v3 INT4, v3, v2, Japanese), Whisper Large v3 Turbo 626 MB, GGUF SenseVoice Small, Whisper Small/Base; cloud providers with keys; language choice, with a search in long lists. A downloaded model is deleted from its More menu after a question that gives its size; one in use says what uses it. The model in use whose files are gone, such as after moving to a new iPhone, says so and offers its download |
| Refinement | Off, Apple Intelligence, OpenAI, Anthropic, Gemini, OpenRouter, Groq, Cerebras, a self-hosted server, whose address starts empty because localhost is the iPhone itself, and one saved earlier is refused with that reason and never asked about (plain http works on the local network only: iOS refuses other names and Glyvox other numeric addresses, before the key or any text is sent; iOS asks about that network at the first connection, usually Load Models, and a refusal says where to turn it on); model list loading; raw text on failure. While it is off, Home and Profiles say that words are kept as spoken |
| Online services | Before a speech or refinement service receives anything for the first time, one question says what is sent, to whom and why. Agree uses the service; Cancel keeps the earlier choice. Speech and text are separate questions, and a server of one's own is asked about by its address, again when the address changes. A service chosen before this question existed stays chosen but receives nothing until the person agrees. Recording, the keyboard session, controls, links, retries and Transcribe share the check (`OnlineService`, `ServiceConsents`): a refusal says why and keeps the recording. Settings → Online services lists every answer and withdraws it. Withdrawing also stops work under way: speech recognition keeps its recording for a retry, refinement delivers the words as spoken, and a Transcribe upload or job pauses while the copies the service holds of unfinished transcripts are deleted |
| Provider keys | Only whether a key is saved is shown, never the key. A key is readable after the first unlock since the iPhone started, so a dictation that ends behind the lock can still use it, and it stays on this iPhone. What is typed belongs to one provider and is dropped when another is chosen; a key that could not be saved stays in its field with the reason. A key that can’t be read is not called missing, and removing one asks first |
| Retiring cloud models | The Mac's rules and dates (Core's `SpeechModelRetirement` and `RefinementModelRetirement`). Speech model and Refinement say below the model in use when it stops working or which model its provider switches to, and the speech model menu dates every retiring model. Home reminds only while dictation uses a model that stops, with a button to its page; it is no setup problem. Nothing is blocked, hidden or replaced |
| Profiles and vocabulary | Choose the active profile; add, edit and delete terms. Misheard forms are separated by a comma, semicolon (also 、，；) or a new line |
| History | Every dictation, read page by page; day sections, search, a mark where the field did not confirm an insertion, detail with original transcript, delivery and engines; delete, which says when saved audio goes with the text; times on the 24-hour clock in every language |
| Transcribe | Import audio or video, record long audio from the microphone (kept up to the moment something stops it, and recovered after the app was closed, with a Live Activity that shows the running time), a model menu with only what can start now, optional on-device speaker labels whose download can be cancelled, resumable jobs whose progress and Cancel are also on the transcript's page, copy and share; the list and the page say why a transcript failed or paused, also after Glyvox was closed, and that and where parts are missing, or that no speech was detected; the list says how many saved transcripts this version cannot read; a recording nobody named reads in the app's language, also when shared or copied, while the saved title stays English; play, seek and share the recording; deleting a transcript deletes its recording too, unless something else uses it, and what an online service still holds |
| Saved audio | Keep recordings (Off, 1, 7 or 30 days, forever) is applied to dictation audio at launch, on return to the app and when it changes, with a question before a shorter limit, or before a first choice that would delete recordings. Without a saved choice nothing expires. Recordings without a transcript, left by older versions, are counted in Settings and deleted only there |
| Failures | Each says what happened, whether the text or audio is safe, then the next step by this app's page names (Glyvox Settings → Speech model); the system's own words come last. A dictation missing from History says so on its card, and a History that did not open says so in History and Transcribe; profiles or vocabulary that could not be read say so on their pages, where Reload reads the file again and asks before it replaces changes made meanwhile. A transcript list that could not be read keeps what it showed and offers Reload |
| Onboarding | Welcome, microphone, speech, keyboard; can be skipped |
| About | Version, third-party notices, and links to the privacy policy and support in the interface language and to the source code |
| Languages | English, Spanish, Japanese, Simplified and Traditional Chinese |

## Not in this version

Payments (deferred), profile editing and app rules, live text, the Edit and
send-after-paste features, iCloud sync of profiles and vocabulary, measured iOS
model recommendations, and an iPad layout.
