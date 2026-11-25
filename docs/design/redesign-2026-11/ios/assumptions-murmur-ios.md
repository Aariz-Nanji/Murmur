# Murmur for iPhone — assumptions and decisions

## 2026-11-14 · The phone's role is capture in the room, then reading and reviewing
- Decided by: iOS design agent, default (no iOS-only spec exists)
- Why: PRODUCT.md places the iPhone in the lecture hall and revision on the move; the platform spec lists Library, Recording and Detail as the phone's screens.
- Rejected: a phone that also holds dictation or meetings; neither is specified for iOS.
- Rests on: PRODUCT.md (Users, Operating Context); specs/2026-08-17-ai-notes-platform-design.md §4.

## 2026-11-14 · The old visual world is discarded
- Decided by: the request ("start from scratch")
- Why: the archived "Murmur Ui" palette (terracotta #C25B3E, Figtree/Inter) is no constraint; it was not opened.
- Rejected: refining the incumbent look.
- Rests on: the request; PRODUCT.md Brand Commitment 1 is superseded for this redesign only once the user approves a direction.

## 2026-11-14 · Three directions: Concourse, Highlighter, Spectrum
- Decided by: iOS design agent, default
- Why: seven candidate worlds from students' lives were ranked (highlighter and index flags; Cornell notes; campus wayfinding and the timetable; the exam paper; revision flashcards; the chalkboard; the library card catalogue). The concept roll assigned the third, campus wayfinding (seed:7f14f3590b178e2f), the top-ranked candidate became the alternative, and the emission-line rail challenger was kept as a full alternate because it wins on product clarity (state by line form) while losing on audience identification.
- Rejected: transit-map diagram (folded into Concourse as the strip map: competitive); boarding pass and gate board (declined; its "a changed row stays lit until noticed" became Concourse's library rule); dark developer console (declined; its "destructive actions isolated by empty space" became the Stop spacing rule); botanical folio and grid specimen (declined, no product fit).
- Rests on: impeccable concept-seed, mode operate.

## 2026-11-14 · Recommended: A · Concourse
- Decided by: iOS design agent, default
- Why: the product's defining failure was work that failed invisibly (four lectures lost on 2026-09-22). Concourse's strip map gives every step after Stop a name and a place; it reads in a glance from the library row.
- Rejected: Highlighter as the world (more familiar, weaker on pipeline state; its mark-to-note payoff is recommended as a feature either way); Spectrum (least familiar, hardest AA in light mode).
- Rests on: specs/2026-10-02-transcribing-with-the-screen-off-design.md, "What the user sees".

## 2026-11-14 · No tab bar; Record pinned above the home indicator
- Decided by: iOS design agent, default
- Why: the app has one section (lectures); a tab bar is for sections, and Record is an action. Settings sits in the toolbar.
- Rejected: Lectures / Folders / Settings tabs (Folders is a filter of Lectures, Settings is rare).
- Rests on: Apple HIG, tab bars; current LibraryView structure.

## 2026-11-14 · A recording Live Activity exists and offers Mark only
- Decided by: iOS design agent, default (no Live Activity is built or specified for recording)
- Why: the student pockets the phone; marking without unlocking is the cheapest useful action. Stop is left off so a pocket press cannot end a lecture.
- Rejected: Stop on the Lock Screen; no Live Activity at all.
- Rests on: platform spec §2 (timestamped bookmarks); PRODUCT.md Brand Commitment 2.

## 2026-11-14 · The transcription progress after Stop is the system's continued-processing UI
- Decided by: specs/2026-10-02-transcribing-with-the-screen-off-design.md
- Why: BGContinuedProcessingTask draws its own UI from a title (the lecture's name) and subtitle ("Transcribing · 1 of 3"); the app does not style it.
- Rejected: a custom Live Activity for transcription.
- Rests on: that spec; it depends on raising the deployment target to iOS 26, which is still open.

## 2026-11-14 · Designed for current iOS chrome (iOS 26 glass toolbars and sheets)
- Decided by: iOS design agent, default
- Why: the user's phone runs iOS 27; system materials come from the OS. On iOS 17–25 the same structure renders with the older bar materials.
- Rejected: drawing iOS 17 chrome.
- Rests on: specs/2026-10-02-transcribing-with-the-screen-off-design.md, piece 1.

## 2026-11-14 · Inter stands in for SF Pro on the Paper boards
- Decided by: iOS design agent, default
- Why: SF Pro is not available in Paper. The app ships SF Pro with Dynamic Type; each direction adds one display face for titles only (Overpass, Bricolage Grotesque, Geist).
- Rejected: drawing everything in a brand face.
- Rests on: Paper font lookup; impeccable iOS reference ("San Francisco carries the UI").

## 2026-11-14 · Folder tint slots keep their names and get new colours per direction
- Decided by: iOS design agent, default
- Why: `FolderTint` (sage, tan, clay, slate, moss, rose) is stored server-side; remapping colours avoids a migration.
- Rejected: replacing tints with subject colours (a subject is chosen separately and may be absent).
- Rests on: Sources/MurmurKit/Capture/FolderTint.swift.

## 2026-11-14 · Sample content is a UK first-year student in November
- Decided by: iOS design agent, default
- Why: realistic lecture names, folders and notes make the note shapes legible: Linear Algebra (maths), Thermodynamics (science), Modern History (history), Microeconomics (economics). All content is illustrative.
- Rests on: PRODUCT.md (students first); the subject sections in specs/2026-10-02-subject-notes-on-the-phone-design.md.

## 2026-11-14 · First run asks for the microphone first, then the speech model, then the server
- Decided by: iOS design agent, default
- Why: recording is the one thing that must work in the first lecture; the model download and enrolment can follow, and recordings wait for both visibly.
- Rejected: enrolment first (current EnrolmentView), which blocks recording behind a setup secret.
- Rests on: CaptureFinisher's durable write; WaitingSectionText.

## 2026-11-14 · New copy written where MurmurKit has none
- Decided by: iOS design agent, default
- Why: first-run facts, offline banner, notes-failed body, denied-microphone recovery and the processing reassurance have no shipped string. Existing MurmurKit strings are used verbatim elsewhere.
- Rests on: states-murmur-ios.md marks each new string.

## 2026-11-14 · No impeccable decision page or user interview was run
- Decided by: the request (the agent cannot reach the user)
- Why: the structured-question and decision-page steps were answered from PRODUCT.md and the specs; the three directions stand in for the decision round.
- Rests on: the request.

## 2026-11-14 · Highlighter draws an optional label on a mark
- Decided by: iOS design agent, default
- Why: `CaptureBookmark.label` exists and is optional; Highlighter shows "Add a label" after the fact, in the app, never during the tap on the Lock Screen.
- Rejected: prompting for a label at the moment of marking (costs attention mid-lecture).
- Rests on: platform spec §9 (bookmark UX open); CapturePayload.swift.

## 2026-11-14 · Spectrum's mark text uses #8A5E00 on light grounds
- Decided by: iOS design agent, default
- Why: the sodium line colour #B07800 fails 4.5:1 as small text on #F5F5F4; lines keep #B07800.
- Rests on: WCAG 2.2 AA, 1.4.3.

## 2026-11-14 · Concourse's dark library marks an unseen change with an elevated navy row, not a yellow wash
- Decided by: iOS design agent, default
- Why: a yellow wash on #061226 read muddy; "Notes ready" is set in yellow text on #142A4D instead, with the words carrying the state.
- Rests on: the A · Concourse 09 board.

## 2026-11-14 · Direction D · Pastel Cards added from the user's four reference screenshots
- Decided by: the user, via the coordinator
- Why: the user asked to try the references' theme; tint mapping, font and state forms align with the desktop designer's D (docs/design/redesign-2026-11/desktop/brief.md).
- Rejected: desaturated pastels for failed cards (an earlier draft); replaced by the desktop's charcoal-with-rim form so all platforms read the same.
- Rests on: the four reference screenshots; desktop brief.

## 2026-11-14 · D keeps per-pastel muted inks for card dates instead of one #333333
- Decided by: iOS design agent, default
- Why: both pass AA; #333333 sits too close to the #1A1A1A title to read as secondary, while the references tint the date with the card's own colour.
- Rejected: #333333 everywhere (simpler, but flattens the title/date hierarchy).
- Rests on: WCAG 2.2 AA 1.4.3; reference screenshots.

## 2026-11-14 · D is dark-first; light mode is a fallback
- Decided by: iOS design agent, default
- Why: pastels sit at 1.25–2.4:1 against white, so cards need hairlines and outline states fade; the theme's character is pastel on charcoal.
- Rests on: the D 09 and 10 light boards.

## 2026-11-14 · The phone gets search (A and D)
- Decided by: the user, via the coordinator
- Why: answers open question 4.
- Rests on: the coordinator's message.

## 2026-11-14 · Search scope matches the desktop
- Decided by: the desktop designer's settled scope, adopted on the phone
- Why: one scope across Murmur. Titles, folders and summary lines come from data the client already holds; note text and transcripts need a new server search endpoint (backend work outside the current specs). Offline, only titles, folders and summaries; a recording only on this phone matches by title; a lecture being written up matches on its transcript, not its notes.
- Rejected: an offline index of notes and transcripts cached on the phone (an earlier draft); it would make the phone and the Mac answer the same query differently, and it needs a local index nothing else requires.
- Rests on: docs/design/redesign-2026-11/desktop/; specs/2026-08-17-ai-notes-platform-design.md §6.

## 2026-11-14 · The red recording dot is approved as the one exception hue
- Decided by: the user, via the coordinator
- Why: recording needs the platform's recognised signal; #FF6B5E, recording only.
- Rests on: the coordinator's message.

## 2026-11-14 · D · Pastel Cards is the design for every surface, dark only for now
- Decided by: the user
- Why: the user's choice; light variants are not needed.
- Rests on: the coordinator's message.

## 2026-11-14 · Lock-screen privacy is one user setting, default Private
- Decided by: the user (setting, default); iOS design agent (name, scope, wording)
- Why: one choice, "Lock Screen & widgets", covers everything visible on a locked phone or the Home Screen: the Live Activity, the Dynamic Island and the Home Screen, Lock Screen and StandBy widgets. Private shows "Recording · 32:10". It also hides the folder, because "Microeconomics" reveals as much as a lecture name.
- Rejected: separate switches per surface (a privacy choice someone has to make four times will be wrong in one place).
- Rests on: the coordinator's message.

## 2026-11-14 · Marks can carry an optional word; default Just a tap
- Decided by: the user (setting, default); iOS design agent (5-second field, chip in the note, Lock Screen marks always just a tap)
- Why: typing on the Lock Screen needs an unlock, so a word is offered only in the app; a field that disappears by itself costs nothing to ignore.
- Rests on: CaptureBookmark.label (optional, already in the payload).

## 2026-11-14 · No Stop on the Lock Screen; state only in the Dynamic Island
- Decided by: the user
- Why: Mark only on the Lock Screen. Older iOS stays supported, so the island and Live Activity show state words, not transcription progress.
- Rests on: the coordinator's message. The iOS 26 screen-off design conflicts and is an open question in the brief.

## 2026-11-14 · Privacy copy is non-specific
- Decided by: the user
- Why: legal caution, including the recording of minors. The copy says "Murmur is built to keep your lectures private.", describes today honestly (the text goes to a server), and links to details. It never promises where audio or text goes.
- Rejected: "Audio stays on the device", "Only the transcript is uploaded", "Transcribed on this iPhone" as a promise.
- Rests on: the coordinator's message; PRODUCT.md "Privacy: commitment or architecture" (open decision).

## 2026-11-14 · The folder is chosen with a cycling Live Activity button; the notification is only the fallback
- Decided by: iOS design agent, default (from the coordinator's options a, b and c)
- Why: no unlock needed, visible for the whole lecture, one tap per step through the recent folders; the full list opens the app.
- Rejected: (b) a start-of-recording notification as the main path (a second alert, hidden buttons, capped count); kept only for when Live Activities are off. (c) a long-press list of folder buttons (undiscoverable, capped).
- Rests on: App Intents in Live Activities (iOS 17+); the coordinator's message.

## 2026-11-14 · Folder names follow the lecture-name privacy setting
- Decided by: iOS design agent, default
- Why: a folder like "Microeconomics" says as much as a lecture name. In Private mode the card is neutral and the folder shows only as a small swatch until a Face ID glance reveals privacy-sensitive text; with names shown, the card takes the folder's pastel.
- Rests on: the Lock Screen & widgets decision; system redaction of privacy-sensitive Live Activity content (to verify on device).

## 2026-11-14 · Action Button: start on iOS 18+ without unlocking, open the app on iOS 17; a second press marks
- Decided by: the user (earlier decisions, via the coordinator); iOS design agent (the single "Record or Mark" action)
- Why: one button, one meaning at a time: start when idle, mark while recording. Stop stays in the app.
- Rests on: AudioRecordingIntent (iOS 18+), which requires starting a Live Activity.
