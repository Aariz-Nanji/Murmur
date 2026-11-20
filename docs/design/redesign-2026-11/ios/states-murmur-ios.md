# Murmur for iPhone — state inventory

Strings in quotes are shipped copy where a MurmurKit file already holds them
(`CaptureCardText`, `WaitingSectionText`, `DiscardRecordingText`, `MarkListText`,
`SpeechModelState`); new strings are marked new.

## Library

| State | Trigger | Shows | Action |
|---|---|---|---|
| Empty, first run | No lectures | "No lectures yet." / "Record one on your phone and it will show up here." (new, phone wording) | Record a lecture |
| Empty folder filter | Folder has no lectures | "Nothing in Microeconomics yet." (new) | Record into this folder |
| Working rows | Any lecture transcribing, syncing or generating | Row status: "Transcribing" · "Syncing" · "Making notes…" · "New version coming" | — |
| Changed since seen | Status moved to Notes ready or failed since last view | Row stays lit (direction's treatment) until opened (new) | Open |
| Ready | Notes exist | Note summary as the row's second line | Open |
| Transcript only | Notes failed, no earlier version | "Notes did not generate" (attention) | Open → Try again |
| New version failed | Regeneration failed, older notes kept | "New version failed" (attention) | Open |
| On this phone | Outbox not empty | Heading "ON THIS PHONE" or "WAITING TO UPLOAD"; footnote per `WaitingSectionText.footnote` | Get the speech model · Finish transcribing · Try uploading again |
| Offline | No network | Quiet banner: "You’re offline. Uploads and new notes wait until you’re back." (new) | — |
| Server unreachable | Network up, API failing | "Murmur can’t reach your server. Recordings are safe on this phone." (new) | Settings |

## Recording

| State | Shows |
|---|---|
| Starting | "Starting…" until the first audio buffer lands; Mark disabled |
| Recording | Timer, live level, "Recording · keeps going when you lock the phone" (new) |
| Paused | "Paused. Recording restarts by itself if you leave the app or lock the phone — a paused recorder can be shut down by iOS, and that would cost the whole lecture." |
| Interrupted (call, Siri) | "Something else is using the microphone. Recording starts again by itself." Gap drawn in the track. |
| Low disk | "About 20 minutes of space left on this iPhone." (new) shown while there is time to act |
| No marks | "Tap Mark to note a moment you want to come back to." |
| Marks | "2 MARKS", latest four visible |
| Discard confirm | "Discard 23 minutes of recording?" + `DiscardRecordingText.message` |
| Reduce Motion | Level drawn static, updated once a second |

## Lock Screen and Dynamic Island

| State | Shows |
|---|---|
| Recording, locked | Live Activity: lecture name, red dot, timer, level, Mark, "2 marks · Thermodynamics" |
| Recording, other app open | Compact island: red dot + level, timer; minimal: red dot |
| Island long-press | Expanded: title, timer, level, Mark, Open |
| Transcribing after Stop (iOS 26) | System UI: lecture title, "Transcribing · 1 of 3", progress, system Stop |
| Transcription stopped from system UI | Row: "Transcribing did not finish" + Finish transcribing |

## Lecture detail

| State | Shows |
|---|---|
| Processing | Step list: Saved on this phone ✓ · Transcribed on this phone ✓ · Transcript uploaded ✓ · Writing science notes (current) · Notes ready (pending); "You can lock your phone or leave. The transcript is already safe." (new) |
| Notes ready | Sections in catalogue order; empty sections omitted; unknown keys under a derived heading |
| Regenerating | "A new version is being generated. These notes stay until it arrives." |
| Notes failed | "Notes did not generate" / "The server tried three times and gave up. Your transcript is complete and safe — nothing was lost." (new) / Try again · Read the transcript |
| Notes failed, offline | Try again disabled, "Available when you’re back online" (new) |
| Not synced yet | "This recording has not finished syncing." |
| Versions | "3 versions kept. This is the newest." |

## Settings → speech model

| State | Label | Explanation |
|---|---|---|
| unknown | "Checking…" | "Murmur transcribes on this phone, so the speech model has to be downloaded once before any recording can be turned into text." |
| missing | "Not downloaded" | "Recordings are safe, but none of them can be transcribed until this is downloaded. It is about 600 MB and only happens once — use Wi-Fi if you can." |
| downloading | "64%" | progress + "Keep Murmur open. Recordings already on this phone will wait for it." |
| ready | "On this phone" | "Transcription runs entirely on this phone. Nothing about a recording is sent anywhere until its transcript is ready." |
| failed | "Download failed" | message + Try again |

## Microphone permission

| State | Shows |
|---|---|
| Not determined | Pre-permission screen, then system alert |
| Denied | "Murmur can't record without the microphone. You can turn it on in Settings." (new) + Open Settings; never re-prompts |
| Restricted (Screen Time, MDM) | "The microphone is turned off on this iPhone by a restriction." (new) |

## Direction D · Pastel Cards — how each state is drawn

| State | Card | Words on the card |
|---|---|---|
| Notes ready | Filled folder pastel, ink title, muted-ink date | — |
| Changed since seen | Filled, 10 pt ink dot top-right (VoiceOver: "New") | — |
| Saved on this phone, waiting to upload | Dashed pastel outline on charcoal, stage bar 1 lit | "Saved on this phone · waiting to upload" |
| Transcribing / uploading / writing notes | Dashed pastel outline, stage bars lit up to the current one | "Transcribing on this phone…" · "Uploading transcript…" · "Writing science notes…" |
| Notes did not generate (no notes) | Charcoal card, solid 2 pt pastel rim, dark chip with alert glyph | "Notes did not generate" |
| Transcript only | Charcoal card, solid pastel rim, dark chip, no glyph | "Transcript only" |
| New version failed (older notes kept) | Filled pastel, dark chip | "New version failed" |
| Offline | #3B3B3B rounded bar under the nav controls | "You’re offline. Uploads and new notes wait until you’re back." |
| Recording | The recording is a filled pastel card; small #FF6B5E dot + "Recording" | "Keeps recording when you lock the phone." |

Detail screens repeat the stage bars as four rounded squares: done = filled pastel with an ink
check, current = pastel outline, failed = charcoal with a pastel rim and a dark "!" chip,
pending = #3B3B3B.

## Search (A · Concourse and D · Pastel Cards)

| State | Trigger | Shows |
|---|---|---|
| Entry | Library | Concourse: field in the header band. Pastel Cards: magnifier control beside Settings. |
| Focused, empty | Tap the field or control | Keyboard up; "Recent" with the last three searches; Cancel |
| Typing, one character | — | Recent stays; no results yet |
| Live results | Two or more characters | Groups Folders · Lectures · In notes · In transcripts; matched words highlighted; each note or transcript row names its lecture and its section or timestamp |
| Being written up | A match in a lecture without notes | Row: "Notes not written yet · title and transcript searched" (new) |
| Only on this phone | A match in a recording not yet uploaded | Title match only; row: "Saved on this phone · title only" |
| Result opened | Tap a row | Lecture on the Notes or Transcript tab, scrolled to the match; "1 of 3 matches for “eigen”" with previous / next (44 pt) and Done |
| No results | Query matches nothing searchable | "No lectures mention “lagrangian”." / "Searched titles, folders, notes and transcripts of 9 lectures." / "Check the spelling, or try a word the lecturer would have said." (new) |
| Offline | No network | Banner "Offline · searching titles, folders and summaries only. Note text and transcripts need a connection." No In notes / In transcripts groups; a quiet row "Note text and transcripts weren’t searched · Search again when you’re back online." (new) |
| Server unreachable | Network up, API failing | Same as offline, worded "Murmur can’t reach your server, so only titles, folders and summaries were searched." (new) |

## Direction D · onboarding and settings (chosen direction)

| State | Shows |
|---|---|
| Onboarding · Lock Screen & widgets | Live Lock Screen preview with the selected option; "Private" selected, labelled Default; "You can change this in Settings › Lock Screen & widgets." |
| Onboarding · Marks | Live note preview with a mark; "Just a tap" selected, labelled Default; "You can change this in Settings › Marks." |
| Onboarding · microphone denied | "Murmur can't record without the microphone. You can turn it on in Settings." + Open Settings |
| Onboarding · speech model downloading | In-app progress card "Downloading · 64%"; "You can record now. Recordings wait for the model." |
| Live Activity, private (default) | Ink chip with the red dot, "Recording", "32:10", level, "2 marks", Mark. No lecture or folder name. |
| Live Activity, name shown | "Linear Algebra · 32:10", level, "2 marks · Linear Algebra", Mark |
| Dynamic Island compact | Red dot · "32:10" (both modes) |
| Dynamic Island expanded | Private: "Recording" · 32:10 · Mark. Named: "Linear Algebra" · 32:10 · Mark. |
| After Stop (Live Activity / island) | State words only: "Saved · Transcribing on this iPhone" → "Writing notes" → "Notes ready". Private mode says "Your recording" instead of the name. No progress bar. |
| Widgets (Home Screen, Lock Screen, StandBy) | Follow the same Private / name setting |
| Mark, just a tap | Chip "12:03" |
| Mark, add a word (on) | Transient card "Marked 32:10" + field "Add a word (optional)" + Skip + 5-second bar; then chip "21:48 · exam" |
| Mark in the note | Outline card "You marked this · 27:41"; with a word, a dark chip "exam" inside the card |
| Settings rows | "Lock Screen & widgets — Private", "Marks — Just a tap", "Speech model — On this iPhone", "Folders — 5", "Server — Connected" |

## D · Lock Screen recording

| State | Shows |
|---|---|
| Action Button pressed, iOS 18+, locked | Recording starts; the island shows Murmur's indicator; the Live Activity appears at 00:00 |
| Action Button pressed, iOS 17 | Face ID → Murmur opens already recording, with a banner "Started from the Action Button" |
| Recording, locked, Private | Neutral card: red-dot "Recording", time, level, "Folder ▸" with a colour swatch, Mark, mark count |
| Recording, after a Face ID glance, Private | Same, and the folder button shows its name |
| Recording, name shown | Card in the folder's pastel, lecture name, "Linear Algebra ▸", Mark |
| Folder cycled | Swatch (Private) or card colour (name shown) changes; VoiceOver "Folder, Linear Algebra, 2 of 5" when unlocked, "Folder, 2 of 5" when locked |
| Marked | "Marked · 32:10" replaces the level for about 3 s; count increments; system haptic |
| Action Button mark, unlocked in another app | Dynamic Island expands briefly: red dot, "Marked · 32:10" |
| Other folder… | Opens Murmur (Face ID) to the "Record into" sheet: recent folders, No folder, New folder… |
| Live Activities turned off | One notification "Recording since 11:00" (no live timer in a notification) with Mark and Change folder… (Face ID) |

## D · Folders & states (added 2026-11-20)

Row 5 on `p-3-0`, drawn to cover states listed above that had no D board.

| Board | State | Shows |
|---|---|---|
| F1 | Settings › Folders | Each folder: colour swatch, name, its subject ("Maths notes", "No subject · general notes"), lecture count. "No folder" row (lilac, dashed, not editable). "To change a lecture's subject, move it to another folder. Notes already written keep their shape until you regenerate them." |
| F2 | New folder | Name field; six colour swatches (lilac withheld, it means No folder); subject chips None · Maths · Science · History · English · Economics · Computer science; a card in the chosen colour naming the sections that subject produces, from `noteSchemaFor` |
| F3 | Library, first run (empty) | "No lectures yet."; dashed first-card slot explaining Record, lock and the four stages; peach "One folder per subject" card with Make a folder |
| F4 | Transcript tab, new version coming | Dashed banner "New version coming · Your current notes stay until it arrives. The transcript never changes."; timestamped transcript with the marked passage ruled in the folder colour |
| F5 | Recording, interrupted by a call | Card turns to a dashed outline (not live); pill "Paused by a call" with a hollow dot; level track goes flat after the gap; Mark and Pause disabled; "Everything up to 23:14 is saved on this phone." |
| F6 | Microphone denied / restricted | "The microphone is off for Murmur"; path card Settings › Murmur › Microphone; restricted explanation; Open Settings · Not now; never re-prompts |

Assumptions (Claude, unconfirmed): folders are created on the phone; a subject change doesn't rewrite existing notes until regenerated; Mark is disabled while a call holds the microphone.
