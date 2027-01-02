/** What a change is: release notes group their items under these. */
export type ChangeKind = "new" | "improved" | "fixed";

export interface ChangelogChange {
  title: string;
  description: string;
  /** Required from 0.33.1: scripts/release.py refuses a release without it. */
  kind?: ChangeKind;
}

/**
 * Someone outside the project whose work shipped in this release. `for`
 * completes "Thanks to <name> for …" in English; each language words its own.
 */
export interface ChangelogThanks {
  name: string;
  login: string;
  for: string;
  pr?: number;
}

export interface ChangelogEntry {
  id: string;
  date: string;
  version?: string;
  title: string;
  changes: ChangelogChange[];
  thanks?: ChangelogThanks[];
  source: { label: string; url: string };
}

// Newest first, one entry per product version. Rebuilds share an entry.
// Publication dates: the UTC day of the GitHub release, checked 2026-12-22.
// Releases up to 0.28.0 are no longer on GitHub: those entries link to the
// tagged source. Later ones link to their GitHub release ("Release notes").
// The build number in that link is known only after the release: until then the
// entry links to https://github.com/ixchen0123/glyvox/releases, and the build
// says when to replace it. A link to a version that does not exist fails.
// Descriptions: published notes and commits between the corresponding tags.
// Releases are free. Those up to 0.28.0 were signed with Apple Development and
// not notarized; from 0.29.0 they use Developer ID and are notarized by Apple.
// 0.28.1 was withdrawn the day it appeared; its changes are listed under 0.29.0.
// Keep summaries out of this schema: release title, then described change items.
// This file is the one source of release notes: scripts/release.py writes the
// GitHub release and the in-app update notes from the released version's entry
// and refuses to prepare a release that has none. Give every change a kind
// (new, improved or fixed) and credit outside contributors under `thanks`.
export const changelog: ChangelogEntry[] = [
  {
    id: "0-39-0",
    version: "0.39.0",
    date: "2027-01-02",
    title: "Quiet while you dictate, and words from other apps",
    changes: [
      {
        title: "Mute other sounds while you dictate",
        description:
          "Turn on Mute other sounds while dictating in Settings → Microphone, and music, videos and calls stay silent while you speak. The sound comes back as soon as recording stops. This is off by default. Some outputs, such as certain displays, can’t be muted, and Settings tells you when yours can’t.",
        kind: "new",
      },
      {
        title: "Bring your words from another app",
        description:
          "Choose Import… in Vocabulary, then paste a list or choose a file. You see what will be added before anything changes. Glyvox doesn’t read other apps’ data, so export or copy the list there first.",
        kind: "new",
      },
      {
        title: "Add a misheard word from History",
        description:
          "Select the word in History and press the book button, or Control-click it and choose Add to Vocabulary…, then type the correct spelling. When the misheard word appears in later dictations, Glyvox replaces it.",
        kind: "new",
      },
      {
        title: "Refinement copes better with a long Vocabulary",
        description:
          "With many words in Vocabulary, Apple Intelligence used to get names wrong more often or leave your words unrefined. Now each refinement uses at most 50 of them, or 300 with other providers: the ones that sound closest to what you said. Replacements always apply.",
        kind: "improved",
      },
      {
        title: "Each of your own servers keeps its own API key",
        description:
          "Each speech or refinement server of your own now has its own API key. Changing the address no longer carries a key over, and going back finds the one you saved. If you switched servers before this update, you may need to enter the earlier server’s key once more.",
        kind: "improved",
      },
      {
        title:
          "Less waiting when a dictation is too long for Apple Intelligence",
        description:
          "With the Clean profile and its original instructions, if your earlier dictations show that Apple Intelligence clearly can’t finish within the Timeout set in Models, Glyvox now pastes what you said right away and tells you why, instead of waiting first.",
        kind: "improved",
      },
      {
        title: "A number that refinement changed is put back",
        description:
          "With the Clean profile and its original instructions, if refinement clearly writes another number or day in place of yours, such as 112 for 120, Glyvox usually puts back what you said and keeps the rest.",
        kind: "fixed",
      },
      {
        title: "Correcting yourself is less likely to come out as the opposite",
        description:
          "If you correct yourself in English, Chinese, Japanese or Korean and refinement writes the opposite, such as “John, not Jane” for “John, no wait, Jane”, Glyvox now often pastes the words you said instead, with the Clean profile and its original instructions.",
        kind: "fixed",
      },
      {
        title: "“5 PM.” at the end of a sentence no longer stops a dictation",
        description:
          "When refinement ended a sentence with a time, such as “9 AM to 5 PM.”, Glyvox misread it, and Send after pasting or Review before pasting could stop at a correct result. It now reads the time correctly, and also notices an AM or PM there that you didn’t say.",
        kind: "fixed",
      },
      {
        title: "More of your words reach speech recognition on this Mac",
        description:
          "When a word in Vocabulary no longer fits what a speech model on this Mac can take, Glyvox now skips it and sends shorter words after it, up to 50 in all as before, instead of leaving out everything that follows.",
        kind: "fixed",
      },
      {
        title: "Simplified Chinese uses macOS’s name for Apple Intelligence",
        description:
          "The Simplified Chinese interface now says “Apple 智能”, as macOS does, so it matches what you see in System Settings. Some sentences in Japanese, Spanish and Chinese were corrected too.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.39.0-build.1947",
    },
  },
  {
    id: "0-38-16",
    version: "0.38.16",
    date: "2027-01-02",
    title: "Refinement stays closer to what you said",
    changes: [
      {
        title: "Glyvox stops when “tomorrow” becomes “yesterday”",
        description:
          "Refinement can swap the day or time of day you said, such as “yesterday” for “tomorrow”, and Glyvox didn’t notice. Send after pasting and Review before pasting now stop at such a swap in English, Chinese, Japanese, Korean or Spanish. They can still miss some, so check important dates before you send.",
        kind: "fixed",
      },
      {
        title: "Refinement adds less that you never said",
        description:
          "Refinement sometimes wrote a reply, such as “This request can’t be processed”, or repeated a long text as a list. With the Clean profile and its original instructions, Glyvox now recognizes many of these and usually pastes what you said. Apple Intelligence could also replace a time or weekday you said with an example from Glyvox’s instructions, such as “at three” with “at four”; now Glyvox usually notices and pastes what you said. Very short dictations, and replies that repeat many of your words, can still get through.",
        kind: "fixed",
      },
      {
        title: "Long texts are refined to the end",
        description:
          "With Apple Intelligence, a Text only transcription with several minutes of speech or more could outlast the Timeout set in Models (20 seconds by default) and stay unrefined. Glyvox now refines it in parts, gives longer texts more time, and tells you if a part stays as recognized. Dictation still keeps to your Timeout.",
        kind: "fixed",
      },
      {
        title: "Apple Intelligence summarizes instead of copying",
        description:
          "Summaries from Apple Intelligence often repeated the transcript, and one declined passage could cost you the whole summary. Now they give the main points and say when a passage was left out. They can still credit a task to the wrong person or keep a date that was later corrected, so check before you share.",
        kind: "improved",
      },
      {
        title: "API keys are less likely to reach the wrong server",
        description:
          "While you typed your own server’s address, Glyvox contacted it after every letter, so an unfinished address could receive your API key or a file to transcribe. Now it waits until you finish, for example by pressing Return. A speech server of your own that you chose with glyvox models use and --base-url could also receive the API key of the service you used before; one you set up now doesn’t. If an earlier one still does, Models and glyvox doctor tell you: press Use a Separate Key in Models, then enter the server’s own key if it needs one. If you’re worried that a key went to someone else’s address, replace it at its provider.",
        kind: "fixed",
      },
      {
        title: "An app that hangs no longer holds up your dictation",
        description:
          "Glyvox reads your clipboard before it pastes, and if the app you last copied from had stopped responding, Glyvox stopped as well, and even Esc did nothing. Now it waits at most five seconds, then pastes, and Esc cancels meanwhile. If it can’t put back what you copied before, the recording window says so.",
        kind: "fixed",
      },
      {
        title: "Pasting supports Dvorak and Turkish F keyboards",
        description:
          "With a Dvorak, right-handed Dvorak or Turkish F keyboard layout, Glyvox pressed the wrong key, so your words weren’t pasted, and a terminal could even clear its screen. Glyvox now finds the V key of the layout you use.",
        kind: "fixed",
      },
      {
        title: "Recordings without words no longer pile up",
        description:
          "Glyvox kept recordings in which it found no words, and after three of them you couldn’t dictate until you dealt with one. Now it discards them and tells you, so you can say it again at once. When speech recognition itself fails, the recording is still kept.",
        kind: "improved",
      },
      {
        title: "Whisper subtitles no longer start late",
        description:
          "With timestamps and a Whisper model on your Mac, a subtitle could now and then appear up to half a minute late. Glyvox now finds these wrong times and corrects them. Finished transcripts don’t change: to correct one, transcribe the recording again.",
        kind: "fixed",
      },
      {
        title: "Online speech services get the right language settings",
        description:
          "Some language settings could make a dictation fail: xAI with automatic detection, Soniox in Filipino or Norwegian, and OpenAI in Filipino. They are now corrected. AssemblyAI retires the real-time model of Universal-3.5 Pro on February 1, 2027, so its live text now comes from AssemblyAI-STT-3.7-Realtime.",
        kind: "fixed",
      },
      {
        title: "Fast mode no longer switches to another Claude model",
        description:
          "In Claude Code, Fast mode could switch you to Opus 5.5 at its higher price if you had chosen no model, or opus where that means Opus 5.6. Glyvox now offers Fast mode there only when the model you chose has it.",
        kind: "fixed",
      },
      {
        title: "First setup says less, and Home leads back to it",
        description:
          "The Permissions step is shorter, and its instructions appear beside System Settings. If you chose Set Up Later and the speech model, its key or a permission is still missing, Finish Setup on Home takes you back to guided setup. Pressing Return saves an API key you typed.",
        kind: "improved",
      },
      {
        title: "A paused glyvox command no longer stops Glyvox",
        description:
          "If you paused glyvox transcribe, or an AI agent stopped reading its progress, Glyvox could stop responding for several seconds at a time. Now it carries on.",
        kind: "fixed",
      },
      {
        title: "Locking the screen lets go of your shortcut",
        description:
          "If you locked the screen while holding a single-key shortcut, such as right Option, the first press after unlocking could do nothing. Glyvox now ends that hold when the screen locks.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.16-build.1881",
    },
  },
  {
    id: "0-38-15",
    version: "0.38.15",
    date: "2026-12-28",
    title: "Files wait when an online service says no",
    changes: [
      {
        title: "One refused file no longer fails the whole batch",
        description:
          "When you transcribe several files with the glyvox command, a rejected key, a used-up balance or a lost connection used to mark every remaining file as failed. Now the files that would meet the same problem wait, and Transcribe says why. After a lost connection they continue by themselves; after a rate limit Glyvox tries again a few times. When you need to fix something, press Continue afterwards. A file that a service may already have charged for is not sent again by itself.",
        kind: "improved",
      },
      {
        title: "Refinement’s answers no longer replace your words as often",
        description:
          "If you dictated a question or a request, refinement sometimes answered it or carried it out instead of writing it down. With the Clean profile and its original instructions, Glyvox now recognizes many of these answers and inserts what you said. Very short answers, such as a yes or no, can still get through.",
        kind: "fixed",
      },
      {
        title: "Glyvox’s name is redrawn",
        description:
          "The window that opens with the download, where you drag Glyvox into Applications, shows Glyvox’s name in new, even lettering. The website uses it too. The app’s icon stays the same.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.15-build.1794",
    },
  },
  {
    id: "0-38-14",
    version: "0.38.14",
    date: "2026-12-26",
    title: "Sending understands more spoken corrections",
    changes: [
      {
        title: "A correction written the wrong way round stops the send",
        description:
          "When you correct yourself, as in “Thursday, no wait, Friday”, refinement can turn it around and write “Thursday, not Friday”. Glyvox often didn’t notice. With Send after pasting or Review before pasting, it now stops in more of these cases, and when only the day you took back is left. It looks for corrections in Chinese, English, Japanese and Korean, and it still misses some, so read important dates, numbers and names before you send.",
        kind: "fixed",
      },
      {
        title: "Fewer needless stops when refinement got it right",
        description:
          "Glyvox could stop because refinement had removed a “no” that belonged to a correction, or had written “thirty-five gigabytes” as 35 GB. It now sends when the correction is clear and the rest of the sentence is what you said, and when the unit or the half of the day is one you said. If it can’t be sure, it still stops, sometimes when nothing is wrong.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.14-build.1762",
    },
  },
  {
    id: "0-38-13",
    version: "0.38.13",
    date: "2026-12-26",
    title:
      "Fewer repeated uploads when you dictate during a cloud transcription",
    changes: [
      {
        title: "Cloud transcriptions send less audio twice when you dictate",
        description:
          "This is about files you transcribe with the glyvox command and an online service. When you dictated meanwhile, Glyvox stopped the section it was working on and sent its audio again afterwards, which the service could charge for twice. If the service already has the whole section, Glyvox now waits for the answer and saves the text before it pauses. A section that is still being uploaded and a custom server still start that section again.",
        kind: "fixed",
      },
      {
        title: "Dictation starts without delay during a cloud transcription",
        description:
          "While the glyvox command transcribed files with an online service, the speech model on your Mac was taken out of memory for every section, so the next dictation had to load it again before it could record. The model now stays loaded. Glyvox still unloads it when it hasn’t been used for a while or when memory runs low.",
        kind: "fixed",
      },
      {
        title: "Japanese written only in kanji stays Japanese",
        description:
          "With Japanese as the speech language, Apple Intelligence could turn a short dictation written only in kanji into Chinese, for example 三時半 into 三时半. Glyvox now tells it that you are speaking Japanese. With automatic language detection, Glyvox goes by your Mac’s preferred languages, and Chinese still comes first if it is one of them.",
        kind: "fixed",
      },
      {
        title: "glyvox history retranscribe waits for your dictation",
        description:
          "If you started dictating while the command transcribed saved audio again, it ended with an error. It now waits up to a minute and then goes on by itself. If an online service may already have the audio, the command stops instead of sending it again, and tells an AI agent to ask you first.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.13-build.1751",
    },
  },
  {
    id: "0-38-12",
    version: "0.38.12",
    date: "2026-12-26",
    title: "More wrong units noticed after refinement",
    changes: [
      {
        title: "Glyvox notices more units that refinement got wrong",
        description:
          "Refinement could turn 35 GB into 35 MB, or 90 centimeters into 90 meters, without Glyvox noticing, because the number stayed the same. If you use Send after pasting or Review before pasting, it now stops for these changes, but not when 1,000 meters becomes 1 km. In the review, choosing Original brings back the number together with its unit. Glyvox compares common units, such as file sizes, lengths, weights, temperatures and currencies; in languages other than English, Chinese, Japanese and Korean, mostly when they are written as symbols, such as kg. It still can’t catch everything, such as a unit that was left out, and it sometimes stops when nothing is wrong.",
        kind: "fixed",
      },
      {
        title: "Markers that apps add to a copy are put back",
        description:
          "After pasting a dictation, Glyvox puts back what you had copied before. A marker that an app had added without content of its own could be missing, such as one asking clipboard managers not to keep the copy. Glyvox now puts these back too; the copied text itself was not affected. If an app doesn’t hand over a format, such as an image, that format still isn’t put back.",
        kind: "fixed",
      },
      {
        title: "VoiceOver reads when a dictation needs your attention",
        description:
          "When a dictation failed, wasn’t sent or still had to be pasted, the recording window said so for five seconds, but VoiceOver didn’t read it. It now reads these messages, also with Recording window set to None. Ordinary results, such as a copy you asked for, are still not read. While a microphone is recording, the message only appears on the screen, so that the voice doesn’t end up in the recording.",
        kind: "fixed",
      },
      {
        title: "Long dictations with live text are handled like any other",
        description:
          "When live text comes from the selected speech model, Parakeet, SenseVoice, Orukeet and Haas-ja transcribe a dictation longer than about 30 seconds in parts while you speak. The result could differ a little from transcribing the whole recording, for example in the spaces between Chinese and English. Glyvox now checks and joins the parts the same way in both cases, and transcribes the whole recording if a part doesn’t match it. With Parakeet, Review before pasting can now also mark words the model was unsure of while live text is on.",
        kind: "fixed",
      },
      {
        title:
          "Dictations with numbers arrive sooner in Russian, Arabic and Hindi",
        description:
          "Before pasting, Glyvox compares the refined text with what you said. In languages such as Russian, Arabic and Hindi, this check was slow when refinement wrote numbers as digits, above all in long dictations. It now takes less time, so the text is pasted sooner. What it checks hasn’t changed, and languages such as English, Spanish, Chinese, Japanese and Korean weren’t affected.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.12-build.1736",
    },
  },
  {
    id: "0-38-11",
    version: "0.38.11",
    date: "2026-12-26",
    title: "Long transcriptions and summaries pick up where they stopped",
    changes: [
      {
        title:
          "Long transcriptions and summaries continue instead of starting over",
        description:
          "If you paused or quit while a Text only transcript was being refined, that part of the recording was transcribed again. Glyvox now keeps its words and only finishes the refinement. When a long summary fails or you cancel it, trying again writes only the missing parts, until you quit Glyvox. And when Soniox could not process a recording, Resume tries again instead of showing the same error every time.",
        kind: "fixed",
      },
      {
        title: "Your Mac stays awake while Glyvox transcribes",
        description:
          "Your Mac no longer goes to sleep from inactivity while Glyvox transcribes a file or writes a summary, on battery too. The display can still turn off, and closing the lid still puts the Mac to sleep. Speech recognition on your Mac then goes on when it wakes; work done by an online service can still be interrupted.",
        kind: "improved",
      },
      {
        title: "More time for long recordings in the cloud",
        description:
          "Cloud speech services now get more time for a long recording, so a slow connection is less likely to end it early. When a service takes too long after it received everything, the message says that it may already have charged for the recording. Glyvox also tells AssemblyAI explicitly when live text has ended.",
        kind: "fixed",
      },
      {
        title: "Glyvox no longer waits forever for Apple Speech",
        description:
          "If Apple Speech stopped responding, a dictation or transcription could hang. Glyvox now stops waiting after a while and keeps your recording, so you can try again.",
        kind: "fixed",
      },
      {
        title: "The menu says Cancel when there is nothing to resume",
        description:
          "For a summary or an import, the menu bar offered Pause, although neither can be resumed. It now says Cancel Summary or Cancel Import.",
        kind: "fixed",
      },
      {
        title: "The glyvox command saves to USB drives",
        description:
          "The command could not save new files to a drive or memory card formatted as FAT or exFAT. Now it can. When a result can’t be saved, it says whether the disk is full, read-only or disconnected, or permission is missing.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.11-build.1706",
    },
  },
  {
    id: "0-38-10",
    version: "0.38.10",
    date: "2026-12-25",
    title: "Longer summaries, and a note when an audio file is incomplete",
    changes: [
      {
        title: "Longer transcripts can be summarized",
        description:
          "Summaries had the same short time limit as dictation, so a long transcript could fail, above all with a model on your Mac. Each part now has more time, and parts are small enough for Apple Intelligence. If a summary still fails, Glyvox says why and what to do next. A Chinese summary also uses the same script as its transcript. You can’t dictate while a summary is being written, but you can cancel it in Transcribe.",
        kind: "fixed",
      },
      {
        title: "Glyvox tells you when an audio file is incomplete",
        description:
          "An MP3, WAV or FLAC file that was cut off, for example by an interrupted download, was transcribed as if nothing were missing. The transcript now shows which part is missing. When several MP3 files were joined into one, Glyvox transcribes all of them instead of only the first. Both depend on the length written in the file, which some MP3 files don’t have.",
        kind: "fixed",
      },
      {
        title: "Correct Traditional Chinese stays as it is",
        description:
          "With Chinese script set to Traditional, a character that was already right could be changed: the surname 范 could become 範. Glyvox now leaves a sentence alone when it is already in Traditional Chinese. A sentence written only with characters that both scripts share can still be changed; adding the name to Vocabulary prevents that.",
        kind: "fixed",
      },
      {
        title: "Saving audio no longer holds up dictation",
        description:
          "While you saved a long recording to a slow disk, new dictations had to wait before they appeared in History. They no longer do. You can also stop saving, and Glyvox asks before you quit while a file is still being saved.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.10-build.1666",
    },
  },
  {
    id: "0-38-9",
    version: "0.38.9",
    date: "2026-12-25",
    title: "Vocabulary in subtitles, and more changed numbers noticed",
    changes: [
      {
        title: "Vocabulary also corrects subtitles and timed transcripts",
        description:
          "With timestamps, Transcribe didn’t use your Vocabulary, so a name that dictation got right could stay wrong in your subtitles. New transcripts now use it, in the app and in exported files. Original still shows what was recognized. Finished transcripts don’t change: to use your Vocabulary there, transcribe the recording again.",
        kind: "improved",
      },
      {
        title: "Glyvox notices more numbers that refinement got wrong",
        description:
          "Refinement could turn Wednesday into Thursday, or $3.5M into $3.5B, without Glyvox noticing. If you use Send after pasting or Review before pasting, it now stops for these changes. It also knows that half an hour and 30 minutes are the same, so it doesn’t stop for that. It still can’t catch everything: a wrong unit, such as MB instead of GB, or a small number that was left out can go unnoticed.",
        kind: "fixed",
      },
      {
        title: "Search ignores accents and capital letters in every language",
        description:
          "Searching History for reunion didn’t find Reunión, and москва didn’t find Москва. In History, Transcribe, Vocabulary and Models, search now ignores accents, capital letters, and the difference between full-width and half-width characters.",
        kind: "fixed",
      },
      {
        title: "A newer version of Parakeet TDT v3 (ONNX)",
        description:
          "If you installed this model before Glyvox 0.35.0, you still have its older files. Models now offers the newer version, which made fewer mistakes in Glyvox’s tests. The download is 671.6 MB and starts only when you click Download. You can keep dictating with the version you have until the new one is ready.",
        kind: "new",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.9-build.1647",
    },
  },
  {
    id: "0-38-8",
    version: "0.38.8",
    date: "2026-12-25",
    title: "Fixes for Vocabulary and long recordings",
    changes: [
      {
        title:
          "Vocabulary corrects names written beside Chinese, Japanese or Korean",
        description:
          "A misheard word in Latin letters wasn’t replaced when it stood directly beside Chinese, Japanese, Thai or Korean, as in 打開glivox看看. It no longer needs a space.",
        kind: "fixed",
      },
      {
        title: "Vocabulary looks for the longest match first",
        description:
          "If you listed cloud as a misheard form of Claude, Glyvox wrote “Google Claude Run” even when Google Cloud Run was in your Vocabulary too. The longest match now comes first, so Google Cloud Run stays as it is. Vocabulary still doesn’t look at context: if Google Cloud Run isn’t in it, its Cloud is replaced.",
        kind: "fixed",
      },
      {
        title: "Whole words only in languages such as Russian and Greek",
        description:
          "Vocabulary could change part of a longer word, yet miss a word that started with a capital letter. It now replaces only whole words, capitalized or not. If a word has other endings, add those forms to Vocabulary too.",
        kind: "fixed",
      },
      {
        title: "With timestamps, speech is split at quieter points",
        description:
          "With timestamps, speech models on your Mac other than Whisper cut long speech at fixed intervals, even in the middle of a word, which could then be missing or wrong. Glyvox now looks for a quiet point, as it does for dictation. If nobody pauses, a cut can still fall inside a word.",
        kind: "fixed",
      },
      {
        title: "More time for long recordings on a slower Mac",
        description:
          "With Text only, Glyvox transcribes a long recording in parts. Every part had the same time limit, so a slower Mac could run out of time, and Resume started that part over. Longer parts now get more time. A very slow Mac can still run out.",
        kind: "fixed",
      },
      {
        title: "A long MP3 is no longer mistaken for more than two hours",
        description:
          "Some MP3 files don’t state their length. Glyvox went by an estimate and could refuse an ordinary long file. It now works out the exact length first. The limit is still two hours.",
        kind: "fixed",
      },
      {
        title: "See when OpenRouter may remove your speech model",
        description:
          "OpenRouter gives some speech models a date after which it may remove them. After you dictate with one of these, Home, Models and glyvox doctor now show the date, as they already do for refinement models. On December 25, 2026, only fish-audio/transcribe-1 had one: December 31, 2026. If you use it, choose another model by then.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.8-build.1611",
    },
  },
  {
    id: "0-38-7",
    version: "0.38.7",
    date: "2026-12-25",
    title: "Hold Esc to cancel a recording",
    changes: [
      {
        title: "A short press of Esc no longer discards your recording",
        description:
          "When you record without holding the shortcut, you now hold Esc to cancel. If you only tap it, the recording window reminds you.",
        kind: "improved",
      },
      {
        title: "Fewer false alarms when refinement writes numbers as digits",
        description:
          "Refinement can write “fifty percent” as 50%. If you use Send after pasting or Review before pasting, Glyvox could take that for a different number and not send, or ask you to check it. It now compares what the numbers mean, not how they’re written. In languages such as Chinese, Japanese, Korean and Russian, a phone number, percentage, time or email address dictated on its own could also be pasted as raw text. That happens less often now. Glyvox can still misjudge some dates, times and units, and it doesn’t catch every number that changed.",
        kind: "fixed",
      },
      {
        title:
          "Glyvox checks whether refinement left out most of what you said",
        description:
          "A refinement model can shorten a long dictation to a sentence or two. With the Clean profile and its default instructions, Glyvox now uses the raw text when it notices this, and tells you. It can’t notice every case.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.7-build.1586",
    },
  },
  {
    id: "0-38-6",
    version: "0.38.6",
    date: "2026-12-25",
    title: "Know when your words weren’t recorded",
    changes: [
      {
        title: "Glyvox tells you when a shortcut press recorded nothing",
        description:
          "Glyvox records one dictation at a time. If you pressed the shortcut while it was still processing the last one, nothing was recorded and nothing told you. The recording window now shows “Not recording” right away, and when the last dictation is done, Glyvox asks you to say it again. If you use Trigger Delay, a press is no longer lost when the last dictation ends during that delay.",
        kind: "fixed",
      },
      {
        title: "A notice when the microphone cuts out in Transcribe",
        description:
          "If your microphone stopped sending audio during a Transcribe recording, the rest was recorded without your voice, and only Recording Details mentioned it. When three seconds or more are missing, Glyvox now tells you after the recording stops, and from what time. What was missed can’t be recovered. A muted microphone usually gets no notice. If app audio ends early, only Recording Details says so.",
        kind: "fixed",
      },
      {
        title:
          "Reminders that FaceTime and Phone calls may miss the other person",
        description:
          "When you record a FaceTime call, or an iPhone call you answered on your Mac, the other person’s voice may be missing, even with All Apps chosen. Glyvox now says so before you start, if you chose FaceTime or Phone, or if one of them is open and you chose All Apps. If you open one later while recording All Apps, the recording window tells you once. This is only a reminder: the other person may still be missing. On macOS 26 or later, it also points to Call Recording, Apple’s own way to record both sides, which isn’t available in every region.",
        kind: "improved",
      },
      {
        title: "Unnamed recordings follow your interface language",
        description:
          "In Transcribe, a recording you hadn’t named was called “Recording” or “Imported Recording” in every language. Its name now appears in the language Glyvox uses, also in the text file you export and in suggested names for exported transcripts, and you can search for it that way. Names you chose stay the same. JSON files and the glyvox command keep the English name.",
        kind: "fixed",
      },
      {
        title: "Loading status stays right when you load a model again",
        description:
          "In rare cases, if loading a speech model was stopped and the same model was loaded again right away, Home and Models no longer showed that it was loading. Dictation wasn’t affected.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.6-build.1562",
    },
  },
  {
    id: "0-38-5",
    version: "0.38.5",
    date: "2026-12-25",
    title: "Fewer false “Dictation copied” messages in Mail and Google Docs",
    changes: [
      {
        title: "Glyvox checks that your words arrived in Mail",
        description:
          "In the body of an email you write in Mail, Glyvox couldn’t see the text it pasted, so it could say “Dictation copied” even when your words were already there. It now compares the email just before and after pasting. If your words were added, Glyvox shows no message, and what you had copied before returns to the clipboard. What it reads for this check stays on your Mac and isn’t saved. You still see “Dictation copied” when Glyvox can’t find your words, when Mail is slow to answer, or when the email is longer than 50,000 characters, including any text you’re replying to.",
        kind: "fixed",
      },
      {
        title: "Fewer “Dictation copied” messages in Google Docs and Sheets",
        description:
          "Google Docs and Sheets don’t let Glyvox see the text it pastes, so it could say “Dictation copied” even when your words were already there. When Glyvox recognizes that you’re writing in a document, or that a cell is selected but not being edited, it now shows no message, and History says “Pasted, unconfirmed”. What you had copied before returns to the clipboard, as it does with Warp. Shift to send doesn’t press Return in Google Docs or Sheets, because that would add a line or leave the cell. Glyvox can’t tell when nothing was pasted, for example in a document you can only view. If your words aren’t there, copy them from History.",
        kind: "improved",
      },
      {
        title: "See when OpenRouter may remove your refinement model",
        description:
          "OpenRouter gives some models a date after which it may remove them. If it refines your dictation with one of these, Home, Models and glyvox doctor now tell you the date. Glyvox asks OpenRouter only after words refined there have been delivered, so a date first appears after your next refined dictation. Once it has an answer, it doesn’t ask about that model again for a day. The request names only the model and contains neither your words nor your API key. OpenRouter may keep the model after that date. If it does remove it, your words are pasted without refinement until you choose another model. Glyvox doesn’t switch models for you.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.5-build.1533",
    },
  },
  {
    id: "0-38-4",
    version: "0.38.4",
    date: "2026-12-25",
    title: "Fewer false “Dictation copied” messages in terminals",
    changes: [
      {
        title: "Fewer false “Dictation copied” messages in terminals",
        description:
          "In the terminal inside VS Code and Cursor, Glyvox can’t see the text it pastes, so it said “Dictation copied” even when your words had arrived. The same could happen in Terminal and iTerm2 when a program showed the text differently, for example by folding a long paste into one line. When Glyvox can’t confirm a dictation in any of these four, it now shows no message, and History says “Pasted, unconfirmed”. What you had copied before returns to the clipboard, as it does with Warp and Ghostty. Nothing changes in the VS Code and Cursor editors, where Glyvox still checks that your words arrived. If Send in terminals that can’t confirm is on, Shift to send now presses Return in these terminals too. If the text isn’t in the terminal, copy it from History.",
        kind: "improved",
      },
      {
        title: "Setup tells you when you can try dictating",
        description:
          "The practice step asked you to use the shortcut even while the speech model was still downloading, when nothing could happen yet. It now says that you can try as soon as the model is ready, and about how long that takes once Glyvox can tell from the download. If something needs you first, such as a failed download, it points you to that step. When you can start, the shortcut instructions are back, and VoiceOver reads them out.",
        kind: "fixed",
      },
      {
        title: "Practice explains what to do if you let go too soon",
        description:
          "If you only tapped the shortcut while practicing, Glyvox showed nothing or suggested moving closer to the microphone. It now tells you to keep holding while you speak. If your shortcut is set to Toggle, it tells you to speak first and then press it again. If the speech model is still loading, it says so.",
        kind: "fixed",
      },
      {
        title: "Setup says where to find Glyvox afterwards",
        description:
          "The last step now says that Glyvox stays in the menu bar after you close the window. Open at login, in setup and in Settings, now explains what happens when it’s off: after each restart, you open Glyvox before your shortcut works. Your choice stays as it was.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.4-build.1509",
    },
  },
  {
    id: "0-38-3",
    version: "0.38.3",
    date: "2026-12-25",
    title: "Unsaved transcript changes stay when you leave",
    changes: [
      {
        title: "Unsaved transcript changes stay when you leave",
        description:
          "If another page opened while you were editing a transcript, for example from the menu bar or because a dictation couldn’t start, changes you hadn’t saved were gone. They are now there when you open that transcript again, and its card in Transcribe says Unsaved changes. Glyvox asks before it quits. If the same part was changed elsewhere meanwhile, the editor tells you before saving replaces it.",
        kind: "fixed",
      },
      {
        title: "Quit works while a window is open in Glyvox",
        description:
          "While the transcript editor, a model’s details or a similar window was open, Quit did nothing and didn’t say why. Logging out and installing an update were held up in the same way. Glyvox now quits, and asks first if something would be lost.",
        kind: "fixed",
      },
      {
        title: "The shortcut says what Glyvox is busy with",
        description:
          "If you pressed the shortcut while Transcribe was downloading a model, writing a summary or saving a recording, Glyvox told you to wait for a transcription or to stop a recording. It now names the work that is really running, also when you start a dictation from Apple Shortcuts.",
        kind: "fixed",
      },
      {
        title: "Remove History counts transcripts separately",
        description:
          "Before removing your History, Glyvox called everything in it a dictation, even if you only transcribe files. The confirmation now gives dictations and transcripts their own numbers, and counts every version of a transcript. When you remove audio files, it also says if the size includes interrupted recordings or files that Transcribe hasn’t finished.",
        kind: "fixed",
      },
      {
        title: "Two more browsers never send automatically",
        description:
          "0.38.2 didn’t recognize newer versions of LibreWolf and ungoogled-chromium as browsers. If you had added a rule for one of them, Send automatically could still press Return on a web page. It no longer does.",
        kind: "fixed",
      },
      {
        title: "glyvox commands say when a file may already have your text",
        description:
          "If a profile adds your dictations to a file and writing breaks off partway, glyvox dictate stop now says that the text may already be there. You or your AI agent can look at the file before adding anything again. In 0.38.2, open, cleanup request and record start could end with 6 because a transcript had unsaved changes. They now run again. Commands that would change that transcript still end with 6.",
        kind: "fixed",
      },
      {
        title: "glyvox status and doctor tell you more",
        description:
          "glyvox status now tells saving a recording, writing a summary and downloading a model apart. glyvox doctor says when the Glyvox skill in Claude Code or Codex comes from an older version. glyvox updates check answers right away while the update window is open. Before, it waited until you closed the window. If you write your own scripts, docs/cli.md on GitHub lists the new fields and values. If an AI agent uses Glyvox, choose Update Skill in Settings.",
        kind: "improved",
      },
      {
        title: "The menu bar shows when there’s a new version",
        description:
          "The update window could open behind your other apps, so a new version was easy to miss. Now the menu-bar icon gets a small dot, and the menu starts with Update to and the version number. Choose it to see what’s new and install it. If updates download automatically, the menu names the version that installs when you quit. Choose it if you don’t want to wait.",
        kind: "new",
      },
      {
        title: "A missed update check no longer waits a day",
        description:
          "If Glyvox was busy or offline when it looked for a new version, it waited another day to try again, and Settings showed that it had just checked. It now tries again soon after it is free and online. If you install an update during a dictation, recording or transcription, Glyvox now says what it is waiting for.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.3-build.1436",
    },
  },
  {
    id: "0-38-2",
    version: "0.38.2",
    date: "2026-12-25",
    title: "Automatic sending stays with AI apps",
    changes: [
      {
        title: "Send automatically works only in AI apps",
        description:
          "Send automatically is meant for AI apps, but it also pressed Return in any app Glyvox didn’t recognize as a browser, email or chat app, so a message could go out before you read it. It now sends only in AI apps Glyvox knows, code editors and terminals. To use it in another app, such as ChatGPT installed as a web app, add a rule for that app under Profile by app and choose the same profile there. Browsers and known email and chat apps never send automatically, even with a rule. In any other app, and in terminals that can’t confirm a paste, such as Warp, Glyvox pastes the text and tells you once that it wasn’t sent.",
        kind: "fixed",
      },
      {
        title: "You can stop Return until it is pressed",
        description:
          "After pasting, you can now keep Glyvox from sending right up to the moment it presses Return: with Esc, Cancel Dictation in Apple Shortcuts or glyvox dictate cancel. The pasted text stays. Before, only Esc worked, and not at the last moment. Once Return is pressed, it can’t be taken back. Stop Dictation and Cancel Dictation also return what they did. Start Dictation no longer reports success while an earlier recording is still ending, and it says when the speech model is still loading.",
        kind: "fixed",
      },
      {
        title: "The Edit shortcut no longer shares the app’s name",
        description:
          "Even with Read app context off, using the Edit shortcut also told your refinement provider the name and type of the app your text was in. It no longer does.",
        kind: "fixed",
      },
      {
        title: "The log no longer names your microphone",
        description:
          "The bug report form asks for Glyvox’s log. It showed the name of your microphone, the app you dictated into and where Claude Code is installed, which can include your own name. These are now hidden. Entries from earlier versions may still show them, so read a log before you share it.",
        kind: "fixed",
      },
      {
        title: "Fewer connections and clearer settings",
        description:
          "Opening Cloud in Models connected to OpenRouter even if you didn’t use it. Glyvox now connects only when you choose OpenRouter or already use it. When Glyvox runs Claude Code to refine your words, it turns off Claude Code’s usage statistics and error reports. Settings now says more clearly what Read app context sends, and that live text from an online model sends your audio while you speak, even if you then cancel.",
        kind: "fixed",
      },
      {
        title: "Files and scripts report what really happened",
        description:
          "If another program keeps a file busy, Glyvox now stops waiting after 10 seconds and keeps your text in History. Before, it could wait without end, and quitting then could lose the text. A script that has finished is no longer reported as failed because of something it left running. {app} in a file path is now the name of the app in front when you start recording, not Unknown App.",
        kind: "fixed",
      },
      {
        title: "Messages no longer point to something that isn’t there",
        description:
          "Glyvox could ask you to recover a recording that never started, or to copy text from History that hadn’t been saved there. When you quit, it now says what happens to a file you are adding or a summary in progress. If your profiles or vocabulary can’t be read, Reload reads the file again. The Retry Saving button shown there before did nothing.",
        kind: "fixed",
      },
      {
        title: "glyvox commands say what is already done",
        description:
          "When a command is interrupted or stops partway, its error now says what is already done, such as which transcription is still in Glyvox. You or your AI agent can collect the result instead of transcribing again. Commands also leave a transcript alone while it is open in Glyvox with changes you haven’t saved. Some results and exit codes changed: for example, collecting a result that is no longer there now ends with 7, not 0. If you write your own scripts, docs/cli.md on GitHub lists the exit codes that changed. If an AI agent uses Glyvox, choose Update Skill in Settings.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.2-build.1410",
    },
  },
  {
    id: "0-38-1",
    version: "0.38.1",
    date: "2026-12-25",
    title: "Finished transcripts stay finished",
    changes: [
      {
        title: "Finished transcripts stay finished",
        description:
          "If Glyvox couldn’t delete the copy of the audio at Soniox, a transcript that already had all its words could be marked as failed. It now stays finished, and Glyvox deletes the copy later. Transcripts marked by mistake are corrected when you open Glyvox.",
        kind: "fixed",
      },
      {
        title: "Delete confirmations match what is kept",
        description:
          "When you delete a transcript, a recording or a dictation, the confirmation mentions a related recording or transcript only when there is one. Before, it could say that something stays when nothing did.",
        kind: "fixed",
      },
      {
        title: "Home and History show a dictation saved late",
        description:
          "If saving a dictation failed and a later try worked, Home and an open History page could leave it out. Both now update right away. Home also updates when you delete a dictation with the glyvox command.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.1-build.1372",
    },
  },
  {
    id: "0-38-0",
    version: "0.38.0",
    date: "2026-12-24",
    title: "New online speech models you can choose now",
    changes: [
      {
        title: "Five new online speech models",
        description:
          "Models now offers Soniox v6, AssemblyAI-STT-3.7, Scribe v3 from ElevenLabs, Gemini Transcribe 1 and Voxtral Mini Transcribe 3 (Preview) from Mistral. Each works with the speech key you already saved for that provider. In Transcribe, With timestamps lets you choose Soniox v6 or v5. Glyvox keeps your current model until you choose another.",
        kind: "new",
      },
      {
        title: "Keep your Vocabulary out of AssemblyAI-STT-3.7",
        description:
          "AssemblyAI charges $0.21 per hour of audio for this model, or $0.26 when Glyvox sends your Vocabulary. To send none, turn off Vocabulary in speech recognition in Settings. That switch doesn’t change what other online models receive.",
        kind: "new",
      },
      {
        title: "Reminders say which model comes next",
        description:
          "Soniox replaces v5 on February 1, 2027, and AssemblyAI plans to replace Universal-3.5 Pro on March 1, 2027. Models now says that you can choose the new model already or do nothing. GPT-4o Transcribe, GPT-4o Mini Transcribe and Voxtral Mini Transcribe will stop working. If you use one of them with an OpenAI or Mistral key, the reminder now names the provider’s replacement. AssemblyAI no longer lists Universal-3.6 Pro (Preview), so Glyvox shows it only if you already use it.",
        kind: "improved",
      },
      {
        title: "Model lists open at the model you use",
        description:
          "If your speech model is far down a long list in Models, the list now opens there instead of at the top. A model’s details explain its price per hour of audio, as the list does, and its retirement date is easier to find.",
        kind: "improved",
      },
      {
        title: "Home shows what is still missing",
        description:
          "Home now invites you to dictate only once everything it needs is ready. Until then, its buttons say where they lead: Open Models, Get Model or Add API Key.",
        kind: "improved",
      },
      {
        title: "Easier to read",
        description:
          "The percentages under Dictation timing on Home stand out more, and Home’s numbers have more room at the larger text sizes. When Review before pasting finds more than four places to check, it shows which one you are at, such as 3 of 12. In dark Neumorphism, switches that are off are much easier to see.",
        kind: "improved",
      },
      {
        title: "History opens again without losing your words",
        description:
          "If Glyvox couldn’t open History, for example because the disk was full, a message asked you to restart. That would have lost the dictations still waiting to be saved. There is now one message, and Retry Saving opens History and saves them. Recording, importing and summaries then work without a restart, and deleting a transcript also deletes any audio of it still at Soniox.",
        kind: "fixed",
      },
      {
        title: "Setup and practice keep your choices",
        description:
          "Setup and practice no longer change your refinement, output or speech model choices, and when several speech models download, the one you chose last is used.",
        kind: "fixed",
      },
      {
        title: "Reset checks that everything is gone",
        description:
          "Reset now checks that your settings, keys and files are really gone, and offers Retry when macOS could not remove them.",
        kind: "fixed",
      },
      {
        title: "Settings match what Glyvox does",
        description:
          "Claude Code and Codex always have at least 60 seconds to refine, but Timeout could show less. It now shows the time in use. Data & reset now says that removing your history and audio files deletes your dictations too. Transcribe no longer says that recordings stay on this Mac, because an online model receives the audio you upload.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.38.0-build.1355",
    },
  },
  {
    id: "0-37-7",
    version: "0.37.7",
    date: "2026-12-24",
    title: "A reminder before your refinement model is retired",
    changes: [
      {
        title: "Know before a refinement model is retired",
        description:
          "OpenAI retires GPT-4o, GPT-4o Mini, GPT-4.1 and GPT-4.1 Mini on January 14, 2027, and other models later. If Glyvox refines with one of them, Home now names the day, and Models shows it below the model. Glyvox doesn’t switch models for you. After that day, your words are pasted without refinement until you choose another model, and the message says the model may have been retired.",
        kind: "new",
      },
      {
        title: "No recording starts while you’re away",
        description:
          "While your Mac is locked, asleep or shows another user, no shortcut or command starts a dictation, and an AI agent can’t start a recording. A recording in Transcribe still continues behind the lock screen, but switching to another user now stops it and saves what was recorded.",
        kind: "fixed",
      },
      {
        title: "Deepgram’s multilingual Nova-3 accepts Chinese",
        description:
          "Nova-3 · Multilingual recognizes 54 languages, including Mandarin and Cantonese, but Glyvox knew only ten and refused Chinese. You can now use all of them. Nova-3 · Single language also offers 100 languages instead of 60.",
        kind: "fixed",
      },
      {
        title: "Up-to-date prices for online speech models",
        description:
          "The prices in Models were checked again with every provider on December 24, 2026. ElevenLabs costs $0.20 an hour, not $0.22. The models from Speechmatics, xAI and Gemini, and most from OpenRouter, now show an hourly price instead of See pricing. Pricing and performance also gives the day each model was checked.",
        kind: "fixed",
      },
      {
        title: "Thinking effort and Fast mode match the model",
        description:
          "For some newer refinement models, Glyvox offered a thinking effort or a Fast mode switch that the provider doesn’t accept, or left out a level that it does. Both now follow the providers’ own lists. Your saved choice stays, and Glyvox sends the closest level the model accepts.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.37.7-build.1315",
    },
  },
  {
    id: "0-37-6",
    version: "0.37.6",
    date: "2026-12-24",
    title: "Recordings keep their microphone and your words",
    changes: [
      {
        title: "Locking your Mac ends a dictation",
        description:
          "A dictation used to go on behind the lock screen. It now stops when you lock your Mac. What you said is still transcribed, then copied and saved in History, and never sent for you. While the Mac is locked, asleep or showing another user, Apple Shortcuts and the glyvox command can’t start a dictation, and they say why. An idle screen no longer turns off while you dictate. Recordings in Transcribe continue while the Mac is locked.",
        kind: "improved",
      },
      {
        title: "A recording stays with its microphone",
        description:
          "With System Default, if your microphone stopped sending audio after macOS had switched to another one, the recording went on with the other microphone without telling you. Glyvox now reopens only the microphone it started with. If that one is gone, it says so and keeps what you said for a retry.",
        kind: "fixed",
      },
      {
        title: "Microphones that lower their quality keep recording",
        description:
          "Some USB microphones switch to a lower sound quality during a recording. Glyvox could take such a microphone for a silent one, restart it again and again, and then say that no audio arrived. It now gives the microphone the time it needs.",
        kind: "fixed",
      },
      {
        title:
          "A microphone that disconnects as you finish no longer costs your words",
        description:
          "If the microphone disconnected just after you let go of the shortcut, while Glyvox was still finding where to put your text, what you had said was gone. It is now transcribed as usual.",
        kind: "fixed",
      },
      {
        title: "Your voice and the app’s audio stay in step",
        description:
          "When Transcribe records your microphone together with an app, small timing differences could add up until the two no longer matched. Glyvox now corrects them while it records.",
        kind: "fixed",
      },
      {
        title: "Online speech models show an explanation, not a link",
        description:
          "For seven online speech models, including those from AssemblyAI, Gemini and Mistral, Pricing and performance in Models showed a web address where the explanation belongs. It now says what to know before you choose one, such as how audio you upload is deleted.",
        kind: "fixed",
      },
      {
        title: "Descriptions match what Glyvox does",
        description:
          "A few descriptions in Settings and Models were not quite right. They now say that only some online services always receive your Vocabulary, that a model also leaves memory when your Mac runs low, and that you can stop an interrupted cleanup.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.37.6-build.1293",
    },
  },
  {
    id: "0-37-5",
    version: "0.37.5",
    date: "2026-12-24",
    title: "What you typed, quitting and shortcuts are more dependable",
    changes: [
      {
        title: "Unsaved text stays when you leave the page",
        description:
          "If you left Profiles or Vocabulary while typing, or closed the window, what you had not saved was gone. It is now there when you come back, and Glyvox asks before it quits. A profile name that is already taken stays in its field with the reason.",
        kind: "fixed",
      },
      {
        title: "Quitting says what would be lost",
        description:
          "The question before quitting named every kind of work at once. It now lists only what is unfinished, starting with what would be lost, and says whether the dictation in progress will be saved in History. If something else would be lost by the time you answer, it asks again.",
        kind: "improved",
      },
      {
        title: "Quitting ends a script that is still running",
        description:
          "If you send dictations to a script, one that was still running went on after Glyvox had quit, and its text could be missing from History. Glyvox now waits up to five seconds, ends the script and saves the text.",
        kind: "fixed",
      },
      {
        title: "Recording ends when you leave the Mac",
        description:
          "If the Mac went to sleep or switched to another user, a recording could go on. Every dictation now stops there, and what you said is still transcribed. While the screen is locked, the text is copied instead of pasted. A held shortcut also ends its recording when you change the shortcut or move into a password field.",
        kind: "fixed",
      },
      {
        title: "Shortcuts that share keys work side by side",
        description:
          "Shortcuts such as ⌃⌥ and ⌃⌥E could stop each other or start twice. Each press now runs one action, and letting go of a larger key combination no longer starts a dictation. Settings also says when one shortcut keeps another from starting.",
        kind: "fixed",
      },
      {
        title: "Vocabulary keeps one entry for each word",
        description:
          "The same word could be added twice, and Undo could bring back more than you had just removed. A word you already have now stays in its field with the reason, and Undo restores only the last removal.",
        kind: "fixed",
      },
      {
        title: "A refinement provider chosen during practice stays",
        description:
          "If you chose another refinement provider from the menu bar during practice, Glyvox went back to the earlier one afterwards. It now keeps your choice.",
        kind: "fixed",
      },
      {
        title: "Removing data no longer locks Glyvox",
        description:
          "If a cleanup could not start, for example on a full disk, or the History database was damaged, Glyvox could stay locked even after you opened it again. It now says what was deleted and what is left, and you can retry or stop the cleanup. Reset App also works with a damaged database.",
        kind: "fixed",
      },
      {
        title: "Commands and open editors no longer overwrite each other",
        description:
          "Saving a prompt or language note could replace what the glyvox command had changed meanwhile. Glyvox now tells you first and saves only what you edited.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.37.5-build.1267",
    },
  },
  {
    id: "0-37-4",
    version: "0.37.4",
    date: "2026-12-24",
    title: "Quitting, online services and model changes are more dependable",
    changes: [
      {
        title: "Quitting keeps words that are already text",
        description:
          "If you quit while Glyvox was refining or pasting a dictation, its text could be missing from History. Glyvox now saves it before it closes, and no new recording can start once you have confirmed.",
        kind: "fixed",
      },
      {
        title: "Dictation with an online service arrives sooner",
        description:
          "With Soniox, AssemblyAI, Speechmatics or Gemini, Glyvox waited for the provider to delete your recording before it pasted the text. It now pastes the text at once and deletes the recording in the background. If that fails, for example without a connection, Glyvox tries again later, even after you reopen it.",
        kind: "improved",
      },
      {
        title: "Switching speech models no longer gets stuck",
        description:
          "If you switched to another model and straight back, the first one could fail until you reopened Glyvox. It now loads as expected. A model that finishes downloading while you dictate loads afterwards, and asking for an installed model again no longer makes it look missing.",
        kind: "fixed",
      },
      {
        title: "Deleting a model frees its memory",
        description:
          "A model you deleted stayed in memory until Glyvox unloaded it later. It now goes at once. Deleting the last Whisper model also removes a shared file that nothing else uses.",
        kind: "fixed",
      },
      {
        title: "Transcribe keeps recordings and transcripts it still needs",
        description:
          "When a Mac ran out of space or Glyvox closed unexpectedly, a transcription started with the glyvox command could be lost or appear twice. Each result is now kept once. If a recording stops because the disk is full, Glyvox says correctly that it was saved.",
        kind: "fixed",
      },
      {
        title: "Speakers without a name follow your language",
        description:
          "In Transcribe, a speaker you had not named was always “Speaker 1” in English. The name now follows the language of the app, also in what you copy and export.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.37.4-build.1242",
    },
  },
  {
    id: "0-37-3",
    version: "0.37.3",
    date: "2026-12-24",
    title: "Saved recordings and transcripts are better protected",
    changes: [
      {
        title:
          "Pressing the shortcut again right away no longer loses your words",
        description:
          "If you let go of the shortcut while Glyvox was still finding where to put your text, then pressed and let go once more, your words disappeared without a message. Glyvox now keeps them and delivers them as usual. Esc still cancels.",
        kind: "fixed",
      },
      {
        title: "Failures are explained even when you keep dictating",
        description:
          "If a script or Add to File failed and you had already started the next dictation, you never saw why. Glyvox now tells you after the newer dictation and gives the time of the one that failed. If your microphone falls silent right after you start, Glyvox tells you that too.",
        kind: "fixed",
      },
      {
        title: "Losing your settings no longer deletes recordings",
        description:
          "If Glyvox’s settings were lost or damaged while your data was still there, Keep recordings went back to Off, and the next launch deleted your saved dictation recordings. Glyvox now deletes them only after you have chosen Off or a time limit yourself.",
        kind: "fixed",
      },
      {
        title:
          "Recordings stay when their folder or History is moved or restored",
        description:
          "If the Recordings folder was missing when Glyvox opened, its recordings were unlinked from History and later deleted. If you restored an older backup of History, newer recordings were deleted at the next launch. Glyvox now keeps them. Put the folder back and its recordings play again. Recordings that the older History doesn’t know stay on your Mac but aren’t listed.",
        kind: "fixed",
      },
      {
        title: "One unreadable transcript no longer hides the others",
        description:
          "If one transcript was damaged or came from a newer version of Glyvox, Transcribe couldn’t show any of them, and Remove History failed. The others now appear as usual, and Transcribe tells you how many couldn’t be read. Those stay saved until you delete them.",
        kind: "fixed",
      },
      {
        title: "Long recordings leave room to be saved",
        description:
          "Saving a Transcribe recording takes extra disk space. On a nearly full Mac, a long recording could use up the space it needed, and couldn’t be saved until you made room. It now stops while there is still enough, and tells you why.",
        kind: "fixed",
      },
      {
        title: "Empty recordings no longer stay in Transcribe",
        description:
          "If a recording was cut off before any sound arrived, it stayed in Transcribe, and Recover Recording only showed an error. Glyvox now tells you that nothing was recorded and removes it.",
        kind: "fixed",
      },
      {
        title:
          "Profiles and vocabulary aren’t replaced when they can’t be opened",
        description:
          "If Glyvox couldn’t open your profiles or vocabulary, it set the file aside and started over without them, even if nothing was wrong with it. It now leaves the file where it is and doesn’t save over it. Changes that a newer version of Glyvox made to them are kept too.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.37.3-build.1216",
    },
  },
  {
    id: "0-37-2",
    version: "0.37.2",
    date: "2026-12-24",
    title: "Errors that tell you what to do next",
    changes: [
      {
        title: "Errors say what happened and what to do",
        description:
          "Some errors showed only a code or a technical message in English. They now say what went wrong, whether your text or recording is safe, and what to do next. The technical details come last, in parentheses. When refinement fails and your original words are pasted, you also see why, such as a rejected key or a used-up quota.",
        kind: "improved",
      },
      {
        title: "Long dictations join more cleanly",
        description:
          "Speech models on this Mac transcribe a long dictation in parts. A cut could fall inside a word and lose it, and live text could leave an extra full stop or space where two parts met. Glyvox now cuts in quieter places and joins the parts the same way everywhere. A word can still be lost at a cut, but less often.",
        kind: "fixed",
      },
      {
        title: "Settings rests when you switch to another app",
        description:
          "If you left Settings open at the recording window or text animation previews, they kept moving behind other apps and used your processor. They now stop until you come back. The recording window also does less work while you dictate, and looks the same.",
        kind: "fixed",
      },
      {
        title: "Nothing is cut off at larger text sizes",
        description:
          "With a larger text size, some titles, hints and details were cut off or broken over several lines. Menus now take only the space they need, and long text wraps.",
        kind: "fixed",
      },
      {
        title: "Prices and percentages follow your region",
        description:
          "Prices, percentages and decimals were always written the American way. They now use your Mac’s region, such as 0,27 US$ in Spain. The recording window’s timer does too.",
        kind: "fixed",
      },
      {
        title: "Recording Details says when the microphone was silent",
        description:
          "If your microphone sent only silence for a whole Transcribe recording, nothing told you that your voice was missing. Recording Details now says so.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.37.2-build.1174",
    },
  },
  {
    id: "0-37-1",
    version: "0.37.1",
    date: "2026-12-24",
    title: "Clearer about what wasn’t recorded or saved",
    changes: [
      {
        title: "A recording that stops by itself now tells you",
        description:
          "If a Transcribe recording stopped because of an error, no audio, sleep or the two-hour limit, only the Transcribe page said so. The recording window now tells you why it stopped and where the audio is, and the menu shows Recording Stopped until you look. If an app you chose to record sent only silence, Recording Details now says that no app audio was received.",
        kind: "fixed",
      },
      {
        title: "Problems are shown even with the recording window off",
        description:
          "With Recording window set to None, nothing told you when dictation failed or your text couldn’t be pasted. Those messages now appear for five seconds. Recordings and ordinary results stay hidden.",
        kind: "fixed",
      },
      {
        title: "A notice when the microphone cuts out",
        description:
          "If your microphone went silent for a moment and came back, the words you said then were missing without a warning. Glyvox now tells you when it lost a second or more. It still pastes the text, but doesn’t send it automatically or replace selected text with it.",
        kind: "fixed",
      },
      {
        title: "A warning when History can’t be saved",
        description:
          "If a dictation couldn’t be saved in History, only the Home and History pages said so. The recording window now tells you too, so you can copy your text before you quit Glyvox.",
        kind: "fixed",
      },
      {
        title: "Retrying a recording after Remove History keeps its text",
        description:
          "If you removed your history and then retried a recording that was still waiting, both its text and its audio could be lost. The text is now saved in History, and the audio is kept until then.",
        kind: "fixed",
      },
      {
        title: "Words you really repeat are kept",
        description:
          "If you said the same word or phrase many times in a row, some models on this Mac kept it only once. Glyvox now listens to that part again and keeps the repeats it hears. That part takes longer to transcribe, and long repeats a model makes up can still appear.",
        kind: "fixed",
      },
      {
        title: "Time saved is more accurate for Chinese and Japanese",
        description:
          "Home counted Chinese and Japanese characters as if each were a word, so the time saved was too high. It now uses a typing speed for each language: 60 Chinese characters, 90 Japanese characters or 40 words a minute. Your number may go down, but none of your dictations are gone. After the update, it may be blank for a moment while Glyvox counts older dictations.",
        kind: "fixed",
      },
      {
        title: "Claude Code and Codex leave nothing running",
        description:
          "After refining text, programs that Claude Code or Codex had started could keep running in the background. Glyvox now stops them too. Those you opened yourself are not affected.",
        kind: "fixed",
      },
      {
        title: "Clearer Simplified Chinese",
        description:
          "The Simplified Chinese text in Glyvox and on this website is easier to understand and uses the terms people in mainland China expect.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.37.1-build.1147",
    },
  },
  {
    id: "0-37-0",
    version: "0.37.0",
    date: "2026-12-23",
    title: "Open Glyvox when you log in",
    changes: [
      {
        title: "Open Glyvox when you log in",
        description:
          "Glyvox can now open by itself when you log in to your Mac. It waits in the menu bar for your shortcut, without opening a window or loading a speech model until you dictate. Turn on Open at login in Settings, under Behavior, or in the last step of guided setup. It is off until you do.",
        kind: "new",
      },
      {
        title: "The menu bar icon shows when dictation can’t work",
        description:
          "If a permission, speech model or key is missing, or your shortcut can’t work, the microphone in the menu bar now carries a small exclamation mark. The first line of the menu says what is wrong and takes you to the place where you can fix it. The mark disappears as soon as dictation works again.",
        kind: "new",
      },
      {
        title: "Transcribe shows progress and the time left",
        description:
          "With models on this Mac, Text only showed no progress at all for files shorter than 10 minutes, and moved only every 10 minutes of audio for longer ones. The bar now moves steadily for a file of any length and, once Glyvox knows the speed, shows about how long is left. If refinement or speaker labels still follow, only the progress is shown. Resume continues from the last part that was saved.",
        kind: "improved",
      },
      {
        title: "Transcribe a recording with one click",
        description:
          "Transcribe on a recording now starts right away and gives you plain text, with the speech model you dictate with. Glyvox asks first only when the audio would leave your Mac, the model isn’t ready, or you chose With timestamps last time. For other choices, open Transcription Options in the recording’s menu. Finished recordings have a Copy button, so you no longer have to open the transcript.",
        kind: "improved",
      },
      {
        title: "Change the language while a model downloads",
        description:
          "If you changed the speech language during a download, Glyvox didn’t switch to the new model and didn’t say why. It now switches if the model supports the new language. If it doesn’t, Models explains why and what to do.",
        kind: "improved",
      },
      {
        title: "Choose your own online speech model",
        description:
          "Glyvox no longer picks a model for you when you start using an online speech service that offers several, or your own server. Choose one in Models or during setup. If you already use one, nothing changes.",
        kind: "improved",
      },
      {
        title: "Soniox and AssemblyAI models that switch automatically",
        description:
          "Soniox will replace Soniox v5 with v6 on February 1, 2027, and AssemblyAI plans to replace Universal-3.5 Pro with AssemblyAI-STT-3.7 on March 1, 2027. Models now shows these dates. You don’t need to do anything: dictation should keep working. Earlier versions of Glyvox will report AssemblyAI’s change as an error, so update before then if you use it. If you use Voxtral Mini Transcribe through OpenRouter, Glyvox now warns you that it may stop working on April 30, 2027.",
        kind: "improved",
      },
      {
        title: "Shorter, more consistent messages",
        description:
          "The same situation is now described in the same words, and messages say what you can do next. Glyvox also calls the permission it needs for pasting by what it does, inserting text, because newer versions of macOS moved it to another page in System Settings.",
        kind: "improved",
      },
      {
        title: "Better Japanese and Spanish",
        description:
          "The Japanese and Spanish text in Glyvox and on this website is more accurate and reads more naturally. In Japanese, statistics now say characters, which is what Glyvox counts, not words.",
        kind: "improved",
      },
      {
        title: "An unfinished instruction no longer replaces your text",
        description:
          "If you were editing selected text by voice and the recording stopped at its limit, Glyvox could replace the selection based on half an instruction. It now leaves your text as it is, copies the result and tells you why.",
        kind: "fixed",
      },
      {
        title: "A notice when reviewed text wasn’t pasted",
        description:
          "With Review before pasting on, nothing told you when you chose Paste but the text field had changed in the meantime. The recording window now comes back and tells you where your text is.",
        kind: "fixed",
      },
      {
        title: "Quitting Glyvox also stops Claude Code and Codex",
        description:
          "If you quit Glyvox while it was testing refinement or waiting for an answer, Claude Code or Codex could keep running in the background. Glyvox now stops the ones it started. Those you opened yourself are not affected.",
        kind: "fixed",
      },
      {
        title: "Your saved online speech model stays yours",
        description:
          "If Glyvox no longer listed the online model you had saved, it used another one without telling you. It now keeps the model you choose, and Models tells you if it isn’t in the list. If Glyvox had already replaced yours, it keeps using the replacement; you can change it in Models.",
        kind: "fixed",
      },
      {
        title:
          "Brief connection problems no longer end an online transcription",
        description:
          "While AssemblyAI, Gemini, Speechmatics or Soniox worked on a recording, one refused status check or a short connection loss made the whole transcription fail. Glyvox now waits and checks again.",
        kind: "fixed",
      },
      {
        title: "No more “<unk>” in your text",
        description:
          "Some models on this Mac could write “<unk>” for a sound they didn’t recognize. Glyvox now removes it.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.37.0-build.1121",
    },
  },
  {
    id: "0-36-0",
    version: "0.36.0",
    date: "2026-12-23",
    title: "Claude Code and Codex in guided setup",
    changes: [
      {
        title: "Choose Claude Code or Codex in guided setup",
        description:
          "If Claude Code or Codex is installed and you are signed in, the last step of guided setup can now use it to tidy your words with your Claude or ChatGPT subscription. Setup tells you where your words go, sends a sample, and turns refinement on only if that works. If it doesn’t, Glyvox tells you why when it can, for example that you need to sign in, have reached your usage limit or are offline. Where Apple Intelligence is available, it is still suggested first. While refinement is off, Open Models on Home takes you straight to its settings.",
        kind: "new",
      },
      {
        title: "A countdown before a recording stops",
        description:
          "When a dictation nears its recording limit, the recording window counts down the last 30 seconds. The limit is 10 minutes unless you set a shorter one in Settings. It can also be shorter while recordings on Home are waiting to be retried. If the recording stops there, Glyvox pastes what you said until then and tells you why it stopped, so you know the rest wasn’t recorded. It doesn’t send the message for you in that case. With a limit under two minutes the countdown is shorter, and under 20 seconds there is none.",
        kind: "new",
      },
      {
        title: "Another model when a download can’t be reached",
        description:
          "Most speech models that run on your Mac have a single download source, and some networks can’t reach it. When that happens, guided setup and Models now offer SenseVoice, which can also be downloaded from another source. It recognizes Chinese, Cantonese, English, Japanese and Korean, so the button appears only if you dictate in one of these languages. Nothing changes until you press it.",
        kind: "new",
      },
      {
        title: "A notice before a cloud speech model is retired",
        description:
          "OpenAI plans to retire GPT-4o Transcribe and GPT-4o Mini Transcribe on February 26, 2027, and Mistral plans to retire Voxtral Mini Transcribe on April 30, 2027. On OpenRouter, both GPT-4o models and Whisper 1 may stop working too. Models now shows these dates, and Home reminds you if dictation or one of your profiles uses such a model. Glyvox never changes your model by itself, so choose another one before then.",
        kind: "new",
      },
      {
        title: "No long wait for refinement when you are offline",
        description:
          "Without a connection, Claude Code could keep you waiting for about a minute before your words appeared, and Codex for more than ten seconds. Glyvox now notices, pastes your words without refinement right away and tells you that you are offline. If you used the Edit shortcut, the selected text stays as it was.",
        kind: "improved",
      },
      {
        title: "Clearer errors from Claude Code and Codex",
        description:
          "When Claude Code or Codex fails, Glyvox now shows the tool’s own message instead of a code such as “HTTP 1”, which said nothing about the cause.",
        kind: "improved",
      },
      {
        title: "Cancelling during refinement keeps your words",
        description:
          "If you cancelled a dictation while it was being refined, the words already recognized were lost. They now stay in History, marked as cancelled, and nothing is pasted or copied. Cancelling earlier, while you speak or while speech is being transcribed, still discards the dictation.",
        kind: "fixed",
      },
      {
        title: "Transcribe finishes a file even if a part can’t be recognized",
        description:
          "If a model on this Mac couldn’t finish one part of a file, the whole transcription stopped there, and Resume stopped at the same place again. Transcribe now marks that part with its time and finishes the rest. The transcript and copied text show where words are missing, exported SRT subtitles leave that part empty, and summaries say that they may be incomplete. To finish a file that got stuck before, choose Resume.",
        kind: "fixed",
      },
      {
        title: "Models on this Mac no longer drop words without a notice",
        description:
          "Many local models can write only so much text for each stretch of audio. With very dense speech, or when a model got stuck repeating a phrase, the words after that point could be missing. Since 0.35.1, some models transcribe such a stretch again in shorter pieces. Now Qwen3-ASR, Whisper and the other local models with this limit do so too. If a model still can’t finish a dictation, Glyvox tells you and keeps the recording.",
        kind: "fixed",
      },
      {
        title: "GPT-4o Transcribe no longer cuts off long recordings",
        description:
          "OpenAI’s GPT-4o Transcribe and GPT-4o Mini Transcribe can write only so much text per request, so the end of a long dictation or file could be missing without a notice. Glyvox now sends recordings over four minutes in parts, split at quiet points, and joins the text in order. This also applies to these models on OpenRouter. If the text still comes back incomplete, Glyvox tells you and keeps the recording.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.36.0-build.1044",
    },
  },
  {
    id: "0-35-2",
    version: "0.35.2",
    date: "2026-12-23",
    title: "You choose the refinement model",
    changes: [
      {
        title: "You choose the refinement model",
        description:
          "Glyvox used to fill in a model for every refinement provider. It hasn’t compared them and doesn’t recommend one over another, so the first time you use a provider, you now choose from the models it offers. Claude Code and Codex can also use their own default. The provider and model you already use stay as they are, and Glyvox remembers your model for each provider.",
        kind: "improved",
      },
      {
        title: "Refinement starts off on a new Mac",
        description:
          "On a new installation, Glyvox inserts your words as the speech model wrote them until you choose a refinement provider in Models. Guided setup still offers Apple Intelligence where your Mac supports it.",
        kind: "improved",
      },
      {
        title: "Glyvox says when a model isn’t available",
        description:
          "If a provider doesn’t offer your model, for example because it was retired, Glyvox names the model and asks you to choose another one. Your dictation is still inserted without refinement. Models also shows when your model is missing from the provider’s list.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.35.2-build.975",
    },
  },
  {
    id: "0-35-1",
    version: "0.35.1",
    date: "2026-12-23",
    title: "Model downloads continue where they stopped",
    changes: [
      {
        title: "Downloads continue where they stopped",
        description:
          "If you cancel a model download, lose the connection or quit Glyvox, downloading that model again continues instead of starting over. Short interruptions are retried automatically, and a running download shows about how long is left. If a download makes no progress for seven days, Glyvox deletes the unfinished part the next time it opens.",
        kind: "improved",
      },
      {
        title: "Failed downloads say why",
        description:
          "Glyvox tells you when you are offline, when the disk is too full or when your network can’t reach the download. It offers Retry if trying again can help, and otherwise asks you to choose another model. Disk space is checked before a download starts. In guided setup, a failed download no longer disappears without a word while you are on another step.",
        kind: "improved",
      },
      {
        title: "Delete an unfinished download",
        description:
          "In Models, a paused or failed download now has a trash button that deletes the part you have and frees the space. The next download then starts from the beginning.",
        kind: "new",
      },
      {
        title: "A failed edit no longer replaces your text",
        description:
          "If refinement failed after you used the Edit shortcut, Glyvox pasted your spoken instruction over the selected text. Now that text stays as it was, the recording window says why, and History keeps your instruction. With Read app context on, if refinement fails when you dictate over selected text, Glyvox copies what you said instead of pasting over it.",
        kind: "fixed",
      },
      {
        title: "Editing a long selection no longer loses the rest",
        description:
          "Glyvox can edit up to 4,000 characters at a time. If you selected more, everything after that disappeared, even when the edit worked. The Edit shortcut now tells you the limit before it starts recording. If you dictate over a longer selection with Read app context and refinement both on, Glyvox copies the result instead of pasting it.",
        kind: "fixed",
      },
      {
        title: "Dictation no longer replaces text selected somewhere else",
        description:
          "If you start dictating before clicking in a text field, Glyvox looks for one again just before it pastes. If text was selected in that field, it was replaced. Glyvox now copies your dictation instead and leaves that text alone.",
        kind: "fixed",
      },
      {
        title: "Recordings without recognized words are no longer lost",
        description:
          "When the speech model found no words, Glyvox stopped without a message and the recording was gone. Now a recording of three seconds or more is kept on Home, where you can retry or discard it. If it holds no sound at all, Glyvox asks you to check the microphone instead. If a retry finds no words either, the recording stays.",
        kind: "fixed",
      },
      {
        title: "Repeating a phrase is less likely to fail a dictation",
        description:
          "Some local models, such as Cohere Transcribe 2 Nano, could get stuck when you repeated the same phrase for several seconds. The whole dictation then failed with a technical message, and retrying gave the same result. Glyvox now transcribes that part again in shorter pieces, and may keep the repeated phrase only once. If the model still can’t finish, your recording is kept and you are asked to choose another model.",
        kind: "fixed",
      },
      {
        title: "Setup no longer replaces the main window after an update",
        description:
          "If you already dictate with Glyvox and macOS 27.3 lets it control only some apps, Glyvox now opens its usual window instead of guided setup. Home explains what is limited and helps you change it.",
        kind: "fixed",
      },
      {
        title: "Clearer messages",
        description:
          "Several messages now tell you what to do. When a recording can’t be read, Glyvox warns that Remove Audio Files also deletes all your saved audio. When a recording in Transcribe stops early, it says that what was recorded is saved. When the Edit shortcut finds no selected text, it adds that Glyvox may not have access to that app.",
        kind: "improved",
      },
      {
        title: "Sharper logo in the installer",
        description:
          "The Glyvox logo in the installer window is no longer blurry.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.35.1-build.972",
    },
  },
  {
    id: "0-35-0",
    version: "0.35.0",
    date: "2026-12-23",
    title: "Clearer setup on macOS 27.3, and a flat look",
    changes: [
      {
        title: "Clearer setup on macOS 27.3",
        description:
          "macOS 27.3 can let Glyvox control only some apps. Setup could show that as done, although the default shortcut then does nothing and pasting works only in those apps. Setup now tells you which button to click. It also says beforehand that macOS will show a strong warning and ask for your Mac password. If only some apps are allowed, Glyvox tells you and shows how to change it. If Glyvox only copied your words without trying to paste them, the recording window now tells you to press ⌘V.",
        kind: "improved",
      },
      {
        title: "Flat is now the default style",
        description:
          "Glyvox opens in Flat: plain surfaces with fine edges instead of raised ones with shadows. If you have chosen a style yourself, nothing changes. If you never have, Glyvox looks different after this update. To go back, choose Neumorphism in Settings > Appearance > Interface style.",
        kind: "improved",
      },
      {
        title: "Clearer edges and matching buttons in Flat",
        description:
          "In Flat, the microphone picker and the Review before pasting window stand out from what is behind them, the prompt and permission windows use the same buttons as the rest of the app, and a switch that is on no longer shows a leftover outline.",
        kind: "improved",
      },
      {
        title: "Stronger outlines with Increase Contrast",
        description:
          "When Increase Contrast is on in macOS, Flat now draws a clear outline around the selected page, the waveform on Home and the Review before pasting window.",
        kind: "improved",
      },
      {
        title: "Interface text that reads more naturally",
        description:
          "The Spanish, Japanese, Simplified Chinese and Traditional Chinese interfaces have been reworded, and a few buttons and settings have new names. In Spanish, the button that frees a model from memory no longer reads like a download.",
        kind: "improved",
      },
      {
        title: "Parakeet TDT v3 (ONNX) downloads again",
        description:
          "This model’s file was replaced at its source in mid-December, so every new download failed the final check. Glyvox now downloads speech models from fixed versions, so a replaced file can’t break them. If you already have Parakeet, it keeps working. And if Hugging Face can’t be reached, SenseVoice, FireRedASR2 and Haas-ja download from GitHub instead.",
        kind: "fixed",
      },
      {
        title: "API key rows are no longer cut off",
        description:
          "“Get a Key” and messages about a saved key now sit below the field. Beside it, they could leave too little room for a long provider name.",
        kind: "fixed",
      },
      {
        title: "Download progress in your language",
        description:
          "In Spanish, Japanese, Simplified Chinese and Traditional Chinese, a model download no longer switches to English while it connects, verifies and unpacks.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.35.0-build.930",
    },
  },
  {
    id: "0-34-0",
    version: "0.34.0",
    date: "2026-12-21",
    title: "Review before pasting shows you what to check",
    changes: [
      {
        title: "Review stops only when something needs a look",
        description:
          'With Review before pasting on, Glyvox now pauses only for a number, a "not" or a name that refinement changed, an unfamiliar code word, or words the speech model was unsure of. Everything else pastes straight away. Chinese and Japanese are checked too, and spoken numbers are compared by value, so 三百 and 300 match.',
        kind: "improved",
      },
      {
        title: "The answers are already there",
        description:
          "Each place shows its sentence with the word marked and two answers side by side: the refined text and what you said. Press 1 or 2 to choose and move to the next one. Words the speech model was unsure of open selected, so you can type the fix, and you can play that moment of the recording. Return pastes; Escape keeps the draft in History.",
        kind: "new",
      },
      {
        title: "Speech models flag words they were unsure of",
        description:
          "Parakeet, Whisper Large v3 Turbo and Qwen3-ASR 1.7B now mark the words they were least sure of, using limits measured on real recordings. Your text is unchanged; only review uses them.",
        kind: "new",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.34.0-build.863",
    },
  },
  {
    id: "0-33-5",
    version: "0.33.5",
    date: "2026-12-21",
    title: "Refinement keeps the language you spoke",
    changes: [
      {
        title: "Apple Intelligence no longer translates into English",
        description:
          "Apple Intelligence sometimes rewrote short dictation in other languages as English. Glyvox now tells it the language you spoke and asks it not to translate, and words you mix in from another language stay as you said them.",
        kind: "fixed",
      },
      {
        title: "Short sentences get the language check too",
        description:
          "If any provider returns a short sentence in a different language from the one you spoke, Glyvox pastes your raw transcript instead. Before, only sentences of about 30 letters or more were checked.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.33.5-build.850",
    },
  },
  {
    id: "0-33-4",
    version: "0.33.4",
    date: "2026-12-21",
    title: "Only the cleaned text, from every provider",
    changes: [
      {
        title: "A model’s reasoning is never pasted",
        description:
          "Some models occasionally wrote their reasoning, a label or a second draft along with the cleaned text. Glyvox now recognizes these in many languages and from every provider, and pastes your raw transcript instead. Transcript summaries get the same check and keep the earlier summary.",
        kind: "fixed",
      },
      {
        title: "Claude Code and Codex see only your dictation",
        description:
          "Codex no longer reads your own AGENTS.md, settings, skills or memories when it refines a dictation, so it cannot change your text by those rules. Claude Code is told to ignore the identity and environment text it adds, and both send less usage and analytics data.",
        kind: "improved",
      },
      {
        title: "No long wait when a subscription hits its limit",
        description:
          "When Claude Code or Codex reports a rate or usage limit, Glyvox pastes your words right away instead of waiting up to 90 seconds.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.33.4-build.846",
    },
  },
  {
    id: "0-33-3",
    version: "0.33.3",
    date: "2026-12-21",
    title: "Lighter on the Mac, steadier pasting",
    changes: [
      {
        title: "No more work in the background",
        description:
          "With the Glyvox window open, a hidden setup window kept redrawing and used about 15% of one CPU core. It is no longer built, so Glyvox stays idle when you are not dictating.",
        kind: "fixed",
      },
      {
        title: "Pastes into busy apps are confirmed",
        description:
          "Glyvox now waits up to 2 seconds for a slow app to show the pasted text, and accepts chat boxes such as Claude, ChatGPT and Codex that merge blank lines. Fewer dictations end with Dictation copied when the text was in fact pasted.",
        kind: "fixed",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.33.3-build.832",
    },
  },
  {
    id: "0-33-2",
    version: "0.33.2",
    date: "2026-12-21",
    title: "Clearer profile buttons",
    changes: [
      {
        title: "New Profile and Use Profile stand out",
        description:
          "On the Profiles page, New Profile and Use Profile are now blue. Choosing a profile only opens it for editing; press Use Profile to make it the one dictation uses.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.33.2-build.828",
    },
  },
  {
    id: "0-33-1",
    version: "0.33.1",
    date: "2026-12-20",
    title: "Times that always fit",
    changes: [
      {
        title: "Complete times in History",
        description:
          "The History timeline now shows every time in full. Before, Macs using a 12-hour clock could cut off the minutes.",
        kind: "fixed",
      },
      {
        title: "One time format in every language",
        description:
          "Times throughout the app use the 24-hour clock, such as 13:32, without AM, PM or other day-period words. Dates keep your region’s format.",
        kind: "improved",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.33.1-build.823",
    },
  },
  {
    id: "0-33-0",
    version: "0.33.0",
    date: "2026-12-20",
    title: "Use Glyvox from the command line and with AI agents",
    changes: [
      {
        title: "Let an AI agent do the work",
        description:
          "Ask Claude Code or Codex to create a profile, transcribe a folder and export subtitles. Text the agent reads may be sent to the AI service behind it.",
      },
      {
        title: "Off until you allow it",
        description:
          "Turn on Allow command-line control in Settings → Command line and AI agents, then install the command and the skill there. Starting recordings needs a second switch.",
      },
      {
        title: "Transcribe many files in one go",
        description:
          "Files wait in a queue and run one at a time. If one fails, the others continue. The queue pauses while you dictate.",
      },
      {
        title: "Deleting stays in your hands",
        description:
          "Commands delete only with --yes. Full cleanup and reset can only be confirmed in the app, and saved API keys can’t be read back.",
      },
      {
        title: "Shorter subtitles",
        description:
          "SRT and VTT files now come in short cues of a few seconds each, whether you export them in the app or with a command. Cuts follow punctuation and pauses.",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.33.0-build.810",
    },
  },
  {
    id: "0-32-0",
    version: "0.32.0",
    date: "2026-12-20",
    title: "Try speaker identification in Experimental features",
    changes: [
      {
        title: "Choose when to identify speakers",
        description:
          "In Settings → Experimental features, turn on Identify speakers. Then choose With timestamps and select it for each recording. Speaker counts and labels can be wrong, so the feature starts off.",
      },
      {
        title: "Keep your transcripts",
        description:
          "Turning the feature off keeps existing speaker names, corrections and exports available.",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.32.0-build.753",
    },
  },
  {
    id: "0-31-0",
    version: "0.31.0",
    date: "2026-12-20",
    title: "Review by profile and correct meeting speakers",
    changes: [
      {
        title: "Choose when to review",
        description:
          "In Profiles, turn on Review before pasting for the profiles where you want it. All profiles start with review off, even if you used the old global setting. You can also switch it on from the menu bar.",
      },
      {
        title: "Check one change at a time",
        description:
          "A smaller window highlights the words in context. Listen to the clip when available, restore the original wording, edit it or keep a draft. If the destination has changed, Glyvox holds the text for you.",
      },
      {
        title: "Correct speaker labels across pages",
        description:
          "If you know how many people spoke, you can give local transcription a speaker count. Select multiple turns, assign them to the correct speaker and undo the change if needed.",
      },
      {
        title: "Typing and clicking in other apps",
        description:
          "Glyvox waits for the shortcut listener to respond before reactivating it after a timeout. Hidden previews also pause while idle.",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.31.0-build.750",
    },
  },
  {
    id: "0-30-0",
    version: "0.30.0",
    date: "2026-12-19",
    title: "Review before pasting",
    changes: [
      {
        title: "Check a change in context",
        description:
          "Turn on review under Settings > Send after pasting. When Glyvox flags a change, it pauses before pasting so you can compare the transcript with the refined text. If a recording is available, listen to the relevant part. Some playback positions are approximate.",
      },
      {
        title: "Decide what to paste",
        description:
          "Edit the text or restore the original wording. You can paste the reviewed text without sending it, or keep a draft in History without pasting.",
      },
      {
        title: "Swapped numbers and misplaced negatives",
        description:
          "Glyvox can now pause automatic sending if refinement swaps two amounts, drops a repeated number or moves a negation from one action to another. It can still miss errors, especially when the transcript and the refined text share the same mistake.",
      },
      {
        title: "Recover your last dictation",
        description:
          "Choose Copy Last Dictation from the menu bar before you start another dictation. This puts the text on the clipboard without pasting it. History now shows where the text went and whether Glyvox pressed Return when asked to send.",
      },
      {
        title: "Settings and History",
        description:
          "Settings opens directly from the menu bar even if setup is unfinished. Go to Settings > Permissions > Guided setup for help adding Glyvox to Accessibility. History filters stay clear of the entries as you scroll.",
      },
      {
        title: "Typing and clicking in other apps",
        description:
          "Glyvox now handles global shortcuts separately from window updates, so a busy Glyvox window is less likely to delay typing or mouse clicks in other apps.",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.30.0-build.668",
    },
  },
  {
    id: "0-29-0",
    version: "0.29.0",
    date: "2026-12-19",
    title: "A guided first dictation",
    changes: [
      {
        title: "Guided setup",
        description:
          "The first time you open Glyvox, setup has its own window. It picks a speech model for your language, shows where to allow the microphone and Accessibility in System Settings, and ends with a real dictation. If something is missing later, setup opens at that step.",
      },
      {
        title: "A flat interface",
        description:
          "Settings > Appearance > Interface style has a new Flat choice for every window and the recording window. Neumorphism stays the default.",
      },
      {
        title: "Text-only transcription",
        description:
          "Imported recordings can use your dictation model, language and dictionary, with optional refinement, and skip timestamps and speakers. Choose With timestamps when you need them.",
      },
      {
        title: "Notarized by Apple",
        description:
          "Glyvox is now signed with a Developer ID and notarized by Apple, so it opens without a trip to System Settings. If you used an earlier version, allow the microphone and Accessibility once more, and allow access to your saved API keys or enter them again.",
      },
      {
        title: "Shorter style pickers",
        description:
          "The recording window, live text style and text animation settings open with three choices, including the one you use. Show All lists the rest.",
      },
      {
        title: "Faster first transcription with Whisper Turbo",
        description:
          "Importing a recording with Whisper Turbo no longer waits minutes on the first use, and Transcribe shows when the model is loading. If a part takes too long, the finished parts are kept and you can resume.",
      },
      {
        title: "Sharper recording window",
        description:
          "The cube no longer has a ring around it, and the waveform bars line up with your display’s pixels.",
      },
    ],
    source: {
      label: "Release notes",
      url: "https://github.com/ixchen0123/glyvox/releases/tag/v0.29.0-build.658",
    },
  },
  {
    id: "0-28-0",
    version: "0.28.0",
    date: "2026-12-19",
    title: "Glyvox",
    changes: [
      {
        title: "The first version named Glyvox",
        description:
          "The app, its downloads and its updates now use the Glyvox name and their own new address. macOS treats it as a new app, so allow the microphone and Accessibility when it asks.",
      },
      {
        title: "Oruk Fourier 2B",
        description:
          "A new Experimental English speech model that runs on your Mac, a 2.2 GB download. Its license allows noncommercial use only.",
      },
    ],
    thanks: [
      {
        name: "Nathan Roll",
        login: "Nathan-Roll1",
        for: "adding the Oruk Fourier 2B speech model",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.28.0-build.643",
    },
  },
  {
    id: "0-27-1",
    version: "0.27.1",
    date: "2026-12-19",
    title: "A smaller app",
    changes: [
      {
        title: "Only the speech parts Glyvox uses",
        description:
          "The app no longer includes text to speech components and pronunciation data that came with one of its speech libraries and were never used. Dictation and your installed models stay the same.",
      },
      {
        title: "Corrected acknowledgements",
        description:
          "The third-party list in Settings > Updates now matches the components inside the app.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.27.1-build.636",
    },
  },
  {
    id: "0-27-0",
    version: "0.27.0",
    date: "2026-12-18",
    title: "No usage data",
    changes: [
      {
        title: "Nothing about your use leaves your Mac",
        description:
          "Glyvox no longer collects usage data or crash reports. The question about sharing them is gone from Home, setup and Settings, and anything an earlier version kept for it is deleted when the app starts.",
      },
      {
        title: "A website without analytics",
        description:
          "glyvox.com loads no analytics or tracking and asks for no consent. The privacy page explains what stays private.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.27.0-build.633",
    },
  },
  {
    id: "0-26-1",
    version: "0.26.1",
    date: "2026-12-18",
    title: "Calmer shadows",
    changes: [
      {
        title: "Shorter, even shadows",
        description:
          "Cards, the Home overview and buttons cast shorter shadows, and every raised surface is now lit evenly from the top left, so pages look calmer.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.26.1-build.628",
    },
  },
  {
    id: "0-26-0",
    version: "0.26.0",
    date: "2026-12-17",
    title: "Free for everyone",
    changes: [
      {
        title: "No trial or license key",
        description:
          "Glyvox is now free and open source under GPL-3.0. The trial, license keys and the License window are gone, and every copy has every feature.",
      },
      {
        title: "One link to the newest app",
        description:
          "Every release now also publishes Glyvox.dmg, so the website’s Download for Mac button always gets the newest build.",
      },
      {
        title: "Text reaches the field you click",
        description:
          "If no text field had a caret when you started dictating, Glyvox looks again just before pasting, so the text lands in a field you clicked in the meantime.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.26.0-build.623",
    },
  },
  {
    id: "0-25-0",
    version: "0.25.0",
    date: "2026-12-16",
    title: "Seven new models on your Mac",
    changes: [
      {
        title: "Seven new local speech models",
        description:
          "Models adds Cohere Transcribe 2 and 2 Nano, GigaAM v4 and GigaAM Multilingual v2, Granite Speech 5.0 470M TurboCTC, Nemotron Labs Unified 0.6B and Haas-ja v1.0 for Japanese. Each runs on this Mac after you download it.",
      },
      {
        title: "Profiles opens with the profile’s name",
        description:
          "The selected profile’s name is now the page heading and the menu for switching profiles. It shows In Use or a Use Profile button, and the pencil renames the profile in place. Choosing a profile to edit does not activate it.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.25.0-build.612",
    },
  },
  {
    id: "0-24-0",
    version: "0.24.0",
    date: "2026-12-16",
    title: "Faster answers, when you want them",
    changes: [
      {
        title: "Fast mode for refinement",
        description:
          "A Fast mode switch under Thinking effort uses a provider’s faster paid tier when the selected model offers one. It is off by default and saved per provider, Settings names what it costs, and a refused fast request is sent once more at standard speed.",
      },
      {
        title: "A shorter refinement prompt",
        description:
          "Misheard aliases from Vocabulary no longer go to the refinement model; Glyvox still replaces them after refinement. The Chinese language note is also much shorter.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.24.0-build.609",
    },
  },
  {
    id: "0-23-0",
    version: "0.23.0",
    date: "2026-12-16",
    title: "Thinking effort beside every model",
    changes: [
      {
        title: "Set thinking effort per model",
        description:
          "Thinking effort now sits beside the model for every refinement provider and offers only the levels that model accepts, or says Not supported.",
      },
      {
        title: "Cloud settings that actually apply",
        description:
          "Before, the cloud picker ignored the model, and with the default Claude Haiku model the setting did nothing. Requests now follow each model’s own rules.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.23.0-build.606",
    },
  },
  {
    id: "0-22-0",
    version: "0.22.0",
    date: "2026-12-14",
    title: "Language notes you can edit",
    changes: [
      {
        title: "Edit each language’s writing note",
        description:
          "In Profiles, open Base system prompt and then Language notes to edit, empty or restore the instructions for each language. An empty note sends nothing for that language.",
      },
      {
        title: "A leaner base prompt",
        description:
          "The default base system prompt is a little over half its former length, with the same rules. A default you never edited updates itself; your own text stays.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.22.0-build.604",
    },
  },
  {
    id: "0-21-9",
    version: "0.21.9",
    date: "2026-12-14",
    title: "The microphone you chose, only",
    changes: [
      {
        title: "Recording leaves the default device alone",
        description:
          "Glyvox now captures the selected microphone directly. A Bluetooth headset that is the Mac’s default input no longer switches to call quality on each dictation or takes the recording away from your microphone.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.9-build.602",
    },
  },
  {
    id: "0-21-8",
    version: "0.21.8",
    date: "2026-12-13",
    title: "Garbled terms, read in context",
    changes: [
      {
        title: "Refinement corrects terms from the topic",
        description:
          "Refinement now reads the whole dictation for its subject before fixing a term that speech recognition split into sound-alike words, and writes every mention of that term or a repeated name the same way.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.8-build.600",
    },
  },
  {
    id: "0-21-7",
    version: "0.21.7",
    date: "2026-12-13",
    title: "Flatter surfaces",
    changes: [
      {
        title: "One flat tone on every surface",
        description:
          "Key caps, the sidebar microphone button, Home’s waveform, meters and the recording window use one flat color instead of a gradient. Light and shadow still give them depth.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.7-build.598",
    },
  },
  {
    id: "0-21-6",
    version: "0.21.6",
    date: "2026-12-08",
    title: "History names the app again",
    changes: [
      {
        title: "The destination app, without reading context",
        description:
          "History had shown Unknown app while Read app context was off, the default. It now records the app you dictated into, and refinement still receives nothing from it unless you turn that setting on.",
      },
      {
        title: "A silent microphone restarts itself",
        description:
          "If macOS starts an input that delivers no audio, Glyvox restarts it and keeps what it already captured, and tells you when no audio arrives.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.6-build.595",
    },
  },
  {
    id: "0-21-5",
    version: "0.21.5",
    date: "2026-12-07",
    title: "First dictation, first try",
    changes: [
      {
        title: "Retry a busy microphone switch",
        description:
          "Switching to a selected microphone could fail on the first dictation while macOS was still setting up audio. Glyvox now retries, and shows any Core Audio error code in its readable four-character form.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.5-build.593",
    },
  },
  {
    id: "0-21-4",
    version: "0.21.4",
    date: "2026-12-04",
    title: "Switching between different interfaces",
    changes: [
      {
        title: "Selected microphones use their own format",
        description:
          "With a multichannel audio interface as the Mac’s default, choosing another microphone could leave its meter empty, capture nothing or crash. Glyvox now uses the selected microphone’s own format.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.4-build.581",
    },
  },
  {
    id: "0-21-3",
    version: "0.21.3",
    date: "2026-11-05",
    title: "Writing notes in each language",
    changes: [
      {
        title: "Fillers and self-corrections for more languages",
        description:
          "Refinement instructions for fillers, self-corrections, lists and punctuation are now written with each language’s own words, adding English, Korean, French, German, Italian, Portuguese, Russian, Arabic, Hindi and Indonesian to Chinese, Japanese and Spanish.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.3-build.578",
    },
  },
  {
    id: "0-21-2",
    version: "0.21.2",
    date: "2026-11-04",
    title: "Details for every model",
    changes: [
      {
        title: "An info button on every model",
        description:
          "Each local and cloud model in Models has an info button. Hover it or click it to see the developer or provider, how it runs, size or price, testing tier, ratings and languages.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.2-build.575",
    },
  },
  {
    id: "0-21-1",
    version: "0.21.1",
    date: "2026-11-02",
    title: "Silence stays silent",
    changes: [
      {
        title: "No invented text from a quiet room",
        description:
          "Recordings without speech are no longer sent to the speech model, and Glyvox drops Groq Whisper segments that are marked as not speech or that repeat its own prompt, so subtitle-like lines no longer appear.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.1-build.573",
    },
  },
  {
    id: "0-21-0",
    version: "0.21.0",
    date: "2026-11-01",
    title: "See where dictation time goes",
    changes: [
      {
        title: "Dictation timing on Home",
        description:
          "A new card splits an average dictation into speaking, transcription and refinement, with seconds per 100 words. Show Advanced Statistics lists the speed of every speech and refinement model you have used.",
      },
      {
        title: "Tidier model rows",
        description:
          "Models gives names more room, drops the Verified tag from rows, sets the model in use into a recessed well and labels a loaded model In use.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.21.0-build.565",
    },
  },
  {
    id: "0-20-0",
    version: "0.20.0",
    date: "2026-10-30",
    title: "Your language, your Disco",
    changes: [
      {
        title: "Choose Glyvox’s language",
        description:
          "Settings > Appearance > Language lists System Default and English, Español, 日本語, 简体中文 and 繁體中文. Pick one and choose Relaunch to switch. Speech languages, model recommendations and refinement keep following your Mac’s languages.",
      },
      {
        title: "Disco intensity",
        description:
          "With Disco on, a Disco intensity slider runs from Gentle to Vivid. Gentle keeps soft, slow pastel color; Vivid saturates sooner, spreads more of the palette across the artwork and moves faster. The middle is the look Disco had before.",
      },
      {
        title: "Ten minutes by default",
        description:
          "Maximum recording now starts at 600 seconds on setups that never changed it. A limit you already chose stays.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.20.0-build.553",
    },
  },
  {
    id: "0-19-1",
    version: "0.19.1",
    date: "2026-10-28",
    title: "A shorter notice when a paste can’t happen",
    changes: [
      {
        title: "Just “Dictation copied”",
        description:
          "When Glyvox can’t paste, because the destination changed or couldn’t be identified, the paste couldn’t be sent or confirmed, or a retry copied instead, the recording window used to widen into a full explanation. It now shows one short “Dictation copied” notice, and the reason stays in History.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.19.1-build.528",
    },
  },
  {
    id: "0-19-0",
    version: "0.19.0",
    date: "2026-10-28",
    title: "Live text becomes your transcript",
    changes: [
      {
        title: "No second pass when live text matches",
        description:
          "When live text comes from the model you dictate with, it is now the transcript that gets refined and pasted. Parakeet, SenseVoice and Orukeet keep the parts already decoded while you speak and decode only the rest when you stop, and Apple Speech finishes in its own language. If live text missed anything, Glyvox transcribes the recording as before.",
      },
      {
        title: "Live text for cloud models",
        description:
          "With Selected speech model as the Live preview source, cloud models whose provider has a real-time API show text while you speak. Soniox, Deepgram Nova-3 with a chosen language, xAI, Cartesia and Speechmatics stream the same model, so nothing is sent again. AssemblyAI, ElevenLabs, OpenAI, Mistral and Gemini stream a different model, so the recording is still sent after you stop and billed twice; Settings and the Live text badge in Models say which.",
      },
      {
        title: "Audio streams while you record",
        description:
          "Cloud live text sends audio to the provider as you speak, including recordings you then cancel. Groq, OpenRouter and custom endpoints show no live text, and Transcribe’s live transcript stays on this Mac.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.19.0-build.526",
    },
  },
  {
    id: "0-18-3",
    version: "0.18.3",
    date: "2026-10-28",
    title: "Pin the models you use",
    changes: [
      {
        title: "Pin speech models to the top",
        description:
          "Every local and cloud model in Models now has a pin. Pinned models move to the top of their list, under Pinned on this Mac and first among cloud models, so the models you used before are easy to find. Search keeps its usual order.",
      },
      {
        title: "Smaller fixes in Models",
        description:
          "The download, delete and pin buttons now show their own tooltips, long language tags wrap instead of widening the table at larger text sizes, and Spanish one-language tags write the language name in lowercase.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.18.3-build.517",
    },
  },
  {
    id: "0-18-2",
    version: "0.18.2",
    date: "2026-10-28",
    title: "Models shows languages at a glance",
    changes: [
      {
        title: "Languages in one tag, for every model",
        description:
          "Each model in Models, including cloud models, now shows its languages as one short tag such as 30 languages or English only. Hover it for the full list, or click it for a list with your languages first and a search field.",
      },
      {
        title: "Click anywhere in a row to choose a model",
        description:
          "Choosing a model no longer needs a click on its name or icon. Download, delete and the language tag keep their own clicks.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.18.2-build.513",
    },
  },
  {
    id: "0-18-1",
    version: "0.18.1",
    date: "2026-10-27",
    title: "Transcribe holds up in more meetings",
    changes: [
      {
        title: "Meetings with Parakeet transcribe again",
        description:
          "Transcribing with a Parakeet Core ML model could fail a whole meeting when someone said something very short. Short passages now transcribe like the rest.",
      },
      {
        title: "Cleaner Chinese and Japanese transcripts",
        description:
          "Transcribe no longer puts a space after each sentence in Chinese and Japanese, and short Japanese replies such as うん are no longer written as Chinese 嗯.",
      },
      {
        title: "No stray dash from Apple Intelligence",
        description:
          "Refining with Apple Intelligence sometimes started plain text with a dash, as if it were a one-item list. It no longer does.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.18.1-build.509",
    },
  },
  {
    id: "0-18-0",
    version: "0.18.0",
    date: "2026-10-26",
    title: "Meetings becomes Transcribe",
    changes: [
      {
        title: "One page for any recording",
        description:
          "Meetings is now Transcribe, with Record Audio as its main action. It still records one app or all apps, with your microphone if you like, or imports a file, and transcribes it with speakers. Meeting Minutes stays as one of the summary templates.",
      },
      {
        title: "Live transcript no longer ends a recording",
        description:
          "Recording with Live transcript on could quit Glyvox after about ten seconds. It now runs for the whole recording.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.18.0-build.500",
    },
  },
  {
    id: "0-17-0",
    version: "0.17.0",
    date: "2026-10-26",
    title: "Live text that keeps up, and words that arrive in style",
    changes: [
      {
        title: "Live text keeps scrolling",
        description:
          "With several lines, every new line now pushes the earlier ones up. Before, long dictations froze the top lines and rewrote the last one behind an ellipsis.",
      },
      {
        title: "Choose how words appear",
        description:
          "Settings > Live preview > Text animation offers Fade, Rise, Focus, Pop, Typewriter, Wave, Glow or None, each with a looping preview. Only new words animate, and moving effects fade instead under Reduce Motion.",
      },
      {
        title: "Plainer previews",
        description:
          "The live-text style previews sit on a plain gray backdrop instead of a light-to-dark split.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.17.0-build.493",
    },
  },
  {
    id: "0-16-2",
    version: "0.16.2",
    date: "2026-10-26",
    title: "A little more edge",
    changes: [
      {
        title: "Edges you can see again",
        description:
          "Controls and cards keep their flat faces but get back a faint edge, half as strong as before 0.16.1.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.16.2-build.489",
    },
  },
  {
    id: "0-16-1",
    version: "0.16.1",
    date: "2026-10-26",
    title: "Calmer controls",
    changes: [
      {
        title: "Flat faces, softer edges",
        description:
          "Buttons, fields, menus and cards no longer have shading across their face or a light outline around them, so light and shade alone lift them, in light and dark appearance.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.16.1-build.485",
    },
  },
  {
    id: "0-16-0",
    version: "0.16.0",
    date: "2026-10-26",
    title: "Live text your way, and one list of speech models",
    changes: [
      {
        title: "Choose how live text looks",
        description:
          "Settings > Live preview offers five live-text styles (Glass, Solid, Frost, Subtitle and Text Only), one to four lines and three text sizes, each with a preview.",
      },
      {
        title: "See which models show live text",
        description:
          "Local models that can show live text while you speak carry a Live text badge in Models.",
      },
      {
        title: "One list of speech models",
        description:
          "Models brings local and cloud speech into one Speech models section: choose On this Mac or Cloud, then the provider. Choosing a local provider lists all of its models.",
      },
      {
        title: "A shorter notice",
        description:
          "When the selected model can’t show live text, the recording window says so in one line for 1.2 seconds, once per profile and model.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.16.0-build.477",
    },
  },
  {
    id: "0-15-0",
    version: "0.15.0",
    date: "2026-10-26",
    title: "Send after pasting, flagged words and profile shortcuts",
    changes: [
      {
        title: "Press Return once the paste lands",
        description:
          "Hold Shift while recording, or turn on Send automatically for a profile you use with AI chats and agents, and Glyvox presses Return once after the original field confirms the paste. Automatic sending skips browsers, email and chat apps, email never sends, and Esc during the short window keeps the text unsent.",
      },
      {
        title: "Words worth a second look",
        description:
          "When refinement changes a number or a negation, adds a name, or writes a code-like word that isn’t in your Vocabulary, Glyvox pastes but doesn’t send, and the recording window lists up to three of them.",
      },
      {
        title: "Profiles that copy or write to a file",
        description:
          "A profile can insert at the cursor, copy only, or add each dictation as a line to a file, with {date}, {time} and {app} in the line.",
      },
      {
        title: "Profile and Edit shortcuts",
        description:
          "Give up to two profiles their own shortcut, and use the Edit shortcut to rewrite the selected text by voice.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.15.0-build.473",
    },
  },
  {
    id: "0-14-1",
    version: "0.14.1",
    date: "2026-10-26",
    title: "A lighter live-text window",
    changes: [
      {
        title: "Translucent live text",
        description:
          "The live-text window above the recording pill is now a compact card of smoked glass: one line until the text wraps, then the newest two lines. Reduce Transparency makes it opaque.",
      },
      {
        title: "A brief notice instead",
        description:
          "Models that can’t show live text no longer open the window; a short notice names the model while recording continues.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.14.1-build.468",
    },
  },
  {
    id: "0-14-0",
    version: "0.14.0",
    date: "2026-10-25",
    title: "Spanish, Japanese and better defaults in every language",
    changes: [
      {
        title: "Use Glyvox in Spanish or Japanese",
        description:
          "The interface, native menus and App Shortcut phrases are available in Spanish and Japanese, following your Mac’s language. Shortcut instructions are written as whole sentences in each language, and controls widen to fit longer labels.",
      },
      {
        title: "Defaults that fit your language",
        description:
          "A new setup on a Mac without Chinese no longer starts with Traditional Chinese script or a Taiwanese Apple Speech locale; the Chinese script setting applies only to Mandarin and Cantonese and appears only there. Live preview lists every language your Mac supports.",
      },
      {
        title: "Recommended local models for seven more languages",
        description:
          "First-run setup and Models recommend from Glyvox’s own measurement in Spanish, French, Portuguese, Russian, Arabic, Hindi and Indonesian: Qwen3-ASR 1.7B, with lighter choices on Macs with 8 GB of memory or less (Parakeet TDT v3, GigaAM v3 or Whisper Large v3 Turbo, by language).",
      },
      {
        title: "Refinement keeps your language",
        description:
          "Refinement is discarded for the raw transcript when it changes the language you spoke, in any script. Thai, Lao, Khmer and Burmese dictations are no longer skipped as too short, and setup no longer offers Apple Intelligence for a language it cannot write.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.14.0-build.455",
    },
  },
  {
    id: "0-13-0",
    version: "0.13.0",
    date: "2026-10-24",
    title: "Optional anonymous usage data and crash reports",
    changes: [
      {
        title: "Choose whether to share anonymous usage data",
        description:
          "Downloads from glyvox.com ask once whether to share anonymous usage counts and crash reports, listing what is shared and what never is. Nothing is sent before you choose, Settings > Behavior turns it off at any time, and builds from source never send anything. Your words, transcripts, audio, vocabulary, app names, window titles, URLs, file paths and keys are never sent.",
      },
      {
        title: "Live text from Apple Speech as the selected model",
        description:
          "When Apple Speech is your speech model and Live preview uses the selected model, live text now appears in the recording window and during meetings.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.13.0-build.411",
    },
  },
  {
    id: "0-12-1",
    version: "0.12.1",
    date: "2026-10-24",
    title: "Steadier insertion on busy Macs",
    changes: [
      {
        title: "Confirm the destination more reliably",
        description:
          "Before recording, Glyvox checks that the text field and cursor have stopped changing. It now also reads them twice in a row, so a slow or busy Mac cannot accept a field that is still moving and later report that the destination changed.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.12.1-build.405",
    },
  },
  {
    id: "0-12-0",
    version: "0.12.0",
    date: "2026-10-24",
    title: "Profiles by app, live text and Simplified Chinese",
    changes: [
      {
        title: "Choose a profile for each app",
        description:
          "Profiles > Profile by app maps an app, or a family such as code editors, terminals, email, chat or documents, to one of your profiles. It is off by default, and Home names a rule whose profile still needs setup.",
      },
      {
        title: "See live text from your local model",
        description:
          "Live preview can use the selected speech model (Parakeet, SenseVoice or Orukeet) as well as Apple Speech, in the recording window and while recording a meeting. The final transcript is unchanged.",
      },
      {
        title: "Use Glyvox in Simplified Chinese",
        description:
          "The interface, native menus and App Shortcut phrases are available in Simplified Chinese. A new setup on a Mac set to Simplified Chinese starts with Simplified script.",
      },
      {
        title: "A better first model for English, Japanese and Korean",
        description:
          "First-run setup recommends Parakeet TDT v2 for English and Qwen3-ASR 1.7B for Japanese and Korean, based on Glyvox’s own measurement. SenseVoice now installs the original multilingual model; the Cantonese fine-tune that 0.11.0 and earlier installed keeps working as SenseVoice Cantonese.",
      },
      {
        title: "Your vocabulary helps on-device recognition",
        description:
          "Qwen3-ASR, Parakeet and Orukeet use the spellings in Vocabulary while they recognize speech. Settings > Behavior turns this off.",
      },
      {
        title: "Cleaner local transcripts",
        description:
          "Repeated loops are cut, a wrongly detected language is retried, and SenseVoice and FireRedASR2 write English in normal case with punctuation. Japanese kanji are no longer converted to Chinese script, and refinement that turns Japanese or Korean into Chinese falls back to your transcript.",
      },
      {
        title: "Meetings remember speaker names",
        description:
          "Speaker names you type are suggested in later meetings, and Summarize offers Brief Summary, Action Items, Decisions & Follow-ups and Meeting Minutes.",
      },
      {
        title: "A simpler Models page",
        description:
          "Models opens with the recommendation for your language and a few alternatives, with Show All Models for the full list and full language names on every row.",
      },
      {
        title: "Paste into Ghostty 1.3 without an error",
        description:
          "Ghostty 1.3 shows a text cursor to Glyvox, which made every paste report that it couldn’t be confirmed. It now gets one paste and no notice, like other terminals that draw their own text.",
      },
      {
        title: "Lighter on memory",
        description:
          "When macOS reports memory pressure, idle local speech models and the LM Studio models Glyvox loaded are unloaded. A dictation in progress keeps its model.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.12.0-build.403",
    },
  },
  {
    id: "0-11-0",
    version: "0.11.0",
    date: "2026-10-22",
    title: "Traditional Chinese interface and dependable delivery",
    changes: [
      {
        title: "Use Glyvox in Traditional Chinese",
        description:
          "The interface, native menus and App Shortcut phrases are available in Traditional Chinese (Taiwan) and follow the macOS language setting. Built-in profile names appear in the interface language until you rename them.",
      },
      {
        title: "Dictate again right after a paste",
        description:
          "A shortcut pressed while the clipboard was being restored or History was saving could be ignored. Glyvox is now ready as soon as delivery is confirmed, and a newer paste never brings back an older clipboard.",
      },
      {
        title: "Paste into terminals that draw their own text",
        description:
          "Warp, Zed, Ghostty, kitty, Alacritty and WezTerm get one paste without an error, and History marks it Pasted, unconfirmed. Your clipboard returns after two seconds. Other apps without a visible cursor still keep the text on the clipboard with a recovery notice.",
      },
      {
        title: "Keep dictating while recordings wait",
        description:
          "A recording kept after a speech failure no longer blocks new dictation. Up to three recordings or 15 minutes of audio wait for retry or discard; when little room remains, the next recording stops early and says why.",
      },
      {
        title: "Clearer setup on Home and in onboarding",
        description:
          "Home counts an installed speech model as ready even before it loads, and names trial, license and kept-recording blockers. Try It now completes with a real dictation, and Ready offers Apple Intelligence refinement when the Mac supports it.",
      },
      {
        title: "Recommended and verified local models",
        description:
          "A Mac set to Chinese is recommended Qwen3-ASR 1.7B, or SenseVoice first with 8 GB of memory or less. Models opens with that recommendation and verified models, with the rest under Experimental. Qwen3-ASR and Whisper downloads are pinned and checked by size and SHA-256 before installation.",
      },
      {
        title: "Adjust text size",
        description:
          "Settings > Appearance > Text size offers Default, Large and Larger, and text wraps instead of clipping at larger sizes. Every control now has a VoiceOver name and state.",
      },
      {
        title: "Start and save dictations faster",
        description:
          "The microphone opens as soon as setup checks pass, refinement prepares while you speak, and saving a dictation no longer scans stored audio. A long recording keeps its local speech model loaded until processing ends.",
      },
      {
        title: "Build Glyvox from source more easily",
        description:
          "Settings > Updates > Acknowledgements lists third-party notices, and source builds now launch without the project’s signing team.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.11.0-build.313",
    },
  },
  {
    id: "0-10-2",
    version: "0.10.2",
    date: "2026-10-14",
    title: "Add AssemblyAI Universal-3.6 Pro preview",
    changes: [
      {
        title: "Choose the 3.6 Pro batch preview",
        description:
          "Models and Profiles now offer Universal-3.6 Pro (Preview) through AssemblyAI’s pre-recorded preview API. Universal-3.5 Pro remains available and keeps its saved selections. Preview availability and transcription quality still need verification with an AssemblyAI account.",
      },
      {
        title: "Keep the selected speech model on the request",
        description:
          "AssemblyAI requests use the model you choose. Preview failures do not retry with 3.5 Pro, and a response that reports a different model version is rejected instead of being recorded as a successful 3.6 Pro transcription.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.10.2-build.218",
    },
  },
  {
    id: "0-10-1",
    version: "0.10.1",
    date: "2026-10-12",
    title: "Recover stalled models and add Disco colors",
    changes: [
      {
        title: "Switch away from a stalled speech model",
        description:
          "Model loading now has a two-minute limit. Cancelling or changing models frees the next selection while unfinished native work cleans up safely. A model still cleaning up stays protected from duplicate loading and deletion.",
      },
      {
        title: "Make recording colors respond to speech",
        description:
          "The saved Disco switch adds flowing colors to Classic, Cube, Sonic, Orbit and Silk. Voice energy and syllable accents shape the palette, which settles during pauses and freezes during delivery. Reduce Motion keeps the colors still.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.10.1-build.216",
    },
  },
  {
    id: "0-10-0",
    version: "0.10.0",
    date: "2026-10-12",
    title: "More local speech models and guided setup",
    changes: [
      {
        title: "Animated recording-window choices",
        description:
          "Mini is now Classic, with an animated Settings preview and the same capsule size as the other styles. Larger preview tiles show all five styles, including Orbit’s interlocking silver rings and Silk’s folded metallic ribbon.",
      },
      {
        title: "More on-device speech models",
        description:
          "The local catalogue adds Whisper Large v3, compressed Turbo, pinned GGUF and Core ML choices, Distil-Whisper and Orukeet. Models, Profiles and Meetings share the exact model selection, language limits and download checks.",
      },
      {
        title: "Learn dictation step by step",
        description:
          "Six optional setup steps guide you through choosing speech, permissions, shortcut practice and your first dictation. Model downloads continue between steps, and shortcut rehearsal pauses recording.",
      },
      {
        title: "Clearer meetings and consistent controls",
        description:
          "Meeting cards keep the next action beside a compact player. Transcript editing has fixed header and footer actions, while buttons, pickers and text fields share one rounded shape.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.10.0-build.213",
    },
  },
  {
    id: "0-9-1",
    version: "0.9.1",
    date: "2026-10-08",
    title: "Fix meeting audio and controls",
    changes: [
      {
        title: "Read and choose meeting apps",
        description:
          "The app chooser now gives each app a full-height row, grows as sources load and scrolls longer lists. Refresh, empty states and errors remain visible.",
      },
      {
        title: "Hear new recordings in both channels",
        description:
          "New and recovered meetings mix microphone and app audio into identical left and right channels. Previously saved files stay unchanged. Meeting meters now use the same linear response and ten-cell display as the microphone picker.",
      },
      {
        title: "Keep primary controls consistent",
        description:
          "Recording, transcription and transcript-save actions use blue raised capsules with the same pressed and disabled states as Glyvox’s other neumorphic buttons.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.9.1-build.203",
    },
  },
  {
    id: "0-9-0",
    version: "0.9.0",
    date: "2026-10-08",
    title: "A dedicated home for meetings",
    changes: [
      {
        title: "Find every meeting and transcript",
        description:
          "Meetings now has its own sidebar page. Each recording has a direct transcription action, saved transcript versions, recovery controls, Finder access and audio export. History stays focused on dictation.",
      },
      {
        title: "Choose more local transcription models",
        description:
          "Speaker-labelled media transcription supports eight local model choices, including both Qwen3-ASR sizes, Cohere, SenseVoice, FireRed, Parakeet and Apple Speech alongside Whisper Turbo. Additional engines show segment timestamps; Whisper retains word timestamps.",
      },
      {
        title: "Start recording with fewer steps",
        description:
          "A compact meeting sheet lets you select app audio and include your microphone. The app chooser opens immediately, and saved recordings stay visible after restarting. Models now appears above Settings, the new name for Configuration.",
      },
      {
        title: "More cloud speech choices and clearer recovery",
        description:
          "Native speech integrations add AssemblyAI, Cartesia, Speechmatics, xAI, Mistral and Gemini. Blocked data and recovery screens now allow normal quitting while active cleanup remains protected.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.9.0-build.202",
    },
  },
  {
    id: "0-8-1",
    version: "0.8.1",
    date: "2026-10-07",
    title: "Recover text when a paste cannot be confirmed",
    changes: [
      {
        title: "Keep unconfirmed text available",
        description:
          "Glyvox now checks the destination text before reporting a successful paste. If an editor ignores the paste or cannot expose its text, your transcript stays on the clipboard and a recovery notice appears. Check the destination before pasting again; Glyvox never retries an uncertain paste automatically.",
      },
      {
        title: "Preserve recovery details in History",
        description:
          "History saves the transcript and delivery diagnostic when a paste cannot be confirmed, including after successful refinement. If another app changes the clipboard, its newer content is preserved and the notice points you to History.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.8.1-build.197",
    },
  },
  {
    id: "0-8-0",
    version: "0.8.0",
    date: "2026-10-07",
    title: "Recordings, meeting capture and configuration search",
    changes: [
      {
        title: "Keep audio independently of transcripts",
        description:
          "Browse and export recordings, import media, edit speaker transcripts and capture meeting audio. Saved audio remains available for transcription and recovery, with separate cleanup controls for recordings and text.",
      },
      {
        title: "Find settings and choose your recording window",
        description:
          "Search Configuration by setting name or description. Choose Mini, Cube or Sonic recording windows, enable an optional timer, and select separate light and dark app icons.",
      },
      {
        title: "Protect privacy and interrupted work",
        description:
          "Provider redirect checks, browser context boundaries and interrupted cleanup recovery are stricter. Shared busy-state checks protect active operations, while History scrolling and recovery notices receive reliability fixes.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.8.0-build.194",
    },
  },
  {
    id: "0-7-0",
    version: "0.7.0",
    date: "2026-10-06",
    title: "Hold to start with Trigger Delay",
    changes: [
      {
        title: "Prevent accidental dictation",
        description:
          "Set Trigger Delay from 0 to 1000 ms in Configuration. Short presses keep the shortcut key’s normal action; holding past the delay starts dictation. The default is off, and stopping stays immediate.",
      },
      {
        title: "Keep recordings within ten minutes",
        description:
          "The recording limit now ranges from 10 seconds to 10 minutes. Longer saved limits are reduced to ten minutes, while shorter choices and the five-minute default are preserved. Imported audio keeps its separate limits.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.7.0-build.175",
    },
  },
  {
    id: "0-6-2",
    version: "0.6.2",
    date: "2026-10-05",
    title: "Speech languages follow each model",
    changes: [
      {
        title: "Choose a supported language",
        description:
          "Language choices now follow the active speech model, including profile overrides. Unsupported combinations stop before recording with an explanation. Parakeet does not support Chinese.",
      },
      {
        title: "Set the language for Cohere",
        description:
          "The local Cohere Transcribe model now requires a language choice. Auto Detect is unavailable in this runtime because it can turn Chinese speech into incorrect English output.",
      },
      {
        title: "Apply language choices consistently",
        description:
          "SenseVoice receives the chosen language, Qwen uses the expected language names, and Apple Speech shows available system locales. Switching models preserves your shared preference.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.6.2-build.169",
    },
  },
  {
    id: "0-6-1",
    version: "0.6.1",
    date: "2026-10-05",
    title: "App context is now opt-in",
    changes: [
      {
        title: "Choose when to share app context",
        description:
          "Read app context now defaults to off when no preference is saved. Existing choices are preserved, and cursor insertion continues to work independently.",
      },
      {
        title: "A neutral app icon",
        description:
          "The app icon now uses the same neutral grays, raised waveform and graphite caret as the app window.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.6.1-build.157",
    },
  },
  {
    id: "0-6-0",
    version: "0.6.0",
    date: "2026-10-04",
    title: "A speech model for every profile",
    changes: [
      {
        title: "Choose speech per profile",
        description:
          "Bind a speech model to a writing profile, or keep using the app default. Switching profiles applies that choice to the next recording.",
      },
      {
        title: "Read a dictation from Home",
        description:
          "Click a waveform bar to open its transcript. Expand long text, copy it, or switch to another dictation without leaving Home.",
      },
      {
        title: "Find models more easily",
        description:
          "Browse speech models by provider, with brand icons and hosting labels. Browsing a filter leaves your active model unchanged.",
      },
      {
        title: "Clearer progress and controls",
        description:
          "Download bars and percentages move together. Shorter page headers leave more room for content, and the menu groups model controls and recovery actions.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.6.0-build.139",
    },
  },
  {
    id: "0-5-1",
    version: "0.5.1",
    date: "2026-10-03",
    title: "Models ready when you are",
    changes: [
      {
        title: "Start after an idle break",
        description:
          "Beginning a dictation reloads an installed speech model automatically. Idle unloading defaults to 30 minutes, with 5, 10, 30 minutes and Never available.",
      },
      {
        title: "Watch real download progress",
        description:
          "Model downloads report incoming bytes throughout each file. Preparing and unpacking show activity instead of an invented percentage.",
      },
      {
        title: "Messages leave on their own",
        description:
          "Errors, recovery notices and confirmations stay for five seconds, then fade. Recovery details remain available on Home and in History where applicable.",
      },
      {
        title: "A more precise sidebar",
        description:
          "A raised icon follows the sliding selection well. The microphone button, page toggle and card shadows keep consistent placement and depth.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.5.1-build.130",
    },
  },
  {
    id: "0-5-0",
    version: "0.5.0",
    date: "2026-10-02",
    title: "The app takes a new shape",
    changes: [
      {
        title: "One material across the window",
        description:
          "Rounded page islands, raised cards and controls, recessed selections and a neutral Home waveform share the same light and shadow in both appearances.",
      },
      {
        title: "Navigation moves with you",
        description:
          "The selected sidebar well slides between pages. The carved brand mark and opaque window chrome complete the new interface.",
      },
      {
        title: "Keep English in English",
        description:
          "Chinese script hints are sent only when Chinese is selected, avoiding unwanted translation during automatic speech-language detection.",
      },
      {
        title: "Quieter clipboard confirmations",
        description:
          "Clipboard confirmations dismiss automatically. The following 0.5.1 release extends timed dismissal to all HUD messages.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.5.0-build.119",
    },
  },
  {
    id: "0-4-6",
    version: "0.4.6",
    date: "2026-10-01",
    title: "Keep the words you just said",
    changes: [
      {
        title: "Keep past dictations out of new ones",
        description:
          "Refinement separates context from the current transcript and checks fidelity to reduce reused sentences and unintended translation.",
      },
      {
        title: "A compact menu and clearer selection",
        description:
          "Long dynamic menu titles fit within the menu width, while the active sidebar destination sits in a deeper recessed well.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.4.6-build.100",
    },
  },
  {
    id: "0-4-5",
    version: "0.4.5",
    date: "2026-10-01",
    title: "Support editors without an exposed caret",
    changes: [
      {
        title: "Paste through the focused app",
        description:
          "Editors that do not expose an accessible text caret can use the app-window paste path, while changed destinations still trigger recovery.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.4.5-build.95",
    },
  },
  {
    id: "0-4-4",
    version: "0.4.4",
    date: "2026-10-01",
    title: "Read the whole error",
    changes: [
      {
        title: "Make room for diagnostics",
        description:
          "The recording capsule expands to show complete error and recovery messages. Oversized messages scroll within the screen.",
      },
      {
        title: "Copy the full message",
        description:
          "A trailing Copy Message action copies the diagnostic without taking focus from the app you were using.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.4.4-build.93",
    },
  },
  {
    id: "0-4-3",
    version: "0.4.3",
    date: "2026-10-01",
    title: "Follow you between apps",
    changes: [
      {
        title: "Wait for the destination to settle",
        description:
          "Glyvox waits for the selected app, text field and caret when an app switch is in progress. Transient focus reads can settle before delivery.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.4.3-build.91",
    },
  },
  {
    id: "0-4-2",
    version: "0.4.2",
    date: "2026-09-30",
    title: "A single, safer paste path",
    changes: [
      {
        title: "Avoid conflicting insertion attempts",
        description:
          "Text delivery uses one normal paste path instead of a speculative Accessibility write followed by paste.",
      },
      {
        title: "Preserve text during cancellation",
        description:
          "If cancellation happens after delivery begins, the dictated text remains on the clipboard long enough for the destination to read it.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.4.2-build.90",
    },
  },
  {
    id: "0-4-1",
    version: "0.4.1",
    date: "2026-09-30",
    title: "More reliable everyday dictation",
    changes: [
      {
        title: "Leave unselected iPhones disconnected",
        description:
          "Opening the microphone picker previews a Continuity microphone only when it is selected, including through System Default.",
      },
      {
        title: "Follow History with accessibility",
        description:
          "Visible timestamps follow timeline navigation, and offscreen entries leave the accessibility representation when you return to the top.",
      },
      {
        title: "Recover focus and provider failures",
        description:
          "Insertion waits for editor focus and selection. Claude failures preserve the original transcript with an actionable diagnostic; the License sheet uses fewer controls.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.4.1-build.86",
    },
  },
  {
    id: "0-4-0",
    version: "0.4.0",
    date: "2026-09-30",
    title: "A guided first dictation",
    changes: [
      {
        title: "Set up by doing",
        description:
          "Optional onboarding walks through permissions and speech setup, then lets you try a real dictation.",
      },
      {
        title: "Trial and activate the official build",
        description:
          "Official builds add a user-started, full-feature 14-day trial and license activation. Self-built editions remain fully unlocked.",
      },
      {
        title: "Keep long text inside History",
        description:
          "Long transcripts and text selections stay within their cards. The recording capsule fits its label and fades after successful delivery.",
      },
      {
        title: "An explicit open-source license",
        description:
          "The repository adopts GPL-3.0-only, with the license linked from the website.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.4.0-build.79",
    },
  },
  {
    id: "0-3-0",
    version: "0.3.0",
    date: "2026-09-28",
    title: "Local intelligence, replay and automation",
    changes: [
      {
        title: "Refine with Apple Intelligence",
        description:
          "On supported Macs running macOS 26 or later, an on-device Foundation Models session cleans up each dictation. Unavailable or failed refinement preserves the raw transcript.",
      },
      {
        title: "More ways to hear and review speech",
        description:
          "Parakeet TDT v3 joins local speech recognition. Optional live transcription previews show provisional words while recording.",
      },
      {
        title: "Save and replay audio",
        description:
          "Opt in to retaining dictation audio, replay it from History, and retry transcription from the saved recording.",
      },
      {
        title: "Connect dictation to your workflow",
        description:
          "Start and stop through Shortcuts, and send delivered text to a configured script.",
      },
      {
        title: "Better text fidelity and History",
        description:
          "Refinement corrects terms while preserving literal text. History bounds work during scrolling, adds calendar dates to its timeline, and gains progressive header blur.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.3.0-build.65",
    },
  },
  {
    id: "0-2-0",
    version: "0.2.0",
    date: "2026-09-26",
    title: "New speech controls and a refreshed interface",
    changes: [
      {
        title: "Check your connection",
        description:
          "Test API access for Soniox, Groq, ElevenLabs, OpenAI and Deepgram before you dictate. OpenRouter adds model and provider controls.",
      },
      {
        title: "Compare supported speech models",
        description:
          "Browse provider models with pricing and available quality and speed information linked to official documentation. Unpublished metrics stay marked.",
      },
      {
        title: "A refreshed native interface",
        description:
          "A collapsible sidebar, live microphone meters and a scrolling History timeline join consistent settings and model lists.",
      },
      {
        title: "Recover interrupted work",
        description:
          "Recording prerequisites are checked before capture. Failed speech audio stays available to retry or discard, and refinement errors preserve the raw transcript.",
      },
      {
        title: "A version for the feature release",
        description:
          "This release carries the same feature set as 0.1.9 build 44 under a new minor version. Its installer uses Apple Development signing and is not notarized.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.2.0-build.46",
    },
  },
  {
    id: "0-1-9",
    version: "0.1.9",
    date: "2026-09-26",
    title: "Desktop controls take shape",
    changes: [
      {
        title: "Choose and preview a microphone",
        description:
          "The microphone overlay adds a live input-level preview. Sidebar and profile controls become more compact across this series of builds.",
      },
      {
        title: "Edit the shared refinement rules",
        description:
          "Base prompt editing joins profile customization, so shared instructions can be saved or restored.",
      },
      {
        title: "A website and branded installer",
        description:
          "The Astro website and a custom drag-to-Applications disk image join the project. Later builds in this series lead into the 0.2.0 feature release.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.1.9-build.44",
    },
  },
  {
    id: "0-1-8",
    version: "0.1.8",
    date: "2026-09-23",
    title: "Make writing profiles your own",
    changes: [
      {
        title: "Edit, duplicate and reset",
        description:
          "Profiles gain an open editor, inline renaming and duplication, including Verbatim behavior. Shared rules offer Save, Cancel and Restore Defaults.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.1.8-build.12",
    },
  },
  {
    id: "0-1-7",
    version: "0.1.7",
    date: "2026-09-23",
    title: "Fewer interruptions during setup",
    changes: [
      {
        title: "Ask for key access deliberately",
        description:
          "Page navigation and background checks stop requesting Keychain approval. Protected keys get an explicit access action, and denied reads preserve saved credentials.",
      },
      {
        title: "Capture the selected input channel",
        description:
          "Microphone capture uses the chosen channel. Releasing the shortcut while permission is pending prevents a delayed recording from starting.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.1.7-build.10",
    },
  },
  {
    id: "0-1-6",
    version: "0.1.6",
    date: "2026-09-22",
    title: "More refinement providers",
    changes: [
      {
        title: "Use Cerebras or Groq",
        description:
          "Choose Cerebras or Groq for text refinement independently of your speech-recognition provider.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.1.6-build.8",
    },
  },
  {
    id: "0-1-5",
    version: "0.1.5",
    date: "2026-09-21",
    title: "A stable identity for updates",
    changes: [
      {
        title: "Keep signing consistent",
        description:
          "Certificate-signed releases replace the earlier ad-hoc identity. The update process checks signing continuity; upgrading from older builds may require granting permissions again.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.1.5-build.7",
    },
  },
  {
    id: "0-1-4",
    version: "0.1.4",
    date: "2026-09-21",
    title: "Recover microphone interruptions",
    changes: [
      {
        title: "Resume a disrupted input",
        description:
          "Microphone capture recovers from input interruptions, alongside more consistent spacing across settings.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.1.4-build.6",
    },
  },
  {
    id: "0-1-3",
    version: "0.1.3",
    date: "2026-09-21",
    title: "Separate development and installed apps",
    changes: [
      {
        title: "Recognize the right app",
        description:
          "Development and installed builds use separate identities, with refreshed permission state so access checks apply to the intended app.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.1.3-build.5",
    },
  },
  {
    id: "0-1-2",
    version: "0.1.2",
    date: "2026-09-21",
    title: "Respect the system microphone",
    changes: [
      {
        title: "Preserve the selected route",
        description:
          "Capture keeps the system microphone route instead of unexpectedly replacing the input you chose.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.1.2-build.4",
    },
  },
  {
    id: "0-1-1",
    version: "0.1.1",
    date: "2026-09-21",
    title: "The first packaged builds",
    changes: [
      {
        title: "Remember your microphone choice",
        description:
          "Microphone defaults become part of setup, and locally built releases arrive as a DMG with a signed Sparkle update feed.",
      },
    ],
    source: {
      label: "Source code",
      url: "https://github.com/ixchen0123/glyvox/tree/v0.1.1-build.3",
    },
  },
  {
    id: "initial-source",
    date: "2026-09-18",
    title: "Glyvox is on GitHub",
    changes: [
      {
        title: "Speak into the app you use",
        description:
          "Hold a shortcut, speak and release to insert text at the cursor. Glyvox stays in the menu bar between recordings.",
      },
      {
        title: "Choose each step independently",
        description:
          "Use local or cloud speech recognition and choose refinement separately. Editable writing profiles, vocabulary corrections and local History are part of the source build.",
      },
    ],
    source: {
      label: "Initial source",
      url: "https://github.com/ixchen0123/glyvox/commit/be8c7e134de1cc5749072f7eaedff5f66b5845a0",
    },
  },
];

/**
 * A language's release notes, by entry id: the same titles and changes, in
 * the same order, as the English entries above (src/locales/<code>/changelog.ts).
 */
export type ChangelogText = Record<
  string,
  {
    title: string;
    changes: { title: string; description: string }[];
    /** One per English `thanks` item, in order: what follows the name. */
    thanks?: string[];
  }
>;
