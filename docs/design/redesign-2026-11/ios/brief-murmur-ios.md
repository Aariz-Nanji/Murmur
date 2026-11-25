# Murmur for iPhone — redesign 2026-11

## Users

**A student in a lecture hall.** Records in-person lectures on the iPhone, often with no wifi, and
pockets the phone the moment the lecture starts. Taps Mark when the lecturer says something that
matters. Stops on the way out and is in the next lecture before the first one has been written up
[PRODUCT.md, Operating Context; specs/2026-10-02-transcribing-with-the-screen-off-design.md].

**The same student, later, on the move.** Reads the note on the bus or between classes, finds the
moment they marked, checks a worked example, and revises in NotebookLM from the Mac
[PRODUCT.md, Users].

**Files by subject.** Recordings go into user-made folders that match the student's modules. A
folder can carry one of six subjects (maths, science, history, english, economics, computer
science), and a lecture filed there gets that subject's note shape
[specs/2026-10-02-subject-notes-on-the-phone-design.md].

Professionals recording meetings are a second audience, later. Nothing on the phone is designed
for them yet.

## The phone's role

1. **Capture in the room.** Start a recording in two taps, trust it with the screen locked for 90
   minutes, mark moments without unlocking.
2. **Say what happens after Stop.** The recording is saved first, then transcribed on the phone,
   then its transcript is uploaded, then notes are written on the server. Each step is visible,
   named and retryable, including from the Lock Screen and the Dynamic Island.
3. **Read and revise.** A note shaped to the subject, with the transcript always one tap away and
   every mark findable.

Dictation does not exist on the phone. Settings, enrolment and the speech model live in Settings.

## Product truths the design carries

- The transcript is sacred; notes are disposable. Every failure keeps the transcript, and a failed
  note shows the transcript beneath it with Try again beside it [PRODUCT.md, Product Principles].
- Durable before fallible. The recording is written and queued at Stop, before anything that can
  fail [Sources/MurmurKit/Capture/CaptureFinisher.swift].
- Only a tap starts a recording. The Lock Screen and Dynamic Island offer Mark, never Record and
  never Stop (user decision) [PRODUCT.md, Brand Commitments 2].
- Privacy copy is deliberately general. The UI says "Murmur is built to keep your lectures
  private." and describes today honestly ("Your iPhone turns the recording into text. The text goes
  to a server, which writes your notes."), with a link, "How Murmur handles your recordings". It
  never promises where audio or text goes ("never leaves", "only the transcript", "nothing leaves"),
  for legal reasons including the recording of minors.
- Shape to the subject, never beyond the transcript. An empty section is omitted, an unknown
  section renders under a derived heading [specs/2026-10-02-subject-notes-on-the-phone-design.md].
- The UI says lecture; the product is Murmur on every surface.

## Information architecture

```
Lectures (navigation stack root, large title)
├── Search (field or control) → results → lecture, scrolled to the match
├── Folder filter: All · <user folders>
├── On this phone            ← only when something has not reached the server
├── Today / This week / Earlier
│   └── Lecture (push)
│       ├── Notes | Transcript | Marks   (segmented control)
│       └── More: Rename · Move to folder · Regenerate notes · Delete recording
├── Record a lecture (pinned action above the home indicator)
│   └── Recording (full-screen cover): title, folder, timer, level, Mark, Pause, Stop
│       └── More: Discard recording…
└── Settings (toolbar)
    ├── Speech model (state, download, size)
    ├── Folders → Folder (name, tint, subject incl. "No subject")
    └── This iPhone (device key, server)
```

No tab bar: the app has one section, and Record is an action, not a place. Search opens from the
Library (Concourse: a field in the header band; Pastel Cards: a magnifier control beside Settings).

## Screens designed per direction

01 First run and microphone · 02 Library · 03 Recording · 04 Lock Screen and Live Activity ·
05 Dynamic Island (recording compact, minimal, expanded; transcription progress after Stop) ·
06 Processing and generating · 07 Lecture note (maths) · 08 Error and offline · 09 one screen in
dark mode.

Every direction shares the structure, content and copy above. The world lends type, palette,
density and one signature move.

## Directions

**Chosen: D · Pastel Cards, for every Murmur surface, dark only for now.** A–C stay on the page as
the explored alternatives.

### A · Concourse — campus wayfinding and the lecture timetable

- **World:** corridor signage outside lecture theatres, the printed weekly timetable, the transit
  map's "you are here". White ground, signage navy #0B1F3A, "now" yellow #FFC72C as a fill with navy
  text, one line colour per folder tint slot. Dark: midnight #061226.
- **Type:** Overpass (a highway-signage face) for titles and step labels; SF Pro for everything else.
- **Signature move:** the strip map. A lecture's life is a line with stations: Saved, Transcribed,
  Uploaded, Notes. The current station is a yellow disc; pending stations are hollow on a dashed
  line. In the library the folder's line runs through each row's leading slot, and a row whose
  status changed stays lit until it is opened.
- **First viewport (Library):** a navy header band with "Lectures" and a one-line timetable ("Today:
  2 lectures · 1 still being written up"), folder chips, Today and This week groups on the strip
  map, Record pinned at the bottom.
- **Recommendation (superseded by the choice of D):** build this one. It makes the hardest thing in the product legible: a lecture
  passes through four steps on two machines, and the student needs to know which step it is on
  without opening anything.

### B · Highlighter — the revision desk

- **World:** a textbook bristling with index flags; highlighter over the line the lecturer said
  twice. White ground, ink #141414, mark yellow #F2FF4D reserved for marks, five flag inks for
  folders, always with ink text on top. Dark: #111214 with the same inks.
- **Type:** Bricolage Grotesque for titles; SF Pro for everything else.
- **Signature move:** the swipe. Every Mark becomes a yellow highlighter swipe on the recording
  track, on the Lock Screen, and in the note over the transcript passage it caught.
- **Recommendation:** keep its mark-to-note payoff. If Concourse is chosen, the passage a mark
  caught should still come back quoted in the note; the swipe itself belongs to this world.

### C · Spectrum — the lecture as a spectrum strip

- **World:** a lecture theatre with the lights down for slides; a spectrogram plate on a light box.
  Charcoal #121314, bone text #ECE7DC, colour only as hairlines; sodium #FFC93C reserved for marks,
  always doubled. Light mode is a day plate #F5F5F4.
- **Type:** Geist for titles and labels, Geist Mono for every time and duration, SF Pro for body.
- **Signature move:** every lecture drawn as a strip of its own duration: loudness as a quiet band,
  sections as thin folder-coloured lines, marks as doubled sodium lines. State is line form (solid
  done, dashed working, struck failed) with words beside it.
- **Recommendation:** do not build as the app's world; it is the least familiar to students and the
  hardest to hold at AA in light mode. Its dark recording screen is the best answer to the
  dim-theatre scene, so the chosen direction's recording screen should open in dark appearance
  when the system is dark.

### D · Pastel Cards — charcoal ground, pastel lecture cards

- **World:** taken from four reference screenshots of a dark notes app. Charcoal ground #252525;
  rounded-square controls (52 × 52, radius 14, #3B3B3B, white glyph or label); lectures as pastel
  cards in a two-column masonry with an occasional full-width card; a dark Record FAB with a soft
  shadow. Presentation boards sit on peach #F6CD8F.
- **Type:** Google Sans Flex throughout. Library title 38 regular; card titles 20 regular (24
  full-width); detail title 30 bold white; body #EBEBEB 17 / 27.
- **A card's colour is its folder.** Tint slot → pastel, the same mapping the desktop uses:

  | Tint slot | Pastel | Muted ink for dates |
  |---|---|---|
  | clay | salmon #F2AB93 | #5B463E |
  | tan | peach #F6CD8F | #655742 |
  | moss | lime #E7EB9F | #66674B |
  | slate | cyan #94DCE8 | #435C60 |
  | sage | teal #8FCDBF | #3E514D |
  | rose | pink #E895B0 | #503A41 |
  | none (unfiled) | lilac #C893D6 | #423645 |

- **Signature move:** a card fills in when its notes are ready. Until then it is a dashed outline
  in the folder's pastel that names its step and shows four stage bars (Saved, Transcribed,
  Uploaded, Notes), which answers "where is my lecture" from the library, the way Concourse's
  strip map does.
- **States, no new hues:** ready = filled; being written up and waiting to upload = dashed
  outline + stage bars + the step's name; notes did not generate / transcript only = charcoal
  card with a solid pastel rim and a dark chip; new version failed (older notes kept) = filled card
  with a dark "New version failed" chip; changed since seen = a small ink dot. The one other hue
  is the recording dot #FF6B5E.
- **Recording:** the recording is itself a large pastel card (timer 92 ink, level bars in ink);
  Mark is an 88-pt white rounded square; Pause and Stop are standard controls. The Live Activity is
  a teal card with an ink Mark button; the Dynamic Island uses teal accents; after Stop both show
  state words only (see Onboarding and Settings).
- **Recording dot:** #FF6B5E is the one approved exception hue across Murmur, used only for
  recording: the recording screen, the Live Activity (inside a small ink chip, because red on teal
  is 1.55:1) and the Dynamic Island (7.5:1 on black).
- **Contrast:** grey on charcoal raised from #8A8A8A to #929292 (4.7:1). Dates on cards use each
  pastel's muted ink (4.6–4.7:1) instead of one #333333, so the date still reads quieter than the
  title; ink on every pastel is 7.1–13.9:1. Pastel text on charcoal is 6.3–12.3:1. Controls and the
  FAB rely on white glyphs and labels (11–18:1); their fills sit at 1.2–1.4:1 to the ground.
- **Light mode:** not shipping (D is dark only for now). It survives only as a fallback. Lime and peach cards are 1.25–1.5:1 against white and
  need a hairline; the outline states lose their force; pastel text cannot be used on white and
  switches to the muted inks. Dark is the identity.
- **Against A · Concourse:** D is warmer and more personal, and the library is the most glanceable of
  the four, a wall of subjects. It is weaker on everything after Stop: the stage bars carry the
  steps, but Concourse's strip map explains them, and a failed or waiting lecture is a card among
  cards rather than a lit row. D is a good skin; Concourse is the better instrument. If D is
  chosen, keep Concourse's processing screen as the model for D's 06.

## Onboarding and Settings (D)

**Flow.** Welcome → Microphone → Lock Screen & widgets → Marks → Speech model → Connect this iPhone
(unchanged). Each choice has its own page with a live preview, a marked default and "You can change
this in Settings".

**Lock Screen & widgets.** One privacy choice for everything visible while the phone is locked or on
the Home Screen: the recording Live Activity, the Dynamic Island, and the Home Screen, Lock Screen and
StandBy widgets.
- Private (default): "Recording · 32:10". No lecture name and no folder, because a folder can reveal the
  subject.
- Show lecture name: "Linear Algebra · 32:10".
- Settings › Privacy › Lock Screen & widgets: one switch, "Show lecture name", off.

**Marks.**
- Just a tap (default): the mark saves the moment.
- Tap, then add a word: a small field shows for 5 seconds after Mark; skipping it still saves the
  mark. A word shows as a small chip on the mark in the note ("12:03 · exam").
- Marks made from the Lock Screen are always just a tap.
- Settings › Recording › Marks: one switch, "Add a word after marking", off.

**Settings structure.** Privacy (Lock Screen & widgets · How Murmur handles your recordings) ·
Recording (Marks · Speech model) · Library (Folders) · This iPhone (Server · Device key) · version.

**After Stop.** Older iOS stays supported, so the Live Activity and Dynamic Island show state only
("Saved · Transcribing on this iPhone" → "Writing notes" → "Notes ready"), never a progress bar.
In-app screens may still show progress.

**Accessibility.** Switches are 51 × 31 inside 52-pt rows; the whole row toggles. VoiceOver:
"Show lecture name, switch button, off. When on, the Lock Screen and widgets show the lecture's
name." and "Add a word after marking, switch button, off." The option cards in onboarding are a
single radio group: "Private, selected, 1 of 2, default". The live preview is read as its text
("Preview: Recording, 32 minutes 10 seconds") and is not focusable on its own.

## Lock Screen recording (D)

**Start.** The Action Button runs Murmur's "Record or Mark" action.
- iOS 18 or later: an `AudioRecordingIntent` starts recording without opening the app or asking for
  Face ID, and the Live Activity appears at once.
- iOS 17: a Shortcut opens Murmur. That needs Face ID, and the app opens already recording.
- While a recording is running, the Action Button adds a mark on both versions, without unlocking.
- Stop is only ever in the app.

**Choosing the folder.** iOS has no dropdown or picker on the Lock Screen; only buttons backed by App
Intents.
- The Live Activity carries a folder button that cycles through recent folders: last used, up to three
  more recent folders, then No folder, then it wraps.
- Tapping the card body opens Murmur to the full folder sheet ("Other folder…"), which needs Face ID.
- A start-of-recording notification with folder buttons was rejected as the main path: it adds a
  second alert, and its buttons sit behind a long-press and are capped at a few. It remains only as
  the fallback when the user has turned Live Activities off: "Recording since 11:00" (a plain
  notification cannot run a timer) with "Mark" (no unlock) and "Change folder…" (opens the app).
- A recording's suggested title follows its folder ("Linear Algebra — 14 Nov") until the student
  renames it.

**Privacy.** Folder names follow the Lock Screen & widgets setting.
- Private (default): the Live Activity is a neutral charcoal card. The folder button reads
  "Folder ▸" with a small swatch of the folder's colour; cycling changes only the swatch. After a
  Face ID glance on the Lock Screen, privacy-sensitive text is revealed and the button shows the
  name.
- Lecture name shown: the card takes the folder's pastel, and cycling recolours the card.

**Live Activity while recording.**
- Shows: the red-dot "Recording" chip, elapsed time, a level, the folder button, Mark, and the mark
  count.
- Mark confirms with the system haptic, and for about 3 seconds "Marked · 32:10" replaces the level.
- If the phone is unlocked in another app, an Action Button mark briefly expands the Dynamic Island
  with "Marked · 32:10".

**What needs Face ID while locked.**

| Action | Face ID |
|---|---|
| Start, iOS 18+ | No |
| Start, iOS 17 | Yes; opens the app |
| Mark | No |
| Cycle folder | No |
| See folder names in Private mode | Yes; a glance |
| Other folder…, Stop | Yes; opens the app |

**Platform limits.**
- There is no picker, menu or text field in Live Activities or notifications.
- A Lock Screen Live Activity is about 160 pt tall at most, and it cannot expand; only the Dynamic
  Island expands.
- `AudioRecordingIntent` is iOS 18 or later and must start a Live Activity as soon as it starts
  recording. iOS 17 cannot start a recording from the Action Button without opening the app.
- Notification actions are few and hidden behind a long-press, and a notification cannot show a
  running timer.
- With the lecture name shown, the title line, level, folder button and Mark do not all fit in
  160 pt, so named mode drops the level, and "Marked · 32:10" briefly replaces the title line.
- Revealing privacy-sensitive text after Face ID depends on the system's redaction behaviour; it
  needs checking on a device.
- Typing a word for a mark is impossible on the Lock Screen, so Lock Screen marks are always just a
  tap.
- How often a Live Activity can be updated is limited by the system; marks and folder changes are
  rare enough to stay well within it.

## Search

The user decided the phone gets search. Designed for Concourse (A) and Pastel Cards (D), boards S1–S5.

**Scope (matches the desktop).**
- Searches lecture titles, folder names, every note section and transcripts. Results are grouped
  Folders · Lectures · In notes · In transcripts.
- Titles, folders and note summary lines come from data the phone already holds. Note text and
  transcripts need a new server search endpoint, which is backend work outside the current specs.
- Offline, only titles, folders and summary lines are searched, and a banner says so.
- A lecture still only on this phone matches by title only.
- While notes are being written up, the transcript is searchable and the notes are not; the row
  says "Notes not written yet".
- Audio is never searched. Find-in-note is out of scope.

**Flow.** Entry → focused field with recent searches → live results from the second character →
open a result → the lecture opens on the matching tab (Notes or Transcript) scrolled to the match,
the matched words highlighted, with "1 of 3 matches for “eigen”" and up/down controls.

**Highlight.** Concourse: matched words bold navy with the yellow "now" underline. Pastel Cards:
matched words bold in the folder's pastel on charcoal, bold ink underlined inside a pastel card.

**No results.** "No lectures mention “lagrangian”." with what was searched ("Searched titles,
folders, notes and transcripts of 9 lectures.") and one suggestion. No dead end, no upsell.

## Accessibility

WCAG 2.2 AA: body 4.5:1, large text 3:1, targets at least 44 × 44, no state carried by colour
alone. Full Dynamic Type: titles may wrap, never truncate a lecture title to one line in the note
header. VoiceOver reads a recording as "Recording, 23 minutes 14 seconds, 2 marks"; the strip map
and spectrum read as their step list or mark list, never as a picture. Reduce Motion replaces the
live level with a static level and stops the "you are here" pulse.

## Out of scope

Meetings and dictation on the phone; find-in-note; searching audio; NotebookLM export; audio backup; iPad; account
sign-in.

## Open questions

1. The iPhone microphone string in `ios/MurmurNotes/Info.plist` ("Audio stays on the device.") and the
   Mac's ("the audio never leaves the device") make the specific promise the new privacy wording
   avoids. The boards propose "Murmur uses the microphone to record lectures when you tap Record."
   PRODUCT.md requires both strings to change together. Who approves the change?
2. With older iOS supported, the Dynamic Island shows state only. On iOS 26 or later the screen-off
   transcription design uses `BGContinuedProcessingTask`, whose system UI always draws a progress
   bar. Is that system bar acceptable on iOS 26 or later, or should that design use a different
   mechanism?
3. Is the subject chosen per folder only, or can a single lecture override its folder's subject?
4. What does "How Murmur handles your recordings" link to? No privacy page exists yet.
5. Is the cycling folder button's reveal-after-Face-ID behaviour acceptable if a device check shows the
   system does not redact Live Activity text? The fallback is a swatch only, with names shown only in
   the app.
