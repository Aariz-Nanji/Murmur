# Murmur iPhone UI Assessment — 2026-12-10

The pastel cards and the note reading style work really well — the coloured exercise books make the library immediately scannable, and the dark note layout with pastel callouts feels warm and distinct. The cluttered feeling comes from extra chrome stacked around those cards, a few unaligned flows between Paper and code, and settings panels placed inline where a single row belongs. Everything below keeps the pastel look and note style intact.

---

## Top 5 things most worth fixing

1. **Stop the Action Button and Control Center from ending recordings (P1 · M).** Right now a second press of the Action Button or Control Center control **stops** the lecture instead of adding a Mark (`ToggleRecordingIntent.swift`, `RecordingControl.swift`). That directly breaks the no-Stop rule and makes an accidental pocket press (or an intentional Mark press) cut a lecture short.
2. **Declutter the three screens you look at most: Library, Lecture Note, and Settings (P2 · M).** On Library, stop pushing the 2-column pastel grid down behind a second full-width featured card and trim card footers from 3 wrapped lines to 1–2. On Lecture Note, pull the `In Drive` row and bottom `This version` box out of the reading flow and bring back Paper's 2-column rhythm for short pastel record cards. On Settings, tuck Google Drive and the 8-icon App Icon grid behind single rows so Settings fits on one screen like Paper `S1`.
3. **Add microphone-denied recovery and stop offline errors from popping modal alerts (P1 · M).** Tapping Record with the mic turned off never checks permission or opens Paper's `F6` recovery screen (`AudioRecorderService.swift`), and opening Library offline fires a blocking `"Something went wrong"` alert right over the Offline bar (`LibraryView.swift`).
4. **Fix the silent accessibility and token bugs: tiny tap targets, failing disabled contrast, white-on-white toggles, and clipped Dynamic Type inputs (P1 · S).** `FilterChip` (36pt), the Search scope pill (~26pt), and Live Activity `Mark` (~36pt) miss the 44pt target; disabled controls use `#8F8F8F` and `#A3A3A3` on `#3B3B3B` (3.46:1 and 4.44:1, both failing WCAG AA); `PastelButton` stays bright white when disabled; the Settings `Toggle` tints white on white; and `NamePrompt` clips text at a hardcoded 24pt height.
5. **Fix the broken everyday flows: waiting lectures disappear inside folder filters, Search drops the match on open, and you can't switch folders while recording (P1 · M).** Queued/offline recordings vanish whenever a folder filter is active (`LibraryView.swift:847`), tapping a search result opens a plain note with no highlight or match bar (`SearchView.swift`), `"New folder…"` inside Move abandons the move (`LibraryView.swift:176–194`), and the Recording screen's folder line isn't tappable (`RecordingView.swift:202–207`).

---

## Clutter: screen-by-screen tweaks (keeping the pastel and note style)

The pastel cards and note typography aren't the problem — it's the extra headers, duplicated indicators, inline configuration panels, and repeated footnotes fighting them for attention.

### Library (`LibraryView.swift`, `LibraryCards.swift` · Paper: *02 Library (dark)*)
- **What competes for attention:** Five vertical blocks stack before the 2-column pastel masonry starts (title + 2 buttons → status subtitle → filter chips → full-width dashed in-progress card → full-width featured summary card). Inside the grid, date + time + duration + folder name wrap onto 3 lines per card (`Yesterday, 2:00 PM` / `48 min · Modern` / `History`). After Stop, transcription progress also shows twice (top dashed card + floating toast over the FAB).
- **Remove:** The always-on `"Everything is written up."` subtitle (and only show a subtitle when something needs attention); the floating `transcribingNotice` toast whenever a waiting card is already at the top; the lone `"All"` chip when you have zero folders; the duplicate `"Record into this folder"` button inside empty folders (the Record FAB is already pinned right there).
- **Merge / demote:** Drop the second full-width featured summary card (or only show it when no in-progress card is at the top) so 4+ coloured pastel cards sit immediately above the fold like Paper *02 Library*.
- **Quieten:** Match Paper's shorter card meta — drop the clock time on `"Yesterday"`, drop duration on settled grid cards, and don't repeat the folder name on filed coloured cards (show `"No folder"` on lilac cards only, or keep it to 1–2 crisp lines).

### Recording (`RecordingView.swift` · Paper: *03 Recording in progress (dark)*)
- **What competes for attention:** Asymmetric 3-item top bar (`⌄` on the left, `● Recording` + `⋯` bunched on the right); a very dense 72-bar waveform inside the pastel card; two stacked durability messages (`"Keeps recording when you lock the phone."` inside the card + a 2-line storage footer below); a 3-line empty marks block (`"No marks yet"`, `"Started 12:54 PM"`, and a hint sentence); and a drop shadow on the docked white `Mark` button.
- **Remove:** The `"About 3 h 20 min of space left."` storage text when storage is healthy (keep `diskWarningLine` for low space only) so the footer stays a single line; remove the drop shadow from `MarkButton`.
- **Quieten:** Thin the waveform closer to Paper's ~40–48 bars; centre `● Recording` between `⌄` and `⋯`; when there are 0 marks, drop `"No marks yet"` and show just `"Started 12:54 PM"` cleanly until the first mark lands.

### Lecture Detail — Notes, Processing & Failed (`CaptureDetailView.swift`, `SubjectSectionView.swift` · Paper: *06 Processing*, *07 Lecture note*, *U5*, *F4*)
- **What competes for attention:**
  - *Ready notes:* Five stacked chrome layers take up almost the top half of the screen before Summary (`Back/Share/More` → Title → Swatch + meta → `In Drive: a Drive folder [Open]` bar → `Notes | Transcript | Marks (2)` segments). Then every subject item (`Results`, `Definitions`, `Equations`, `Worked examples`, `Practice questions`) stacks as a full-width pastel slab, and a settings-style `This version` box with raw model IDs sits at the bottom of the reading flow.
  - *Processing / Failed:* Stacks 6 blocks before any transcript text (`StageSquares` + duplicate `StageBars` inside the dashed card + `"Check for notes"` button + `Notes | Transcript | Marks` segments + an empty Notes paragraph).
- **Remove:** The unusable top-bar Export button during Processing/Failed (matching Paper *06*); the duplicate `StageBars` inside `processingPanel` (you already have `StageSquares` 12pt above it); `"Check for notes"` (pull-to-refresh + auto-sync already handle it); and the duplicate `"Export to Google Drive…"` item inside `⋯`.
- **Move behind a tap:** Fold `In Drive: ... [Open]` into a quiet inline link or inside the Export / `⋯` menu instead of a chunky button bar above the tabs. Move `This version` / `"Regenerate notes"` into `⋯` (leaving at most a quiet one-line timestamp footer at the end of the note).
- **Quieten & restore rhythm:** Restore Paper *07*'s **2-column grid** for short pastel record cards (`Results`, `Definitions`, short `Equations`), keeping full-width pastel cards for `Worked examples` and `Practice questions`. Cap inline marks under Summary at 2 (with a quiet `"See all N marks →"` link to the `Marks` tab when there are more). Use `#252525` instead of `#2F2F2F` inside the dashed `"New version coming"` banner so it feels lighter like Paper *F4*.

### Settings & Subpages (`SettingsView.swift`, `DriveSettingsGroup.swift`, `AppIconSettingsGroup.swift` · Paper: *S1–S3*)
- **What competes for attention:** Paper *S1* fits 4 calm groups on one screen. Shipped Settings injects all of Google Drive (4 rows, a full-width 56pt `Disconnect` button, and a 6-line footnote) AND an inline 4×2 grid of 8 colourful app icons right into the root Settings list, pushing `This iPhone` off-screen and making the chrome louder than the lecture cards.
- **Move behind a tap:** Collapse `Google Drive` to a single `SettingsRow` (`Google Drive · Connected >`) and `App icon` to a single `SettingsRow` (`App icon · Default >`), pushing each onto its own page. Move the Action Button help text out of `Privacy › Lock Screen & widgets` into `Recording`.
- **Remove:** Paper *S2*'s redundant 3-row static `"This setting also covers"` card (already said in the footnote); Paper *S3*'s Lock Screen note when `"Add a word after marking"` is off; the repeated 56-word Drive privacy footnote once Drive is already connected (replace with one short sentence).
- **Quieten:** Shorten the `Name before recording` footnote from 3 lines to 1 line, and use just the white `SelectionRing` on the chosen app icon (drop the extra floating circle badge).

### Search (`SearchView.swift` · Paper: *S1–S5*)
- **What competes for attention:** Up to 3 scope disclaimers visible at once (field placeholder + top `OfflineBar` + bottom `"Note text and transcripts weren't searched"` footnote), plus an extra `"Lectures"` heading above the top pastel card.
- **Remove:** The bottom footnote when `isOffline` (the `OfflineBar` already explains it), and the `"Lectures"` heading when no `"Folders"` group sits above it (matching Paper *S2*).
- **Quieten:** Trim the empty-search helper copy to one short line (`"Titles, folders and summaries."`).

### Folders, Folder Edit & Move to Folder (`FoldersView.swift`, `FolderEditSheet.swift`, `MoveToFolderSheet.swift` · Paper: *F1*, *F2*, *L7*)
- **What competes for attention:** `FoldersView` wraps a 5-row list in 4 blocks of instructional prose (`subtitle`, `notice`, `subjectNote`, and `deletionNote` telling you to long-press). `FolderEditSheet` adds a tall 64pt `"Automatic"` colour row (leaving the preview card flat grey on open) plus an extra bottom footnote. `MoveToFolderSheet` adds `"N recordings"` counters to every pastel row.
- **Remove:** The `"Automatic"` colour row in `FolderEditSheet` (pre-select an unused pastel like Paper *F2* so the preview starts in colour) and its bottom footnote; remove `deletionNote` from `FoldersView`.
- **Move behind a tap:** Put `"Delete folder"` and Google Drive folder pairing inside `FolderEditSheet` (keeping long-press as a shortcut) so you don't need instructions explaining where they hide.
- **Quieten:** In `MoveToFolderSheet`, drop `"N recordings"` (show the folder's subject or keep rows clean like Paper *L7*).

### Drive Export Sheets (`SingleExportSheet.swift`, `DriveExportSheet.swift`, `DriveExportProgressView.swift`)
- **What competes for attention:** Bulk export in Map mode stacks 7 groups on one sheet (including a redundant top `"Into:"` row and `"FOLDERS WITH NO DRIVE FOLDER"` even when every folder is already paired, plus 2 separate footnotes). Progress prints zeroed counters (`Done 0 · Unchanged 0 · Skipped 0 · Failed 0`).
- **Remove / merge:** Hide `"Folders with no Drive folder"` when 0 folders are unpaired; hide or merge the top `"Into:"` row in Map mode; merge the two footnotes into one short line; omit zero categories on the progress counter line.

### Live Activity, Dynamic Island & Designed Widgets (`RecordingLiveActivityWidget.swift`, `RecordingControl.swift` · Paper: *U1–U3*, *L1–L5*, *iOS — Widgets 01–05*)
- **What competes for attention:** Paper's Lock Screen & Dynamic Island boards pack a 36-bar static waveform, app icon + `"Murmur"` wordmark, `"0 marks"`, `"Open"` button, and `"Folder >"` all into one banner (the shipped Live Activity already wisely drops the waveform, wordmark, `"0 marks"`, and `"Open"` — keep that!). On Paper's Home Screen widgets, Small Record repeats `"Record"` twice, Medium Recording crams 3 clauses (`"2 marks · audio stays on this phone · stop in Murmur"`), and Large Revise adds two eyebrows plus a tiny 28×28 chevron button.
- **Remove / quieten:** Inside Dynamic Island expanded view, drop the `#1C1C1C` pill fill around `"● Recording"` so it sits cleanly on black. On Paper's future widgets: keep Medium Recording to `"2 marks"` only; drop the `"Revise · Maths"` eyebrow and 28×28 chevron button on Large Revise (make the whole question card tappable); show folder name + single `"Record"` button on Small Record.

---

## Where Paper and code differ most

| Area | Paper shows | Code actually builds |
|---|---|---|
| **Onboarding (*O1–O5*)** | 5-step pastel onboarding (Welcome, Mic, Lock Screen, Marks, Speech model) | **Not built.** First run goes straight to `EnrolmentView` (`"Setup secret"`). |
| **Mic denied (*F6*)** | Dedicated `"The microphone is off for Murmur"` screen with `Open Settings` | **Not built.** `AudioRecorderService.start` never checks mic permission. |
| **Library (*02*)** | Full-width dashed in-progress card, then 2-column pastel cards immediately | Adds a second full-width featured summary card above the 2-column grid + 3-line meta. |
| **Recording (*03*, *U4*, *L7*)** | Tappable folder picker, 5s post-mark optional word field, white Stop button | Static folder text (no picker), no post-mark word field; white Stop matches Paper (but conflicts with `DESIGN.md:211`). |
| **Search (*S1–S5*)** | Full-text notes/transcripts, dashed in-progress hits, match bar on open (*S3*) | Local titles/folders/summaries only (honest for now), all title hits filled pastel, no *S3* match bar on open. |
| **Lecture Note (*06*, *07*, *U5*)** | Transcript preview while processing; 2-column short pastel cards; no Drive bar | Tabs + empty state while processing; 1-column slabs; extra `In Drive` bar and bottom `This version` card. |
| **Settings (*S1–S3*)** | 1-screen 4-group hub; working toggles on *S2* (Lock Screen) and *S3* (Marks) | Huge inline Drive & 8-icon App Icon sections; *S2* and *S3* are read-only dead ends with no toggles. |
| **Action Button & Control (*L5*, *04*)** | Second press marks (never stops); Control switches `Record` → `Mark` | Second press **stops** recording; Control stays statically labelled `Record`. |
| **Widgets (*iOS — Widgets 01–05*)** | Home Screen (Small/Medium/Large), Lock Screen, StandBy, Tinted/Clear | **Not built.** Only Live Activity (Private only, no folder cycling) and Control Center exist. |

---

## Ranked findings

### P1 — Hurts use

#### 1. Action Button and Control Center stop active recordings instead of adding a Mark
- **Where:** Paper *D · Lock Screen recording — L5 Action Button mark (unlocked, other app)* & *D · Pastel Cards — 04 StandBy (day, night) · Control Center · Action Button*; `ios/MurmurWidgets/RecordingControl.swift:15–21`, `ios/MurmurNotes/Intents/ToggleRecordingIntent.swift:39–59`, `ios/MurmurNotes/Intents/RecordingIntents.swift:28–78`, `ios/MurmurNotes/Intents/RecordingToggle.swift:79–110`, `ios/MurmurNotes/Views/SettingsView.swift:283–285`.
- **What is wrong:** Pressing the Action Button or tapping the Control Center button while recording calls `.toggle`, which **stops and ends** the lecture. Meanwhile the Control Center tile stays statically labelled `"Record"`, so tapping `"Record"` silently stops recording. (`SettingsView.swift:284` even teaches this `"next press stops"` behaviour.)
- **Why it matters:** Violates Nielsen's **Error prevention**, **Visibility of system status**, and Murmur's locked user decision (`DESIGN.md:644, 695`: *"Nothing on the Action Button stops a recording"*). A pocket press or a student trying to bookmark loses the rest of the lecture.
- **Fix:** Replace `ToggleRecordingIntent` on the Action Button and Control Center with a `RecordOrMarkIntent` (start when idle, `RecordingRemote.shared.mark()` when recording). Back `RecordingControl` with a `ControlValueProvider` so the tile switches from `"Record"` to `"Mark"` while recording, update `SettingsView.swift:284`, and reconcile Paper *04* ("opens the recording screen") with *L5* ("adds a mark").
- **Effort:** M

#### 2. Microphone-denied recovery (`F6`) is unbuilt and recording start never checks permission
- **Where:** Paper *D · Folders & states — F6 Microphone turned off*; `ios/MurmurNotes/Recording/AudioRecorderService.swift:50–58, 210–284`, `ios/MurmurNotes/Views/LibraryView.swift:233–240, 1123–1135`.
- **What is wrong:** `RecordingError.microphoneDenied` is declared at line 51 but never checked or thrown in `start(type:)`. Tapping Record with mic permission off either records silence or dumps a generic error into `.alert("Something went wrong")` with only an `"OK"` button and no way to open iOS Settings.
- **Why it matters:** Breaks the #1 core task; violates Nielsen's **Help users recognize, diagnose, and recover from errors** and Intent / Articulate error standards (state what happened, why it matters, and give the recovery action).
- **Fix:** Check `AVAudioApplication.shared.recordPermission` before starting and present Paper's *F6* view with an `"Open Settings"` button (`UIApplication.openSettingsURLString`), `"Not now"`, and the Screen Time / school restriction note.
- **Effort:** M

#### 3. Offline and queued recordings vanish when a folder filter is active
- **Where:** Paper *D · Pastel Cards — 02 Library (dark)* & *08 Error + offline (dark)*; `ios/MurmurNotes/Views/LibraryView.swift:847`.
- **What is wrong:** `let pending = filter.folderId == nil ? await CaptureCoordinator.shared.pendingUploads() : []` drops every phone-local outbox recording whenever the user filters to a specific folder, even though `QueuedCapture.filing` already stores `.folder(id)`.
- **Why it matters:** Violates Nielsen's **Visibility of system status** — a student viewing `Thermodynamics` who records and stops offline sees nothing appear and assumes their lecture was lost.
- **Fix:** Filter `pendingUploads()` by `item.filing` (`.all` shows everything, `.unfiled` shows `.none`/`.unchanged`, `.folder(id)` shows items filed to `id`).
- **Effort:** S

#### 4. Going offline triggers a blocking `"Something went wrong"` alert on top of the Offline bar
- **Where:** Paper *D · Pastel Cards — 08 Error + offline (dark)*; `ios/MurmurNotes/Views/LibraryView.swift:233–240, 858–901`.
- **What is wrong:** `LibraryView.reload()` still fires network requests when `isOffline` is true, catches `URLError`, and pops a modal `.alert("Something went wrong")` with raw `error.localizedDescription` directly over the `OfflineBar`.
- **Why it matters:** Violates Nielsen's **Error prevention** and Intent / Articulate (vague `"Something went wrong"` + raw system error strings).
- **Fix:** Skip server calls inside `reload()` when `isOffline` (still refresh local outbox + speech model state silently and let `OfflineBar` speak). Map real server failures to plain-language recovery copy instead of raw `localizedDescription`.
- **Effort:** S

#### 5. Tappable controls under 44×44pt (`FilterChip`, Search scope pill, Live Activity `Mark`)
- **Where:** Paper *02 Library (dark)*, *S1 Search entry (dark)*, *U1 Lock Screen, private*; `ios/MurmurNotes/Design/PastelComponents.swift:264–288`, `ios/MurmurNotes/Views/SearchView.swift:98–114`, `ios/MurmurWidgets/RecordingLiveActivityWidget.swift:160–177`.
- **What is wrong:** (1) `FilterChip` puts `.padding(.vertical, 4)` and `.contentShape(Rectangle())` *outside* the `Button`, leaving the real hit target at 36pt. (2) Search's removable folder scope pill is ~26pt tall. (3) Live Activity `MarkButton` uses `.padding(.vertical, 8)` on subheadline text (~36pt tall vs Paper's 44pt) — missing it taps the card background and unlocks/opens the app instead of quietly marking.
- **Why it matters:** Fails **WCAG 2.2 Target Size**, Apple HIG 44×44pt minimum, and `design-tokens.json › size.minTargetIOS: 44` (Intent / Include).
- **Fix:** Move `.padding(.vertical, 4)` + `.contentShape(Rectangle())` *inside* `FilterChip`'s `Button` label; give the Search scope pill a `minHeight: 44` hit container inside the 52pt search bar; set `.frame(minWidth: 44, minHeight: 44)` on Live Activity `MarkButton`.
- **Effort:** S

#### 6. Disabled controls fail WCAG AA contrast (`#8F8F8F` / `#A3A3A3` on `#3B3B3B`) and `PastelButton` looks active when disabled
- **Where:** Paper *F5 Recording, interrupted by a call*, *08 Error + offline (dark)*, *S1 Search entry (dark)*; `ios/MurmurWidgets/RecordingLiveActivityWidget.swift:82–92, 167–173`, `ios/MurmurNotes/Design/PastelComponents.swift:337, 402, 409–446`, `ios/MurmurNotes/Views/RecordingView.swift:470, 512, 802`, `ios/MurmurNotes/Views/CaptureDetailView.swift:388`, `ios/MurmurNotes/Views/Drive/DriveComponents.swift:148`, `ios/MurmurNotes/Design/SheetChrome.swift:239, 248, 276`.
- **What is wrong:**
  - Live Activity disabled `Mark` uses non-token `#8F8F8F` on `#3B3B3B` = **3.46:1** (fails WCAG AA 4.5:1).
  - `PastelControlLabel` (disabled Pause/Stop/Mark/Back) uses `inkQuiet` (`#A3A3A3`) on `control` (`#3B3B3B`) = **4.44:1** (explicitly listed in `design-tokens.json` `forbiddenPairs`). `SettingsRow` also hits `#A3A3A3` on `#3B3B3B` while pressed.
  - `PastelButton` doesn't read `@Environment(\.isEnabled)` at all, so disabled primary buttons (`"Generate on a better model"`, `"Check for notes"`) stay bright white `#FFFFFF` and silently ignore taps. Other buttons (`RecordFAB`, `WideQuietButton`, `CaptureDetailView:388`) fall back to `.opacity(0.5–0.6)`, violating `DESIGN.md:479` ("solid colours, never reduced opacity").
  - Paper *S1* placeholder (`#929292` on `#3B3B3B` = 3.60:1) and *08* disabled button (`#7A7A7A` on `#2F2F2F` = 3.12:1) also fail AA (code already fixed *S1*).
- **Why it matters:** Fails **WCAG 2.2 AA Contrast (1.4.3)** (Intent / Include) and **Visibility of system status** (Evaluate).
- **Fix:** Use `inkMuted` (`#B5B5B5`, 5.46:1 on `#3B3B3B`) for disabled glyphs/labels on `control` (including Live Activity's disabled `Mark` and `PastelControlLabel`), read `@Environment(\.isEnabled)` in `PastelButton` to draw solid disabled faces matching `WideAccentButton`, and remove all `.opacity(...)` disabled hacks.
- **Effort:** S

#### 7. Settings `Toggle` tints white on white, hiding ON state
- **Where:** Code only — `ios/MurmurNotes/Views/SettingsView.swift:108–116`.
- **What is wrong:** `"Name before recording"` applies `.tint(theme.palette.accent)` (`#FFFFFF`) to a native SwiftUI `Toggle`. On iOS dark mode, `UISwitch`'s knob stays `#FFFFFF` over a `#FFFFFF` track (~1:1 contrast), making ON look flat and ambiguous.
- **Why it matters:** Fails **WCAG 2.2 AA Non-text Contrast (1.4.11)** (≥ 3:1 for active control state) and Apple HIG legibility (Intent / Include).
- **Fix:** Add a tiny accessible `ToggleStyle` matching `DESIGN.md:554` (`#FFFFFF` track with `#252525` knob when ON, `#3B3B3B` track with `#A3A3A3` knob when OFF, preserving native VoiceOver `.isToggle` and Reduce Motion).
- **Effort:** S

#### 8. Dynamic Type breaks `NamePrompt`, Drive `.segmented` picker, 4-column App Icon grid, and fixed `HStack` rows
- **Where:** `ios/MurmurNotes/Views/RecordingView.swift:149–174, 298–308, 773–779, 920–921`, `ios/MurmurNotes/Views/Drive/DriveExportSheet.swift:77–83`, `ios/MurmurNotes/Views/AppIconSettingsGroup.swift:24, 120–126`, `ios/MurmurNotes/Views/SettingsView.swift:385–396, 437–447`, `ios/MurmurNotes/Views/Drive/DriveComponents.swift:25–41`, `ios/MurmurNotes/Design/PastelComponents.swift:127–128, 237`.
- **What is wrong:**
  - `NamePrompt` constrains `SelectedTextField` to a hardcoded `.frame(height: 24)` while enabling Dynamic Type, clipping characters top and bottom at XL–AX5 (and renders SF Pro instead of Google Sans Flex).
  - `DriveExportSheet` uses native `.pickerStyle(.segmented)` for `"Match my folders"` / `"Choose a folder for each"`, which truncates with `"…"` at larger text sizes and drops Google Sans Flex.
  - `AppIconSettingsGroup` hardcodes 4 columns (~76pt each), overflowing/truncating `"Stage Progression"` and `"Four Folders"` at AX sizes.
  - `SpeechModelPage`, `ServerPage`, `DriveRow`, `RecordingView` marks header, and `MarkQuoteCard` header stay horizontal at AX sizes (and `RecordingChip` `.lineLimit(1)` truncates `"Paused by a call"` between two 52pt buttons).
- **Why it matters:** Fails **WCAG 2.2 AA Resize Text (1.4.4)**, Apple HIG Dynamic Type, and the One Family Rule (Intent / Include; Impeccable).
- **Fix:** Switch `NamePrompt` to `minHeight: 24` + proper sizing with Google Sans Flex; replace Drive's `.segmented` picker with `ViewThatFits` rounded segment buttons or two radio rows; drop `AppIconSettingsGroup` to 2 columns at `isAccessibilitySize`; adopt `SettingsRow`'s `VStackLayout` AX fallback on the remaining rows.
- **Effort:** S

#### 9. Tapping a search result opens a plain note with no match bar, highlight, or scroll-to-match
- **Where:** Paper *D · Pastel Cards — S3 Search result opened (dark)*; `ios/MurmurNotes/Views/SearchView.swift:302–306, 315–319`, `ios/MurmurNotes/Views/CaptureDetailView.swift:16–18`.
- **What is wrong:** Opening a match pushes `CaptureDetailView(summary: capture)` with no search query, so there is no `"1 of 3 for “eigen”"` bar, no highlighted hits, and no jump to the matching passage.
- **Why it matters:** Violates **Visibility of system status** and **Recognition rather than recall** (Evaluate) — users search to land on the answer, not re-read a 60-minute lecture from the top.
- **Fix:** Pass `searchQuery: String?` into `CaptureDetailView`, show Paper *S3*'s compact match bar (44×44 previous/next + `Done`), highlight matches, and scroll to the active match.
- **Effort:** M

#### 10. Cannot switch folders while recording, and `"New folder…"` inside Move drops the move
- **Where:** Paper *03 Recording in progress (dark)* & *L7 Choose a folder (Other folder…)*; `ios/MurmurNotes/Views/RecordingView.swift:202–207`, `ios/MurmurNotes/Views/MoveToFolderSheet.swift:52–55`, `ios/MurmurNotes/Views/LibraryView.swift:176–194`.
- **What is wrong:** (1) On Recording, the folder line is static `Text` with no chevron or `"Record into"` sheet — if you started from `"All"` or the Action Button, you can't file the lecture before Stop, so notes may generate with the wrong subject template. (2) In Library's `MoveToFolderSheet`, tapping `"+ New folder…"` jumps to `FoldersView`, creates the folder, and strands you there without moving the lecture you picked.
- **Why it matters:** Cognitive walkthrough breakages; violates Nielsen's **User control and freedom** and **Flexibility and efficiency of use** (Evaluate).
- **Fix:** Make Recording's folder line a 44pt button with a chevron opening a `"Record into"` sheet (`MoveToFolderSheet` style with Paper *L7*'s `"The recording keeps going while you choose…"` line). In `LibraryView`, keep the target lecture when opening `FolderEditSheet` from `MoveToFolderSheet` and file it automatically once the new folder is created.
- **Effort:** M

#### 11. Back / Export / `"Done"` scroll off-screen in Lecture Detail and Drive sheets, and bulk Drive export has no Stop button
- **Where:** `ios/MurmurNotes/Views/CaptureDetailView.swift:110–112`, `ios/MurmurNotes/Views/Drive/DriveComponents.swift:194–199`, `ios/MurmurNotes/Views/Drive/DriveExportProgressView.swift:88–150`.
- **What is wrong:** (1) `CaptureDetailView` puts Back/Export/More inside `ScrollView`, and `DriveSheetBody` puts the grab handle and `"Done"` inside `ScrollView`, so scrolling down a long lecture or folder list hides your exit and actions. (2) A running bulk Drive export has no `"Stop export"` button — closing the sheet leaves the run active.
- **Why it matters:** Violates **User control and freedom** (Evaluate) and **Wayfinding** / motor accessibility (Organize, Include).
- **Fix:** Pin `controlRow` above `ScrollView` in `CaptureDetailView` (matching `RecordingView.swift:70–85`) and pin `SheetGrabHandle` + `ScreenHeading` above `ScrollView` in `DriveSheetBody` (matching `MoveToFolderSheet.swift:30–34`). Add a secondary `"Stop export"` button on `DriveExportProgressView` while `run.isActive`.
- **Effort:** M

#### 12. Dynamic Island compact timer clips 1-hour+ lectures (and paused format disagrees)
- **Where:** Paper *U3 Dynamic Island*; `ios/MurmurWidgets/RecordingLiveActivityWidget.swift:68–71, 233–244`.
- **What is wrong:** `compactTrailing` caps `RecordingTimer` at `.frame(maxWidth: 52)`, clipping `1:05:12` on any lecture over 60 minutes (normal university lectures are 50–90 min). Also, paused/interrupted time formats with `.minuteSecond` (`65:12`), whereas running `Text(timerInterval:)` formats `1:05:12`.
- **Why it matters:** Violates **Visibility of system status** and **Consistency and standards** (Evaluate).
- **Fix:** Remove the hard `52` cap (allow flexible width with `.minimumScaleFactor(0.75)` and `.lineLimit(1)`), and format paused durations `>= 3600` with `.hourMinuteSecond`.
- **Effort:** S

#### 13. Retired privacy promises (`"safe"`, `"nothing is uploaded"`, `"Nothing about a recording is sent"`, `"audio stays"`) remain in iPhone copy and Paper widget boards
- **Where:**
  - `Sources/MurmurKit/Capture/WaitingSectionText.swift:73, 78` (shown on iPhone Library at `LibraryView.swift:580`): `"These are safe on this phone."`
  - `Sources/MurmurKit/Transcription/SpeechModelState.swift:130, 134` (shown on iPhone `Settings › Speech model` at `SettingsView.swift:409`): `"Recordings are safe..."` and `"Nothing about a recording is sent anywhere until its transcript is ready."`
  - `Sources/MurmurKit/Capture/DiscardRecordingText.swift:48–50` (shown on iPhone Recording at `RecordingView.swift:96–100`): `"...nothing is uploaded, and this never appears in your library."`
  - `Sources/MurmurKit/Capture/LibraryStateText.swift:250, 253` & `Sources/MurmurKit/Sync/NoteQueueHealth.swift:71, 77`: `"the transcript is safe"` / `"Your recording and its transcript are safe"`
  - `ios/MurmurNotes/Design/DesignGallery.swift:540` & `Sources/MurmurKit/Core/PrivacyCopy.swift:20`: `"The transcript, not the audio, is sent to your Murmur server..."`
  - Paper *02 Home Screen · dark wallpaper* & *05 States · renderings*: `"2 marks · audio stays on this phone · stop in Murmur"`
  - Paper *06 Processing* (`"The transcript is already safe."`), *08 Error + offline* (`"complete and safe"`), *F4 Transcript* (`"The transcript never changes."`), *S1 Search* (`"Audio is never searched."`), *O1 Welcome* (`"Built to keep your lectures private."`).
- **What is wrong:** Directly violates Murmur's standing privacy copy rule (`HANDOFF.md:49`, `DESIGN.md:692–693`: describe what happens today factually; never use `"safe"`/`"safely"`, `"never"`, `"nothing leaves"`, `"audio stays"`, or negative audio guarantees).
- **Why it matters:** Legal & trust risk (Intent / Articulate + product constraint).
- **Fix:** Replace `"safe"` with `"saved"` (`"Saved on this iPhone"` / `"Your transcript is saved"`), cut `"nothing is uploaded"` / `"Nothing about a recording is sent"` / `"audio stays on this phone"`, and rewrite `PrivacyCopy.whereItGoes` to state only what *is* sent (see Open Decision #3 below).
- **Effort:** S

---

### P2 — Clear improvement

#### 14. Library stacks too much chrome above the pastel cards and wraps card meta onto 3 lines
- **Where:** Paper *D · Pastel Cards — 02 Library (dark)*; `ios/MurmurNotes/Views/LibraryView.swift:330–346, 630–638`, `ios/MurmurNotes/Views/LibraryCards.swift:69–75`, `ios/MurmurNotes/Design/PastelCardState.swift:145–151`, `docs/screenshots/library.png`.
- **What is wrong:** Promoting a full-width featured card with a 3-line summary beneath an in-progress card pushes the 2-column pastel masonry into the bottom 40% of the screen, and narrow grid cards print date + time + duration + folder name (wrapping onto 3 lines with orphaned middots like `"50 min ·"`).
- **Why it matters:** Violates **Aesthetic and minimalist design** (Evaluate) and **Visual Noise Floor** (Impeccable) — the single biggest driver of Library feeling cluttered.
- **Fix:** Keep settled cards in the 2-column grid (or only feature a wide card when `inProgressSection` is empty), drop time from `"Yesterday"`, and omit duration on settled grid cards so meta stays 1–2 clean lines.
- **Effort:** M

#### 15. Lecture Detail stacks 5 chrome blocks before Summary, drops Paper's 2-column pastel cards, and puts `"This version"` in the reading flow
- **Where:** Paper *07 Lecture note (dark)* & *U5 Lecture note*; `ios/MurmurNotes/Views/CaptureDetailView.swift:121, 452–461, 581–599, 634–698, 840–887`, `ios/MurmurNotes/Views/SubjectSectionView.swift:28–32`, `docs/screenshots/lecture-notes.png`.
- **What is wrong:** `driveLine` (`In Drive: a Drive folder [Open]`) adds a 4th header block above the tabs; every subject record card (`Results`, `Definitions`, `Equations`) stacks full-width instead of Paper *07*'s airy 2-column grid; inline marks assume `sections[0]` is Summary and can't jump to the transcript; and a settings-like `This version` card with raw `note.model` interrupts the bottom of Notes.
- **Why it matters:** Violates **Aesthetic and minimalist design** (Evaluate) and **Visual hierarchy** (Impeccable).
- **Fix:** Move `In Drive` into a quiet inline link or Export/`⋯`, move `This version` / Regenerate into `⋯`, restore 2-column layout for short pastel record cards (collapsing to 1 column at AX Dynamic Type), anchor inline marks to `.summary` (cap at 2 + `"See all"` link), and make `MarkQuoteCard` tap-to-jump into Transcript.
- **Effort:** M

#### 16. Settings embeds all of Google Drive and the 8-icon App Icon grid inline
- **Where:** Paper *D · Onboarding & Settings — S1 Settings*; `ios/MurmurNotes/Views/SettingsView.swift:52–178`, `ios/MurmurNotes/Views/Drive/DriveSettingsGroup.swift`, `ios/MurmurNotes/Views/AppIconSettingsGroup.swift`.
- **What is wrong:** Root Settings expands from Paper's clean 4-group single-screen hub into a multi-screen scroll filled with a full Drive dashboard, a 56pt `Disconnect` button, a 6-line footnote, and 8 colourful app icons competing with the quiet charcoal UI.
- **Why it matters:** Violates **Working Memory Rule** (Impeccable) and **Information hierarchy** (Organize).
- **Fix:** Collapse `Google Drive` and `App icon` into single `SettingsRow` entries that push their own detail pages inside Settings' `NavigationStack`.
- **Effort:** M

#### 17. First-run onboarding (*O1–O5*) is unbuilt — new installs hit a jargon-heavy `"Setup secret"` screen with no speech-model download step
- **Where:** Paper *O1 Welcome* through *O5 Speech model*; `ios/MurmurNotes/MurmurNotesApp.swift:101–108`, `ios/MurmurNotes/Views/EnrolmentView.swift:33–100`.
- **What is wrong:** New users get no pastel welcome (*O1*), no mic pre-prompt (*O2*), and no upfront 600 MB speech model download (*O5*) — just `"Setup secret"` / `"device key"` / `"Keychain"`, with no show/hide toggle and a vague `"Registration was refused."` error (`MurmurAPIClient.swift:34`). Students can finish setup and hit a lecture hall offline without the speech model downloaded.
- **Why it matters:** Violates **Error prevention**, **Help and documentation**, and **Match between system and real world** (Evaluate).
- **Fix:** Build a streamlined 3–4 step first-run flow (`O1 Welcome` → simplified `Connect` with reveal toggle and plain error copy → `O2 Microphone` → `O5 Speech model`), skipping the crowded `O3`/`O4` config pages until those settings ship (keep `Private` and `Just a tap` as smart defaults).
- **Effort:** L

#### 18. Settings › `Lock Screen & widgets` and `Marks` are read-only dead ends
- **Where:** Paper *S1–S3*; `ios/MurmurNotes/Views/SettingsView.swift:97, 124, 256–316`.
- **What is wrong:** Both rows display a value + disclosure chevron (`Private >`, `Just a tap >`) like real settings, but open static read-only boxes (`DriveInfoRow`) with no toggles — and `"& widgets"` stays in the title even though no Home/Lock/StandBy widgets exist yet.
- **Why it matters:** False affordance; violates **User control and freedom** and **Consistency and standards** (Evaluate).
- **Fix:** Wire the two toggles into `MurmurPreferences` (renaming *S2* to `"Lock Screen"` until widgets ship), or until built, drop the fake value/disclosure affordance so Settings doesn't promise switches that aren't there.
- **Effort:** M

#### 19. Processing detail duplicates the 4-stage strip, keeps an unusable Export button, and buries the transcript behind tabs
- **Where:** Paper *D · Pastel Cards — 06 Processing & generating (dark)*; `ios/MurmurNotes/Views/CaptureDetailView.swift:153–158, 217–220, 242–318, 474–478`.
- **What is wrong:** `StageSquares` sits 12pt above a duplicate `StageBars` inside the dashed card (also read twice by VoiceOver); the top-bar Export button stays visible even though tapping it can only fail; `"Check for notes"` adds extra chrome; and Paper *06*'s direct transcript preview + `"Read the whole transcript"` CTA is replaced by 3 tabs + an empty Notes sentence.
- **Why it matters:** Violates **Aesthetic and minimalist design** and **Error prevention** (Evaluate).
- **Fix:** Hide Export while notes aren't ready, drop `StageBars` inside `processingPanel`, drop `"Check for notes"`, and show Paper *06*'s transcript preview + `"Read the whole transcript"` button while processing.
- **Effort:** M

#### 20. Library subtitle says `"Everything is written up."` above failed cards, and duplicates transcription status in a floating toast
- **Where:** Paper *02 Library (dark)*; `ios/MurmurNotes/Views/LibraryView.swift:339, 400–413, 455–457, 712–714, 744–757`, `Sources/MurmurKit/Capture/HomePaneText.swift:58–60`.
- **What is wrong:** (1) `HomePaneText.working` ignores failed/transcript-only cards, printing `"Everything is written up."` right above `"Notes did not generate"`. (2) `transcribingNotice` floats a second `"Transcribing on this phone…"` banner above the FAB while `waitingCard` already shows it at the top (and doesn't add bottom scroll clearance). (3) First run shows a lone `"All"` chip, and empty folders show both `"Record into this folder"` and the Record FAB.
- **Why it matters:** Violates **Visibility of system status** and **Aesthetic and minimalist design** (Evaluate).
- **Fix:** Account for failed cards in the subtitle (or hide it when nothing needs attention); drop `transcribingNotice` when `waiting` is non-empty; hide `chipRow` when `folders.isEmpty`; remove the duplicate inline Record button inside empty folders.
- **Effort:** S

#### 21. Search breaks the signature card-state rule, miscounts folder hits, and fails to save Recent searches on tap
- **Where:** Paper *S1–S5*; `ios/MurmurNotes/Views/SearchView.swift:54–56, 128, 256, 261–268, 276–321, 339–363, 376–395`.
- **What is wrong:** (1) `titleResult` draws in-progress and failed lectures as solid filled pastel cards instead of dashed outlines / rimmed cards. (2) Folder hits increment `total` but not `lectures`, showing `"1 match in 0 lectures"`. (3) `remember(query)` only fires on keyboard Submit, not on tapping a live result. (4) No Results drops Paper *S4*'s Recent chips and active folder-scope escape (`"Search all folders"`). (5) Tapping a matched folder keeps `query` typed, hiding other lectures in that folder, and `waitingMatches` returns `[]` whenever a folder scope is active.
- **Why it matters:** Violates **Consistency and standards** (`DESIGN.md:162`), **Error recovery**, and **Search/Browse clarity** (Organize).
- **Fix:** Branch `titleResult` on `CardTreatment.of(capture)`, separate folder count in the summary, record `remember(settled)` on result tap, add Recent chips + `"Search all folders"` to No Results, clear `query` on folder-match tap, and filter `waitingMatches` by `scope`.
- **Effort:** S

#### 22. Optional mark word (*U4*) is unbuilt, and Lock Screen `Mark` gives no haptic or `"Marked · 32:10"` confirmation
- **Where:** Paper *U4 Recording, mark with an optional word* & *L4 Marked from the Lock Screen*; `ios/MurmurNotes/Views/RecordingView.swift:359–362`, `ios/MurmurNotes/Intents/RecordingRemote.swift:234–241, 355–360`.
- **What is wrong:** `MarkTag` and `MarkQuoteCard` already render word badges (`"exam"`), but Recording has no transient post-mark word field. On the Lock Screen, `RecordingRemote.feedback(.success)` returns early unless `applicationState == .active`, so tapping `Mark` gives no haptic and no `"Marked · 32:10"` confirmation.
- **Why it matters:** Violates **Visibility of system status** (Evaluate) — students tapping `Mark` discreetly can't tell if it worked.
- **Fix:** Add an optional `lastMarkElapsed` confirmation state to the Live Activity (respecting Reduce Motion) and implement Paper *U4*'s 5-second optional word field behind the `Marks` setting.
- **Effort:** M

#### 23. Folders hides Delete and Drive pairing behind a long press, and `FolderEditSheet` adds a grey `"Automatic"` row
- **Where:** Paper *F1 Settings · Folders* & *F2 New folder (subject)*; `ios/MurmurNotes/Views/FoldersView.swift:146–149, 223, 236–247`, `ios/MurmurNotes/Views/FolderEditSheet.swift:92, 110–124, 241, 326–331, 348–392`.
- **What is wrong:** Delete and Google Drive pairing only exist in a hidden `.contextMenu`, forcing a 2-line instruction footnote. `FolderEditSheet` adds a 64pt `"Automatic"` row that starts the preview card flat grey, appends an extra footnote, and lacks `.scrollDismissesKeyboard(.interactively)`.
- **Why it matters:** Violates **Recognition rather than recall** (Evaluate) and **Visual minimalism** (Impeccable).
- **Fix:** Put `"Delete folder"` and Drive pairing inside `FolderEditSheet` (when editing), remove `deletionNote`, remove the `"Automatic"` row (pre-select an unused pastel like Paper *F2*), and add `.scrollDismissesKeyboard(.interactively)`.
- **Effort:** M

#### 24. Drive settings stack modal sheets 3 deep, lack loading/empty states, and diverge from `SettingsRow`
- **Where:** `ios/MurmurNotes/Views/Drive/DriveSettingsGroup.swift:51–53, 88–93, 120–139`, `DriveFolderMappingView.swift:52, 90–116, 147–180`, `DriveDefaultFolderSheet.swift:26–41`, `DriveComponents.swift:11–67`, `DriveExportSheet.swift:76–166`.
- **What is wrong:** `Settings` → `DriveFolderPairingsSheet` → `DriveFolderMappingView` → `DriveDefaultFolderSheet` stacks 3 modal sheets with repeated `"Done"` pills; `DriveFolderPairingsSheet` renders blank while loading or when 0 folders exist; `DriveRow` is 44pt instead of 52pt, has zero press highlight (`.plain`), and formats `"Label: Value"` on the left instead of trailing quiet values; busy mutations don't show a spinner or guard double-taps; Map mode stacks 7 groups even when 0 folders are unpaired.
- **Why it matters:** Violates **Apple HIG navigation** (drill-down lists belong in a `NavigationStack`), **Consistency and standards**, and **Visibility of system status** (Evaluate).
- **Fix:** Push Drive settings and folder pairing on Settings' `NavigationStack`, unify `DriveRow` onto `SettingsRow` (52pt + `RowPress`), add loading/empty states and busy guards, and hide `"Folders with no Drive folder"` when all folders are paired.
- **Effort:** M

#### 25. Share icon (`square.and.arrow.up`) only opens Google Drive, and Detail's `"Move to folder"` uses a colourless native menu
- **Where:** Paper *07 Lecture note (dark)*; `ios/MurmurNotes/Views/CaptureDetailView.swift:153–158, 916–947`, `docs/screenshots/lecture-notes.png`.
- **What is wrong:** Tapping the universal iOS Share icon only opens Google Drive export (no iOS Share Sheet / copy notes) and duplicates `"Export to Google Drive…"` inside `⋯`. Meanwhile `"Move to folder"` in `⋯` opens a monochrome system submenu instead of the pastel `MoveToFolderSheet` used in Library.
- **Why it matters:** Violates **Match between system and real world** and **Consistency and standards** (Evaluate; Apple HIG).
- **Fix:** Make `square.and.arrow.up` either offer `Share notes…` (`ShareLink`) + `Export to Google Drive…` or remove the duplicate item in `⋯`; present `MoveToFolderSheet` from Detail's `"Move to folder…"` item.
- **Effort:** S

#### 26. Technical jargon and contradictory Discard copy
- **Where:** `ios/MurmurNotes/Views/CaptureDetailView.swift:298, 337, 475, 506, 642–651, 714, 1019–1097`, `ios/MurmurNotes/Views/RecordingView.swift:263, 400`, `Sources/MurmurKit/Capture/DiscardRecordingText.swift:48–50`, `ios/MurmurNotes/Intents/RecordingRemote.swift:379–382`.
- **What is wrong:** (1) Detail says `"your server"` (students don't run a server — `DESIGN.md:684` says `"Murmur's server"`), exposes raw `note.model` strings, and dumps raw `error.localizedDescription` into alerts and Siri/Shortcuts dialogs (`RemoteError.couldNotStart`). (2) Recording's footer says `"Saved to this phone as it records."`, then Discard says `"Nothing has been saved yet"` — a direct contradiction right before an irreversible delete. (3) Paused card copy is a 34-word paragraph about iOS shutting down a paused recorder.
- **Why it matters:** Violates **Match between system and real world** and **Plain language** (Evaluate; Articulate).
- **Fix:** Standardise on `"Murmur"` / `"Murmur's server"`, map API/audio errors to plain recovery text, rewrite Discard to `"The audio on this phone is deleted straight away and won't appear in your library. Nothing brings it back."`, and tighten the paused note to one short sentence.
- **Effort:** S

#### 27. VoiceOver, Reduce Motion, and Always-On Display gaps
- **Where:** `ios/MurmurNotes/Views/RecordingView.swift:292–330, 595, 720–739`, `ios/MurmurNotes/Views/FolderEditSheet.swift:426–439`, `ios/MurmurNotes/Views/SettingsView.swift:224–275`, `ios/MurmurNotes/Views/AppIconSettingsGroup.swift:41, 132–135`, `ios/MurmurWidgets/RecordingLiveActivityWidget.swift:20–78, 108, 148`.
- **What is wrong:**
  - Recording's combined marks container drops `"Started 12:54 PM"` and mark labels (`mark.label`) from VoiceOver.
  - `FolderEditSheet` speaks internal tint enum names (`"Slate"`, `"Moss"`, `"Tan"`) instead of visible pastel names (`"Cyan"`, `"Lime"`, `"Peach"`).
  - `ReducedLevelMeter` still updates at 20 Hz instead of 1 Hz (`DESIGN.md:739`).
  - `AfterStopWords` in Live Activity misuses `.updatesFrequently` on static phase text; Live Activity doesn't handle `@Environment(\.isLuminanceReduced)` (Always-On Display) or `@Environment(\.widgetRenderingMode)` (Tinted/Clear monochrome).
  - `LockScreenSettingsPage` overrides its preview caption's accessibility label; `AppIconChoice` bakes `", selected"` into its label instead of `.isSelected` trait and shows errors as quiet grey footnote text.
- **Why it matters:** Fails **WCAG 2.2 / VoiceOver / Reduce Motion** commitments (`PRODUCT.md:211`, Intent / Include).
- **Fix:** Keep `"Started"` and mark words in VoiceOver, return `tint.pastel.name`, throttle `ReducedLevelMeter` to 1 Hz, drop `.updatesFrequently` from `AfterStopWords`, add AOD/monochrome handling to Live Activity, and use `.isSelected` + `OfflineBar`-style error feedback in `AppIconSettingsGroup`.
- **Effort:** S

#### 28. Home Screen, Lock Screen, and StandBy widgets are unbuilt; headless Action Button ignores last folder; after-Stop Live Activity disagrees with Paper *U3* & `DESIGN.md`
- **Where:** Paper *iOS — Widgets 01–05*, *U2*, *U3*, *L1–L3*; `ios/MurmurWidgets/MurmurWidgetsBundle.swift:10–17`, `ios/MurmurWidgets/RecordingLiveActivityWidget.swift:34–75, 120–150`, `ios/MurmurNotes/Intents/RecordingRemote.swift:245–258`, `ios/MurmurNotes/Intents/RecordingActivityAttributes.swift:36`.
- **What is wrong:** (1) None of the Home Screen, Lock Screen, or StandBy widgets exist yet. (2) `startHeadless()` hardcodes `filing: .unchanged` instead of the last-used folder. (3) `DESIGN.md:636–638` says no after-Stop Live Activity, yet both Paper *U3* and code build one — and code shows a hollow ring in Dynamic Island `compactLeading`/`minimal` (same icon as paused), ignores `state.headline`, and omits the 4 stage pips.
- **Why it matters:** Violates **Consistency and standards** and **Efficiency of use** (Evaluate).
- **Fix:** Resolve the last-used folder in `startHeadless()`, align after-Stop Live Activity (use a crisp checkmark in `minimal`, read `state.headline`, add 4 quiet stage pips, and update `DESIGN.md:636–638`), and build widgets in phases after fixing the stale Paper widget board details in finding #33.
- **Effort:** L

---

### P3 — Polish

#### 29. Mixed `"lectures"` vs `"recordings"` wording
- **Where:** `ios/MurmurNotes/Views/LibraryView.swift:1256, 1287, 1336`, `FolderEditSheet.swift:421, 453`, `MoveToFolderSheet.swift:93, 195`.
- **What is wrong:** Some sheets and alerts say `"recording"`/`"recordings"` where the rest of the app says `"lecture"`/`"lectures"` (`PRODUCT.md:143`: *"The UI says lecture"*).
- **Why it matters:** **Consistency and standards** (Evaluate; Articulate).
- **Fix:** Use `"lecture"` / `"lectures"` everywhere except live capture on `RecordingView`.
- **Effort:** S

#### 30. Drive sheet heading ellipses, ALL-CAPS labels, and awkward fallback phrasing
- **Where:** `ios/MurmurNotes/Views/Drive/SingleExportSheet.swift:47, 65–72`, `DriveExportSheet.swift:87, 157, 327, 351`, `DriveFolderMappingView.swift:121`, `DriveDefaultFolderSheet.swift:50`, `DriveExportProgressView.swift:32–35, 156`, `CaptureDetailView.swift:841`.
- **What is wrong:** Screen headings carry trailing ellipses (`"Export to Google Drive…"`, `"Change…"`), `GroupLabel` uses `.uppercased()` against D's sentence case, single-lecture export says `"Include transcripts"` (plural), missing Drive folder name prints `"In Drive: a Drive folder"`, nil destination prints `"Into: Choose a Drive folder…  Change… ›"`, and progress keeps `"Exporting to Google Drive"` as its title after finishing.
- **Why it matters:** **Wayfinding** and **Plain language** (Organize; Articulate).
- **Fix:** Strip ellipses from headings (`"Export to Google Drive"`, `"Choose Drive folder"`), drop `.uppercased()`, use singular `"Include transcript"`, show `"Exported to Google Drive"` when folder name is absent, and switch the progress heading to `"Export finished"` / `"Export stopped"` when done.
- **Effort:** S

#### 31. Dead `"New"` dot, generic `"Making notes…"` on Library cards, and missing `"No folder"` count
- **Where:** Paper *02 Library (dark)* & *F1 Settings · Folders*; `ios/MurmurNotes/Views/LibraryCards.swift:38–45`, `ios/MurmurNotes/Design/PastelCardState.swift:82`, `ios/MurmurNotes/Views/FoldersView.swift:250–266`.
- **What is wrong:** `LectureCard.isChanged` is implemented but never wired by `CaptureCard`; Library cards always show `"Making notes…"` instead of `"Writing science notes…"` (already built in `CaptureDetailView`); `FoldersView` omits the unfiled count on `"No folder"`.
- **Why it matters:** Minor Paper-vs-code polish and **Visibility of system status** (Evaluate).
- **Fix:** Wire `isChanged` (or remove dead code), reuse subject-specific progress strings in `StageStrip`, and pass the unfiled count into `FoldersView`.
- **Effort:** S

#### 32. Small visual and token drifts (`MarkButton` shadow, `failurePanel` ground, `hairline` colour, Dynamic Island box-in-box, widget font)
- **Where:** `ios/MurmurNotes/Views/RecordingView.swift:192, 516–518`, `CaptureDetailView.swift:359, 527–536`, `MurmurPalette.swift:135`, `RecordingLiveActivityWidget.swift:34–37, 195–211`, `ios/MurmurWidgets/Info.plist`.
- **What is wrong:** `MarkButton` casts a shadow on a docked bar (breaks Float Only Rule); `failurePanel` fills `#252525` instead of `#2F2F2F` (`DESIGN.md:715`) and `"New version failed"` has no banner container or inline `"Try again"`; `MurmurPalette.hairline` points to `#3B3B3B` instead of `#333333`; Dynamic Island expanded `StatusChip` draws a `#1C1C1C` pill inside `#000000`; `MurmurWidgets/Info.plist` doesn't register `GoogleSansFlex` and uses retired `#1A1A1A` ink.
- **Why it matters:** **Visual consistency** and **Token discipline** (Impeccable).
- **Fix:** Remove `MarkButton` shadow, use `groundRaised` on `failurePanel` + rimmed banner on `"New version failed"`, wire `hairline` to `PastelNeutral.hairline`, omit the chip background inside Dynamic Island, sync widget ink to `#1C1C1C`, and register `GoogleSansFlex` in `MurmurWidgets/Info.plist` once card widgets ship.
- **Effort:** S

#### 33. Stale Paper board details to tidy before building widgets & onboarding
- **Where:** Paper *O5 Speech model*, *O3/O4*, *U3 Dynamic Island*, *L2/L8 Lock Screen*, *iOS — Widgets 01*, *02*, *04*, *05*.
- **What is wrong:** (1) *O5* downloading card and widget *01*/*05* in-progress cards draw a **solid** pastel border instead of **dashed** (Ruling 4), and widget *05* State 4 uses a desaturated pastel (retired by Ruling 5). (2) *O3*/*O4* use non-token `#C9C9C9`. (3) *U3* Private Dynamic Island leaks pastel teal. (4) *L2* locked folder cycling relies on colour swatch alone (fails WCAG 1.4.1 Use of Color). (5) *L8*'s locked notification fallback isn't feasible for locked iOS 18+ Action Button starts (iOS requires an active Live Activity to keep the mic open in the background). (6) Control Center 2×1 `"● Recording 23:14"` crowds the right edge on *04*; Small widget State 4/5 buttons are 40pt instead of 44pt.
- **Why it matters:** Fixing these on Paper stops engineers from building retired states or platform-impossible flows.
- **Fix:** Update those borders/colours/sizes on Paper, omit blind locked folder cycling in Private mode, scope *L8* to "started in-app then locked with Live Activities off", and trim Control Center's recording subtitle to `"● 23:14"` or `"Recording"`.
- **Effort:** S

#### 34. Small interaction and microcopy polish
- **Where:** `ios/MurmurNotes/Views/SearchView.swift:204, 293, 320`, `LibraryView.swift:371, 645`, `FolderEditSheet.swift:234–239`, `SettingsView.swift:75, 99, 326`, `Sources/MurmurKit/AppIcon/AppIconVariant.swift:153`, `CaptureDetailView.swift:853, 1177`.
- **What is wrong:** Search rows have no pressed highlight (`.plain`); Library loading `ProgressView`s have no VoiceOver label; 46pt swatches + 5pt outward ring leave 1pt gap on 375pt iPhone; Settings row `"How Murmur handles your recordings"` pushes a page titled `"Your recordings"`; `AppIconText.iOSFootnote` mentions internal name `"Default is Original."`; Drive `Link("Open")` reads only `"Open"` in VoiceOver; Rename alert message sounds scolding (`"A blank name makes a lecture you cannot tell from its neighbours."`).
- **Why it matters:** Native polish and small screen-reader / wayfinding clarity (Impeccable; Include; Articulate).
- **Fix:** Add `RowPress()` to Search rows, `.accessibilityLabel("Loading lectures")` on spinners, shrink `TintSwatch` to 44pt, match the Privacy row/page title, drop `"Default is Original."`, add `.accessibilityLabel("Open in Google Drive")`, and soften/remove the Rename alert body.
- **Effort:** S

---

## Open decisions (`docs/HANDOFF.md`)

1. **Item 1 — The red rule on Start recording:** **Follow the boards** (allow `#FF6B5E` as the record dot on `Start recording` as well as live recording indicators), **and update `DESIGN.md:211` for iPhone Stop** — both Paper (*03 Recording in progress*) and the shipped iPhone app draw the iPhone Stop square in **white** `#FFFFFF`, so keeping iPhone Stop white (with red reserved for live recording + Mac's `Start recording` / `Stop and save`) keeps iPhone's recording screen calm and matches what's already drawn and built.
2. **Item 3 — The `"safely"` and privacy wording (where it appears on iPhone):** **Drop `"safely"` and `"safe"` everywhere and replace `"The transcript, not the audio, is sent…"` with a plain present-tense statement of what is sent** (e.g. `"Recordings are transcribed on this iPhone. The transcript is sent to Murmur's server to write your notes."`). On iPhone, clean up these exact spots: `WaitingSectionText.swift:73, 78` (`"These are safe on this phone."` → `"These are saved on this phone."`), `SpeechModelState.swift:130, 134` (`"Recordings are safe..."` → `"Recordings wait on this phone..."`; cut `"Nothing about a recording is sent anywhere until its transcript is ready."`), `DiscardRecordingText.swift:48–50` (cut `"Nothing has been saved yet"` and `"nothing is uploaded"`), `LibraryStateText.swift:250, 253` & `NoteQueueHealth.swift:71, 77` (`"is safe"` → `"is saved"`), `PrivacyCopy.swift:20` & `DesignGallery.swift:540`, `SettingsView.swift:333` (optional: trim `"The audio isn't uploaded."`), plus Paper widget boards *02* & *05* (`"audio stays on this phone"`), *06*/*08* (`"safe"`), *F4* (`"never changes"`), *S1* (`"never searched"`), and *O1* (`"Built to keep your lectures private."`). Note that `ios/MurmurNotes/Info.plist:30` is already clean (`PRODUCT.md:85–86` is just stale).
3. **Item 5 — Small tokens (`#2A2A2A` / `#333333`, lilac current-stage `#765C7E` vs `#7A6280`):** **Do not add `#2A2A2A` or a duplicate `#333333` surface neutral, and keep `#765C7E` for lilac `stageCurrent`.** `#2A2A2A` is only 1.07:1 from both `#252525` and `#2F2F2F` (visually indistinguishable — keep it strictly as `text.onCardSecondary`), `#333333` already exists as `neutral.hairline` (just wire `MurmurPalette.swift:135` to use it), and `#765C7E` is the exact 50/50 sRGB mix of `#C893D6` into `#252525` matching all 6 other pastels (updating the board from `#7A6280` keeps the formula consistent).

---

## What I could not check

- **Live simulator or real-device rendering:** Per task rules, I did not boot a simulator or run the app. Visual checks used Paper artboards, `docs/screenshots/{library,recording,lecture-notes}.png`, and static SwiftUI layout inspection.
- **Dynamic Type at AX1–AX5 and 375pt iPhone SE viewports at runtime:** Wrapping, truncation, and keyboard avoidance (`EnrolmentView`, `FolderEditSheet`, `NamePrompt`) were audited from code modifiers rather than live renders.
- **Live VoiceOver traversal and interactive pop gesture:** Accessibility modifiers and the `UINavigationController` swipe-back extension (`MurmurNotesApp.swift:41–50`) were verified in source, not tested with VoiceOver or edge-swipe inside horizontal `ScrollView`s on hardware.
- **Hardware-only Live Activity & Action Button behaviour:** Could not test Always-On Display dimming, iOS 18/26 `AudioRecordingIntent` transitions, Lock Screen haptics inside `LiveActivityIntent`, or 1-hour+ Dynamic Island timer width on a physical iPhone.
- **Live Google Drive OAuth, Picker web sheets, and future server-side Search (`GET /api/search`):** Audited SwiftUI views and `DriveExportText`, not live `ASWebAuthenticationSession` sheets or unbuilt server search responses.
