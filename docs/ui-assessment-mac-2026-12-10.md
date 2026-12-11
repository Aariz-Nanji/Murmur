# Murmur Mac UI Assessment

The pastel-card look on `#252525` charcoal and the note reading layout both work really well — keep them. The filled-vs-dashed-vs-rimmed card language is clear at a glance, the reading pane's 680pt measure and aligned timestamp/question lanes are calm to study from, and keeping all the state wording in shared `MurmurKit` types makes failure copy honest and steady.

Where the Mac app feels cluttered or rough isn't the visual style — it's too many controls competing at the same time (three fixed panes while reading, 8 tiny Settings tabs, 7+ buttons on onboarding steps, and non-idle popovers piling the full idle layout underneath). Every recommendation below is a targeted tweak that keeps the pastel look and note style intact.

---

## Top 5 Most Worth Fixing

1. **Stop stacking the idle view under non-idle menu-bar popovers.** When the Mac isn't connected or the speech model is missing/downloading, `MenuBarView` renders the alert panel *and* the full dictation card, 3-line call-offer explanation, and Start recording row right underneath — even advertising "Hold Right ⌥ to dictate" right below "Dictation waits for the speech model". Match Paper: show only the state card, its action, and a clean footer.
2. **Add guardrails to one-click destructive actions.** Clicking **Disconnect this Mac** in Settings immediately wipes the Keychain key with no confirmation, and the menu-bar popover keeps a bare power-button **Quit** (`⌘Q`) next to **Open library** even while recording a live class. Confirm Disconnect (like Drive already does) and hide Quit from the popover footer during recording and writing up.
3. **Let the Library window narrow down and collapse panes while reading.** `LibraryWindow` is locked to `1160pt` minimum width with Sidebar (`232pt`) + Card column (`388pt`) permanently eating `620pt` beside the note. That makes side-by-side study impossible on a 13"/14" MacBook and floods your peripheral vision with bright cards while reading. Add a pane toggle (or collapse the card column/sidebar when reading) and drop the minimum width to ~`820pt`.
4. **Fix stale onboarding instructions and wrong-tab Settings links.** Onboarding Step 6 still tells new users to "click the microphone in the menu bar and choose Start Dictation" and "choose Stop Recording Meeting from the menu bar" — neither exists in the Design D popover. And "Connect this Mac…" in the Library plus "Open Dictation Settings" in onboarding both open Settings on whatever tab was last used instead of jumping to `This Mac` / `Dictation`.
5. **Trim Settings from 8 sparse tabs down to 5 and clean up General & Drive.** Eight 84pt tabs pack the 760pt bar while several panes only hold 2–3 rows. Merge overlapping tabs (e.g. Dictation + Speech model, This Mac + Drive), put the 8 App Icons into Paper's 4×2 grid (tucked away when Dock icon is off), and remove the duplicate `Disconnect`/`Export` row titles and redundant `Create…` buttons on every Drive folder row.

---

## Clutter: Window by Window

Everything here keeps the charcoal ground, pastel cards, and note typography untouched — just lowers the noise floor so the main task wins.

### Menu-bar popover (`MenuBarView.swift`)
- **What competes for attention:** In Idle, five stacked blocks compete inside 340pt: header badge, dictation card, a 3-line prose paragraph explaining call detection, the Start recording button (plus an extra permission note under it), two pastel recent cards, and a 3-button footer. In `notConnected` / `speechModelMissing` / `gettingSpeechModel`, the entire idle body stacks *below* the alert panel. In `Recording` and `Writing up`, the Gear and Quit buttons stay in the footer. Inside the Gear menu, 10 mixed items (including debug actions and a duplicate Quit) sit together.
- **What to change:**
  - **Remove** the idle stack from `notConnected`, `speechModelMissing`, and `gettingSpeechModel` (keep at most a compact Start recording row only if manual recording is still needed there; never show the dictation card when the model is missing).
  - **Quieten** the 3-line call-offer paragraph in Idle — once a user has recorded or dismissed a call once (or just in general), cut it to one short helper line under **Start recording** ("Auto-offers in Zoom, Teams & Meet. Missed one? Start here.") instead of a standalone 3-line block.
  - **Remove** the Gear and Quit buttons from the footer during `Recording` and `Writing up` (matching Paper `8BN-0` and `H0K-0`), leaving full-width **Open library ⌘L**.
  - **Remove** the duplicate **Quit Murmur** inside the Gear menu (or drop the footer power icon and keep Quit inside Gear — having it in both places is redundant).
  - **Move behind a click / Option-key** the debug items in the Gear menu (`Open Meeting Recordings`, `Open Log`, `Save Last Recording to Downloads`) — either into a `Troubleshooting` submenu or Option-held items, matching Paper `H5B-0`'s clean 6-item menu.

### Library window (`LibraryWindow.swift`, `FolderSidebar.swift`, `HomePane.swift`, `LectureList.swift`)
- **What competes for attention:** When a lecture is open, three panes compete at once: the sidebar (`232pt`), a two-column bright pastel card grid (`388pt`), and the reading pane. On Home, the bottom-left sidebar carries a boxed "Ready / Transcribed on this Mac." status card even when everything is healthy, and First Run draws two giant card-like instructional tiles inside a dashed frame plus a footer line repeating the same message.
- **What to change:**
  - **Move behind a click** the sidebar and/or card column while reading: add a quiet sidebar/list toggle (e.g. `⌘\`) or let clicking the reading pane expand to a calm two-pane (sidebar + note) or single-pane reader, especially below `1100pt`.
  - **Quieten** the sidebar's bottom `Ready` status card when healthy — render it as flat quiet text on `#1C1C1C` (no `#2F2F2F` raised box) and reserve the raised card treatment for non-ready states (`Offline`, `Not connected`, `Can't reach Murmur`).
  - **Quieten** the First Run screen (`HomePane.swift`): replace the bright cyan instructional tile with neutral `#2F2F2F` (so pastels stay strictly for actual lectures/folders) and drop the redundant footer line that repeats the same call-offer copy.

### Lecture view / Reading pane (`NoteDetailPane.swift`, `NoteSectionViews.swift`)
- **What competes for attention:** The top-right toolbar lines up four differently sized controls (`Note | Transcript` at 36pt, `Export`, `Regenerate`, and `×` Close at 40pt). When regenerating, both a pastel `regenerationNote` line under the title *and* a full dashed `A new version is coming.` banner say the exact same thing back-to-back.
- **What to change:**
  - **Move behind a click** `Regenerate` (or quieten it into a `⋯` / icon control once notes exist), since students read notes far more often than they regenerate them — keeping `Note | Transcript`, `Export`, and `Close` clean and even at 40pt.
  - **Remove** the duplicate pastel `regenerationNote` line under the metadata whenever the `A new version is coming.` dashed card is already showing.

### Settings window (`SettingsView.swift`, `PermissionsSettingsSection.swift`, `DriveSettingsTab.swift`)
- **What competes for attention:** Eight top-level tabs (`General`, `Dictation`, `Recording`, `Permissions`, `Speech model`, `This Mac`, `Drive`, `Advanced`) crowd the 760pt header, even though several tabs only have 2–3 rows. On **General**, 8 app icons squeeze into a single cramped row right below a Dock toggle that is OFF by default. On **Dictation**, a technical `Event tap: Listening` row sits inside the main `Hotkey` box. On **Recording** and **This Mac**, the identical `Where it goes` privacy box appears twice. On **Drive**, every folder row shows two buttons (`Choose…` and `Create…`) even though `Create` is already inside `Choose…`, and `Disconnect` / `Export` repeat their own label on both sides of the row.
- **What to change:**
  - **Merge** the 8 tabs into **5**: `General` (app behaviour + updates + permissions link/summary), `Dictation` (hotkey, modes, limits, speech model), `Recording` (call offers, indicator position, permissions or keep `Permissions` as tab 4 if troubleshooting stays frequent), `Sync & Drive` (This Mac + Google Drive + one `Where it goes` box), and `Advanced` (text insertion, event tap status, diagnostics).
  - **Move behind a click / collapse** the App icon picker when "Show Murmur in the Dock" is off (or show it in Paper's 4×2 grid inside a disclosure row).
  - **Move** `Event tap` from Dictation › Hotkey into Advanced › Diagnostics (and rename it to something plain like "Hotkey listener").
  - **Remove** the duplicate `Where it goes` group from one of the two tabs, the duplicate `Disconnect`/`Export` left-hand row titles in Drive, and the redundant `Create…` button beside `Choose…` on Drive folder rows.

### Onboarding window (`OnboardingView.swift`)
- **What competes for attention:** Permission steps (Accessibility, Input Monitoring) show **7 buttons at once** (`Take me there`, `Check Again`, `Quit & Reopen Murmur`, `Set Up Later`, `Back`, `Skip for Now`, `Grant Access`), plus 3 more inside the disclosure group. Step 6 (`First recording`) packs dictation instructions, a live key check, a practice text box, a troubleshooting disclosure, *and* a class-recording card into one scrolling 560pt window.
- **What to change:**
  - **Merge** `Grant Access` (footer) and `Take me there` (body) into one primary action per permission step; drop `Check Again` (the 1 Hz poller already updates automatically) and move `Quit & Reopen Murmur` so it only appears once the permission flips to `needsRestart` or inside the troubleshooting disclosure.
  - **Remove** one of `Set Up Later` vs `Skip for Now` on the same footer bar (keep `Set Up Later` as the consistent escape hatch, or `Skip` as a subtle secondary).
  - **Remove** the `Record a class` panel from Step 6 (`firstRecordingStep`), since Step 7 (`Recording classes`) immediately follows and covers class recording properly.

### Floating HUD & Meeting offer (`HUDContentView.swift`, `MeetingPromptView.swift`)
- Already fairly clean and compact — no major clutter to cut, only targeted interaction/copy fixes below.

---

## Ranked Findings

*Priority key: **P1** hurts use, **P2** clear improvement, **P3** polish. Effort: **S** (quick tweak, <2 hrs), **M** (half-day to 1 day), **L** (multi-day).*

### P1 — Hurts use

#### 1. Non-idle popovers stack the entire idle UI underneath and contradict themselves
- **Where:** Paper `D · Pastel Cards — Popover & offer: not connected, model missing, disk, no permission` and `Desktop D · gap fill — 01 Popover: model downloading, offline, you must act, mic unavailable` · `Sources/MurmurCore/UI/MenuBarView.swift` (`PopoverBody.body`, lines 207–215)
- **What's wrong:** In `.notConnected`, `.speechModelMissing`, and `.gettingSpeechModel`, the code renders the status card *and then calls `idle(showsRecents: false)` right below it*. That dumps the dictation card ("Hold Right ⌥ to dictate / Into any app. Works with no network."), the 3-line call-offer explanation, and **Start recording** beneath the error — directly contradicting "Dictation and transcription wait for it" in the card above. Paper shows only the state card, its CTA, and the footer.
- **Why it matters:** Violates **Consistency and Standards**, **Aesthetic and Minimalist Design**, and **Cognitive Load (Single Focus)** — a user hitting a setup error gets a wall of mixed instructions telling them dictation both does and doesn't work.
- **Fix:** Remove `idle(showsRecents: false)` from those three switch cases so they match Paper. If manual recording must stay reachable when not connected or missing the model, render only the single compact `startRecordingButton` underneath — never the dictation panel or offer essay.
- **Effort:** S

#### 2. Destructive actions fire on a single click with no confirmation (and Quit sits in the popover during live recording)
- **Where:** Paper `Desktop D · gap fill — 19 Settings: This Mac (connected)` (draws `"Disconnect this Mac…"`) & `D · Pastel Cards — Menu bar popover: idle, recording, processing` (no Quit button during Recording/Processing) · `Sources/MurmurCore/UI/SettingsView.swift` (`AccountSettingsTab`, lines 679–684) and `Sources/MurmurCore/UI/MenuBarView.swift` (`footer`, lines 592–618)
- **What's wrong:** Clicking **Disconnect this Mac** immediately calls `state.disconnectFromServer()` and deletes the Keychain device key with no confirmation dialog (unlike Drive's Disconnect, which uses `.confirmationDialog`). Meanwhile, the menu-bar popover keeps the bare power-icon **Quit** button right beside **Open library** even during an active class recording, calling `NSApplication.shared.terminate(nil)` immediately on click.
- **Why it matters:** Violates **Error Prevention** and Intent's **Destructive Defaults** anti-pattern. One misclick while opening the Library during a lecture kills Murmur mid-class; one misclick in Settings forces hunting down the bootstrap setup key again.
- **Fix:** Add a `.confirmationDialog` on **Disconnect this Mac…** explaining what happens to waiting recordings and that reconnecting needs the setup key. Hide the Gear and Quit controls from the popover footer during `.recording` and `.writingUp` (matching Paper `8BN-0`), and confirm before quitting if a class is actively recording.
- **Effort:** S

#### 3. Library window locks to `1160pt` wide with three permanent panes while reading
- **Where:** Paper `D · Pastel Cards — Library: lecture note (dark)` · `Sources/MurmurCore/UI/WindowPresenter.swift` (line 52), `Sources/MurmurCore/UI/Library/LibraryWindow.swift` (lines 58–103), `Sources/MurmurCore/UI/Library/FolderSidebar.swift`, `Sources/MurmurCore/UI/Library/LectureList.swift`
- **What's wrong:** `LibraryWindow` fixes Sidebar (`232pt`) + Card column (`388pt`) = `620pt` and enforces `minWidth: 1160`. On a 13" or 14" MacBook Air/Pro (`1440–1512pt` wide), Murmur cannot sit side-by-side in Split View or half-screen beside a browser, PDF, or Zoom call (`~720pt`). And there is no way to hide the bright pastel card column while reading a note for 20 minutes.
- **Why it matters:** Fails **Adaptivity** (Impeccable native audit), **User Control and Freedom**, and **Aesthetic and Minimalist Design**. Revision beside another window is a core scene in `docs/design/redesign-2026-11/desktop/brief.md`, and keeping 6+ pastel cards glowing beside the reading pane is a primary driver of the "cluttered" feel.
- **Fix:** Add a quiet collapse toggle (e.g., `⌘\` or a sidebar/cards button at the leading edge of the reading-pane toolbar) to hide the card column and/or sidebar while reading, and lower `minWidth` to `~780–820pt` (auto-collapsing the card column below `~1050pt`).
- **Effort:** M

#### 4. Onboarding Step 6 gives wrong instructions for the redesigned menu bar, and two "Open Settings" buttons land on the wrong tab
- **Where:** No Paper Mac onboarding board · `Sources/MurmurCore/UI/Onboarding/OnboardingView.swift` (lines 493, 520, 532) and `Sources/MurmurCore/UI/Library/LibraryWindow.swift` (lines 228–230)
- **What's wrong:**
  1. `OnboardingView.swift` line 493 says `"Or click the microphone in the menu bar and choose Start Dictation."` — the menu-bar icon is Four Stages (bars), not a microphone, and `Start Dictation` is inside the Gear menu.
  2. Line 532 says `"To stop, choose Stop Recording Meeting from the menu bar."` — the button is now **Stop and save** in the popover.
  3. `LibraryWindow.connect()` (line 229, called by `"Connect this Mac…"` and `"Open Settings › This Mac"`) and `OnboardingView` `"Open Dictation Settings"` (line 520) both call `WindowPresenter.settings.show()` without setting `SettingsNavigation.shared.tab`, opening whatever tab was last active.
- **Why it matters:** Violates **Consistency and Standards**, **Help and Documentation**, and **Wayfinding** (destination doesn't match the label's promise). First-time users are told to look for UI elements that don't exist.
- **Fix:** Update Step 6 copy to reference the Murmur menu-bar icon and **Stop and save** (or drop the redundant class-recording card from Step 6 since Step 7 covers it). Set `SettingsNavigation.shared.tab = .thisMac` in `LibraryWindow.connect()` and `.dictation` in `OnboardingView` line 520.
- **Effort:** S

#### 5. Clicking a recent lecture card in the menu-bar popover doesn't open that lecture
- **Where:** Paper `D · Pastel Cards — Menu bar popover: idle, recording, processing` · `Sources/MurmurCore/UI/MenuBarView.swift` (`recentCards`, line 401)
- **What's wrong:** Both pastel recent cards in the idle popover are wrapped in `Button(action: actions.openLibrary)`. Clicking "Integration by parts" simply opens the Library window in whatever state it was last left instead of selecting that lecture.
- **Why it matters:** Violates **Match Between System and Real World** and **Consistency and Standards** (Cognitive Walkthrough Failure: the card looks and announces itself like a direct shortcut to that lecture, then ignores which card you clicked).
- **Fix:** Pass `card.id` through a new `openCapture(String)` action that opens the Library window and calls `WindowPresenter.libraryModel.select(captureId: card.id)`.
- **Effort:** S

#### 6. Floating Meeting Offer is unreachable by keyboard/VoiceOver, and its Reduce Motion countdown never updates
- **Where:** Paper `Desktop D · gap fill — 03 Meeting offer: timeout, Screen Recording (Take me there), no room, start failed, not connected` · `Sources/MurmurCore/UI/MeetingPromptView.swift` (lines 93–113, 246–265)
- **What's wrong:** Because `MeetingPromptPanelController` uses `.nonactivatingPanel` + `becomesKeyOnlyIfNeeded = true` + `.ignoresCycle`, a keyboard-only or VoiceOver user has no shortcut or window-cycle path to focus the offer and press **Record** or **Not now** before it disappears. In addition, under Reduce Motion (`line 248`), `"Closes in \(Int(seconds)) s"` renders a static `"Closes in 30 s"` that never ticks down (unlike Paper `H8S-0`'s `"Closes in 4 s"`), and the non-Reduce-Motion accessibility label also stays frozen at 30 seconds.
- **Why it matters:** Fails **WCAG 2.1.1 Keyboard**, **WCAG 2.2.1 Timing Adjustable**, and **Visibility of System Status** (`include` skill). Keyboard and screen-reader users can't act on the call offer at all.
- **Fix:** Tick the Reduce Motion countdown once per second (e.g. via `TimelineView(.periodic(from:by: 1))`), post an accessibility announcement (`NSAccessibility.post(..., notification: .announcementRequested)`) when the offer appears, and provide a keyboard/menu-bar path (or let opening the popover surface the pending offer with Record / Not now) so keyboard users can always answer it.
- **Effort:** M

#### 7. Custom dictation shortcut recorder captures Escape instead of cancelling, allows bare letter keys, and lets you turn off both dictation modes
- **Where:** Paper `Desktop D · gap fill — 22 Settings: Dictation, Speech model, Advanced` · `Sources/MurmurCore/UI/SettingsView.swift` (`ShortcutRecorder` lines 368–405, `Modes` lines 302–311)
- **What's wrong:** Clicking **Record** starts a local `.keyDown` monitor that accepts *any* key immediately — pressing **Escape** binds Escape as your dictation hotkey instead of cancelling, and pressing a plain letter like `a` with no modifier binds `a`. Right below it, **Hold the key to talk** and **Double-tap for hands-free mode** can both be toggled OFF at once, silently breaking dictation with no warning.
- **Why it matters:** Violates **User Control and Freedom** (no Escape exit) and **Error Prevention** (easy to break typing or silently turn dictation off).
- **Fix:** In `ShortcutRecorder`, cancel recording on Escape (`keyCode == 53` with no modifiers) and reject bare non-function keys without at least one modifier (or show an inline hint). In `Modes`, prevent turning off the last active mode or show a clear inline note that dictation hotkey is off.
- **Effort:** S

#### 8. Dictation HUD clips long error messages horizontally and shows "tap to stop" on a click-through pill
- **Where:** Paper `Desktop D · gap fill — 04 Recording HUD: dictation, class, interrupted, mic unavailable, low disk` · `Sources/MurmurCore/UI/HUDContentView.swift` (lines 64–79, 96–97) and `Sources/MurmurCore/UI/RecordingHUD.swift` (lines 29–31, 115)
- **What's wrong:**
  1. In `HUDContentView.message` (lines 96–97), `.frame(maxWidth: 240, alignment: .leading).fixedSize()` puts unconstrained `.fixedSize()` *after* `maxWidth: 240`, which forces single-line horizontal expansion instead of wrapping — long errors clip against the fixed `340pt` `HUDPanel`.
  2. In hands-free toggle mode, the pill displays `"tap to stop"` with no clickable Stop button (`ignoresMouseEvents = true`). Paper `HAZ-0` includes a 40pt Stop button; without it, `"tap to stop"` reads as "click here to stop" and drops clicks into the app behind it.
- **Why it matters:** Violates **Help Users Recognize, Diagnose, and Recover from Errors** (clipped errors) and **Match Between System and Real World** (false click affordance).
- **Fix:** Replace `.fixedSize()` with `.fixedSize(horizontal: false, vertical: true)` so errors wrap cleanly inside `240pt`. Either make the hands-free pill interactive with Paper's 40pt Stop button (using `ClickableHostingView` like the meeting offer so it doesn't steal focus), or change the copy to `"tap Right ⌥ to stop"` / `"press Esc to stop"` so it clearly means the keyboard.
- **Effort:** S

---

### P2 — Clear improvement

#### 9. Settings splits sparse panes across 8 cramped tabs
- **Where:** Paper `Desktop D · gap fill — 16 Settings: General` through `22 Settings: Dictation, Speech model, Advanced` · `Sources/MurmurCore/UI/SettingsView.swift` (`SettingsTab`, `SettingsTabBar`, lines 6–36, 92–161)
- **What's wrong:** Eight 84pt tabs (`700pt` total in a `760pt` window) crowd the top bar while several tabs hold very little (`Recording` has 2 rows; `Speech model` has 1 picker and read-only storage info; `This Mac` has 1 status card). The tab bar also lacks left/right arrow-key navigation (unlike `FolderSidebar`).
- **Why it matters:** Violates **Cognitive Load (Working Memory Rule: ≤5 top-level nav items)**, **Organize** (flat navigation degrades past 7 items), and **Aesthetic and Minimalist Design** — users have to hunt across `Dictation`, `Recording`, `Permissions`, `Speech model`, and `This Mac` to figure out where a setting lives.
- **Fix:** Consolidate into 5 tabs: **General**, **Dictation** (hotkey, modes, limits, speech model), **Recording** (call offers, indicator), **Sync & Drive** (This Mac + Google Drive + one `Where it goes`), and **Permissions & Advanced** (or keep **Permissions** as its own tab and fold **Advanced**'s 4 rows into General/Dictation). Add left/right arrow key support to `SettingsTabBar`.
- **Effort:** M

#### 10. Disabled controls fail contrast (55% fade & forbidden `#A3A3A3` on `#3B3B3B`) and several controls lack keyboard focus rings
- **Where:** Paper `D · Pastel Cards — Library: transcript while notes are written (dark)`, `Desktop D · gap fill — 18 Settings: This Mac (not connected)` · `Sources/MurmurCore/UI/Library/LibraryComponents.swift` (lines 84–102, 151), `Sources/MurmurCore/UI/PastelChrome.swift` (lines 245, 468), `Sources/MurmurCore/UI/MenuBarView.swift` (lines 670–698), `Sources/MurmurCore/UI/SettingsView.swift` (lines 225–250, 726–740)
- **What's wrong:**
  1. `LibraryToolbarButton`, `LibrarySegmentedControl`, and `PastelToggleStyle` fade disabled controls to `0.55` opacity (dropping labels to ~2.5:1), while `PastelButton` uses solid AA faces (`PastelButtonFace`).
  2. `RoundedControl` uses `textQuiet` (`#A3A3A3`) on `control` (`#3B3B3B`) when disabled — `4.44:1`, explicitly listed in `design-tokens.json › forbiddenPairs`.
  3. `PopoverControlStyle` has no disabled fill/label handling and no focus ring; `LibrarySegmentedControl` segments, `AppIconPicker` tiles, and `settingsField()` text inputs draw no focus ring (`IIK-0` draws a bright white focus border on active inputs).
  4. `PastelFocusRing` (`PastelCards.swift` line 234) fires `onSpace()` without checking `@Environment(\.isEnabled)`.
- **Why it matters:** Fails **WCAG 1.4.3 Contrast (Minimum)**, **WCAG 2.4.7 Focus Visible**, and **Consistency and Standards** (`include` skill).
- **Fix:** Move Library toolbar buttons, segmented control, `PopoverControlStyle`, and `PastelToggleStyle` onto solid disabled faces (`PastelButtonFace`), change `RoundedControl` disabled glyph to `textTertiary` (`#B5B5B5`, 5.47:1), add `SelectionRing` / white focus border to segmented buttons, popover buttons, app icon tiles, and `settingsField()`, and guard `onKeyPress(.space)` with `isEnabled`.
- **Effort:** M

#### 11. Marks in the lecture view are static text rows — no jump to transcript, no spoken quote
- **Where:** Paper `Desktop D · gap fill — 13 Note: marks + Export to Drive` · `Sources/MurmurCore/UI/Library/NoteDetailPane.swift` (`marks`, lines 393–428)
- **What's wrong:** Paper `HZI-0` draws each mark with its timestamp, the spoken quote around that moment, and a trailing `Transcript ›` action that switches to the Transcript view at that timestamp. In code, each mark is a non-interactive box showing only the timestamp and `bookmark.label ?? "Marked"`.
- **Why it matters:** Fails **Match Between System and Real World** and **Flexibility and Efficiency**. Marks exist so a student can jump straight back to "this will be on the exam"; without a click-to-transcript jump, the student has to switch tabs manually and scroll to find `23:10`.
- **Fix:** Make each mark row a focusable button with a trailing `Transcript ›` affordance that switches `isShowingTranscript = true` and scrolls `transcriptText` to the nearest segment matching `bookmark.atMs` (using `ScrollViewReader`). Show the surrounding transcript snippet when `detail.transcript` is loaded.
- **Effort:** M

#### 12. Onboarding permission steps overload the screen with 7–10 buttons at once
- **Where:** No Paper Mac onboarding board · `Sources/MurmurCore/UI/Onboarding/OnboardingView.swift` (`footer` lines 144–189, `permissionStep` lines 359–432)
- **What's wrong:** On Accessibility and Input Monitoring, the user sees 4 buttons in the footer (`Set Up Later`, `Back`, `Skip for Now`, `Grant Access`) *and* 3 more right above them (`Take me there`, `Check Again`, `Quit & Reopen Murmur`), plus 3 more inside the disclosure (`Copy Path`, `Show Murmur in Finder`, `Reset Murmur's Permissions and Relaunch` — the last running `tccutil reset` with no confirmation). Both `Grant Access` and `Take me there` open System Settings.
- **Why it matters:** Violates **Cognitive Load (Working Memory Rule: >4 options)**, **Aesthetic and Minimalist Design**, and **Error Prevention** (unconfirmed permission reset). First-timers hesitate when two buttons appear to do the same thing.
- **Fix:** Keep one primary action (`Grant Access` / `Take me there`), drop `Check Again` (the 1 Hz poller already detects changes), show `Quit & Reopen Murmur` only when a relaunch is actually needed (or inside the disclosure), drop `Skip for Now` when `Set Up Later` is already in the footer, and confirm before `Reset Murmur's Permissions and Relaunch`.
- **Effort:** M

#### 13. Settings › General squeezes all 8 app icons into one cramped row (even when the Dock icon is off)
- **Where:** Paper `Desktop D · gap fill — 16 Settings: General` · `Sources/MurmurCore/UI/SettingsView.swift` (`AppIconPicker`, lines 216–253)
- **What's wrong:** `AppIconPicker` uses `count: 8` columns in one horizontal row inside `648pt`, forcing labels like "Stage Progression" and "Four Folders" to wrap tightly with almost no gap. Paper `IB3-0` lays them out in a calm **4 × 2 grid**. Worse, the whole picker takes up the center of General even though `Show Murmur in the Dock` is OFF by default.
- **Why it matters:** Violates **Aesthetic and Minimalist Design** and **Visual Hierarchy** — a decorative picker for an off-by-default Dock tile dominates the first Settings screen.
- **Fix:** Change `AppIconPicker` to a 4-column grid matching Paper `IB3-0`, and either collapse it behind a compact "App icon" disclosure/row when `Show Murmur in the Dock` is off, or move it under Updates.
- **Effort:** S

#### 14. Settings › Drive duplicates row labels and puts two redundant buttons on every folder row
- **Where:** Paper `Desktop D · gap fill — 20 Settings: Drive (connected, folder mapping)` · `Sources/MurmurCore/UI/Drive/DriveSettingsTab.swift` (lines 88, 187, 248–260)
- **What's wrong:**
  1. Line 88 renders `SettingsRow("Disconnect") { disconnectButton }` — printing "Disconnect" on the left *and* "Disconnect" on the button right beside it. Line 187 does the same with "Export" (group title) → "Export" (row title) → "Export all lectures…" (button). Paper `INU-0` omits the redundant left titles.
  2. Every folder row renders both `Choose…` and `Create…` side-by-side, even though `Create "<folder>" in …` is already inside the `Choose…` menu (lines 283–286). Paper `INU-0` shows one popup (`→ Maths (Drive) ⌄`) for paired folders and one `Drive folder…` button for unpaired ones.
- **Why it matters:** Violates **Aesthetic and Minimalist Design** and **Articulate** ("every word should earn its space on screen"). Repeating buttons across 6+ folders adds pure visual noise.
- **Fix:** Match Paper `INU-0`: drop the redundant left titles on Disconnect and Export rows, and collapse each folder row to a single menu/button showing its current Drive destination (keeping "Create…" inside that menu).
- **Effort:** S

#### 15. Developer jargon leaks into user-facing Settings
- **Where:** Paper `Desktop D · gap fill — 22 Settings: Dictation, Speech model, Advanced` · `Sources/MurmurCore/UI/SettingsView.swift` (lines 285–292, 500–517)
- **What's wrong:**
  1. Dictation › Hotkey shows a row literally called **`Event tap`** (`Listening` / `Not listening`) — macOS CoreGraphics jargon most students won't recognize.
  2. Speech model shows **`This engine isn't compiled into this build.`** if an unavailable engine is chosen (and lists unavailable engines in the picker at all).
  3. Speech model › Location labels its button **`Models`** (the folder basename) instead of Paper's **`Show in Finder`**, hiding what clicking it does unless you hover.
- **Why it matters:** Violates **Match Between System and Real World**, **Recognition Rather Than Recall**, and **Articulate (Jargon Overload)**.
- **Fix:** Move `Event tap` to Advanced › Diagnostics (or rename to `Hotkey status`), filter out unavailable engines from the picker instead of showing a "not compiled" error, and label the Location button `Show in Finder` (matching Paper `IT1-0`). Also confirm before **Re-download model** (600 MB download).
- **Effort:** S

#### 16. Library hides the folder's subject (`notes shaped for maths` / `maths notes`) even though `Folder.subject` is already in `MurmurKit`
- **Where:** Paper `D · Pastel Cards — Library: lecture note (dark)` · `Sources/MurmurCore/UI/Library/LectureList.swift` (lines 46–50) and `Sources/MurmurCore/UI/Library/NoteDetailPane.swift` (lines 184–202)
- **What's wrong:** Paper `7T0-0` displays `14 lectures · notes shaped for maths` under the folder title in the card column and `Today, 09:05 · 52 min · maths notes` in the reading-pane header. The code omits both (a worklog note assumed the data wasn't available, but `Folder.subject: FolderSubject?` is already decoded on every loaded `Folder` in `LibraryModel.folders`).
- **Why it matters:** "Notes shaped to the subject" is one of Murmur's two headline product traits (`PRODUCT.md`). Hiding it weakens **Visibility of System Status** and makes subject folders feel indistinguishable from generic folders.
- **Fix:** Expose `folderSubject(for:)` on `LibraryModel` and append `· notes shaped for <subject>` to the folder subtitle and `· <subject> notes` to the reading-pane metadata line when `subject != nil`.
- **Effort:** S

#### 17. Static action-item boxes look like clickable checkboxes, and first-run tiles look like clickable buttons (and break the pastel rule)
- **Where:** Paper `Desktop D · gap fill — 06 Library: first run, no lectures yet` · `Sources/MurmurCore/UI/Library/NoteSectionViews.swift` (lines 147–152) and `Sources/MurmurCore/UI/Library/HomePane.swift` (lines 298–349)
- **What's wrong:**
  1. `NoteSectionViews.swift` draws an empty 15×15 rounded-square checkbox outline beside every action item, even though action items are read-only and clicking does nothing.
  2. `HomePane.swift`'s `firstRun` draws two card-like boxes with rounded icon wells — one filled in bright **cyan** (`LibraryPalette.fill(.slate)`) — that look like clickable action buttons, yet neither is clickable, and using cyan for an instructional tip violates `DESIGN.md`'s **Folder Owns the Colour Rule**.
- **Why it matters:** Violates **Consistency and Standards** (false interactive affordances — users click them and think the app is frozen) and `DESIGN.md`'s core colour rule.
- **Fix:** Replace the empty checkbox outline on read-only action items with a small filled bullet or dash (`–`) matching `keyPoints` style. Restyle the two first-run tips as quiet neutral `#2F2F2F` info rows (or make the second one actually trigger **Start recording**).
- **Effort:** S

#### 18. Popover gear menu mixes 10 items (including debug tools and duplicate Quit), has no hover state on the gear button, and omits shortcut hints
- **Where:** Paper `Desktop D · gap fill — 02 Popover: update available, Check for Updates…, overflow menu` · `Sources/MurmurCore/UI/MenuBarView.swift` (lines 604–652) and `Sources/MurmurCore/UI/PastelMenu.swift` (line 102)
- **What's wrong:**
  1. The gear button is a `PastelMenuButton` rather than `RoundedControl`, so it stays flat `#3B3B3B` on hover while **Open library** and **Quit** next to it lighten to `#4A4A4A`.
  2. `PastelMenu.show` hardcodes `keyEquivalent: ""`, so `Settings…` and `Quit Murmur` don't show `⌘,` / `⌘Q` like Paper `H5B-0`.
  3. `moreItems` lists 10 items including `Open Meeting Recordings`, `Open Log`, `Start Dictation`, `Save Last Recording to Downloads`, and a duplicate `Quit Murmur`.
- **Why it matters:** Violates **Consistency and Standards**, **Flexibility and Efficiency** (shortcuts hidden), and **Aesthetic and Minimalist Design**.
- **Fix:** Add hover highlight (`#4A4A4A`) and `SelectionRing(radius: 12)` to `PastelMenuButton` (or share styling with `RoundedControl`), support optional `keyEquivalent` on `PastelMenuItem`, drop the duplicate Quit, and group debug/file items (`Open Log`, `Open Meeting Recordings`, `Save Last Recording`) into a `Troubleshooting` submenu.
- **Effort:** S

---

### P3 — Polish

#### 19. Card and outline styling drifts from `DESIGN.md` Rulings 5 and 8
- **Where:** Paper `D · Pastel Cards — Library: home (dark)` & `Desktop D · gap fill — 05 Card states` · `Sources/MurmurCore/UI/Library/LibraryPalette.swift` (lines 23, 83), `HomePane.swift` (line 482), `LectureCard.swift` (line 343)
- **What's wrong:** Local in-progress cards (`content.isLocal`) draw a neutral `#6B6B6B` dashed border instead of lilac (`#C893D6`, `DESIGN.md` Ruling 8), and `Transcript only` rimmed cards use `#333333` fill with a `1.5pt` rim instead of `#2F2F2F` (`raised`) with a `2pt` rim (`DESIGN.md` Ruling 5).
- **Why it matters:** Small **Consistency and Standards** drift between `DESIGN.md`, iOS, and Mac — makes unfiled recordings look different on Mac than on iPhone.
- **Fix:** Use `LibraryPalette.fill(.none)` (lilac) for local in-progress outlines and `LibraryPalette.raised` + `LibraryMetrics.outlineWidth` (`2pt`) for all rimmed cards.
- **Effort:** S

#### 20. Reading-pane toolbar height mismatch and duplicate "A new version is coming" copy while regenerating
- **Where:** Paper `Desktop D · gap fill — 12 Note: new version coming` · `Sources/MurmurCore/UI/Library/LibraryComponents.swift` (lines 89, 104, 143) and `Sources/MurmurCore/UI/Library/NoteDetailPane.swift` (lines 204–209, 225–227)
- **What's wrong:** `LibrarySegmentedControl` is `36pt` tall (`30 + 3×2`) sitting beside `40pt` buttons (`Export`, `Regenerate`, `Close`). Also, right after clicking **Regenerate**, `NoteDetailPane` renders both the pastel `regenerationNote` ("A new version is coming…") under the date *and* the dashed `A new version is coming.` banner right beneath it.
- **Why it matters:** **Aesthetic and Minimalist Design** polish — uneven toolbar rhythm and repeated status text.
- **Fix:** Bump `LibrarySegmentedControl` inner segment height to `34pt` (outer `40pt`) to match its neighbours, and suppress the inline `regenerationNote` line whenever `detail.status == "generating"` is already showing the dashed card.
- **Effort:** S

#### 21. Popover `Speech model missing` drops the `Download failed` chip and splits the CTA into two cramped buttons
- **Where:** Paper `D · Pastel Cards — Popover & offer: not connected, model missing, disk, no permission` · `Sources/MurmurCore/UI/MenuBarView.swift` (`speechModelMissing`, lines 265–290)
- **What's wrong:** Paper `FQ8-0` shows a `#1C1C1C` `Download failed` state chip, the specific failure reason as the lead, and a single full-width white **Try again** button. Code drops the chip, uses a generic heading, glues the raw error onto the body, and puts **Try again** and **Settings…** side-by-side at half width.
- **Why it matters:** Weaker scannability (**Help Users Recognize, Diagnose, and Recover from Errors**) and breaks the shared state-chip vocabulary.
- **Fix:** Add `PastelChip(text: "Download failed", systemImage: "exclamationmark.circle")` when a failure reason exists, promote the reason to the lead line, and keep **Try again** full-width (Settings is already one click away in the footer gear).
- **Effort:** S

#### 22. Settings titlebar stays fixed on "Murmur Settings", `This Mac` omits device name, and `Where it goes` appears on two tabs
- **Where:** Paper `Desktop D · gap fill — 16 Settings: General`, `19 Settings: This Mac (connected)`, `D · Pastel Cards — Settings: Recording (dark)` · `Sources/MurmurCore/UI/WindowPresenter.swift` (line 26) and `Sources/MurmurCore/UI/SettingsView.swift` (lines 452, 594–604, 672)
- **What's wrong:** Every Paper Settings board titles the window after the active tab (`General`, `Recording`, `This Mac`, `Drive`), whereas code keeps a static `"Murmur Settings"`. Connected `This Mac` omits the `Name` and `Waiting on this Mac` rows shown on Paper `IKT-0`. And `WhereItGoesGroup` is rendered identically on both `Recording` and `This Mac`.
- **Why it matters:** Minor **Wayfinding** and **Aesthetic and Minimalist Design** polish.
- **Fix:** Sync the Settings `NSWindow.title` with `navigation.tab.title`, show the device's name and waiting status on connected `This Mac`, and keep `WhereItGoesGroup` in one place only (on `This Mac` / `Sync & Drive`).
- **Effort:** S

#### 23. HUD position picker is missing "Top right" (Paper's default) and `Transcribing…` shows a frozen spinner
- **Where:** Paper `D · Pastel Cards — Settings: Recording (dark)` & `Desktop D · gap fill — 04 Recording HUD` · `Sources/MurmurCore/Core/Settings.swift` (lines 205–218) and `Sources/MurmurCore/UI/HUDContentView.swift` (lines 50, 111–121)
- **What's wrong:** `HUDPosition` offers `Bottom center` (default), `Top center`, and `Bottom right` — no `Top right`, even though Paper `8S6-0` and `HAZ-0` default to Top right (matching the meeting offer). And `ProgressArc` in `HUDContentView` is a completely static quarter-circle ring, which looks frozen during a 2-second transcription pause.
- **Why it matters:** **Consistency and Standards** (Paper vs code) and **Visibility of System Status** (a static spinner reads like a hung process).
- **Fix:** Add `.topRight` to `HUDPosition` (and consider making it default or keeping `Bottom center` for dictation if preferred), and replace the static `ProgressArc` with either a calm waveform/ellipsis icon or a slow rotation that stops under Reduce Motion.
- **Effort:** S

#### 24. Tight stage labels in the popover and inconsistent download progress style in Onboarding
- **Where:** Paper `D · Pastel Cards — Menu bar popover: idle, recording, processing` & `Desktop D · gap fill — 01 Popover` · `Sources/MurmurCore/UI/PastelChrome.swift` (`StageStripView`, lines 163–180) and `Sources/MurmurCore/UI/Onboarding/OnboardingView.swift` (lines 447–459)
- **What's wrong:** Inside the 340pt popover (280pt inner card width), `StageStripView` splits four equal columns (`~67pt` each), so `Transcribed` and `Uploaded` at 11pt sit nearly touching (also visible on Paper `8BN-0`). Meanwhile, Onboarding's speech-model download prints a percentage (`68%`) with native `ProgressView`, while Settings › Speech model and Paper `H0K-0`/`IT1-0` use byte counts (`412 of 600 MB`) with `DownloadBar`. Also, Onboarding's practice `TextEditor` (`#3B3B3B`, radius 10) uses a different input style from Settings' `settingsField()` (`#252525`, 1pt `#4A4A4A` border, radius 8).
- **Why it matters:** Minor **Consistency and Standards** polish across surfaces.
- **Fix:** Increase `StageStripView` segment gap slightly or tighten label font to `10.5pt` / allow `minimumScaleFactor(0.8)` with 2pt trailing padding so `Transcribed` and `Uploaded` never kiss; reuse `DownloadBar` + byte counts and `settingsField()` styling in Onboarding.
- **Effort:** S

#### 25. Hard-coded hex literals in `PastelChrome` / `PastelCards` and leftover legacy light-theme files
- **Where:** `Sources/MurmurCore/UI/PastelChrome.swift` (lines 27, 29), `Sources/MurmurCore/UI/Onboarding/PastelCards.swift` (lines 18–45), `Sources/MurmurCore/UI/MurmurPalette.swift`, `Sources/MurmurCore/UI/MurmurType.swift`
- **What's wrong:** `PastelCards.swift` re-declares hex literals already in `PastelTokens.swift`, and `PastelChrome.swift` hard-codes `0x3A3A3A` (`settingsDivider`) and `0x8A8A8A` (`timeoutRule`). `MurmurPalette.swift` (the old light theme, still used only by un-migrated Drive export sheets) and `MurmurType.swift` (unused Figtree/Inter ramp) remain in `Sources/MurmurCore/UI/`.
- **Why it matters:** Violates **Appearance & Theming** (`DESIGN.md` Do's: "take every colour from `design-tokens.json`, through the platform's token type") and invites silent token drift.
- **Fix:** Have `PastelCards` read from `PastelToken` directly, add `neutralRim`, `settingsDivider`, and `timeoutRule` to `design-tokens.json` / `PastelToken`, and retire `MurmurType.swift` now (and `MurmurPalette.swift` once the Drive export sheets move to D).
- **Effort:** S

*(Note on benign Paper-vs-code differences that are already improvements in code: Paper `8BN-0` and `FQ8-0` still draw the retired white `Recording` chip where red fails contrast; code correctly implements `DESIGN.md` Ruling 7's `#1C1C1C` dark chip. No code change needed there — only Paper needs updating later if you want the boards to match.)*

---

## Open Decisions

Recommendations on the Mac open items from `docs/HANDOFF.md` ("Decisions waiting on the user"):

- **Item 1 — Red on Start recording:** **Follow the boards — allow the red dot on Start recording (popover and Library first-run tile) and keep `DESIGN.md`'s updated One Red Rule.**
  *Why:* On macOS, a red dot is the universal "record" symbol, and the outlined idle button + grey disabled dot never look like an active recording next to the filled lilac recording panel and dark "Recording" chip.
- **Item 2 — Disabled controls (55% fade vs solid readable faces):** **Use solid readable faces (`PastelButtonFace`) everywhere, replacing the 55% fade in `LibraryComponents.swift` and `PastelToggleStyle`, and move `RoundedControl`'s disabled glyph from `#A3A3A3` to `#B5B5B5`.**
  *Why:* Fading to 55% drops disabled labels like "Already writing notes" below WCAG AA (~2.5:1) right when users need to read why a button is off, and `#A3A3A3` on `#3B3B3B` is 4.44:1 (`forbiddenPairs`).
- **Item 3 — "Recordings wait safely on this Mac." and privacy wording:** **Drop "safely" everywhere (`MenuBarPopover.swift` and Settings) and tighten `PrivacyCopy.whereItGoes` to `"Recordings are transcribed on this Mac. Transcripts are sent to your Murmur server, which asks an AI model to write the notes."`**
  *Why:* Dropping "safely" and "not the audio" keeps every line factual about today's behaviour without sounding like a permanent promise about where audio or files can go in the future.
- **Item 5 — Small tokens (extra neutrals `#2A2A2A` / `#333333`, lilac current-stage `#765C7E` vs `#7A6280`):** **Do not add `#2A2A2A` as a surface (use `#2F2F2F` for rimmed cards per `DESIGN.md` Ruling 5, keep `#333333` only as `hairline`, and promote `#6B6B6B`, `#3A3A3A`, and `#8A8A8A` into `design-tokens.json`), and keep lilac current-stage at `#765C7E`.**
  *Why:* Four tonal surfaces (`#1C1C1C`, `#252525`, `#2F2F2F`, `#3B3B3B`) stay cleaner than near-duplicate greys, and `#765C7E` is the exact 50% charcoal blend matching the other six pastels (indistinguishable by eye from `#7A6280`).

---

## What I Couldn't Check

- **Live running Mac app:** Per task rules, I did not launch Murmur, trigger the dictation hotkey, touch `/Applications/Murmur.app`, or capture live macOS screenshots. That leaves runtime-only checks unverified:
  - Traffic-light hit testing and `TitlebarAboveContent` subview z-order on live macOS windows.
  - Real `MenuBarExtra` popover positioning, shadow, and close-on-window-open behaviour.
  - Live VoiceOver announcements, keyboard focus order across all panes, and `Google Sans Flex` optical sizing / rendering vs SF Pro fallback.
  - Scrolling and masonry layout performance with 100+ lectures.
- **Unbuilt desktop features (excluded per `docs/HANDOFF.md` "Not built (desktop)"):** Search, Drive export sheets and single-export popover in D, popover offline / update-available / mic-lost states, class-recording HUD indicator states, "Offer to record" and "Include my microphone" switches, meeting offer "Try again", and stale cards under the offline banner.
- **iPhone app (`ios/`):** Out of scope for this assessment.
