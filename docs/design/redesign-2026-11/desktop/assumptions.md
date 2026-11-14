# Murmur for Mac — decisions and assumptions

## 2026-11-14 · The user's interview was answered from the repo docs
- Decided by: desktop designer agent, default (no access to the user)
- Why: the brief forbade questions; PRODUCT.md and the Mac specs answer users, scenes, constraints and principles.
- Rejected: pausing for an interview; inventing research.
- Rests on: PRODUCT.md; docs/superpowers/specs/2026-10-17-mac-library-window-design.md; 2026-09-22-macos-meeting-capture-design.md.

## 2026-11-14 · Surface mode is Operate, built code-led in Paper
- Decided by: desktop designer agent, default
- Why: every Mac surface is a working tool; impeccable's Operate rules keep layout, navigation and controls native and let the world lend only type, palette, density and one signature move.
- Rejected: a Persuade treatment for the library.
- Rests on: impeccable mode-operate rules.

## 2026-11-14 · Three directions: assigned, the designer's pick, and one challenger
- Decided by: desktop designer agent, default
- Why: impeccable's concept roll (seed:5a58f53ac3baec75) assigned candidate 6 of a seven-item grounded list, the library catalogue (A). The top grounded candidate, the highlighted handout, became the pick (B). Of six dealt challengers, the transit diagram held on audience recognition and clarity and became C. The cassette j-card, design-annual plate section, timetable slide rack, lexicon shoulder and darkroom exposure record were declined; their disciplines raised A (tabular duration lane, one UI family, rank by weight and case, guide words with a shoulder index, a strict neutral ramp).
- Rejected: the decision page and re-roll, which need a person to answer; the category standard of a white notes app with a purple accent, and the old terracotta world.
- Rests on: impeccable concept-seed output for this session.

## 2026-11-14 · C · Line is the recommended lead
- Decided by: desktop designer agent, default
- Why: the Mac's distinct job is knowing where each class is; C's stations encode pipeline state in the list, the popover and the home pane with one vocabulary.
- Rejected: A as lead (strongest reading, weaker on state); B as lead (most familiar, least distinctive).
- Rests on: brief.md, Success 1 and 2.

## 2026-11-14 · The idle popover has no manual Start for calls
- Decided by: desktop designer agent, default
- Why: MenuBarView.swift deliberately omits a meeting Start so that the offer is the only way a class recording begins; the redesign keeps that rule.
- Rejected: a "Record this Mac's audio" button in the idle popover, which would also count as a deliberate click and would cover calls the detector misses.
- Rests on: Sources/MurmurCore/UI/MenuBarView.swift comment above the Stop button.

## 2026-11-14 · The menu becomes a popover window
- Decided by: desktop designer agent, default
- Why: the brief asks for idle, recording and processing popover states; a `MenuBarExtra` in window style can show per-class stages that a plain menu cannot.
- Rejected: keeping NSMenu rows, which cannot draw a stage route or a level.
- Rests on: the task brief; WaitingSectionText's per-class rows.

## 2026-11-14 · Processing shows four stages: saved, transcribed, uploaded, notes
- Decided by: desktop designer agent, default
- Why: these are the pipeline steps the outbox and server statuses already distinguish (`needsTranscription`, upload queue, `generating`).
- Rejected: a percentage bar; no progress field exists for transcription or generation.
- Rests on: CaptureFinisher.swift; WaitingSectionText.swift; CaptureCardText badge cases.

## 2026-11-14 · Folder colours are remapped per direction
- Decided by: desktop designer agent, default
- Why: the stored tint names (sage, tan, clay, slate, moss, rose) belong to the retired palette; each direction maps them to its six colours in the same order.
- Rejected: keeping the old muted tints, which fail as lines (C) and swipes (B).
- Rests on: Mac library window spec, piece 1 tint list; FolderTint.displayTint.

## 2026-11-14 · Folder sidebar heading stays "Folders"
- Decided by: desktop designer agent, default
- Why: "folder" is the product's word on every surface; C's lines are a drawing, not a rename.
- Rejected: "Lines" as a label in C.
- Rests on: PRODUCT.md, Terminology.

## 2026-11-14 · Settings gains a "Recording" pane and renames Account to "This Mac"
- Decided by: desktop designer agent, default
- Why: offer, microphone mix and indicator position belong together and are the Mac's distinct settings; the account pane is about connecting this device, and v1 has no account.
- Rejected: leaving meeting controls under General.
- Rests on: SettingsView.swift sections; PRODUCT.md, "v1 is single-user".

## 2026-11-14 · Eyebrows above headings are removed
- Decided by: desktop designer agent, default
- Why: impeccable's craft floor bans a kicker above a heading; dates and folder names move beside or under titles, or into stamps (A) and pills (B, C).
- Rejected: HomePane's date eyebrow and the note's folder eyebrow as drawn in the old file.
- Rests on: impeccable craft-floor.md.

## 2026-11-14 · Demonstration content is synthetic
- Decided by: desktop designer agent, default
- Why: folder names (Calculus, Physics, Microeconomics, Modern History, Algorithms), lecture titles, "Dr Okafor", note text and the date Thursday 12 November 2026 are illustrative.
- Rejected: copying anything from the archived Paper file.
- Rests on: task brief.

## 2026-11-14 · Mocks use direction typefaces on chrome
- Decided by: desktop designer agent, default
- Why: SF Pro is not available in Paper; the build uses SF Pro for native controls and the direction face for titles, note body and signature elements.
- Rejected: Helvetica Neue as an SF stand-in, which would blur the directions apart.
- Rests on: get_font_family_info results for this file.

## 2026-11-14 · No file-level tokens
- Decided by: the task brief
- Why: three designers share the Paper file; tokens would collide.
- Rejected: set_tokens and create_tokens.
- Rests on: task brief.

## 2026-11-14 · Direction D · Pastel Cards added from user-supplied references
- Decided by: the user, via the coordinator's theme; layout and states by the desktop designer agent, default
- Why: the user asked for a fourth direction from four notes-app screenshots, shared with the iOS, website and widgets designers.
- Rejected: dropping the middle column entirely; a single reading view replacing the grid, as the phone does.
- Rests on: coordinator theme message; four reference screenshots dated 2026-11-14.

## 2026-11-14 · D's folder tint mapping
- Decided by: desktop designer agent, default; no iOS mapping existed in the iOS docs at the time
- Why: the mapping follows each stored name's hue: sage → teal, tan → peach, clay → salmon, slate → cyan, moss → lime, rose → pink. Lilac goes to unfiled, so all seven pastels are used and no folder shares unfiled's colour.
- Rejected: lilac for rose (pink is closer); unfiled as a neutral card, which would read as a state.
- Rests on: Mac library window spec tint list; coordinator's pastel list.

## 2026-11-14 · D keeps a red recording dot
- Decided by: desktop designer agent, default
- Why: macOS users read red as "recording"; a pastel dot would weaken the one signal that must never be missed.
- Rejected: a pastel or white dot only.
- Rests on: Brand commitment 2 (nothing records without a click, and a recording must be obvious).

## 2026-11-14 · D's controls are 40pt, not 52pt
- Decided by: desktop designer agent, default
- Why: pointer targets on the Mac don't need the phone's 52pt; 40pt with a 12 radius keeps the rounded-square character and exceeds the 24px WCAG 2.2 minimum target size.
- Rejected: 52pt controls in a toolbar.
- Rests on: WCAG 2.2 SC 2.5.8.

## 2026-11-14 · Search is in scope for the Mac library
- Decided by: the user
- Why: the user answered the open question; the library spec's "Not building: Search" needs updating.
- Rejected: leaving D's search control as decoration.
- Rests on: coordinator message relaying the user's answer.

## 2026-11-14 · Search covers titles, folders, notes and transcripts, with server full-text search
- Decided by: desktop designer agent, default
- Why: matching note content and transcripts needs the full text, and the window holds only summaries. A server search endpoint is the honest way to cover them; it is new backend work.
- Rejected: fetching every capture's detail to search on the client, which is the round trip the library spec already declined for summaries; title-only search, which would miss what students actually search for.
- Rests on: Mac library window spec, piece 6; `CaptureSummary.noteSummary`.

## 2026-11-14 · The red recording dot is approved for D
- Decided by: the user
- Why: it is the one exception to D's no-new-hues rule, used wherever recording shows.
- Rejected: a pastel recording mark.
- Rests on: coordinator message relaying the user's answer.
