# Data cleanup and reset

Settings has four independent actions with a native confirmation. A preview
shows how many dictations, transcripts (every version) and recordings there are and
the estimated managed bytes before confirmation. A failed
preview retries the preview, never the deletion. Cancel is the default action.
Shortening dictation retention also asks before removing older audio.
The audio size is everything audio cleanup deletes: saved recordings, unfinished
imports and recordings, the transcription queue's copies and those that an interrupted
`glyvox` command left (`ManagedDataFiles.audioBytes`). Only saved recordings are counted
one by one, so the confirmation says when the size includes the others. The command line's `cleanup
preview` shows the same numbers.

| Action | Deletes | Preserves |
|---|---|---|
| Remove History | Text, context, statistics, pending text saves, remembered meeting speaker names, and the transcription queue's finished jobs and held results | Independent recording assets, files still waiting in the queue, settings and models |
| Remove Audio Files | Managed audio, in-memory recovery samples, the queue's copies of its files and copies that an interrupted `glyvox` command left in `Control/Staging`; unfinished files become cancelled | Saved and pending text, the job list with its results, settings and models |
| Remove History and Audio Files | Both preceding scopes, with every queued job | Settings, profiles, vocabulary, keys, models and permissions |
| Reset App | Both scopes, app files/models/caches, preferences, profiles, vocabulary, every Keychain item under the app's services, current app permission decisions and the login item | Installed app, external originals and exported copies |

Reset targets the shared Glyvox app-data directory. It clears preferences for
Glyvox, Debug and legacy Transcribar and marks legacy import complete, so old
preferences cannot return. Credential removal enumerates attributes only and
deletes every account under the current and legacy services without reading secret
values. Keychain interaction is disabled; refusal
is a partial failure with Retry, never a success claim. The step lists each service again
after deleting and is done only when nothing is listed. External model services and
user-owned source media are not filesystem deletion targets.

`DataCleanupCoordinator` records a fixed scope and completed steps in `cleanup.json`.
The file is private, atomically replaced and synchronized. Each step is idempotent;
Retry skips completed steps, including after relaunch. Nothing is deleted before the
journal is on disk: when it cannot be written, as on a full disk, the cleanup never
began, Settings says that nothing was deleted and Glyvox goes on working. The journal
also holds what the person has to be told at the end (`Notes`: audio or copies a
provider may keep), so it is still said when the app was opened again in between.
SQLite, files, Keychain and TCC are separate effects, not one rollbackable
transaction. Errors name what is removed and what is still to remove, and preserve the
journal.

Reset looks whether what it deleted is gone (AD-346), because macOS does not always say so.
`UserDefaults` reports no failure: a locked settings file keeps every setting, and where the
folder cannot be written macOS answers that the settings are gone while the file, which the
next launch reads, still holds them. `PreferenceReset` therefore compares both macOS's answer
and the file with the marks Reset leaves (`AppResetAdapters.resetMarks`). It looks right after
clearing, then follows only what was left at that moment: for up to half a second what macOS
still answers with, and for up to 13 seconds what only the file still holds. macOS writes a file
in the Preferences folder at most once in ten seconds, so after a recent change this step normally
takes that long. (A settings file elsewhere, as in the tests, is written at once.) What stays is
cleared once more and followed again; if some still stays, the step fails with Retry. Settings that were gone from both and are
written again do not count. While only the file is late, that holds for the window positions AppKit
saves and for nothing else: macOS may have read any other setting from the old file again. Clearing and
looking stay on the main thread, and waiting never holds it. `PreferenceReset` looks at names
only and logs the domain and how many are left, never a name or a value. macOS
writes only what it takes for a change, so a setting left in the file alone is set to nothing
before it is removed; without that, Retry could never succeed. Settings
left right after clearing are always logged, also when they go by themselves, and
`CleanupSequenceTests` fails on any that the test did not keep. The
data folder gets the same second round, and the login item step fails while macOS still opens
Glyvox at login, even without an error. Two effects cannot be looked at afterwards: `tccutil`
reports its own failure, and macOS may create the cache folder again at once.

A cleanup never locks Glyvox for good (AD-331). Stop Cleanup beside Retry deletes the
journal and nothing else: what was removed stays removed, the rest stays, and Glyvox
works again. It is also the way out of a journal that cannot be read. A database that
does not open refuses the three smaller cleanups before they begin; Reset goes on past a
damaged one, since its `files` step deletes the file and fails if anything stays. After
Reset, finished or stopped, `needsReopening` keeps every entry point closed, commands
included: this copy still holds the old vocabulary, profiles and settings in memory, and
saving any of them would bring all of it back.

History that was closed at launch can open later: when a cleanup is counted, when a
dictation is saved, or by any Retry (AD-345). `DictationPipeline.onHistoryOpened` then makes
the media runner, the queue and the recording controller, once, so a cleanup in the same
launch still ends the provider's copies and the queue. Work the app begins by itself
(`AppContainer.startHistoryWork`: the queue, the count of older dictations) waits until the
question is answered and the cleanup has ended. Expired audio goes with the next hourly pass.
A cleanup, or the deletion of one transcript, that finds History open without the runner or
the queue fails before it deletes anything.

A transcription batch never refuses a cleanup. Preparation first lets a delivered
dictation finish saving, then stops the queue at its last checkpoint
(`TranscriptionQueue.beginDataMaintenance`), and only then checks for other work,
sibling copies and the data lease. The queue's own content goes in the journaled
`transcriptionQueue` step, after History. It can be repeated, and it reads the saved
jobs first, because a cleanup interrupted by quitting continues before the queue has
started. Every path ends the pause: a failed preparation, a retry that succeeds and
a finished cleanup all call `endDataMaintenance`, which also starts a queue that
launch held back. While a failed cleanup is pending, the queue stays stopped. After
Reset it stays stopped until the app quits and writes no queue file into the emptied
folder.

Before deleting data, media preparation clears remote jobs and uploads while their
recovery IDs still exist, then removes staging files. It runs again on a journaled
retry while History is open: older journals do not prove that preparation completed.
Cleared IDs make this idempotent, and completed destructive phases stay skipped.
A transcript this version cannot read never blocks it for good: its IDs are read on their
own, and when they cannot be, the cleanup goes on and the result says that the provider may
keep the audio (`docs/media-transcription.md`).
A failed fresh preparation preserves documents and IDs and leaves Settings
available. A failed journaled preparation retains the maintenance fence. When
remote IDs remain, Repair Provider Access explicitly reveals the existing key
editor for their saved references; it does not reopen general data editing.
Resources whose recovery IDs were already deleted by an older completed cleanup
cannot be reconstructed by this recovery path.

Copies that dictation left at a cloud speech provider never hold up a cleanup
(`CloudCopies`, `docs/transcription-apis.md`, Deleting copies at providers). Removing
history or audio tries to delete them at once and keeps trying later. Reset tries once
more in its own journaled step, before the files and keys go, and then names each
provider that may still hold a copy and when it deletes it by itself.

Recording, the window's own media work, downloads and pending history writes must finish first. A
main-actor pipeline fence blocks all new entry points, save retry and retention.
History-only cleanup turns pending retained audio into detached assets before
forgetting its text; audio-only cleanup strips samples from pending text saves.
A dictation kept for retry survives Remove History as audio only, without its
destination, app or context. Retrying it later from Home, the menu or the command
line saves its text in History as not delivered and says so; it is never pasted and
runs no script. The audio is released only once that text is saved (AD-296).
Generation invalidation rejects late transcription callbacks. Playback stops as the
fence begins. Notifications refresh History and sidebar statistics after cleanup.

One app copy holds an exclusive advisory lease on `.glyvox-data.lock` for its
entire lifetime. A second copy using the same directory is blocked; independent
isolated directories remain usable. Cleanup and reset never downgrade the lease.
Known running sibling builds are also checked because
older versions may not implement the lease. A blocked new copy does not open or
repair shared JSON stores. The lock file survives reset so its inode remains the
coordination point. Failed reset keeps new work fenced until retry, or stop and quit.

A copy that cannot open its data directory shows Data Unavailable, without implying
that deletion is running. Quit on this sheet goes through normal model shutdown
without an unfinished-history warning for a database the copy never opened. Idle
recovery and completed-reset sheets allow AppKit termination; only active cleanup
prevents it. The delegate also refuses quitting while cleanup is running.

Reset first stops requests to online speech services that are still ending and waits at
most five seconds for them, since only they can delete a copy whose ID arrives after the
list of copies is closed (AD-423). It then ends every model load, also that of a `glyvox`
command and one that waits for a stopped load, and lets none begin again until Glyvox is
reopened (`EngineFactory.stop`, AD-480). It drains the factory lease, closes SQLite and
removes managed data. Directory roots cannot be symbolic links; child symlinks
are removed without following their targets. Audio export refuses destinations
inside the entire app-data directory, so exported copies survive full reset.

Permission reset uses `/usr/bin/tccutil reset All <current-bundle-id>` with a finite
deadline and an exact app-identity allowlist. Never use a system-wide reset, sudo or
edit TCC.db. The result screen provides the Accessibility settings link: macOS may
retain old path-based entries that the person must remove manually. Successful reset
holds the app closed to new work and offers Quit; reopening begins onboarding.

Reset also turns off Open at login through `LoginItem.remove()`. The step fails, and can
be retried, only while macOS still reports that Glyvox opens at login. Isolated containers
use an in-memory login item, so no render, fixture or test changes the Mac's Login Items.

All destructive verification uses temporary data directories, isolated preferences,
metadata/deletion doubles and fake permission steps. Render/E2E containers skip
real Keychain, TCC, preferences and cache deletion. Playback tests use silent
transports; this workflow must never produce system sound. `ResetActions` holds
everything Reset changes outside the data folder; isolated containers get `.none`.

`CleanupSequenceTests` runs random orders of adding data, asking, confirming, cancelling,
retrying, stopping, crashing at any step, quitting, locked files, damaged databases and
refusing providers through the real container. After every step it reads the raw bytes of
the folder: only what was confirmed is missing, and what a finished cleanup deleted is
nowhere and never comes back. A change to `DataCleanup.swift` or `AppDataCleanup.swift`
runs it with `GLYVOX_LONG_TESTS=1`; keep the shortest sequence of each fault as a fixed test.

Sources: [Apple: reset protected resources](https://developer.apple.com/documentation/xcode/resetting-access-to-protected-resources-in-macos),
[Apple: UserDefaults domains](https://developer.apple.com/documentation/foundation/userdefaults/persistentdomain(forname:)),
[Swift cooperative cancellation](https://forums.swift.org/t/is-task-cancellation-totally-cooperative/83100).
