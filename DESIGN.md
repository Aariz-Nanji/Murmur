---
name: Murmur
description: Lecture notes, shaped by subject. D · Pastel Cards, dark-only, on Mac, iPhone, widgets and the website.
colors:
  charcoal: "#252525"
  sidebar: "#1C1C1C"
  raised: "#2F2F2F"
  control: "#3B3B3B"
  hairline: "#333333"
  stage-pending: "#4A4A4A"
  fab: "#161616"
  white: "#FFFFFF"
  text-primary: "#FFFFFF"
  text-body: "#F2F2F2"
  text-secondary: "#D6D6D6"
  text-tertiary: "#B5B5B5"
  text-quiet: "#A3A3A3"
  text-faint: "#929292"
  ink-on-card: "#1C1C1C"
  ink-on-card-secondary: "#2A2A2A"
  teal: "#8FCDBF"
  teal-date-ink: "#3E514D"
  peach: "#F6CD8F"
  peach-date-ink: "#655742"
  salmon: "#F2AB93"
  salmon-date-ink: "#5B463E"
  cyan: "#94DCE8"
  cyan-date-ink: "#435C60"
  lime: "#E7EB9F"
  lime-date-ink: "#66674B"
  pink: "#E895B0"
  pink-date-ink: "#503A41"
  lilac: "#C893D6"
  lilac-date-ink: "#423645"
  recording-red: "#FF6B5E"
  muted-on-peach: "#5A4A2E"
typography:
  mac-library-title:
    fontFamily: "Google Sans Flex"
    fontSize: "40px"
    fontWeight: 400
    lineHeight: "44px"
    letterSpacing: "-0.01em"
  mac-card-title:
    fontFamily: "Google Sans Flex"
    fontSize: "21px"
    fontWeight: 400
    lineHeight: "27px"
  mac-reading-title:
    fontFamily: "Google Sans Flex"
    fontSize: "38px"
    fontWeight: 700
    lineHeight: "44px"
    letterSpacing: "-0.01em"
  mac-body:
    fontFamily: "Google Sans Flex"
    fontSize: "17px"
    fontWeight: 400
    lineHeight: "30px"
  mac-meta:
    fontFamily: "Google Sans Flex"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: "17px"
  ios-library-title:
    fontFamily: "Google Sans Flex"
    fontSize: "38px"
    fontWeight: 400
    lineHeight: "44px"
    letterSpacing: "-0.01em"
  ios-card-title:
    fontFamily: "Google Sans Flex"
    fontSize: "20px"
    fontWeight: 400
    lineHeight: "26px"
  ios-body:
    fontFamily: "Google Sans Flex"
    fontSize: "17px"
    fontWeight: 400
    lineHeight: "27px"
  web-display:
    fontFamily: "Google Sans Flex"
    fontSize: "clamp(2.5rem, 1.75rem + 3.75vw, 5.25rem)"
    fontWeight: 700
    lineHeight: 1.02
    letterSpacing: "-0.035em"
  web-body:
    fontFamily: "Google Sans Flex"
    fontSize: "clamp(1rem, 0.96rem + 0.18vw, 1.125rem)"
    fontWeight: 400
    lineHeight: 1.55
rounded:
  swatch: "3px"
  chip: "8px"
  small-button: "10px"
  card: "12px"
  control-mac: "12px"
  control-ios: "14px"
  popover: "16px"
  fab: "30px"
spacing:
  xs: "4px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  xl: "20px"
  2xl: "24px"
  3xl: "32px"
  4xl: "40px"
  5xl: "56px"
components:
  card-ready:
    backgroundColor: "{colors.teal}"
    textColor: "{colors.ink-on-card}"
    rounded: "{rounded.card}"
    padding: "20px 20px 18px"
  control:
    backgroundColor: "{colors.control}"
    textColor: "{colors.white}"
    rounded: "{rounded.control-mac}"
    size: "40px"
  button-primary:
    backgroundColor: "{colors.white}"
    textColor: "{colors.ink-on-card}"
    rounded: "{rounded.small-button}"
    padding: "8px 14px"
  button-secondary:
    backgroundColor: "{colors.control}"
    textColor: "{colors.white}"
    rounded: "{rounded.small-button}"
    padding: "8px 14px"
  chip-state:
    backgroundColor: "{colors.sidebar}"
    textColor: "{colors.white}"
    rounded: "{rounded.chip}"
    padding: "3px 9px"
  fab-record:
    backgroundColor: "{colors.fab}"
    textColor: "{colors.white}"
    rounded: "{rounded.fab}"
    height: "60px"
  settings-group:
    backgroundColor: "{colors.raised}"
    textColor: "{colors.white}"
    rounded: "{rounded.card}"
---

# Design System: Murmur · D · Pastel Cards

`design-tokens.json` next to this file is the machine-readable copy of every value below, plus
the contrast pairs the tests enforce. Where the two disagree, the JSON wins and this file is wrong.

## Overview

**Creative North Star: "The Coloured Exercise Books"**

Every lecture is a card in its folder's colour, laid on a charcoal desk. A student who keeps
maths in blue exercise books and history in salmon ones knows where a lecture lives before they
read a word. The charcoal is quiet so that the pastels carry the identity; the controls are
rounded charcoal squares with white glyphs, so the chrome never competes with a card.

The system has one signature move: **a card fills in when its notes are ready.** Until then the
lecture is a dashed outline in its folder's pastel that names the step it is on and shows four
stage segments, Saved → Transcribed → Uploaded → Notes. A failure is a charcoal card with a solid
pastel rim and a dark chip that says what happened in words. No state adds a hue. The single
exception in all of Murmur is the red recording dot, `#FF6B5E`.

It is dark-only. Light variants were drawn on p-4-0 and p-3-0 and are not built. Surfaces are
flat tonal layers. Shadows exist only on things that float over other apps or content (the menu-bar
popover, the meeting offer, the iPhone Record FAB, website device mock-ups).

**Key Characteristics:**
- Charcoal ground `#252525`, sidebar `#1C1C1C`, raised `#2F2F2F`, controls `#3B3B3B`.
- Seven pastels, one per stored folder tint. Card colour is the folder, never the subject.
- Ink `#1C1C1C` on every pastel; dates in each pastel's own muted ink.
- Google Sans Flex on every surface the app draws itself.
- Words carry every state; outline, rim, chip and segments repeat it.
- Red `#FF6B5E` means "recording now" and nothing else.

## Colors

The palette is charcoal neutrals plus seven pastels. Pastels appear as card fills, folder
swatches, stage segments and status text on charcoal. Nothing else is coloured.

### Primary: the pastels and their date inks

The folder tint stored on the server (`folder_tint` enum: sage, tan, clay, slate, moss, rose) maps
to a pastel. Unfiled lectures (`FolderTint.none`) are lilac. This mapping is a user decision and
is identical on every surface.

| Stored tint | Pastel | Fill | Date ink on the fill | Ink `#1C1C1C` on fill | Date ink on fill | Pastel text on `#252525` | Current stage segment |
|---|---|---|---|---|---|---|---|
| sage | **Teal** | `#8FCDBF` | `#3E514D` | 9.46:1 | 4.68:1 | 8.51:1 | `#5A7972` |
| tan | **Peach** | `#F6CD8F` | `#655742` | 11.40:1 | 4.69:1 | 10.25:1 | `#8E795A` |
| clay | **Salmon** | `#F2AB93` | `#5B463E` | 8.94:1 | 4.61:1 | 8.05:1 | `#8C685C` |
| slate | **Cyan** | `#94DCE8` | `#435C60` | 11.09:1 | 4.65:1 | 9.97:1 | `#5C8086` |
| moss | **Lime** | `#E7EB9F` | `#66674B` | 13.62:1 | 4.65:1 | 12.25:1 | `#868862` |
| rose | **Pink** | `#E895B0` | `#503A41` | 7.59:1 | 4.63:1 | 6.83:1 | `#865D6A` |
| none (unfiled) | **Lilac** | `#C893D6` | `#423645` | 6.98:1 | 4.66:1 | 6.28:1 | `#765C7E` |

- **Ink on card** (`#1C1C1C`): titles and chip fills on a pastel.
- **Secondary ink on card** (`#2A2A2A`, at least 5.88:1): a summary line or quoted passage on a card.
- **Date ink** (per pastel): the date and duration lines on a filled card. Quieter than the title
  and still above 4.5:1. *Ruling: the user chose per-pastel muted inks over the desktop's single
  `#333333` and the website's `#3F3A35`.*
- **Current stage segment**: the pastel mixed 50% into `#252525`. Done segments use the full
  pastel, pending ones `#4A4A4A`.

### Secondary: the recording red

- **Recording Red** (`#FF6B5E`): the dot beside the word "Recording", the Stop square, the iPhone
  Live Activity dot and the Control Center bullet. 5.49:1 on charcoal and 6.10:1 on ink. On a
  pastel it measures 1.14 to 1.87:1 and on white 2.79:1, so there it always carries a 1.5pt
  `#1C1C1C` ring or sits inside an ink chip. *Ruling: the desktop's `#D93A3A` (3.37:1) is retired.*

### Neutral

- **Charcoal** (`#252525`): the ground of every window, screen, popover, widget tray and dark
  website section.
- **Sidebar** (`#1C1C1C`): the Mac sidebar and Settings tab bar, the state chip fill, the ink on
  cards.
- **Raised** (`#2F2F2F`): settings groups, the popover's dictation panel, the transcript-only card.
- **Control** (`#3B3B3B`): rounded-square controls, secondary buttons, filter chips, banners,
  the selected sidebar row. 1.37:1 to the ground: a control is found by its white glyph or label,
  which measures 11.20:1.
- **Hairline** (`#333333`): the border between the Mac card column and the reading pane, and the
  Settings title bar's underline. Decoration only.
- **Stage pending** (`#4A4A4A`): unreached stage segments.
- **FAB** (`#161616`): the iPhone Record pill, which is deliberately darker than the ground so it
  reads as a hole you press.

### Text greys on charcoal

Six steps. Each row lists where it may sit; anywhere else is a contrast failure.

| Token | Hex | On `#252525` | On `#1C1C1C` | On `#2F2F2F` | On `#3B3B3B` | Use |
|---|---|---|---|---|---|---|
| primary | `#FFFFFF` | 15.33 | 17.04 | 13.39 | 11.20 | titles, labels, glyphs |
| body | `#F2F2F2` | 13.69 | 15.22 | 11.96 | 10.01 | note body, sidebar rows |
| secondary | `#D6D6D6` | 10.55 | 11.73 | 9.21 | 7.71 | status lines, banner body, explanations |
| tertiary | `#B5B5B5` | 7.48 | 8.31 | 6.53 | 5.46 | meta on any surface, the `⌘L` hint on a control |
| quiet | `#A3A3A3` | 6.08 | 6.76 | 5.31 | **4.44 fails** | counts, settings values, website secondary copy |
| faint | `#929292` | 4.93 | 5.48 | **4.30 fails** | **3.60 fails** | reading-pane date, outline timestamps, iOS subtitle |

### Presentation and website

- **Presentation Peach** (`#F6CD8F`): the website's peach sections and every presentation board.
  The same value as the peach pastel. White on it is 1.5:1, so text on peach is ink `#1C1C1C`
  (11.40:1) or **Muted on Peach** `#5A4A2E` (5.73:1).

### Named Rules

**The Folder Owns the Colour Rule.** A card's pastel comes from its folder's stored tint and
nothing else. The subject decides the note's shape, never its colour. A template preview with no
folder (the website's "No subject" card) is `#3B3B3B`, not a pastel.

**The No New Hues Rule.** Every state is drawn with the folder's pastel, charcoal neutrals, ink and
white. Amber warnings, green ticks, desaturated pastels and blue links do not exist in this system.

**The One Red Rule.** `#FF6B5E` belongs to recording and to nothing else: beside the word
"Recording", on the Stop control, as the dot of the Mac's recording indicator while the microphone
is open, and as the record mark on the Mac popover's **Start recording** control (drawn so on the
D boards; it goes grey when the control cannot be pressed). *Board ruling, 2026-12-08: the last two
are the boards' and widen the earlier wording, which allowed only the first two. Needs the user's
confirmation.*

## Typography

**Family:** Google Sans Flex (variable: wght 1–1000, wdth 25–151, opsz 6–144, slnt, GRAD, ROND).
**Fallback:** the system face at the same weight (SF Pro on Apple platforms;
`system-ui, -apple-system, "Segoe UI", Roboto, sans-serif` on the web).

**Character:** one geometric family at two or three weights. Hierarchy comes from size and from
the 400/700 contrast, never from a second family.

**Licence (checked 2026-11-14).** Google Sans Flex is published in `google/fonts` under
`ofl/googlesansflex/` with `OFL.txt` reading "Copyright 2015 The Google Sans Flex Authors … licensed
under the SIL Open Font License, Version 1.1", and no Reserved Font Name. OFL 1.1 permits bundling
the font in the Mac app, the iPhone app and its widget extension, and self-hosting it as WOFF2 on
the website, commercially, provided `OFL.txt` ships alongside the font file and the font is not
sold on its own. `TRADEMARKS.md` in the same directory reserves "Google", "Google Sans" and
"Google Sans Flex" as Google trademarks: Murmur may name the font in credits and licence files,
and must never use those names in its product, company, domain or social names, or imply Google
endorses it. Sources: github.com/google/fonts/tree/main/ofl/googlesansflex (`OFL.txt`,
`TRADEMARKS.md`).

**One file.** Ship the single variable file `GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf` and
select weight through the `wght` axis (`kCTFontVariationAttribute` on Apple platforms,
`font-weight` on the web). Leave `opsz` on automatic so large titles get the display cut.
Tabular figures (`tnum`) are on for every time, duration, count and timer.

### Hierarchy — Mac (literal points; the window does not scale with Dynamic Type)

| Role | Size / line | Weight | Where |
|---|---|---|---|
| Library title | 40 / 44, −0.01em | 400 | "Lectures" on Home |
| Column title | 28 / 32 | 400 | Folder name over the narrow card column |
| Reading title | 38 / 44, −0.01em | 700 | Note title |
| Card title | 21 / 27 | 400 | Grid card; 27 / 34 on a wide card; 17 / 22 in the narrow column |
| Progress title | 18 / 24 | 400 | In-progress strip card |
| Body | 17 / 30 | 400 | Note body and transcript, measure ≤ 680pt |
| Section heading | 17 / 22 | 700 | "Summary", "Outline", subject sections |
| Card summary | 15 / 22 | 400 | Wide card's summary line |
| Reading meta | 15 / 20 | 400 | Date · duration · subject, in `faint` |
| Button | 14 / 18 | 500 | 40pt controls; 13 / 16 for small buttons, 15 / 18 for Stop |
| Sidebar row | 14 / 18 | 400 (500 selected) | Folder rows |
| Card meta, chip | 13 / 17 | 400 (chip 500) | Dates, durations, state chips |
| Stage label | 11 / 14 | 400 | Saved · Transcribed · Uploaded · Notes under a popover strip |
| Popover timer | 40 / 42, −0.02em | 500, tabular | Recording elapsed time |
| Search field | 22 / 28 | 400 | Expanded search field |
| Settings | group 15 / 18 500; row 13 / 16 600; detail 12 / 17 400; tab 11 / 14 | | Settings window |

### Hierarchy — iPhone (Dynamic Type; size shown at the default Large setting)

Each role scales with the text style named in `design-tokens.json` (`type.ios.*.textStyle`) and
keeps the per-style ceiling that `ios/MurmurNotes/Design/MurmurTypography.swift` already applies.

| Role | Size / line | Weight | Text style |
|---|---|---|---|
| Library title | 38 / 44, −0.01em | 400 | largeTitle, capped at 48 |
| Onboarding title | 34 / 40 | 400 | largeTitle |
| Detail title | 30 / 36 | 700 | title; wraps, never truncates |
| Card title | 20 / 26 (wide card 24 / 30) | 400 | title3 / title2 |
| Section heading | 20 / 26 | 700 | title3 |
| Body | 17 / 27 | 400 | body |
| FAB label | 17 / 22 | 600 | headline |
| Settings row | 17 / 22 | 400 | body |
| Subtitle | 16 / 22 | 400 | callout, in `faint` |
| Card meta, status line, filter chip | 15 / 20 | 400 (status 500) | subheadline |
| State chip | 13 / 16 | 600 | footnote |
| Recording timer | 92 / 96 | 400, tabular | fixed; it is a clock, not reading text |

### Hierarchy — widgets

Text floor 11pt. Card titles 15 / 19 (Headline), meta 12 / 15 (Caption), timer 34 / 38 tabular as a
system timer text. At accessibility sizes the summary or quote line drops first, then the stage
pips; titles never shrink below Headline. Confirm exact values against p-5-0 with
`get_computed_styles` when the widget extension is built.

### Hierarchy — website

Fluid steps from `docs/design/redesign-2026-11/website/responsive-spec.md` §2, which governs. Display
`clamp(2.5rem, 1.75rem + 3.75vw, 5.25rem)` at 700, −0.035em, line 1.02; h2 700 −0.03em; body
`clamp(1rem, 0.96rem + 0.18vw, 1.125rem)` at 400, line 1.55; caption 13px. Every clamp keeps
max ÷ min ≤ 2.5 with a rem term. Self-host WOFF2 with `font-display: swap` and a size-adjusted
fallback.

### Named Rules

**The One Family Rule.** Google Sans Flex for everything Murmur draws. System-drawn chrome (menus,
alerts, the share sheet, the system Live Activity frame, native toggles) stays in the system face.

**The Tabular Clock Rule.** Any digit that changes in place or lines up in a column is tabular.

## Layout

### Mac

- **Library window**, 1280 × 800 at first run (clamped to the visible frame). Sidebar 232pt on
  `#1C1C1C`. Window radius is the system's.
- **Home (no lecture selected):** the content pane runs full width, 32pt side padding, 36pt above
  the title, 22pt between the blocks. Title block, then the **in-progress strip** (one dashed card
  per lecture still being written up, two to a row at half width each, 12pt gap, no label over it:
  title with folder and time at the trailing end, the four segments, the step in words, and
  "Read transcript" once the transcript is on the server), then the **masonry grid**: four equal
  columns at 1280 (a column is never narrower than 228pt), 12pt gaps; the newest lecture with a
  summary spans two columns. Cards are placed shortest-column-first in date order, so the wide
  card lands wherever its turn puts it (columns three and four on the board).
- **A lecture selected:** the grid narrows to a 388pt **card column** of two masonry columns
  (10pt gap, 20pt left and 16pt right padding, title 32pt from the top, `#333333` 1pt divider on
  its right), and the **reading pane** fills the rest: 64pt toolbar row with its controls together
  at the trailing end, 10pt apart and 20pt from the edge (Note | Transcript segmented control 36pt
  tall, Export, Regenerate, both 40pt at radius 12; the app adds a 40pt Close the boards do not
  draw), body at 56pt side padding, max 680pt measure, 28pt between sections.
- **Sidebar:** 12pt inset with 8pt more inside a row, rows 34pt tall and 4pt apart, 22pt between
  groups, a 28pt count lane, 12pt swatches at radius 4. At its foot a status card: an 8pt dot
  (teal when ready, a hollow white ring otherwise), "Ready" over `PrivacyCopy`'s line, or
  "Offline" / "Not connected" / "Can't reach Murmur" over "Classes wait on this Mac."
- **Menu-bar popover:** 340pt wide, 16pt padding, 14pt between blocks.
- **Settings:** 760pt wide, centred tab bar of five tabs (General, Dictation, Recording,
  Permissions, Sync & Drive), content at 40pt side padding, 22pt between groups. The gap-fill
  boards draw eight tabs; the build folds Speech model and text insertion into Dictation, This Mac
  and Drive into Sync & Drive, and Advanced's diagnostics into General. The boards draw 76pt tabs;
  the build uses 108pt so "Sync & Drive" and "Permissions" clear the selection.

### iPhone

- 20pt screen margins (24 for titles). Library: title row with two 52pt controls (Search,
  Settings), subtitle, a horizontal row of filter chips (All, then each folder), then the
  in-progress card(s) full width, then a **two-column masonry** with 12pt gaps; an occasional card
  spans both columns at the wide title size. Record FAB pinned 20pt from the trailing edge and
  42pt above the bottom.
- No tab bar. Search and Settings are controls in the title row.

### Widgets

Content margin 16pt; systemSmall 158 × 158, systemMedium 338 × 158, systemLarge 338 × 354. Large
holds two lecture cards and one practice-question card. No scrolling.

### Website

Mobile-first breakpoints 320 / 390 / 768 / 1024 / 1280 / 1440 / 1920, 1312 max content width,
margins 16 → 64, full-bleed peach and charcoal sections. The subject masonry is CSS columns
(1 → 2 → 3 → 4), `break-inside: avoid`, 12px gap, DOM order fixed. The whole contract is
`responsive-spec.md`; it overrides any artboard.

### Spacing rhythm

4, 8, 10, 12, 16, 20, 24, 32, 40, 56. Card padding on the Mac 20 / 20 / 18 (top, sides, bottom),
24 / 22 / 20 on a wide card, 16 / 16 / 14 in the narrow column; on iPhone 18 leading, 16 trailing,
18 top, 16 bottom. 22pt between a card's title and its meta on the Mac grid, 14pt on iPhone.

## Elevation & Depth

Flat by default. Depth is tonal: sidebar `#1C1C1C` sits below the ground `#252525`, which sits below
raised `#2F2F2F` and controls `#3B3B3B`. Pastel cards need no shadow; their value contrast with the
charcoal (6.3 to 12.3:1) lifts them.

### Shadow Vocabulary

- **Floating panel** (`0 18px 40px rgba(0,0,0,0.35)`): the menu-bar popover and the meeting offer,
  which float over other apps. On Mac use the system window shadow first; add this only where the
  panel is borderless.
- **FAB** (`0 8px 24px rgba(0,0,0,0.45), 0 0 0 1px rgba(255,255,255,0.06)`): the iPhone Record pill.
- **Selection ring** (`0 0 0 3px #252525, 0 0 0 5px #FFFFFF`): a selected card and a focused search
  result: a 2pt white ring outside a 3pt charcoal gap.

### Named Rules

**The Float Only Rule.** A shadow means "this sits over something that is not Murmur". Cards,
banners and settings groups never cast one.

## Shapes

Soft rounded rectangles everywhere, no circles except the recording dot, the iOS changed-since-seen
dot and the FAB's capsule ends.

| Element | Radius |
|---|---|
| Card, banner, settings group (Mac), result panel | 12 |
| Mac control (40 × 40), segmented control outer | 12 |
| iOS control (52 × 52), iOS settings group, search field | 14 |
| Small button (Try again, Read transcript, Offer again) | 10 |
| State chip, folder tag in the reading pane | 8 |
| Segmented control inner thumb | 9 |
| Popover, offer panel | 16 |
| Stage segment (Mac 5pt tall) | 3; iOS pip 18 × 4 at radius 2 |
| Folder swatch (Mac 12pt, iOS 10pt) | 3 to 4 |
| Record FAB (60pt tall) | 30 |

Outlines are 2pt, dashed for "on its way" and solid for "needs you". Dash pattern: 6 on, 4 off.

## Components

### Lecture card (the signature component)

- **Filled (notes ready):** pastel fill, ink title, date-ink meta lines, radius 12, no border.
- **Changed since seen (iPhone, widgets):** a 10pt ink dot top-trailing, 12pt in from the corner;
  VoiceOver says "New".
- **Wide card (Mac and iPhone):** spans two columns, carries the summary line in
  `ink-on-card-secondary` and puts the date at the trailing end of the meta line.
- **Selected (Mac):** the selection ring.
- **Search match:** a header line ("Lecture title", "In notes · Summary", "In transcript · 34:12")
  in date ink, the title, an optional quoted snippet, and the matched word semibold with a 1pt
  underline in ink.

### Rounded control

40 × 40 on the Mac, 52 × 52 on iPhone and as the website's menu square. `#3B3B3B`, white 1.6 to 2pt
stroke glyph, radius 12 / 14. Pressed: `#4A4A4A`. Focus: the selection ring. Disabled: glyph at
`#A3A3A3` (6.08:1 on charcoal) plus a help tooltip naming why.

### Buttons

- **Primary** (Try again, Record in the offer, Continue, Stop and save): white fill, ink label, 500.
  Mac 10 radius with 8 × 14 padding; full-width iOS buttons 56pt tall, radius 14.
- **Secondary** (Read the transcript, Not now, Open library, Regenerate): `#3B3B3B` (or `#252525`
  inside a banner) with white label.
- **Tertiary** (Never for Zoom): no fill, `#D6D6D6` label.
- **Disabled** (Mac): solid colours, never the enabled face at reduced opacity. Primary `#A3A3A3`
  fill with the ink label (6.83:1); secondary keeps `#3B3B3B` with a `#B5B5B5` label (5.47:1);
  tertiary a `#A3A3A3` label (5.31:1 on `#2F2F2F`). The values are `PastelButtonFace` in MurmurKit.
- **Stop and save:** primary button, 44pt tall, with an 11pt red square (`#FF6B5E`, 3pt radius,
  1.5pt ink ring) before the label.
- Hover on Mac: fill lightens one step (`#3B3B3B` → `#4A4A4A`; white → `#F2F2F2`), 150ms.

### FAB (iPhone)

"Record" capsule, `#161616`, 60pt tall, microphone glyph + 17pt 600 label, FAB shadow. On the Mac
there is no FAB; recording starts from the popover or the meeting offer.

### Chips

- **State chip:** `#1C1C1C`, white 13pt 500 to 600, radius 8, 3 × 9 padding. Text is one of the
  shipped `CaptureBadge` labels: "New version failed", "Notes did not generate", "Transcript only".
  "Notes did not generate" carries a 14pt alert-circle glyph; "Transcript only" carries none.
- **Recording chip:** `#1C1C1C`, red dot, white "Recording". *Ruling: replaces the desktop's white
  chip, because the red dot measures 2.79:1 on white.*
- **Status badge (popover header):** `#3B3B3B`, radius 10, 5 × 10 padding, white 13pt 500. "Ready"
  carries an 8pt teal dot; "Writing up 3" carries no mark; "Not connected", "Speech model missing"
  and "Getting the speech model" carry an 8pt hollow white ring.
- **Filter chip (iPhone):** 36pt tall, radius 12, `#3B3B3B` with a 10pt folder swatch; selected =
  white fill with ink label.
- **Folder tag (reading pane):** pastel fill, ink 13pt, radius 8.
- **Key hint:** `#252525` inside a control, `#B5B5B5` 13pt ("esc").

### Stage strip

Four named stages in this order, on every surface: **Saved → Transcribed → Uploaded → Notes.** No
percentage, ever (user decision). Each stage is done, current, pending or failed.

- **Mac card / popover:** four equal segments, 5pt tall, radius 3, 4pt gaps. Done = pastel, current
  = `stageCurrent` (pastel 50% into charcoal), pending = `#4A4A4A`. The popover adds 11pt labels
  under the segments with the current one in white and the rest in `#A3A3A3`. The status line names
  the step in words in the pastel ("Transcribing here…", "Waiting to upload", "Making notes…").
- **iPhone card:** four 18 × 4 pips with the step's words beside them in the pastel, 500.
- **iPhone detail:** four 72pt rounded squares in a row: done = filled pastel with an ink check,
  current = dashed pastel outline with three dots, failed = charcoal with a pastel rim and a dark
  "!" chip, pending = `#3B3B3B`. Below them a dashed panel says "Step 4 of 4 · Notes", the step's
  sentence, and the timeline ("Saved on this phone · 11:52", "Transcribed on this phone · 3 min 10 s",
  "Transcript uploaded").
- **Widgets:** four pips; in monochrome renderings they turn white.
- VoiceOver reads the strip as one element: "Step 3 of 4, Uploaded. Making notes."

### Search

- **Mac:** a 40pt search control in the Home header; ⌘F from any pane (also Edit › Find) expands
  it into a 52pt full-width field, `#3B3B3B`, radius 14, 2pt white ring while focused, 22pt text,
  "esc" key hint. Results replace the grid as result cards in the masonry, grouped Folders · Lecture
  titles · In notes · In transcripts, under a count line ("6 results across titles, folders, notes
  and transcripts"). With a lecture open, the field sits atop the card column and the reading pane
  shows a find bar (`#3B3B3B`, radius 12: "“history” · 1 of 2 in this note", up, down, Done) with
  the matched passage inside a pastel panel.
- **iPhone:** the magnifier control opens a focused field with Recent; results from the second
  character; matched words semibold in the folder's pastel on charcoal, semibold ink underlined on
  a card; the opened lecture shows "1 of 3 matches for “eigen”" with 44pt previous / next and Done.
- **Debounce** 150ms. Esc / Cancel clears and restores the grid.
- **Scope:** titles, folders and summary lines from local data; note text and transcripts from the
  server search endpoint. A lecture still only on this device matches by title only and says so; a
  lecture whose notes are being written up matches on its transcript only and says "Notes still
  being written up. They're searched once ready." Offline, a banner says only titles, folders and
  summaries were searched. Audio is never searched.

### Banner

`#3B3B3B` (or `#2F2F2F` inside the popover), radius 12, 18 × 20 padding, 20pt white line glyph,
bold 15pt title, 14 / 21 `#D6D6D6` body, then primary + secondary buttons. Used for "The new version
of these notes didn't generate.", "Can't reach Murmur", "You're offline." The iPhone offline banner
is a single-line `#3B3B3B` bar under the title row.

### Settings rows

- **Mac:** groups on `#2F2F2F`, radius 12; 15pt 500 group title above at 4pt inset. Rows 12 × 16
  padding, title 13pt 600 white, detail 12 / 17 `#B5B5B5`, trailing control. Divider `#3A3A3A` 1pt.
  Toggle: 38 × 22 white track with a `#252525` knob when on, `#3B3B3B` track with a `#A3A3A3` knob
  when off; the knob is 18pt at a 2pt inset. Popup: `#3B3B3B`, radius 10, chevron-up-down glyph.
  Status in a row is the state chip (`#1C1C1C`, radius 8, 3 × 9, white 12pt 600 with a glyph); one
  that still needs something adds a 1.5pt `#6B6B6B` rim. A group that is waiting for the user has a
  2pt `#6B6B6B` rim. Text field: `#252525`, 1pt `#4A4A4A` border, radius 8, 32pt.
- **iPhone:** groups on `#2F2F2F`, radius 14; group label 15pt `#929292` on charcoal. Rows 52pt,
  17pt white title, trailing value `#A3A3A3`, chevron `#929292`; 1pt `#3B3B3B` divider inset 16.
- **Privacy statement row** ("Where it goes", "How Murmur handles your recordings"): a lock glyph
  and the current-behaviour copy from `PrivacyCopy` (see Do's and Don'ts).

### Menu-bar popover (Mac)

Charcoal, radius 16, 340pt. Header: "Murmur" 22pt + status badge. States:
- **Idle:** dictation panel (`#2F2F2F`: "Hold [Right ⌥] to dictate" 15 / 20 / "Into any app. Works
  with no network." 13 / 18 `#B5B5B5`), the offer explanation ("… It never starts on its own.
  Missed one? Start it yourself."), then **Start recording** (user decision: a manual start that
  sits beside the call offer, so a call or lecture the detector misses is never lost): a 40pt
  outlined control (1.5pt `#3B3B3B`, radius 12) with a 10pt red dot, the words in white 14pt 500
  and "Mac audio + mic" in `#A3A3A3` at the trailing edge. Then the two most recent lecture cards
  (radius 10, 12 padding, 15 / 20 title, one 12 / 16 date line), then Open library ⌘L (centred) +
  Settings + Quit controls.
- **Recording:** the recording chip in the header; a pastel recording panel in the folder's colour
  (lilac when unfiled): source 15 / 20 over "Started 09:10 · Mac audio and your mic" 12 / 16
  `#2A2A2A`, the 40pt timer at the trailing edge, and a row of 5pt ink level bars 26pt tall; the
  durability sentence; Stop and save (44pt); Open library. When the disk stops taking the
  recording, the bars give way to a `#1C1C1C` inset (radius 10) that says so, and the button reads
  "Stop and keep what was saved".
- **Writing up N:** "Safe on this Mac from the moment you press Stop."; one card per class (radius
  12, 14 padding): title and the status words on one line when they fit, the stage strip and its
  labels. Dashed 2pt pastel outline while it is on its way; a solid 2pt `#6B6B6B` rim and the one
  action inside the card when a person must act.
- **Not connected:** a dashed 2pt `#6B6B6B` outline, radius 14, 17 / 22 title, 13 / 19 body, and
  a full-width white "Connect this Mac…" under it. **Speech model missing:** a `#2F2F2F` panel with
  a solid 2pt `#6B6B6B` rim, radius 14, and full-width Try again. **Getting the speech model:** a
  `#2F2F2F` panel, radius 12, no rim.
- The popover's full-width controls are 40pt at radius 12; the 10-radius small button is for
  actions inside a card or an offer.

### Dictation indicator (Mac)

Floating, non-activating, charcoal, radius 16, 56pt tall, as wide as what it says, 18pt side
padding. While the microphone is open: a 10pt red dot, 3pt white level bars, the elapsed time in
15 / 20 500, and "tap to stop" in `#B5B5B5` in hands-free mode. Otherwise a white glyph and 15 / 20
500 words ("Transcribing…", "Inserting…"; "Didn't catch that" in `#D6D6D6`). A problem has a 2pt
`#6B6B6B` rim. It takes no clicks.

### Meeting offer (Mac)

Floating, non-activating, charcoal, radius 16, 320pt, no rim: "Zoom meeting started" 17 / 22 (the
shipped `MeetingPromptText` title, which the gap-fill board keeps), "Record it and write up
notes?" 14 / 20 `#D6D6D6`, Record (primary), Not now (secondary) and Never for Zoom (tertiary) on
one row, and a 3pt timeout rule (`#8A8A8A` on `#3B3B3B`) that shrinks over 30s. A message that must
be read (no permission, no room, a failing recording) has a 2pt `#6B6B6B` rim, no glyph and no
timeout.

### Recording (iPhone)

The recording is a large pastel card in the folder's colour: title, folder picker, 92pt timer, ink
level bars, "Keeps recording when you lock the phone." Marks below as small pastel tags with a
bookmark glyph and tabular time. Bottom row: Pause (52pt control), **Mark** (88pt white rounded
square, ink bookmark glyph), Stop (52pt control). When "Add a word after marking" is on, a mark opens
an optional one-word field after the tap; the mark is saved before the field appears.

### Live Activity (iPhone, Lock Screen)

Drawn on p-3-0, rows "D · Onboarding & Settings" and "D · Lock Screen recording".

- **Private (default, "Show lecture name" off):** a neutral charcoal card (no pastel fill): a small
  Murmur glyph and name, the ink recording chip with the red dot and "Recording", the elapsed time
  34pt tabular, a level line, a **Folder** button that shows the folder only as its colour swatch
  plus the word "Folder" and a chevron, the mark count, and a white **Mark** button.
- **Named (setting on):** the card fills with the folder's pastel, shows the lecture name, and the
  red dot sits inside the ink chip (red on teal is 1.55:1).
- **Folder button:** each tap cycles through recent folders (for example Thermodynamics → Linear
  Algebra → Modern History → No folder) without unlocking. Folder names are revealed only after
  Face ID, by the system's Live Activity redaction. Tapping the card body offers "Other folder…",
  which opens Murmur. A start-of-recording notification is the fallback only when Live Activities
  are turned off.
- **What needs Face ID:** start from the Action Button on iOS 18+ no; start on iOS 17 yes (opens the
  app already recording); Mark no; cycle folder no; see folder names in Private mode yes; Other
  folder… or Stop yes (opens the app).
- **No Stop button** anywhere on the Lock Screen (user decision). Stop lives in the app.
- **Dynamic Island:** red dot + level compact, red dot minimal, expanded with timer and Mark. No
  transcription progress after Stop: the app keeps supporting iOS 17, and the iOS 26 continued
  processing UI draws a progress bar, which conflicts with stages-only (an open decision).

### Action Button and recording intents (iPhone)

The Action Button starts a recording through an `AudioRecordingIntent` on iOS 18 and later; on
iOS 17 it opens Murmur already recording. While recording, a second press adds a mark. Nothing on
the Action Button stops a recording.

### Onboarding (iPhone)

Charcoal screens: 52pt back control, 34pt question title, the choice in the middle, five-step page
pips, a full-width white Continue. Order: Welcome → Microphone → **Lock Screen & widgets** ("What
shows when your phone is locked?", default Private) → **Marks** ("How should marks work?", default
"Just a tap") → Speech model; Connect this iPhone is unchanged. Both choices reappear in Settings:
S2 Privacy › Lock Screen & widgets ("Show lecture name", off; "This setting also covers" Home Screen
widgets, Lock Screen widgets, StandBy) and S3 Recording › Marks ("Add a word after marking", off),
each with the same live Lock Screen preview captioned "Preview · what anyone near your phone can
see". Settings › Privacy also links "How Murmur handles your recordings", a page the app and the
website both need and neither has yet.

### Website blocks

- **Download actions:** iPhone is Apple's official "Download on the App Store" badge, used unaltered
  per Apple's marketing guidelines (black badge on peach and on charcoal), at least 40px tall. Mac is
  a charcoal rounded rectangle (`#252525`, radius 12, white 600 label "Download for Mac", file size
  and "macOS 14+ · Apple Silicon" under it) linking to the signed, notarised download. On touch
  widths the App Store badge comes first.
- **Pricing section (user: paid subscription):** a charcoal section of plan cards on `#2F2F2F`,
  radius 12; every figure is a visibly marked placeholder ("£— / month · price to be announced"),
  never an invented number.
- **NotebookLM:** a single line or card labelled "Coming soon: export to NotebookLM", in the How it
  works section; never phrased as available.
- **Publisher:** footer and policy show "[Publisher name]" as a marked placeholder.
- **Privacy page** ("How Murmur handles your recordings", `/privacy`): the step-by-step data flow in
  current-behaviour language, shared with the app's Settings link; needs legal review before launch.

## Do's and Don'ts

### Do:
- **Do** take every colour from `design-tokens.json`, through the platform's token type. No view
  writes a hex literal.
- **Do** say every state in words first: chip text, status line, stage label, VoiceOver label.
- **Do** use `#FF6B5E` only for recording, ringed in 1.5pt ink on any pastel or white.
- **Do** keep `#929292` on `#252525` or `#1C1C1C` only; use `#A3A3A3` or lighter on `#2F2F2F` and
  `#B5B5B5` or lighter on `#3B3B3B`.
- **Do** write privacy copy that describes what happens today and promises nothing: "Transcribed on
  this Mac." "The transcript, not the audio, is sent to Murmur's server to write your notes."
- **Do** keep the transcript reachable from every failure state ("Read the transcript").
- **Do** mark every upcoming feature as upcoming ("NotebookLM export · coming soon") and every
  placeholder as a placeholder (prices, publisher name).

### Don't:
- **Don't** introduce a hue for a state: no amber, green, blue or desaturated pastel.
- **Don't** show a percentage for transcription or note writing. Stages only.
- **Don't** write "never leaves", "never uploaded", "nothing leaves" or any other permanent promise
  about audio or data. These phrases appeared on the D boards and are retired.
- **Don't** colour a card by subject, or give an unfiled lecture any colour but lilac.
- **Don't** put a Stop button on the Live Activity, a widget, a control or the Action Button.
- **Don't** imply recording has started before the user pressed Record or Start recording.
- **Don't** use a shadow on anything that does not float over another app or page.
- **Don't** use "Google Sans" in any product, domain or marketing name.

## States

The state language is shared by the Mac library, the popover, the iPhone library and detail, the
widgets and the website's sample screens. Words come from `CaptureBadge.of(_:)`,
`WaitingSectionText` and `HomePaneText` in MurmurKit, so the same state says the same thing
everywhere.

| State | Card | Words |
|---|---|---|
| Notes ready | Filled pastel | — (title, date, folder · duration) |
| Changed since seen (iPhone, widgets) | Filled, 10pt ink dot | VoiceOver "New" |
| Saved on this device, waiting to transcribe or upload | Dashed 2pt pastel outline on charcoal, stage 1 or 2 lit | "Saved on this Mac · transcribing here…" / "Saved on this phone · waiting to upload" |
| Transcribing / uploading / making notes | Dashed outline, segments lit to the current stage, white title | "Transcribing here…", "Uploading transcript…", "Making notes…", "Writing science notes…" |
| New version coming | Filled pastel (older notes readable) | chip-free; status "New version coming" |
| New version failed, older notes kept | Filled pastel + dark chip; reading pane banner above the kept note | "New version failed"; banner names the reason, the kept note's date, that the transcript is safe |
| Notes did not generate | `#2F2F2F` card, solid 2pt pastel rim, dark chip with alert glyph | "Notes did not generate" |
| Transcript only | `#2F2F2F` card, solid 2pt pastel rim, dark chip | "Transcript only" |
| Did not finish | `#2F2F2F` card, solid rim, dark chip with alert glyph | "Did not finish" |
| Needs a person (speech model missing, upload parked) | Dashed outline + one action button | `WaitingSectionText.Action` titles: "Get the speech model", "Finish transcribing", "Try uploading again" |
| Recording | Filled pastel recording panel; red dot in the recording chip | "Recording" |
| Offline | Banner | "You're offline. Uploads and new notes wait until you're back." |
| Not connected | Banner | "This Mac is not connected to Murmur yet" + Connect this Mac… |
| Loading | Skeleton cards: `#2F2F2F` at card radius, no shimmer | — |
| Empty | Dashed `#4A4A4A` card slot | "No lectures yet." + where one will come from |

Widget monochrome renderings (tinted, clear, Lock Screen, StandBy night) remove every pastel: cards
become translucent white tiles or white outlines, the date line gains the folder name, the red dot
becomes ink, and the words carry the state.

## Motion

Quiet and functional. Ease-out `cubic-bezier(0.2, 0, 0, 1)`.

| Moment | Motion | Reduce Motion |
|---|---|---|
| Popover status badge changes | 150ms cross-fade | instant |
| Stage advances | the segment fills over 200ms | instant |
| Card fills in when notes arrive | outline cross-fades to fill over 250ms | instant |
| Popover / offer appears | 180ms fade + 4pt rise | fade only |
| Recording level | live bars at 20fps | static bars, updated once a second |
| Offer timeout | 3pt rule shrinks over 30s | text "Closes in 30 s" |
| Search typing | results update after a 150ms debounce, no animation | same |
| Website section reveal | none required; if used, 200ms fade | none; tilts stay, parallax off |

No pulsing, breathing or looping animation anywhere except the live level while recording.

## Accessibility

Commitment: WCAG 2.2 AA, full VoiceOver and keyboard paths, Dynamic Type on iPhone, Reduce Motion.

- **Contrast:** every text pair in `design-tokens.json › contrastFloors` is at least 4.5:1, checked
  by `DesignTokensTests`. Forbidden pairs are listed under `forbiddenPairs`.
- **Never colour alone:** a card's folder is also printed (meta line, chip, monochrome tiles), and
  every state has words. Pastel and stage segments repeat what the words say.
- **Targets:** iPhone and touch web ≥ 44 × 44 with 8pt spacing; Mac ≥ 24 × 24 (controls are 40).
- **VoiceOver:** each card is one element: "Integration by parts, Calculus, Today 09:05, 52 minutes,
  notes ready." A stage strip reads as "Step 3 of 4, Uploaded. Making notes." A recording reads as
  "Recording, 23 minutes 14 seconds, 2 marks." The changed dot reads "New".
- **Keyboard (Mac):** ⌘F search, Esc clears, arrow keys move through cards in reading order,
  Return opens, ⌘L opens the Library from the popover, Tab reaches every control; focus shows the
  selection ring.
- **Dynamic Type (iPhone):** titles wrap and never truncate in the note header; at accessibility
  sizes the masonry drops to one column.
- **Focus on the web:** 3px `#1C1C1C` on peach, 3px `#FFFFFF` on charcoal, 2px offset.
- **Reduce Motion:** see Motion.

## Platform differences

| Topic | Mac | iPhone | Widgets | Website |
|---|---|---|---|---|
| Control | 40pt, r12 | 52pt, r14 | system button shapes on `#3B3B3B` | 52pt menu square, r14 |
| Type sizing | literal points | Dynamic Type with caps | system Dynamic Type, floor 11 | fluid clamp() |
| Record entry | popover Start recording, meeting offer | FAB, Action Button, widget | Record intent | n/a |
| Stage strip | 5pt segments (+labels in popover) | pips on cards, squares on detail | pips | static sample screens |
| Rendering modes | dark only | dark only | full colour + tinted / clear / Lock Screen / StandBy monochrome | peach and charcoal sections |
| Red dot | chip, Stop square | chip, Live Activity ink chip, Dynamic Island | full colour only; ink in monochrome | sample screens |
| System chrome | native window, menus in SF | native nav, alerts, sheets in SF | system frame | — |

## Rulings

Where designers disagreed, this is what holds. User decisions are marked **user**.

1. **Date ink** is the per-pastel muted ink everywhere. **user**
2. **Red** is `#FF6B5E` everywhere; desktop `#D93A3A` retired. **user** (approval of the iPhone red)
3. **Ink on card** is `#1C1C1C`; the iPhone and widget boards' `#1A1A1A` is retired (≤ 0.3:1
   difference). Website hero headline `#000000` becomes `#1C1C1C`.
4. **"On its way" is a dashed outline on every surface.** The widgets' solid outline for "being
   written up" is retired; "only on this device" is also dashed and is told apart by its first
   stage and its words.
5. **Failed and transcript-only** are a `#2F2F2F` card with a solid 2pt pastel rim and a dark chip.
   The widgets' desaturated card is retired (a desaturated pastel is a new hue). The desktop's
   1.5px rim and `#333333` fill become 2pt and `#2F2F2F`.
6. **State chip fill** is `#1C1C1C`; the iPhone's `#161616` is kept only for the FAB.
7. **Recording chip** is dark with a red dot; the desktop's white chip is retired.
8. **Unfiled** in-progress cards use lilac; the desktop's neutral `#6A6A6A` dashed outline is retired.
9. **Grey ramp** collapses to six steps (`#FFFFFF`, `#F2F2F2`, `#D6D6D6`, `#B5B5B5`, `#A3A3A3`,
   `#929292`); `#E6E6E6` maps to body, `#C9C9C9` to secondary. The popover's `⌘L` hint moves from
   `#A3A3A3` (4.44:1 on `#3B3B3B`) to `#B5B5B5`.
10. **Stage labels** are Saved, Transcribed, Uploaded, Notes (the popover's "Upload" becomes
    "Uploaded"), named only, no percentage. **user**
11. **Processing screens** take A/C's clarity: iPhone detail uses the four stage squares plus the
    step panel; the Mac popover labels the four stages. **user**
12. **Dark only.** The light-variant boards are not built; the Library's light pin becomes a dark
    pin. **user**
13. **Search** covers titles, folders, every note section and transcripts, with a server endpoint
    for the last two. **user**
14. **Manual Start recording** sits in the Mac popover beside the call offer. **user**
15. **Live Activity** has Mark only, no Stop. **user** Lecture and folder names are hidden on the
    Lock Screen, Dynamic Island and widgets unless the user turns "Show lecture name" on. **user**
16. **Marks** are a bare tap by default; "Add a word after marking" is off by default. **user**
17. **Privacy copy** describes current behaviour, promises nothing, and is never false. "Audio never
    leaves this Mac", "The audio never leaves your device" and "Never uploaded" are retired. **user**
18. **Website "No account"** card stays only while it is true; Murmur is a paid subscription
    (**user**), so the card is reviewed when the billing model is decided.
