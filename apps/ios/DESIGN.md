# Glyvox for iPhone: design

The Mac app's neutral neumorphism, on a phone. Neumorphism belongs to the
content; navigation belongs to the system.

## Layers

- **System layer:** `TabView` (Home, History, Transcribe, Settings), navigation
  bars, sheets, menus, search fields, `List` rows in History and Vocabulary,
  switches and pickers. They keep iOS's Liquid Glass and behavior; do not
  restyle them.
- **Content layer:** pages scroll over `MobileTheme.background`, the Mac
  island's mid-tone (0.90 light, 0.15 dark), and hold raised cards, wells and
  soft buttons. Light comes from the top left in both appearances.

## Shared with the Mac

`SurfaceShadows.swift`, `NeumorphicSurface.swift` and `NavigationStyle.swift`
are the Mac files themselves, compiled into the iOS targets. A change to them
changes both apps: build both and look at both.

`Glyvox/Design/MobileTheme.swift` translates the Mac values that cannot be
shared (they live in files that use AppKit). Change them together:

| iOS | Mac source | Values |
| --- | --- | --- |
| `MobileTheme.background` | `Theme.islandBackground` | white 0.90 / 0.15 |
| `MobileRaisedSurface` | `SoftRaisedSurface` | faces 0.90/0.18 (card), 0.91/0.20 (control); shade black 0.27/0.525; light white 1/0.09; spread ×0.5 card, ×0.25 control |
| `SoftCard`, `SoftSection` | `SettingsCard`, `PageSection` | 16-point insets, 18-point corners, sentence-case headings |
| `RowDivider` | `RowDivider` | engraved groove: shade line over highlight line |

## Phone rules

- Touch targets are at least 44 points; compact buttons keep 44 points of hit
  area around a 36-point face.
- A text button on a page uses a soft button style, and so does a button that opens a menu.
  Plain blue text is only for the system's bars and questions and a menu picker's value.
- Text uses Dynamic Type text styles, never fixed sizes; copy wraps at large
  sizes. The Mac's own Text size setting does not exist here.
- In the accessibility text sizes a row's value or control goes below its text
  (`AdaptiveRow`), a pair of buttons stacks when its labels do not fit
  (`SoftButtonPair`), and button labels wrap instead of being cut.
- The one accent, the system blue, marks the primary action, selection and
  recording. Warnings may use the system orange symbol: `IssueNote` puts it before a
  reason inside the card the reason is about, in the text's usual color.
- `RecordKey` is the only large control: a raised key with the microphone in a
  recessed socket, sunk into its well while recording.
- Model rows put their action (Download, Use, Cancel) at the trailing edge;
  the selected model shows a checkmark. Without its files it shows Download or Resume
  instead, and an `IssueNote` that it is in use.
- `APIKeyField` opens empty and closes only when the key is saved. Until the Keychain has
  answered, its row keeps its place without saying anything.
- A field outside a form uses `TitledField`: its name stays above it, and the prompt is an example.
- A control that looks the same in every row names its row for VoiceOver (`spokenName(_:of:)`).
- At the accessibility sizes a menu's chosen value is drawn by the app (`SettingPickerRow`), so
  it wraps and grows; the system's own label is cut.
- Setup's page dots have a row of their own below the pages and never lie over text.
- Home's reminder of a retiring model sits in the record card below a `RowDivider`: a neutral
  calendar, the sentences, then a button named after its page. The orange triangle is for
  problems that keep dictation from working.
- The question before an online service receives anything is the system's alert, with Agree and
  Cancel. Under a chosen service without an answer, `ConsentNote` says that nothing is sent and asks again.
- No private API: the Mac's progressive header blur is not used; the system
  scroll edge effect handles bars.

## Keyboard

The keyboard reuses `SurfaceShadows` for raised keys that sink while pressed.
One wide microphone key over `123`, the language's comma and period, space, delete
and return; the globe key appears when iOS asks for it. Status text sits above the
keys in footnote size, up to four lines. Text grows no further than the first
accessibility size: a taller keyboard would cover the text being written, as the
system's own avoids. A microphone key that cannot work yet is dimmed and flat but
still takes a press, which looks again, and the line above it names the next step
in primary text.

`123` puts ten digits and a row of nine marks in place of the status and the
microphone key (AD-368). Both pages are equally tall: the bottom row stays 44
points and the two rows above share the rest. The bottom row's keys never move; a
smaller microphone takes the place of the comma and period, returns to the first
page and acts like the large key, unless a recording waits for a retry, which is
shown first. While Glyvox listens or writes, the microphone page stays, so the
finish key and the countdown are always in view, and `123` is dimmed while it
writes. `#+=` shows
the next row of marks. Nothing is hidden behind a long press.

During a recording Cancel takes the place of `123`, the comma and the period, 136
points wide, or 88 where the comma and period have left (AD-371). It is a word,
never a cross, which the delete key beside it already shows. The first press only
sinks it and changes it to Tap Again; a second within three seconds discards the
recording. Any other key takes the question back. With VoiceOver or Switch Control
it stays until then. The status line never changes for it. On Home, Cancel stands
at the leading end of the navigation bar, far from the record key, and one press
is enough. What is under way is cancelled; a recording that was kept is discarded.

The digits and marks are about 32 points wide, like the system keyboard's: the
only exception to the 44-point rule. They are at least 44 points tall, and the
gaps between keys take touches. Where the space key would be narrower than 56
points, the comma and period leave the bottom row and stay on the second page.

`KeyboardMarks` holds the marks of each interface language, in rows of nine, with
a period in every first row for decimals. Which marks appear never depends on
what the user wrote. A third row serves people who write another language than
their interface. VoiceOver names every mark: the interface language's own form
has the plain name, and only the other width says so.

While a recording waits for a retry, a 92-point Retry key stands beside the
microphone key and the status says what happened, then what the next failure
would replace.

## Recording limit

`RecordingTimeLabel` (Home and the keyboard) replaces the running time with the
seconds left, from the moment the Mac's `RecordingLimitCountdown` gives. The
width of the first number is reserved, and for the last ten seconds the label is
inverted: a dark capsule in light mode, a light one in dark mode. The Live
Activity lets iOS count down, so it shows minutes and seconds. VoiceOver says
the reason once the microphone is closed, never during the recording.

The keyboard shows the whole reason while the text is made. Once the recording is
over it first says what became of the words, such as Dictation copied, then the
reason in one short sentence, so a large text size never cuts off the first. Home
keeps the whole reason.

## Kept recording card

Home shows it right under the record card: the orange triangle and title with
the recording's length, the reason, why it stopped if it reached its limit, Retry (primary) and Discard side by side,
the two reminders, then the speech model as a navigation row. The buttons keep
their places while a retry runs (Retrying… and Cancel) and stack when larger
text no longer fits. The reason appears only here, never again under the key.

## App icon

`scripts/render-app-icon.swift` renders the iOS icon full bleed and opaque:
Carved Wave for light, Night Wave for dark, the same wave geometry as the Mac
icon. Never hand-edit the PNGs.
