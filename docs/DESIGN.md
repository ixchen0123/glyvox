---
name: Glyvox native macOS
description: Compact navigation and an open profile editor with restrained native controls.
colors:
  prominent-fill: "rgb(5% 36% 73%)"
typography:
  title:
    fontSize: "18pt"
    fontWeight: 600
  section:
    fontSize: "14pt"
    fontWeight: 600
  body:
    fontSize: "13pt"
    fontWeight: 400
  field-label:
    fontSize: "13pt"
    fontWeight: 500
  supporting:
    fontSize: "11pt"
    fontWeight: 400
  metadata:
    fontSize: "11pt"
    fontWeight: 400
rounded:
  destination: "12pt"
  navigation: "7pt"
  editor: "8pt"
  card: "18pt"
  island: "12pt"
spacing:
  islandInset: "10pt"
  sectionTitleSpacing: "12pt"
  controlSpacing: "12pt"
  cardPadding: "16pt"
  sectionSpacing: "28pt"
  pagePadding: "24pt"
components:
  section-title:
    typography: "{typography.section}"
    minHeight: "32pt"
    textLeadingInset: "4pt"
  sidebar-destination:
    typography: "{typography.body}"
    rounded: "{rounded.destination}"
    height: "34pt"
  overlay-row:
    typography: "{typography.body}"
    rounded: "{rounded.navigation}"
    height: "32pt"
  text-editor:
    typography: "{typography.body}"
    rounded: "{rounded.editor}"
    padding: "{spacing.controlSpacing}"
  settings-card:
    rounded: "{rounded.card}"
    padding: "{spacing.cardPadding}"
    elevation: "raised, the microphone button's reach: radius 4, offset 2"
  soft-control:
    height: "28pt"
    elevation: "raised, radius 3, offset 1.5"
  soft-control-prominent:
    backgroundColor: "{colors.prominent-fill}"
    textColor: "white"
    height: "28pt"
  content-island:
    rounded: "{rounded.island}"
    inset: "{spacing.islandInset}"
---

# Design System: Glyvox native macOS

## Overview

**Creative North Star: "Codex-inspired native workspace"**

Glyvox uses compact navigation, monochrome SF Symbols and quiet selection.
Settings > Appearance > Interface style changes materials independently of the
color scheme. Flat, the default, uses solid fills and fine edges. The optional
Neumorphism style uses raised cards and controls lit from the top left. The user chose the Codex reference for the sidebar and Profiles
editor. The editor gives instructions room and places secondary actions in menus.

This record describes the built sidebar, Profiles page and its sheets as inspected
on 2026-09-23. Other native pages inherit the shared spacing and components;
their complete layouts were not redesigned. The marketing site has a separate
[design system](../apps/marketing/DESIGN.md). Release verification remains a
separate gate; these workspace captures do not establish a published release.

**Key Characteristics:**

- System typography and appearance-aware colors.
- Compact navigation with full-row selection and plain symbols.
- Open editing areas, with boundaries around editable text.
- Native menus, disclosure controls, sheets and confirmation dialogs.

## Colors

Use SwiftUI and AppKit semantic colors for the current appearance. The
frontmatter records the shared prominent-button fill; other semantic colors
remain defined by their native source rather than sampled screenshots.

### Primary

`Color.accentColor` marks focused text editors and native prominent controls.
Navigation icons and selection remain neutral. Native controls retain their
system appearance, including the accent shown in the live Save button.
Transcribe uses `SoftButtonStyle(prominent: true)` with the blue `prominent-fill`
token and white text for its primary actions. It retains the shared 8-point
control geometry and top-left lighting in both appearances.

### Neutral

In Flat, the default, `FlatPalette` sets each tone (light / dark): page 0.965 / 0.125,
card 1 / 0.175, control 0.975 / 0.235, inset track 0.925 / 0.11, selection
0.86 / 0.32 and waveform ink 0.33 / 0.77. The levels below are Neumorphism's; the
chrome is the same in both styles.

Pages sit on `Theme.islandBackground`: white level 0.90 in light mode and 0.15
in dark mode. In both appearances the island stays darker than the chrome and at
the Home hero's surface gray (0.90 light, the same gray; 0.18 dark, just above
it), so the hero and other neumorphic elements rise softly from it
instead of floating on white or near-black. The light mid-tone leaves the white
highlight about 0.10 of headroom; the light hero's well (0.85) and bars
(0.665) step down from its surface in the same order. Light cards (0.90),
controls (0.91) and inset tracks (0.85) follow the same step. Every face and
background is one flat tone, never a gradient or sheen; light and shade carry
the depth. The chrome is
therefore the lighter layer in both appearances. The window chrome, behind the sidebar and around the island, uses
`SidebarBackground`: one fully opaque neutral color, white level 0.95 in light
mode and 0.21 in dark mode, with no translucency or desktop blur. The window
itself is opaque with the same background color.
The island has no divider beside the sidebar. Its 0.5-point edge uses primary
color at 0.06 opacity in light mode, 0.08 in dark mode and 0.35 with Increase
Contrast. It casts no shadow, since it sits below the chrome.
Text uses `.primary` and `.secondary`.
`NavigationRowStyle` applies `Color.primary` at 0.09 opacity for selection,
0.045 for hover and 0.14 for a press.

Text editors use primary color at 0.025 opacity, with a 0.13-opacity border.
Shared cards use a 0.05-opacity fill and a 0.06-opacity border. These are semantic
overlays, so keep the source color and opacity together.

**The Neutral Selection Rule.** Use the shared row style for navigation and
profile selection. Color does not identify a page or profile category.

## Typography

Use SwiftUI `.system` typography at the roles in the frontmatter. Titles are
semibold; ordinary navigation and editable prose are regular. Labels use medium
weight and supporting text uses secondary color. Leave tracking and line height
at native defaults except for the text editor's existing 3-point line spacing.

The resolved prompt preview uses system monospaced text. SF Symbols supply icons;
do not substitute text glyphs. The native system font is intentional and must not
be replaced with a web display font.

The sidebar brand is a standalone neumorphic capsule without visible lettering.
`SidebarBrandMark` in `MainWindow.swift` keeps the app icon's five waveform
levels and separated caret, scaling the original compact mark proportionally
by 1.4 to about 57 by 28 points in a 30-point row. In both styles, round
the groove width, gap and extra caret spacing to physical pixels before
centering the row. At 1× use 3 px strokes, 2 px gaps and 2 px extra before
the caret. At 2× use 6 px strokes, 5 px gaps and 3 px extra.
The capsule is raised without an outline: its face is the sidebar itself, with
no fill or edge stroke, lifted by soft, wide shadows that light the top left and
shade the bottom right. A rim stroke or tight highlight would read as an outline.
The waveform bars and caret are carved into it as grooves: a darker floor (0.80
light, 0.12 dark), shaded inside the top-left edge and lit at the bottom right.
Increased contrast adds explicit edges to the capsule and grooves. Keep the original leading alignment
and header spacing, with 54 points above and 20 points below the row.
It has no hover, click or meter behavior.
Expose it as one image named `Glyvox` to assistive technology. Its `height`
parameter scales the mark and its shadow depth for other surfaces; the sidebar
size is unchanged.

The outlined `SidebarWordmark.imageset/wordmark.svg` remains the installer
wordmark, and `apps/marketing/scripts/render-brand.py` takes the lettering of
`glyvox-logo.svg` from it. Its letters are those of the website's wordmark,
`apps/marketing/src/assets/wordmark.svg`; change both together. Sidebar branding
no longer renders it.

The profile name is the editor's only visible heading. Long names can truncate
in the heading. Its tooltip and accessibility value retain the full name.

## Layout

`Theme.swift` owns the spacing tokens above. The window has a 180-point expanded
sidebar and a fixed width of 784 points. Every main-window page renders
inside one rounded content island (`.contentIsland()`), inset 10 points from the
window's top, trailing and bottom edges. The gutter repeats the sidebar's content
inset, which also forms the island's leading gutter, so the selected row sits
centered between the window edge and the island. Window controls and the sidebar
stay on the chrome; the recording HUD is a separate panel. The collapsed sidebar remains an icon
rail, sized from the unchanged brand width plus its 20-point inset on each side,
about 97 points total. Destination and microphone icons are
centered horizontally and keep the same vertical positions, row heights and
group spacing as the expanded sidebar. Text and the microphone chevrons disappear;
tooltips, accessible names and selection remain. The footer keeps its
30-point row with its text hidden, so the microphone stays in place. Height
resizes from a 600-point minimum.
Close and Minimize have 16-point top and leading insets within a 46-point
titlebar. The green zoom/full-screen button is
hidden and full-screen/tiling is disabled. Destinations are 34 points high with a
2-point gap; the microphone button is 38 points high. The sidebar separates daily
destinations from Settings and Models with space rather than headings.

`PageScaffold` applies `pagePadding` and `sectionSpacing` across the available
content width. Section headings, heading controls and cards share a right edge.
Settings pickers use `SoftPicker`, a raised control whose visible edge aligns
with the card's trailing 16-point inset. Editable numeric settings use
`SettingsNumberStepper` for direct entry and arrow adjustments. Every page has
the same header row: its destination name on the
left and page controls on the right. Profiles keeps New Profile and its action
menu together in that right-side control group. Comparable actions use the shared
soft button. The sidebar toggle sits in the island's heading row, outside the
sidebar, whether the sidebar is expanded or collapsed. Its symbol aligns with the page title's leading inset and its
center with the heading row.
The native window controls retain their 46-point titlebar. Page headings have
a separate 32-point row with equal 16-point insets above and below.
`PageScaffold` keeps this header fixed with `safeAreaInset`. The island clips the
header and its blur to its rounded top; the blur never samples the chrome.
`ProgressiveHeaderBlur` ends at the 64-point header boundary. The heading row
and controls stay in place, with their center 32 points from the island's top.
The bottom 5-point feather joins the clear page to a visible 1-point blur.
From there, the radius increases quadratically
to 32 points at the top. Text entering the header must soften while its letter
shapes remain identifiable. The 24-point scroll-content inset remains below
the header; the blur stays clear of that inset.
The radius mask drives the blur filter; it never changes the
opacity of a material or adds a tint. Header labels and controls remain above
the filtered layer and stay sharp. Suppress the system's hard scroll-edge separator
on macOS 26+. The implementation isolates the undocumented `CABackdropLayer` and
`CAFilter` variable-blur APIs behind capability checks. If they are unavailable,
use standard within-window header material; it does not provide variable radius.
Verify live compositing after macOS upgrades. No screen capture, scroll snapshots
or per-frame application rendering are used.
Only Reduce Transparency replaces the blur with a solid background.
History splits its 24-point top margin equally between the fixed filter row
and the two scroll views. Its timeline uses calendar-date headings such as
Sep 25 for every day; only the main card column uses Today and Yesterday.
Header positions stay unchanged on sidebar collapse.
The sidebar changes width with the existing 0.18-second
ease-in-out animation.

Speech and refinement providers use compact pickers in their section headings.
Speech models has two: a location (On this Mac, the default, or Cloud) and that
location's providers, defaulting to All. Both only filter; selecting a row
changes the active provider and model. The local list opens with a short selection,
and Show All Models reveals the rest. `ModelTable` fixes its column header above
a scrollable body capped at `Theme.modelTableMaxHeight` (300 pt). Short results
shrink to their measured height. Rows retain equal 16-point insets, with 13-point
model names and 11-point secondary text. Local rows show language coverage;
cloud rows identify the hosting provider, even when several hosts offer the same
model. Brand icons use the model's mark or its creator's logo, bundled locally.
Their 24-point white tiles clip the artwork to 6-point continuous rounded corners
in both appearances, including transparent PNGs;
see [brand asset sources](model-brand-assets.md).
A refresh action sits immediately beside the picker whose data it reloads.
Supporting copy appears only for a choice, consequence, or actionable problem
that the controls do not already explain. Do not repeat the provider name or
announce that the model list is visible.

The selected microphone lives in a padded capsule at the bottom of the sidebar,
above a footer line aligned with its socket: the words dictated, or the setup
step Home is waiting on (Finish Setup, Recordings to Retry), which opens Home.
The capsule opens an anchored device list with a checkmark for the selection and
a ten-cell live level meter at the right of every row. Silence leaves all cells
empty; increasing input fills one through ten cells. Each device has its own
preview, and System Default shares the matching device's level. Unselected
Continuity microphones stay disconnected with idle meters until selected;
System Default counts as selected when it resolves to that device. Switching
away stops the Continuity preview. The panel is
compact: 336 points wide, an 8-point inset, a 28-point title row and 32-point
rows on the same scale as the sidebar destinations, with a 15-point corner
concentric to their 7-point selection. It aligns with the capsule's leading edge
and sits 8 points above it. Six rows show before the list scrolls, and long
device names truncate in the middle (most fit within about 175 points). Keep the
title and close button, but omit decorative descriptions, repeated section headings
and a separate meter card. Permission actions and device errors appear only
when needed, directly beneath the list and aligned with the device names.
Previews stop when the overlay closes or dictation starts. The window chrome is a solid opaque color; nothing behind the window shows through.

Profiles uses one scrolling column. Its profile menu, status and rename
control share a row above the first card.

Home remains the most expressive page, and its hero always leads it. Average speed,
words, apps used and time saved sit in one row of four equal-width,
leading-aligned columns, with 23-point headline numbers. Beneath them the hero draws the app icon's pressed-in
capsule from the user's own history: one raised bar per recent dictation, ending
in a raised gray caret. The bars are neumorphic pills, lit from the top left
and shadowed to the bottom right; height follows words, capped at 32 pt so the
metrics lead. Everything is grayscale: the caret is a raised pill a step darker in light
mode and brighter in dark mode than the bars, the hovered bar deepens toward
it, and a new dictation lifts the caret's shadow instead of a coloured glow. The well is pressed in
with inner shade and light. The well is 60 pt tall with 24 pt minimum horizontal inner
insets, bringing the waveform closer to all four edges without enlarging the
bars. Light-mode bar faces are a flat darker silver (0.665) against the pale well.
The hero surface is one flat gray (0.90 light, 0.18 dark) with no ramp or sheen,
and its edge highlight is faint (30% of the rim colour). The card is raised from the island: with
light from the top left at 45 degrees, `SurfaceShadows` casts a 10-point highlight
5 points up-left on both axes (the palette's light color) and a 10-point shade 5
points down-right (its shade at 70% opacity in dark mode, 85% in light mode). With no history it shows the icon's
five decorative strokes and the shortcut. Bars magnify under the pointer and the caption
names the hovered dictation. Entrance waits for initial history so animated
placeholder bars are never replaced mid-flight. Real bars enter once with a
0.45-second scale animation and at most 0.12 seconds of stagger; their layout
height stays fixed. Hover magnification also uses scale.

Each real bar is a native button keyed by its saved record ID, with keyboard and
accessibility activation. Activating it opens that dictation's delivered text
below a `RowDivider` inside the hero; activating it again hides the text. Another
bar switches records and resets text expansion. The selected bar keeps a neutral
highlight and a small dot while retaining hover magnification. The inline text
uses History's selectable six-line preview with Show More and Copy for the complete
saved `finalText`. Close or Escape hides the transcript and returns focus to the
selected bar. Changing the period or removing the selected record from the
overview clears selection. Opening and closing use a smooth 0.25-second transition.
Motion stops after each interaction; Reduce Motion removes it.

Below the hero, one readiness card
shows the active pipeline and expands to the setup checks, opening on its own when
a check fails; it never moves above the hero. Finish Setup, a primary button beside its
summary, appears only while guided setup can fix what is missing. Summary ranks apps
by words with their real icons and lists streak, dictations, active days and the longest
dictation, all computed locally by `HistoryStore.overview`. Keep the brand
colours inside Home; other pages stay neutral.

**The Card Owns Its Insets Rule.** Settings sections use `PageSection` and
`SettingsCard`. `cardPadding` applies equally on all four sides. Rows inside a
settings card add no vertical padding. Use `sectionTitleSpacing` above content,
`sectionSpacing` between sections and `controlSpacing` between card children.
`SectionTitle` uses `sectionTitleMinHeight` for a 32-point minimum row height,
with its title and trailing controls vertically centered. The 12-point content
gap and 28-point section gap keep each heading closer to its own content.
Only the title text receives the 4-point `sectionTitleLeadingInset` for optical
alignment; the row and trailing controls retain their shared edges.

## Elevation & Depth

Flat is the default. The lighting and relief specifications below describe the
optional Neumorphism style. Both styles
share layout, spacing, type, focus indicators, hit targets and keyboard behavior.
Apply `.windowAppearance(from:)` at each window root so that the sidebar, pages,
sheets, setup and permission guides share the saved style. In Flat, use neutral
surface colors, a solid selection, hairline dividers and solid Home waveform
bars. `EdgeBand` draws its fine even edges. With no shadow to separate them, the
microphone picker takes the control tone and edge, and the review panel and permission
guide keep an outline. Keep native system controls and the two style samples in their own material.

Every page, sheet and panel names its backdrop with `PageSurface`, in both styles;
never leave one on a system window color. In Neumorphism `OverlayPanel` uses the same
page tone with a 1-point edge, since it covers cards of nearly that tone.

The floating recording panel follows the style even while visible. Flat uses
a dark plate, a fine outline and a solid meter well without a panel shadow.
Glass and Frost retain their transparency choices with flat fills. Preserve the
independent artwork and motion of all five visualizers, timer, Disco, notices,
caption contrast on bare text and accessibility overrides.

In Neumorphism, Home's top-left lighting extends across the window. Every page card is raised
with the hero's highlight and shade at full strength and the sidebar microphone
button's reach (radius 4, offset 2); buttons, text fields and editors, menu pickers,
segmented controls, switches, sliders and stepper buttons are raised at radius 3,
offset 1.5 (`SoftElevation` and `SoftRaisedSurface` in `SoftControls.swift`). Search
fields are recessed instead, in both styles (`SearchFieldFrame`). The
light falls at 45 degrees, so every raised surface offsets its highlight and its
shade by the same distance on both axes in opposite directions. Pressed buttons sink into an inset well; segmented controls,
switches and sliders sit in inset tracks; a switch's on state fills its track with
the system accent; editing fields show an accent ring. In dark mode switch and slider
knobs (`SoftThumb`) are one light gray, white level 0.8, so they stay visible when on,
off or disabled. Buttons, menu buttons,
pickers, segmented tracks, search fields and text inputs share one shape,
`SoftControl.shape`: 8-point continuous corners, never a capsule or circle.
Segmented thumbs sit concentric 2 points inside their track; only switch and
slider tracks stay round. Every primary action, in onboarding, Transcribe
and Settings, uses `.primaryButtonStyle()`: the prominent variant of
`SoftButtonStyle`, preserving the raised face and pressed well with blue fill and
white type, and keeping that color when the window is not key. Native link
buttons and the menu-bar menu stay native. The same lighting covers selected sidebar
destinations, the sidebar microphone capsule, each device's ten-cell input meter,
shortcut keycaps, appearance preview frames, Home's app-usage tracks and the
recording HUD.
`NeumorphicSurface` supplies the neutral raised and recessed material, scaled
by depth to the component size; Increase Contrast adds an explicit edge.
Light comes from the top left in both appearances. Raised faces have an upper-left
highlight and cast their shadow down-right. Recesses shade the inner upper-left
edge and catch light on the inner lower-right edge. The Home rim follows the
same diagonal. `SurfaceShadows` draws outer shadows in a Canvas so live windows,
Xcode previews and bitmap captures share one direction. Direct offset shadow
modifiers invert vertically in AppKit bitmap capture on the current macOS;
never compensate by reversing the live shadow or by changing only light mode.
Selected sidebar destinations are an opaque recessed well: 2.5-point depth,
inner top-left shading and inner bottom-right highlight, 34 points high. The
microphone button inverts it, so the control never reads as a selected page: a
raised 38-point button in the sidebar's tone with a recessed socket for its plain
symbol and a trailing chevron; it sinks into a well while pressed and dims while
unavailable. Both share 12-point continuous corners (`NavigationStyle.wellShape`),
the same width and a 44-point label start. Increase
Contrast retains an explicit edge. Text and symbols stay opaque.
Inside the well, the selected icon rests on a flat raised island, like a switch
knob on its track: a rounded square concentric with the well (9-point corners) that
touches its top, bottom and leading edges 3 points in, with its light and shade
clipped inside the well. The symbol is carved deep into the island, with a shade
rim up-left and a highlight rim down-right. The well moves first and the island
follows 300 ms later on the same curve, sliding into the new well. Segmented
thumbs and switch knobs likewise keep their light and shade inside their tracks.
A single well serves both destination groups and slides to the newly selected row
on a 0.36-second ease-in-out curve that eases away, glides and settles, whether the page changed from the
sidebar, a Home action or the menu bar; Reduce Motion moves it without animation.
Other list selection remains native.
Preview frames stay recessed and retain an accent selection outline. Usage
fills are raised solid gray pills inside their inset tracks (0.66 light, 0.32
dark), lit from the top left, and remain proportional, with no fill for zero.
Classic is the default waveform preset. Center its 22 bars as a group in the
unchanged well. Round width and spacing once at the effective display scale,
including the Settings preview scale. The full-size waveform uses 2 px bars
with 1 px gaps at 1× and 4 px bars with 3 px gaps at 2×. Keep the height
response and animation independent of horizontal rounding. Saved Mini selections migrate to
Classic; older Classic selections and timer preferences remain intact. All five
visible presets share an 82-by-22-point well and 34-point capsule with equal
six-point outer insets. Cube has six joined silver faces, no orbital rings and a
voice-responsive trace on either side. Sonic has seven braided ribbons.
Orbit has interlocking silver gyroscope rings around
a small pearl, with depth-ordered crossings. Silk is one folded metallic ribbon
whose width and directional highlights change as it twists. Their recent
microphone amplitude controls motion with fast attack and slower release. They
reuse existing input and make no frequency-analysis claim.

Disco is an independent saved switch in Settings > Appearance, off by default
and shared by all five styles. Only the animated well artwork takes color;
the dark capsule, well, timer, processing labels and diagnostics retain their
neutral treatment. An ice/sapphire/amethyst/coral/amber/mint palette loops
smoothly within a short band across neighbouring bars, faces, rings or ribbon
strands. Measured energy drives saturation and continuous palette travel;
smoothed syllable attacks briefly strengthen the color. Silence releases the
envelope and holds the palette position. Preserve metallic shading and depth.
Reduce Motion uses static level-driven color without travel; delivery freezes
the palette alongside phase and energy. All five synthetic Settings previews
use the shared palette and respect their existing pause rules. None hides the
switch without clearing its preference; Settings search reveals it disabled.

The timer is a separate module, off by default. Show timer enables it during
recording; Timer position chooses Left or Right, initially Right. Both
preferences persist across presets and update previews. Disabling the timer
reclaims its space and leaves processing labels visible. Timer and status text
retain a 12-point exposed-edge inset and eight-point gap to the well. Delivery
freezes phase and energy before fading. Reduce Motion stops autonomous motion
while keeping static input response.

Settings places the Recording window title above a right-aligned three-column
picker that opens with one row: Classic, Cube, Sonic. Show All (6), under the row
at the trailing edge, adds Orbit, Silk and None; Show Less returns to the row. A
selected later style takes the third place, so the current choice is always
visible. Live text style and Text animation use the same `ChoiceGrid`. Every visible
specimen uses the production IndicatorView, synthetic changing samples, and the
same 0.78 scale. Preview faces are 115.2 by 72 points, 1.2 times the former
96-by-60-point face; theme previews keep their existing size. Motion pauses for
Reduce Motion, inactive scenes and deterministic renders. ChoiceTile retains
its shared inset material, label, selection border and keyboard action.
Errors and recovery notices expand over 0.28 seconds into a rounded diagnostic
panel with 13-point wrapping text and a 28-point Copy Message icon at the far right. Full
diagnostics remain visible through the pipeline's idle reset for five seconds;
text scrolls only beyond the screen-bound height. Copy preserves all
text without activating the panel. Recording remains click-through, and Reduce
Motion disables spatial expansion. All messages fade over
0.5 seconds after their five-second display. VoiceOver reads those that need
attention once (AD-422). New operations cancel the deadline;
expired notices never reopen on idle or style changes.

Sidebar material, subtle fills and dividers continue to separate ordinary
content. Profiles has no shadowed editor container. Native menus, action
buttons, text lists and sheets retain their existing presentation.

## Shapes

The Auto theme thumbnail clips its dark half to its actual layout bounds so the
diagonal split reaches the bottom and trailing edges without exposing the light base.

Use the destination, navigation, editor and card radii for their respective components.
The content island uses `Theme.islandRadius` for 12-point continuous corners.
With the window's 16-point corner and the 10-point gutter, a concentric corner
would be 6 points; 12 keeps the island's corners visibly soft.
Shared cards use `Theme.cardRadius` for 18-point continuous corners and a half-point border. Editable text
areas have a half-point resting border that becomes a 1.5-point accent border
when focused. Keep these text-area boundaries even though the surrounding
Profiles editor is unboxed.

## Components

### Navigation

Each destination is a `Button` with a complete row hit area, a monochrome symbol
and a text label. Selection adds the accessibility selected trait. The active
dictation profile has a separate checkmark; selecting a profile for editing does
not activate it.

### Menu bar menu

Keep the native menu compact and group it in this order: recording, History and
Settings; current microphone, profile and refinement choices plus Models; app
commands (Check for Updates and Quit). Glyvox Settings opens Settings directly, putting off any active guide. Reopen it under Permissions. The recording row shows a native shortcut badge, with no duplicate
shortcut handler or permanent status header. While processing, its disabled title
names the stage and Cancel remains available. Work in Transcribe is named for what stopping
it means: Pause Transcription, Cancel Summary or Cancel Import. Recovery and shortcut setup appear
only when needed. Models contains role-labeled states, Manage Models and conditional
Unload Models. The active profile determines speech status and refinement off.
Current refinement failures appear on its submenu title, with raw-transcript
fallback explained inside. Prior dictation issues remain separate. Fit dynamic
titles through `MenuTitle.fit` and preserve full details in tooltips and Home.

During data cleanup, the menu contains only Data Cleanup, Open Glyvox and Quit
Glyvox. Quit is disabled while a cleanup step is running. Profile, refinement
and other settings actions stay unavailable until maintenance finishes.

### History timeline and recordings

History keeps the title and search in the sticky header. The All/Recordings
picker and retention action sit below it with 12 points of fixed padding above
and below. Storage notices follow the filters. Each column keeps another 12
points of scrollable top inset. An empty Recordings filter with retention off
explains Keep Recordings. All shows dictations. Recordings shows saved
dictation audio, including recordings without a saved transcript. Both columns follow the current filter and search.

A 52-point guide on the left groups compact timestamps and horizontal ticks by
day. Its dates and times align with the History heading's leading edge. Each 24-point row is a button that jumps to its entry; the active
row uses a longer, stronger tick and emphasized time. Times use the 24-hour clock
in every language (`ClockTime`), so no day period widens or truncates them. The guide follows the
current card without adding a second selection state. When the cards return to
the top, the guide restores its first day heading as well as its first timestamp. Day labels, search
results and deletion use the same record list in both columns. Full dates and
times remain available in tooltips and accessibility labels.

The cards retain the remaining width after the shared 12-point gap, their
16-point insets, lazy loading and native copy, details, version and delete
controls. Their 18-point corners and raised gray material match the shared
`Card`. A dictation with saved audio adds its recording controls below a
`RowDivider`. A recording without a transcript uses the same card with a
13-point medium Recording label, a trailing timestamp, and the 11-point
supporting line No saved transcript. It omits transcript actions.

The recording row contains a play/pause icon, a flexible `SoftSlider`, elapsed
and total time in 10-point monospaced digits, Save Audio, and an ellipsis menu.
Keep the row in the existing neutral material with shared raised buttons and
a recessed slider track. The slider is disabled until that recording is active;
dragging seeks in 0.1-second steps, and arrow keys seek by five seconds while it
has focus. Playback stops when the filter or search changes, the page closes,
or dictation starts. Only the active recording observes progress updates.

Save Audio opens the native WAV save panel and reads Saving while export is in
progress. The native ellipsis menu contains Show in Finder, Retranscribe when
available, and Delete Recording Only when deletion is available. History’s
lightweight accessibility rows expose these shared file actions as direct buttons.
Keep recording
deletion separate from deleting a dictation and its recording, with a native
confirmation for each. Empty results omit the guide. The Recordings empty state
explains how to retain future recordings when retention is off. Timeline jumps
respect Reduce Motion.

### Media import and transcript editor

Transcribe owns recorded audio and imported media. It follows History in the
sidebar with a waveform icon, with Models above Settings in the lower group. Its shared page heading
keeps Import and the primary Record Audio action at the right. The Recordings
section heading carries Search recordings at its trailing edge above one full-width
card column. Use the existing
gray island and raised cards, with equal 16-point insets and 18-point corners.

Each recording has one card. Its header holds the title, one metadata line
(date, duration, processing destination and transcript count), a status dot with
Transcribed, Paused, Not transcribed or the live activity, and an ellipsis
actions menu. A transcript adds at most a two-line preview. An engraved divider
separates one player row: play, position, time and the single next step,
Transcribe, Resume or Open Transcript, with Copy beside Open Transcript. Until the
recording is played the row leaves out the position, since the metadata line has the
duration. A running transcription shows its progress bar and, once its speed is
measured, about how long is left. The actions menu holds Transcription Options
(New Transcription once the recording has a transcript),
Transcript Versions (every saved run by version, date and model), recovery
choices for a paused transcript, Save Audio, Show in Finder and Delete Recording.
New transcripts take the library title, Recording or Imported Recording, so the
date appears only in the metadata. That title is saved in English and shown in the
interface language through `RecordingTitle`, also in the TXT export and the suggested
file name; JSON and the `glyvox` command keep the saved one. A name somebody chose
stays as written. Deleting audio confirms that every transcript
version remains. Missing audio keeps its transcripts visible with an explicit
unavailable note in the player row.

Import opens a native audio/video picker; dropping a file opens the same
Transcribe Recording sheet. A recording's Transcribe action starts at once with what
the sheet preselects; Transcription Options, or Transcribe… when something has to be
asked first, carries that exact source into the sheet. Its source label sits above a segmented choice, Text only or With timestamps, and one
`SettingsCard`. Text only shows the profile, language and speech model dictation uses,
and Refine transcript when refinement is set up. With timestamps shows Process audio,
the local Model picker and Language, and, while the speaker experiment is on, Identify
speakers and Number of speakers. Reuse
`SoftPicker`, `.softSwitch` and `RowDivider`. The local model choices share
readiness checks and explicit speech/speaker downloads in this sheet, preserving
the source and options. Show checking, progress, Cancel Download and actionable
errors beside this setup. Keep transcription unavailable until setup is ready.
Supporting text distinguishes local word timing for Whisper from segment timing
for the other local models. Soniox states upload and cost. The footer names
Transcribe and the two-hour limit, with Cancel beside Transcribe or the explicit
Upload and Transcribe action.

Active processing has a page-level progress card above Recordings, so search and
pagination cannot hide it. Document actions expose Pause, or Cancel while
summarizing, and the available Resume, Without Speakers or Keep Transcript
recovery. Every saved version exposes its recovery actions in the editor too.

The editor's fixed header keeps its editable 18-point title, never focused on
open, above one metadata line (date, duration, model and segment timing) and
Close. Its toolbar holds playback with the current time when audio exists, the
Edited/Original segmented control, Copy and an Export menu on the shared soft
button. Between the fixed header and footer, one scroll view holds sections:
Summary when present, Speakers (a `SettingsCard` of name fields with Add Speaker
in its heading and the estimate note below) and Transcript. Transcript is one
card whose turns are separated by `RowDivider`; each shows the speaker selector,
a timestamp that plays from that point, an overlap note when applicable and
13-point text. Page controls sit in the Transcript heading, with at most 100
turns per page. Original text is selectable; Edited text is editable when
processing has completed.

Keep the scrolling cards clipped above the fixed footer; their shadow allowance
extends horizontally without drawing over footer actions. The footer keeps
Delete Transcript at the leading edge, an unsaved-changes note, optional
Summarize and the primary Save Changes action (Command-S). Close asks before
discarding changes; leaving the page keeps them, and the card reads Unsaved changes. Summarize confirms provider use and cost, and deletion
explains that the recording remains. Native TXT, JSON, SRT and VTT exports follow
the selected version. These documents do not add dictation statistics or insert
text into another app.

### Audio recording

Record Audio opens a compact setup sheet in the same gray material. Its
18-point heading sits above one `SettingsCard`. App audio is a raised selector
with the current choice and chevron; Include microphone uses `.softSwitch` below
a `RowDivider`. The app selector opens a 320-point popover with All Apps,
individual apps, a selection checkmark and Refresh. Its 32-point app rows have
4-point gaps and a content-derived viewport capped at seven complete rows,
or 248 points. Omit an empty scroll view; size loading, empty and permission
messages to their contents. Keep existing rows visible during refresh, with
Open Recording Permissions below an error. An unavailable selected app remains named in the sheet and
disables Start Recording. One short notice covers participant awareness and local
storage; Cancel sits beside the primary Start Recording action.

Record Audio, Start Recording, Stop and Save, Transcribe and Save Changes use
the shared blue prominent button. Preserve its raised, pressed and disabled
geometry; page-header controls share the 28-point height.

Start closes setup and shows recording status on Transcribe. The raised status card
leads with a 23-point monospaced elapsed time and Stop and Save, then selected-app
and enabled-microphone level rows separated by `RowDivider`. Each meter has an
accessible source label and Receiving or Waiting for audio text. Reuse the
microphone picker's ten fixed-height cells and its linear level response, with
no extra view gain. Receipt state remains independent of amplitude. Omit the
microphone row when it is off. Starting offers Cancel and saving shows progress.
Leaving the page keeps capture running; the page and menu bar retain its stop
action. Saving adds an independently transcribable recording to the persistent
library without starting transcription.

Keep recording and recovery errors beside Retry on Transcribe. Interrupted
recordings appear in a `PageSection` with a dated row and Recover Recording action
for each valid draft. One unreadable session must not hide the others. Saved
recording controls say Recorded in Transcribe and disclose capture issues under Recording
Details. These rows reuse the shared card insets,
corners, supporting text and engraved dividers.

### Settings search

A 270 by 28 pt Search settings field sits at the right of the Settings
heading. It uses the shared recessed `SoftInsetTrack` control shape, with a visible
accent focus ring, native text editing, and a clear action. Result position and
previous/next controls fit inside it; no matches is explicit. Command-F focuses
the input. Return or Down moves forward; Shift-Return or Up moves backward,
wrapping through results. Escape clears the query, then releases focus when the
field is empty. Keep native text composition intact.

Search matches every term across the actual section title, row title and full
description, ignoring case, diacritics and character width. Exact setting names
precede incidental matches; other results keep the page's order. All matched
rows gain a recessed neutral well, with greater
depth on the current result. The wells sit 4 pt inside the card edge with 14 pt
continuous corners, concentric with the card's 18 pt corners. They extend behind
the rows while content keeps its 16 pt card inset and control positions. The
current result jumps to the visible center, clear of the sticky header, without
animation.

Typing settles for 160 ms before matching. Row preferences update the in-memory
index only when their copy changes; scrolling does neither indexing nor matching.
Conditional controls appear during search with prerequisite guidance and retain
their disabled state when unavailable. Search never changes persisted settings.

### Settings data cleanup

Data & reset sits below Permissions and above Updates. One `SettingsCard`
contains four rows: History, Audio files, History and audio, and Start fresh.
Each pairs a short preservation note with its labeled removal or Reset App
button. Reuse `SettingRow`, `RowDivider` and `SoftButtonStyle`, with the card's
equal 16-point insets and 18-point corners. Keep the existing neutral treatment.

Actions first show Checking stored data, then a native confirmation with the
selected scope, available counts and approximate managed-file size. Preserve
native Cancel and destructive action roles. State what remains, including
external originals and exports. A preview failure keeps Retry beside the error;
Retry refreshes the preview and returns to confirmation before any deletion.
Disable the four actions while checking, cleaning up, dictating, saving history
or downloading. A completed partial cleanup adds a short result inside the card.

An active or interrupted cleanup opens `DataCleanupProgress`, a sheet that
cannot be dismissed interactively. It shows the current step while running,
then selectable errors and completed steps if interrupted. Its prominent Retry
continues the same scope; Stop Cleanup ends it and keeps what is not removed yet. Quit
Glyvox becomes available when work stops. Reset
completion explains that reopening starts setup. Preserve its Quit Glyvox action, manual Accessibility-removal guidance
and Open System Settings button.

Keep recordings remains in Audio history. Shortening retention or choosing Off
opens a native confirmation before the setting changes. Its message identifies
the pending limit and explains that saved text and exported files remain;
Cancel retains the previous choice.

### Profile editor

The Profiles sidebar item uses `square.and.pencil`. The editor is one scrolling
column in the shared 784-point window. Its 16-point semibold name and down
chevron open the profile menu. The surface rises on hover. Selecting a name
changes the editor only. A green dot and 11-point In Use label follow the
active name. For other profiles, Use Profile sits beside the trailing pencil.

The pencil, Rename Profile and New Profile replace this row with a focused name
field and Done. Return, Done or focus loss commits the edit. Escape cancels.
Empty names keep the saved name and duplicate names show an explanation.

The first card holds Refine transcript and, when the profile's text goes to the
cursor, Review before pasting. Speech model stays visible with refinement off.
Its 240-point `SoftPicker` offers Use App Default, local models, cloud models
and saved selections outside the catalogue. Use App Default follows the choice
in Models; an explicit selection binds that speech recognition model to the
profile. The next row names the resolved model and shows an unavailable-model
reason, a required download, local processing or the cloud audio destination,
with a Models button for setup. Language and script settings remain shared.
When the active profile has a binding, Models explains that selections there
change the app default and provides a Profiles button. Keep Apple Speech locale
available for a bound Apple model; protect the default and active bound model
from deletion. Downloads preserve the default while a profile override is active.

Instructions follows Output when refinement is on. Its optional Task uses
`DisclosureGroup` and opens when a stored task is present. Turning refinement
off hides both fields and adds the short vocabulary and script-conversion note
under Refine transcript. The shared Base system prompt section comes last. It
shows Default prompt or Custom prompt, and Edit warns about effects on all
AI-refined profiles before opening the draft editor. Language notes sits in the same
section with its own editor.

Use `PageSection`, `SettingsCard` and the shared style-aware controls throughout.
Cards own their equal 16-point insets and 18-point continuous corners; do not add
another container around the whole editor. Keep New Profile and one action menu
together at the right of the page title. The menu contains rename, duplicate,
prompt preview, built-in reset or custom-profile deletion, and Reset All Profiles.
Preserve native disabled and destructive states and the existing confirmations.

### Shared controls

`Theme.swift` holds one component per concept: `StatusDot` (ready, attention,
in progress, off), `RefreshButton`, `EmptyNote`, `OverlayPanel` for the
microphone panel, and `.settingsDisclosure()`, which styles only a
disclosure header. Settings row titles use the field-label role (13 pt medium),
below the 14 pt section headings. Descriptions share `.supportingText()`: 11 pt
regular in the native secondary color, with one short phrase where possible.
Privacy and recovery instructions remain explicit; longer model explanations
stay inside their details disclosure. Inline notices keep text and actions in
one horizontal row, and every Home readiness row has a `RowDivider`. Separators
inside cards are engraved: a 1-point shade line (black 13% light, 42% dark) over
a 1-point highlight (white 85% light, 9% dark), lit from the top left like the
cards; Increase Contrast deepens the shade line.
Every provider key is an `APIKeyField` row
followed by a Connection row with Test and Cancel.

### Onboarding

The 784-point setup window shows a single island inset by 10 points on all
sides. The six progress segments at the top have step names for VoiceOver and
tooltips. A longer segment marks the current step. Completed segments go back
until Ready. Set Up Later stays at the top right. Back and a centered primary
action stay below the scrolling content. A pending model download appears above
them on Permissions and Shortcut.

Center the heading and content in a column up to 540 points wide. Online speech
uses up to 680 points for the API key controls and their labels. Welcome plays
one shortcut, waveform and typed sentence demonstration. Reduce Motion shows
the final frame. Speech uses a segmented local/online choice and one card.
The local model shows its size and trade-off. Expand model and language
settings on request or when the language is incompatible. Keep both permissions
in one card with a live level for the selected microphone once allowed.
Shortcut lights printed key caps during rehearsal and reveals customization on
request. Try It pairs a sentence and inline keys with a recessed editor.
Ready shows the shortcut, one instruction, an optional refinement choice and Open at
login.

The 232-point permission panel sits 12 points from System Settings. Only the
draggable app row is raised. Its arrow points toward System Settings. Click + before dragging into the file picker. On macOS 27.3 and later, the panel says to choose Override System Protections, not Choose Apps, and explains the warning, the five confirmations and the login password. Microphone
shows a switch instead. A check replaces the action for 1.4 seconds on success.
Keep the close button available throughout.
Set Up Later preserves progress; successful practice requires real pipeline
delivery. Practice skips refinement and pastes at the cursor without changing the
saved refinement and output settings.

### Text fields and sheets

macOS already draws an empty field's prompt in the secondary color. Bitmap renders draw
the text of a field twice, so prompts and typed text look darker there than on screen.

Pointer clicks clear stale control focus before the new target handles the click.
Clicks inside the active text editor preserve its selection and composition.
Overlay dismissal restores trigger focus for keyboard and VoiceOver interaction;
pointer dismissal clears it. A subsequent pointer action cancels pending focus
restoration. Native keyboard focus cues remain visible.

`ProfileTextEditor` owns the label, empty-state guidance, border and focused
state. Profile changes save through their bindings. The base system prompt uses
a draft in a separate sheet with Save, Cancel and Restore defaults. Cancel
discards the draft, including a pending restore; Save rejects whitespace-only
text. The prompt preview is scrollable, selectable text with a Done action. Keep the existing default and
cancel keyboard shortcuts.

Apple's [sidebar guidance](https://developer.apple.com/design/human-interface-guidelines/sidebars)
and [menu guidance](https://developer.apple.com/design/human-interface-guidelines/menus)
are the platform references. The implemented disclosure and focus behavior uses
[DisclosureGroup](https://developer.apple.com/documentation/swiftui/disclosuregroup)
and [FocusState](https://developer.apple.com/documentation/swiftui/focusstate).

## Do's and Don'ts

- Do reuse `Theme`, `NavigationRowStyle`, `PageScaffold` and the shared settings
  components before adding local spacing or container styles.
- Do inspect light and dark appearances, the minimum window size, long names,
  configured Task fields, refinement-off profiles and the real sheets.
- Do keep secondary actions labeled in menus, with help and accessibility labels
  on their icon-only triggers.
- Don't add profile icons, colored badges or a saturated selection fill to this sidebar.
- Keep Home's full hero treatment on Home, in grayscale; no brand hues. Other cards and
  controls use the smaller raised spread, never the hero's; do not add continuous
  decorative motion.
- Don't tint the hero's surface or return its metrics to the corners.
- Don't wrap the Profiles editor in another card or move its primary instructions
  behind a disclosure control.
- Don't generalize the open Profiles composition into a ban on settings cards,
  native control borders or the existing app icon's neumorphic artwork.
- Don't treat review PNGs as shipped image assets. This redesign adds no raster
  assets, and browser-specific visual detectors do not validate SwiftUI output.
