# Accessibility

This document covers two topics: the macOS Accessibility *permission* that
dictation needs to insert text (the first sections), and how the app itself works
with assistive technologies and display settings (see
[Assistive technologies and display settings](#assistive-technologies-and-display-settings)).

macOS grants access to a particular app identity. Two switches labelled Glyvox
do not prove that the currently running binary is trusted. Glyvox asks macOS about
its own process; it must never treat an earlier prompt or a saved preference as
permission.

`AccessibilityAccess` is the only code that asks, and it has three answers. From
macOS 27.3 a person can allow only some apps. `AXIsProcessTrusted()` may still say yes
then, but event tap shortcuts (modifier keys alone, fn or a Trigger Delay) hear nothing
and keys pasted into any other app disappear without a word. Glyvox therefore asks
about all apps (`kAXTrustedCheckTargetAllApplications`). Earlier systems answer only
`full` or `none`. With `someApps`:

- Setup is not complete. Home, Settings, diagnostics and `glyvox doctor` say so and
  explain the fix. The recording window mentions it once per launch, unless it shows
  live text. Launch still opens the main window for anyone who finished setup or has a
  dictation delivered to another app in History, when nothing else is missing. Setup's
  practice does not count. Others see setup, which does not open by itself again after
  Set Up Later.
- Recording is not refused, and an ordinary key combination works as before. A shortcut
  that needs the event tap says that it does not respond; the tap is still tried, so a
  wrong answer from macOS never costs a working shortcut.
- Before pasting, `mayControl` asks about the destination's bundle ID. After a clear no
  from an app that also refuses to be read, nothing is posted: the text stays on the
  clipboard and History keeps the reason (`appNotAllowed`). Any other answer pastes, and
  the read-back decides. The destination is read either way: for an app set to Ask First,
  macOS asks the person only when it receives such a request.

The first call in a process takes about 13 ms, like `AXIsProcessTrusted()`, and
later ones under 0.1 ms. Do not use `CGPreflightPostEventAccess()`: it takes about
12 ms every time and can keep the answer it gave at launch.

## Add the running copy

The page in System Settings → Privacy & Security depends on the system
(`AccessibilityPage`): Accessibility before macOS 27, Device Control and Data Access on
27.0 to 27.2, and System & App Protection Override from 27.3, where Accessibility is a
different page. Enable Glyvox if listed. If it is missing, click +, drag the icon from
the guide into the file picker and click Open.

From macOS 27.3, choose Override System Protections: with Choose Apps, the default
shortcut does not respond and pasting works only in the chosen apps. The override grants
full control of the Mac and access to its data, and macOS warns about both. Click OK on
all five items, then Allow System & App Protection Override, and enter the login
password. If only some apps were chosen earlier, click ⓘ next to Glyvox and turn on
Control Your Entire Mac and All Apps; without that switch, remove Glyvox with − and add
it again. A new grant should work at once; Try It offers Reopen Glyvox when the shortcut
does not arrive. See [Apple’s explanation](https://support.apple.com/en-us/149699).

## Recover an existing installation

On the affected Mac:

1. Quit all running copies of Glyvox, including development builds.
2. Install the GitHub release in Applications and eject its DMG.
3. In System Settings → Privacy & Security, open the page for this macOS version (see
   Add the running copy), turn off the old Glyvox entries and remove them using the
   minus button.
4. Use the plus button to add the installed copy in Applications and enable it.
5. Open that same app. Home should show Accessibility allowed and the shortcut
   should become active. Hold the actual dictation key to verify capture and
   insertion in another app.

Removing an Accessibility entry does not remove application settings, models,
credentials, or history. Do not reset all apps' permissions or modify TCC.db.
On a managed work Mac, an organization policy may control the setting; involve
the administrator if it is locked or the above recovery fails.

## Reset permissions and remove local app copies

From the repository root, preview the exact bundles first:

```sh
swift scripts/purge-glyvox-apps.swift --dry-run
```

Then run `swift scripts/purge-glyvox-apps.swift` to quit running copies, reset
Accessibility for the release and Debug bundle IDs, and remove verified Glyvox
app bundles. It also handles the legacy Transcribar identity when that app is
still installed. The script searches Applications, Xcode build products, and
Spotlight results, and removes local copies under this user's home directory,
`/Applications` or a build folder that DerivedData links to another volume. It does not touch models, history, settings, credentials,
cloud storage, or other users' Accessibility permissions. An app in
`/Applications` may also be used by other accounts. Run the script as the normal
user, without `sudo`.

Apple's per-bundle `tccutil` reset may not remove an older path-based entry from
the Accessibility list. Remove any such entry manually in System Settings with
the minus button. Do not edit TCC.db or reset other apps' permissions.

Home and Settings expose a setup sheet with the running app's location,
Show in Finder, a live recheck, and Copy Diagnostics. Diagnostics include only
OS/app versions, bundle ID, signing identity, permission status, and paths of
running Glyvox copies. Copying is user initiated and uploads nothing.

## Build identities

| Build | Bundle ID | Display name | Public updater |
|---|---|---|---|
| Release | `com.ixchen.glyvox` | Glyvox | Enabled |
| Debug | `com.ixchen.glyvox.debug` | Glyvox Debug | Disabled |

Debug now has its own UserDefaults domain and asks for its own permissions.
The existing shared model/history directory and Keychain service are unchanged.
Debug does not install official updates. Publishing or rebuilding while it is
running leaves the old core and UI libraries in memory. For a repeated bug,
run `scripts/verify-running-app.py --app <intended-app>` before treating an on-disk
version or a successful build as proof of the running code. The read-only check
rejects duplicate copies and mismatched loaded library UUIDs. Quit normally and
relaunch the intended copy; verify its own Accessibility status after restart.
Older debug copies with the release or legacy bundle ID must be quit and their
stale Accessibility entries removed once. The app cannot transfer their grants.

Releases through 0.1.4 were ad-hoc signed. Their designated requirement was a
`cdhash`, so a changed binary did not match the previous build's identity. This
caused the enabled-but-untrusted state after Sparkle updates; UI refreshes and a
separate Debug bundle ID could not fix it.

Starting with 0.28.1, the local release workflow signs with the pinned Developer
ID certificate (0.1.5 through 0.28.0 used Apple Development; the withdrawn 0.28.1
used another team) and verifies its default designated requirement, team,
bundle ID, certificate and validity before packaging and again inside the DMG.
An absent certificate or incompatible signature blocks the release. Existing
ad-hoc permissions cannot be transferred by the app: use the recovery steps above
when moving from 0.28.1 or earlier, and approve Microphone again if requested.
Subsequent compatible certificate-signed updates retain the same signing identity.

The Developer ID requirement names the team rather than one certificate. The
certificate expires January 18, 2028 and the release gate stops 30 days before
expiry. Renewal must explicitly verify compatibility with the previous designated
requirement, or document the permission migration. The changes made in 0.28.1 and 0.29.0 are
reviewed in [Signing and notarization](updates.md#signing-and-notarization).

Sparkle's Ed25519 signature authenticates updates but does not establish macOS
permission identity. Never use an identifier-only designated requirement to try
to preserve grants; that would discard the signer binding. Never edit TCC.db or
silently reset all permissions as part of an update.

## Insertion warnings with permission granted

"Destination changed" means the captured app, window, field or selection no
longer matches. "Couldn't identify the destination app" means no frontmost app
could be captured when recording began. Both preserve the text on the clipboard
for manual paste. The HUD then says only "Dictation copied. Press ⌘V to paste.", or "Dictation copied"
when a paste was posted but not confirmed and may have arrived; the reason is kept
in History's diagnostic and the log.

Some editors draw their own text and expose no caret through Accessibility:
Zed, Warp and other GPU-rendered terminals report no focused element, a
container without selection attributes, or a text role without a readable
range. Such destinations are verified at the app level: the same process must be
frontmost, keyboard focus must not belong to another process, and the focused
window must match when the app reports one. Then they receive the same single
paste. Capture logs `capture: app window` with the kind of app, whether it draws
its own text, the focused role, selection status, window availability and web
attribute result, never field contents. The app's own identifier is private.

Target capture also checks system-wide focus, verifying that the field belongs
to the original process, and accepts one valid `AXSelectedTextRanges` entry when
the singular attribute is unsupported or has no value. Missing, malformed,
multiple or changed selections cannot authorize insertion. If the editor is not
exposed, capture requests [Electron's documented `AXManualAccessibility`
attribute](https://github.com/electron/electron/blob/main/docs/tutorial/accessibility.md)
and keeps waiting, within the 1.5-second capture deadline, for its field and
caret. Native editors also get a readiness wait when they reject that web
attribute, but once their caretless focus stays unchanged for 250 ms capture
accepts the app-level target so recording is not delayed. Such a target can only
be confirmed for apps that expose a caret, or in a web area read as described below. Only
Google's hidden input, also below, and editors that draw their own text,
listed once in `TextInserter.selfDrawingEditorBundlePrefixes`, report their paste
as sent unverified; any other caretless app keeps the transcript on the clipboard
with a recovery notice. Terminal and iTerm2 publish a caret and go through every
check, but the program inside them may fold, wrap or redraw a paste, so one that
cannot be read back is sent unverified too (`caretTerminalBundlePrefixes`). The
terminal inside VS Code, Cursor and other apps built on xterm.js focuses a hidden
text area that empties itself on every paste, while the editor beside it can be
read back. Capture therefore asks the field, never the app, for its web classes
(`AXDOMClassList`), once and within the same limits. Only the exact class
`xterm-helper-textarea` counts, and a failed read leaves an ordinary field. Such a
paste is sent unverified at once, the clipboard keeps its two-second receiver
window, and a requested Return waits for that window. JetBrains terminals, web
terminals in Firefox and hterm offer no such sign and keep the recovery notice.

Google Docs, Slides and Sheets draw their own text and keep the focus in a hidden input
that never shows a paste. A field that answered the class question is therefore asked
once for its element ID (`AXDOMIdentifier`), also when it exposes no caret. In Sheets the
input has the ID `waffle-rich-text-editor` and holds only line breaks while a cell is
selected. A cell that is being edited shows its text and is read back like any field. In
Docs and Slides the ID `docs-texteventtarget-descendant` belongs to an empty element
beside the input. Chromium browsers report that element as the focused one only with the
page's own screen reader support on, which is off for most people. For a field without an
ID, Glyvox therefore reads its parent, and only when that is a web area with at most four
children, the IDs of those children: at most six requests that share 200 ms. Only the
exact IDs count, never a translated label or an address. The paste is then sent
unverified, with the same receiver window.
Without a caret the input must still hold the focus just before the paste. Return is
never pressed in either input, whatever asked for it, because it would add a line or
leave the cell, and an edit of selected text there still says that nothing confirmed it.

The body of a message in Mail is one editable web area (`AXWebArea`), to which WebKit
gives no caret and no value, only text markers. When a caretless target's focus has
that role, in any app, Glyvox reads the body's length and then its text through
those markers, once just before the paste and again while it waits for confirmation.
The paste is confirmed only if the same body, still focused in the same window, now
holds the words more often than before and changed in one place by about their length.
A web page without a focused field has the same role and ignores the paste, so
finding the words is never enough, and that page keeps the recovery notice. A body
over 50,000 characters is not copied out of its app, all requests of one reading share
200 ms, and a body that cannot be read in time keeps the recovery notice too. Its text
stays in memory until the paste is decided; it never reaches logs, History or
refinement. Return never follows such a paste.

Before delivery, wait
for the original destination even if the app is already frontmost. Individual
AX calls retain their 300 ms timeout.

Cursor insertion uses one normal paste command after checking the captured app
and, when the editor exposes them, its field and selection. Both old `auto` and `paste` preferences use this path.
The command is ⌘ and the key that types V on the keyboard layout in use, since Dvorak and
Turkish F have V elsewhere (`PasteKey`, AD-443).
Settings no longer offers an AX-write mode. Glyvox does not attempt an
`AXSelectedText` write before pasting: some editors advertise that attribute as
writable but cannot verify a replacement.

A posted command does not confirm delivery. Glyvox waits up to two seconds
(Chromium-based apps publish their accessibility tree after rendering, so a
busy Electron window can show the text later than one second) for the
expected replacement text in the original field, using its full value
or the inserted UTF-16 range and resulting caret. These read-only checks remain
local and do not supply refinement context. Only confirmation reports success,
starts the HUD fade and permits restoration of the previous clipboard after
the one-second handoff delay. Confirmation and handoff survive cancellation.
Line endings, runs of line breaks (ProseMirror editors such as Claude, ChatGPT
and Codex drop blank lines from pasted text), curly quotes and non-breaking
spaces count as the same text; any other difference stays unconfirmed. Each
undelivered result carries an `InsertionFailure` code (destination changed,
caret moved, paste ignored, text differs and so on) that the log and the local
delivery counters in `speed-metrics.json` record, never with any text.

A dictation that began without a caret looks for a field again just before delivery, so
clicking one after starting still works. Text selected in a field found that way was never
meant to be replaced (AD-261): the dictation is copied, the notice does not ask for ⌘V, and
History gives the reason. The same holds when such a selection becomes readable only at the
paste. An edit never looks for another field and is copied when its own cannot be recognized.

Ignored, partial, slow or unobservable pastes keep the dictated text on the
clipboard and show "Dictation copied", with "Paste couldn't be confirmed" as
History's diagnostic. Caretless terminals still receive one paste;
the lack of read-back prevents false success, not the initial attempt. History
retains the final text and diagnostic without marking delivery successful.
Before it pastes, Glyvox reads what the clipboard holds, to put it back afterwards. An app
may produce a copied picture, table or format only when somebody asks for it, and macOS
waits for that app without a limit. `ClipboardReader` therefore asks on threads of its own
(AD-447): Glyvox goes on working, Esc and Quit still cancel the paste, and a cancelled
dictation is saved in History as Cancelled before delivery. Something copied meanwhile is
read instead. After five seconds in all the words are pasted anyway, and the old clipboard
returns with what arrived. Only when nothing of an item arrived does the recording window
say that it couldn't be restored and has to be copied again.

There is never a second automatic paste. Newer clipboard contents are preserved;
the notice then directs recovery to History. A failed clipboard write never
claims that text was copied.

`TextDeliveryRegressionTests` calls production `captureTarget()` and `insert()`
together through an injected OS boundary and private pasteboard. Cases cover
both saved insertion preferences, unavailable AX values, native/web focus,
changed destinations, dropped/partial/delayed paste, cancellation, clipboard
ownership and context-off/refined pipeline delivery to History.

Both `pnpm test:local` and release preparation inspect the actual xcresult with
`verify-insertion-regressions.py`. Every mandatory insertion case must execute
and pass; missing, skipped and failed cases block the run. Release preparation
also checks live TextEdit and Chrome insertion for both persisted preferences.
`verify-live-insertion.py` requires the actual resulting text, one callback, no
warning and binary hashes matching the exact committed Debug build. The release
manifest records this acceptance, or the stated reason it was unavailable. See
`docs/local-e2e.md`.

## Implementation

`SystemPermissions` publishes live Accessibility and microphone state. It polls
without prompting, refreshes on activation and wake, and refreshes after an
explicit request. A prompt is asynchronous, not a successful grant. The hotkey
service retries after a grant and stops its monitor after revocation. A trusted
process with a failed event tap gets a shortcut error, not a permission error.
Text insertion and context reading retain their checks at the point of use.

Tests cover changes without hotkey activity, revocation, asynchronous prompts,
observable view invalidation, and fresh-process state. They cannot prove that
permissions survive an update on another Mac.

References:

- [Apple requirements and privilege continuity](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)
- [Apple code-signing identity and designated requirements](https://developer.apple.com/library/archive/technotes/tn2206/_index.html)
- [Apple DTS on ad-hoc signing and TCC](https://developer.apple.com/forums/thread/125438)
- [Apple Developer ID distribution](https://developer.apple.com/developer-id/)
- [Rectangle's Accessibility recovery procedure](https://github.com/rxhanson/Rectangle#try-resetting-the-macos-accessibility-permissions-for-rectangle)

## Assistive technologies and display settings

Audited October 2026 (AD-078) on macOS 27 with the macOS 27 SDK, by code review
and by reading the accessibility tree of the app's own windows. VoiceOver itself
was not turned on and no system accessibility setting was changed; the live
walkthrough below is still required.

### Text size

Settings > Appearance > Text size offers Default, Large and Larger, which multiply
every shared text style by 1.0, 1.12 and 1.24. Default keeps the design sizes.
Views set type through `.appFont(TextStyle)` (`Sources/App/Views/Typography.swift`);
the window root and every sheet presented from it inherit the scale, and History
transcripts remeasure their six-line bound with the scaled AppKit font.

macOS gives SwiftUI no Dynamic Type for app text: on macOS 27, `Font.body` and
`NSFont.preferredFont(forTextStyle: .body)` stay 13 pt for every
`dynamicTypeSize`, and the environment reports `.large` by default. The
System Settings per-app text size applies only to apps Apple names there and has
no public API. Glyvox therefore scales its own tokens. If SwiftUI ever reports a
larger `dynamicTypeSize`, the app uses the larger of that and the user's choice
(`.xLarge` = Large, `.xxLarge` or more = Larger); this path could not be exercised
without changing system settings.

Not scaled: SF Symbols and brand marks (fixed point sizes, aligned by their rows),
the recording HUD (its 82 by 22 well and 34-point capsule are fixed), the native
menu-bar menu, the onboarding key-cap artwork and the Settings HUD previews,
which must match the real HUD.

### VoiceOver audit

`--render-window a11y-audit <dir>` (Debug, with `--e2e-local`) opens every page,
the microphone overlay, the collapsed sidebar, all six onboarding steps and the
transcript editor at Default and Larger, walks the real accessibility tree, writes
one dump per surface and fails on:

- an interactive element (button, switch, slider, picker, menu, text field, link,
  disclosure) without a name; a placeholder does not count;
- a control named after an SF Symbol ("Up and down chevrons", "Ellipsis");
- a visible image without a name, or an element without a role;
- missing expectations: page titles and section titles are headings, the Home
  period filter is a named menu with its choice as value, Text size exposes one
  Selected option, and History cards are named groups.

Findings fixed in this audit:

| Finding | Fix |
|---|---|
| `accessibilityHidden(activeOverlay != nil)` emitted `hidden(false)`, which re-exposed every self-hidden decorative surface below it (sidebar well, island, control faces) as unnamed `AXUnknown` elements | `accessibilityHidden(true, isEnabled:)` for conditional hiding |
| Menus took an SF Symbol's description as their name; AppKit ignores SwiftUI's hidden flag on symbols inside a menu label | Page filters draw a plain template chevron; icon menus name the image itself |
| Status dots, level meters, app shares, key caps, illustrations, model metrics and the single onboarding speech choice were labelled but role-less | Image, level-indicator (`ProgressView` representation) or static-text roles; the speech choice keeps its button role |
| Vocabulary, Base URL, model ID and API key fields were named only by placeholders | Explicit labels |
| Playback sliders read a raw number of seconds; the visible time duplicated it | `SoftSlider(valueDescription:)` reads "0:12 of 1:05"; the duplicate text is hidden |
| Segmented options exposed only the selected trait | Selected / Not selected values, like the theme tiles |
| Section titles were plain text; History card actions (Copy, Details, Delete) had no context | Section titles are headings; each card is a group named by its time, app and status |
| Geometric order read the page heading before the sidebar | The sidebar has a higher sort priority: sidebar, sidebar toggle, page heading, page content |
| The search field's tooltip attached to its decorative surfaces | The tooltip belongs to the text field |

Already correct and kept: the sidebar destinations (selected trait, tooltips),
the microphone button; `SoftSwitch` (a native toggle representation with
its value); `SoftSlider` (adjustable, arrow keys); `SettingsNumberStepper` buttons and typed
field; Home waveform bars (buttons named by app and time, value with words, speed
and expansion); model rows (one "Use …" button per row with Selected value,
separate rating text and Download/Delete buttons, native `List` rows); the History
timeline (headings per day, Jump to dictation buttons, the current entry
selected, rotor entries and evicted timestamps removed, asserted by the History
navigation fixture); recovery notices (message and actions in reading order,
asserted by the native-ui fixture); and modal overlay focus return.

The recording window never takes focus, so VoiceOver is told what to read (AD-422): why
a dictation failed, was not sent or still has to be pasted, each line once and also with
Recording window set to None. Ordinary results are not read. It also reads why a
recording stopped at its limit, and what Esc or an ignored shortcut press did. Nothing
is read while a microphone is open, since the recording would contain it; for someone
who is away, the message is read when they are back. `SpokenMessageTests` checks this
without a sound.

### Increase Contrast, Reduce Motion and Reduce Transparency

- Increase Contrast: raised surfaces, inset tracks, wells, the island and
  `RowDivider` already strengthened their edges. Added: an edge on status dots,
  pill tags (with primary text) and the Home hero; darker empty cells in level
  meters and model rating meters; near-full-strength muted text; visible
  unselected model indicators. Renders accept `GLYVOX_RENDER_CONTRAST=1`
  (high-contrast appearance plus SwiftUI's increased contrast). Native `List`
  rows take contrast from the system rather than from a render override, so their
  Increase Contrast look is verified by code review only.
- Reduce Motion: every spatial animation has a branch. Added for the Home
  readiness disclosure, overview updates, sidebar collapse and settings
  disclosures. Opacity fades remain. The sidebar well, segmented thumbs,
  switches, waveform entrance, onboarding demonstrations, download progress, HUD
  motion and previews already had branches. `GLYVOX_RENDER_REDUCE_MOTION=1`
  sets the environment in renders.
- Reduce Transparency: the progressive header blur becomes the opaque island
  color, and translucent live text styles become opaque; overlays and sheets
  are always opaque.
  `GLYVOX_RENDER_REDUCE_TRANSPARENCY=1` sets the environment in renders.

### Manual VoiceOver walkthrough (required)

The audit proves names, roles and values exist; it cannot judge how VoiceOver
speaks or navigates them. A person must run this with VoiceOver on (Command-F5)
before claiming the app is VoiceOver-ready:

1. Navigate the sidebar with VO-arrows: brand, seven destinations (current one
   announced as selected), microphone (with device), footer. Open the
   microphone overlay; each device reads its name and input level; Escape returns
   focus to the microphone button.
2. On each page, use the rotor's Headings list: the page title and every section
   title should appear.
3. Home: the period filter reads "Statistics period, All time, pop-up button";
   interact with the waveform and activate a bar; the transcript appears and
   Escape closes it.
4. Settings: toggle a switch, change Text size and confirm the window rescales without losing the scroll position,
   use the search field, and step a numeric setting.
5. Models: move through table rows, select a model, start and cancel a download,
   and move the Temperature slider with VO-arrows.
6. History: jump with the timeline buttons; each card announces its time and app
   before Copy, Details and Delete; play a kept recording and seek with the slider.
7. Onboarding (Settings → Permissions → Guided setup): every step's controls, the key caps' pressed
   state while holding the shortcut, and the practice field.
8. A sheet and a destructive confirmation: focus lands inside the sheet and
   returns to its trigger.
9. Recording window: hold the shortcut for five seconds without speaking.
   VoiceOver reads once why nothing was pasted, and only after the microphone is
   off. Do the same with Recording window set to None.
   With `behavior.mute-while-dictating` on, VoiceOver is silent too while the microphone
   records. Restoring the sound is asked for before anything is announced; listen for a
   first word that is cut off.
10. Repeat 1–4 at Text size Larger, with Increase Contrast, Reduce Motion and
   Reduce Transparency each turned on in System Settings.
