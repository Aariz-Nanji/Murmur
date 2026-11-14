# Murmur for Mac — redesign brief

Paper: file "Murmur — Redesign" (`01M7DSP4VVWBK402732GMAY3TC`), page "Desktop — macOS" (`p-4-0`).

## Users

A university student who attends online classes through Zoom, Teams or Meet on a MacBook, files lectures into subject folders, and revises later in NotebookLM with the note open beside a browser or problem sheet [PRODUCT.md, Users]. The same student dictates into any app all day from a hotkey [PRODUCT.md, Product Purpose]. Professionals recording meetings are a later, secondary audience; the `meeting` capture type exists but gets no dedicated Mac surface here.

Scenes the design is built for:

- **During class:** Zoom full screen, keyboard in use, a recording offer that must not take focus [macOS meeting capture spec, "What the prompt must do"].
- **After class:** a glance at the menu bar to learn whether the class is safe and how far it has got.
- **Revision:** a twenty-minute read of one note in a resizable window, reached with Cmd-Tab [Mac library window spec, piece 3].
- **Light:** daylight desk, library, and a dim bedroom at night; light and dark appearances are both first-class.

## Product

Surfaces on the Mac, all redesigned here:

| Surface | What it is for |
|---|---|
| Menu-bar popover | Murmur's state at a glance (ready, recording, writing up), dictation hint, recent lectures, entry to the library and Settings |
| Meeting offer | Floating, non-activating panel when a call starts: Record, Not now, Never for this app; times out |
| Library window | Three panes: folders, lectures, note. Home pane when no lecture is selected. Read and regenerate only |
| Settings | Toolbar window: General, Dictation, Recording, Speech model, This Mac, Advanced |

Data the views draw comes from existing types: `CaptureSummary` (title, stamp, duration, `noteSummary`, status), `CaptureDetail` (notes, transcript, `noteFailure`), `Folder` (name, `displayTint`, `captureCount`, subject), `WaitingSectionText` (outbox items on this Mac), `HomePaneText`, `CaptureCardText`, `SectionCatalogue` [Mac library window spec, "Why this is a small job"].

## Constraints

- macOS 14+, Apple Silicon, menu-bar accessory app that becomes a regular app while a window is open [PRODUCT.md, Targets].
- Native controls: `NavigationSplitView`, toolbar items, segmented control, toggles, popup menus, SF Symbols, SF Pro on chrome. Direction typefaces appear in the mocks on chrome only as stand-ins; in the build they carry titles, note body and signature elements.
- No server changes. Anything without a field (progress percentages, uncertainty counts, a source label) is not drawn as data [Mac library window spec, "Where the drawing and the data disagree"].
- The library reads and regenerates; it does not rename, move, delete or create [Mac library window spec, "Read and regenerate, nothing else"].
- Server text renders verbatim; no markdown interpretation.
- WCAG 2.2 AA contrast and target size, full keyboard and VoiceOver paths, Reduce Motion [PRODUCT.md, Accessibility & Inclusion].
- No file-level Paper tokens; palettes live in the brief artboard and inline styles.

## Ethical stance

- Nothing records without a click. An offer never implies recording has begun; its timeout is an answer of "no".
- Privacy copy states the current data flow exactly: audio stays on the Mac; the transcript goes to the user's Murmur server, which sends it to an AI model to write notes.
- No engagement mechanics: no streaks, counts, badges or nudges. The menu-bar icon carries state, never unread counts.
- A failure never hides the transcript or a previous note.

## Success

1. From the menu bar, a student can tell in one glance whether Murmur is ready, recording, or still writing something up, and which class.
2. A class's position in the pipeline (saved, transcribed, uploaded, notes) is readable without opening the library.
3. A lecture whose new notes failed shows the failure and the kept note together, with Try again and the transcript one click away.
4. A note reads comfortably for twenty minutes at a 60 to 72 character measure, in light and dark.
5. Every state reads as a word first; shape and colour repeat it.

## Directions

### A · Catalogue

The reading room. Reading-room green rail, white catalogue-card panes, violet date stamps.

- Palette: rail `#1E3D33`, card `#FFFFFF`, drawer `#F7F6F2`, ink `#1B1A17`, muted `#5E5A52`, stamp violet `#5B3FA6`, live red `#C4372C`. Dark: `#0F211B`, `#161917`, `#1C201D`, ink `#E9EAE4`, stamp `#B9A8F2`, live `#F0675B`.
- Type: Literata for titles and note body (30/36 title, 16/26 body); Hanken Grotesk for UI (13/18, 15/20 row titles); Barlow Condensed 600 caps for stamps (13 to 14, +0.06em).
- Signature: the due-slip column. Each lecture row leads with its `CaptureCardText` date stamped in violet in a fixed lane; the note carries a larger stamp; a class still being written up has a dashed stamp.
- Raised from the declined hand: guide words in the note toolbar naming the first and last section in view, with a shoulder index of sections; durations right-aligned in a tabular lane; rank by weight and case before size; one UI family; neutrals held to a strict ramp.
- Risk: bookish worlds drift toward cream and serif; Literata in the note is the closest this hand comes to the category's literary default.

### B · Highlighter

The marked-up handout. Pure white, black type, six highlighter colours.

- Palette: paper `#FFFFFF`, rail `#F3F3F1`, ink `#111111`, muted `#5C5C5C`, live red `#E5262A`. Swipes: `#FFE45C`, `#A6F28C`, `#FFC46B`, `#FFA8D2`, `#9ED8FF`, `#D2B8FF`. Dark: ground `#0C0C0C`, rail `#161616`, ink `#F2F2F0`, muted `#A3A3A0`; swipes unchanged, text on them stays black.
- Type: Geist throughout. Title 34/38 700 at -0.03em, body 16/26, row title 15/20 600, UI 13/18, meta 12/16 tabular.
- Signature: the swipe. Selection, a folder's identity, the key result and the popover's state badge are all a swipe of colour behind black text. In processing, four marks per class fill in black as stages complete; the stage under way is swiped.
- Risk: under the swipes this is the clean white notes tool the category already ships; the move carries the whole identity, and six fluorescents compete when every folder is on screen.

### C · Line

The transit diagram. Midnight-enamel rail, porcelain panes, one coloured line per folder.

- Palette: enamel `#101A33`, porcelain `#FFFFFF`, ink `#121826`, muted `#586074`, live red `#E0352B`. Lines: cobalt `#1F5FD1`, amber `#E39B00`, green `#12875A`, violet `#7A4FC9`, magenta `#C2337A`, teal `#0E8C9A`. Dark: ground `#0D1528`, panes `#121C33`, ink `#F2F1EC`, muted `#A6AEC2`, lines lifted one step (cobalt `#4C8BFF`).
- Type: Atkinson Hyperlegible Next throughout. Title 32/38 800, body 16/26, station label 15/20 700, UI 13/18, times tabular.
- Signature: the line. The lecture list's gutter is the folder's line and each lecture a station: ringed and filled for notes ready, hollow for being written up, amber ring for a failed new version, square for transcript only. The outline is a route of timestamped stops. Home draws the week as one line per folder. The popover draws recording as a line from start to now, and each class after Stop as a four-stop route.
- Kept from the hand: wins on audience recognition and holds on clarity, because station shapes are the status legend the list already needed.
- Risk: the most new vocabulary; every station must pair with a printed word and a VoiceOver label.

### D · Pastel Cards

Dark-first, from the four notes-app references the user supplied. Charcoal surfaces, rounded charcoal controls, and every lecture a pastel card in its folder's colour.

- Surface `#252525`, sidebar `#1C1C1C`, raised panel `#2F2F2F`, controls `#3B3B3B` (rounded squares, 40pt with a 12 radius on the Mac where the phone uses 52/14), white icons and labels. Card ink `#1C1C1C`, card date `#333333`, reading-pane date `#929292`, body `#F2F2F2`. Presentation boards sit on `#F6CD8F`.
- Type: Google Sans Flex (available in Paper). Cards 21/27 regular (17/22 in the narrow column), reading title 38/44 bold, body 17/30, meta 13/17.
- Folder tint mapping (stored name → pastel), offered to the iOS designer as the shared mapping: sage → teal `#8FCDBF`, tan → peach `#F6CD8F`, clay → salmon `#F2AB93`, slate → cyan `#94DCE8`, moss → lime `#E7EB9F`, rose → pink `#E895B0`, unfiled → lilac `#C893D6`.
- Layout: Home (nothing selected) is a full-width masonry grid of cards with an occasional wide card, under an "in progress" strip. Selecting a lecture narrows the grid to a two-column card column beside the reading pane, so the three-pane window survives with cards in the middle.
- States, with no new hues: notes ready is a filled pastel card. Still being written up is a dashed outline of the folder's pastel, with a white title, a pastel status line and four stage segments (saved, transcribed, uploaded, notes). New version failed is the filled card plus a dark "New version failed" chip, with a charcoal banner above the kept note. Transcript only is a charcoal card with a 1.5px pastel rim and a dark chip. The single exception, approved by the user, is the red recording dot (`#D93A3A`), used on the Recording chip and the Stop square wherever recording shows.
- Contrast adjustments: card dates use `#333333` rather than a pastel-tinted grey, so they reach 4.5:1 on lilac, the darkest pastel. The reading-pane date moves from `#8A8A8A` (4.4:1) to `#929292` (4.7:1) on `#252525`. In the light variant, outlines darken within their hue (teal `#4E8F82`, cyan `#4E9AA8`) and status text on white uses `#2F6B5F`.
- Light variant: the theme survives inversion in the grid. Pastel cards on `#F4F4F2` still read, but they lose the glow the charcoal gives them, and the reading pane becomes a generic white document. Dark stays the default.
- Against C: D is warmer and closer to the notes apps students already use, and it keeps "where is my class?" in the in-progress strip and the popover. C encodes state more precisely and scales better. Inside one folder D's grid is monochrome, and its states rely on outline and chip rather than a dedicated vocabulary.

### Recommendation

Lead with C. It turns the Mac's real job, knowing where each class is, into a glance, and its station vocabulary carries from the menu bar to the list to the home pane. Take A if the library window is the product's centre of gravity; take B if build speed and instant familiarity matter most.

## Search

The user has now brought search into scope. The Mac library window spec (`docs/superpowers/specs/2026-10-17-mac-library-window-design.md`, "Not building") still excludes it and needs updating. Search is drawn for directions C and D on the "Desktop — macOS" page, rows at y 6400 (C) and 7400 (D).

- **Scope:** lecture titles, folder names, every note section, and transcripts, across all lectures, or within the selected folder with "Search all lectures" offered. Results are grouped as Folders, Lecture titles, In notes (naming the section) and In transcripts (naming the timestamp).
- **Where it runs:** title, folder and summary-line matches come from data the window already holds. Note text and transcripts need a server full-text search, which means a new endpoint. That is new backend work; the library spec was written on the premise of "no new endpoints".
- **Entry:** ⌘F from any pane, also listed under Edit › Find. In C the field sits at the top of the lecture column; in D the header's search square expands into a full-width field. Esc clears it and returns to the list or grid.
- **Typing:** results update as you type (debounced about 150 ms). The count line says what was searched.
- **Highlight:** C underlines the matched word in the folder's line colour, in bold. D underlines it in near-black, semibold, on the card's pastel. In the reading view, the matched passage sits in a pastel panel.
- **Opening a result:** this opens the note scrolled to the matched passage, with a find bar ("“history” · 1 of 2 in this note", previous, next, Done). A transcript match opens the Transcript view at its timestamp.
- **Can't be searched yet:**
  - A class still on this Mac (not yet transcribed or uploaded) matches by title only.
  - A class whose notes are still being written up matches on its transcript, not its notes.
  - Offline, only titles, folders and the summary lines already loaded are searched, and a banner says so with Try again.
  - Nothing is cached on disk, so a window opened offline has nothing to search until it reconnects.

## Open questions

- Should the idle popover offer a manual Start for calls the detector misses, or does recording stay offer-only?
- Is "audio stays on the device" a product commitment the UI may state as a promise, or a description of today's architecture?
- Should the Mac show a transcription progress value, given no field carries one today?
- Is dark mode in scope for the first build of the library window?
- Should the folder tint names stored on the server (sage, tan, clay, slate, moss, rose) map one-to-one to each direction's six colours? For D the proposed mapping is listed above.
- Resolved: the user approved the red recording dot as D's one exception to the no-new-hues rule. It is used on the Recording chip and the Stop square.
- Should transcripts be searchable from the Mac, given that search runs server-side? Searching them is assumed here.
