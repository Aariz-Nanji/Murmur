# Murmur for iPhone — journeys

## J1 · First run (D, chosen)

| Step | The student | The screen says | Notes |
|---|---|---|---|
| 1 | Opens Murmur | "Never lose what was said in the room." Cards: "Only you start a recording." · "Built to keep your lectures private." ("Your iPhone turns the recording into text. The text goes to a server, which writes your notes.") · "Notes shaped to the subject." Link: "How Murmur handles your recordings" | No promise about where audio goes. |
| 2 | Continue → Microphone | "Murmur needs the microphone" / "Only to record the lectures you start." System alert: "Murmur uses the microphone to record lectures when you tap Record." | Proposed Info.plist string (open question). |
| 2a | Don’t Allow | "Murmur can't record without the microphone. You can turn it on in Settings." + Open Settings | Asked once. |
| 3 | Lock Screen & widgets | "What shows when your phone is locked?" Live preview. **Private** (default): "Recording · 32:10" / Show lecture name: "Linear Algebra · 32:10". "You can change this in Settings › Lock Screen & widgets." | Covers Live Activity, Dynamic Island and widgets. |
| 4 | Marks | "How should marks work?" Live note preview. **Just a tap** (default) / Tap, then add a word. "You can change this in Settings › Marks." | |
| 5 | Speech model | "One last download" · about 600 MB · "You can record now. Recordings wait for the model." Continue / Download later | |
| 6 | Connect this iPhone | Setup secret, unchanged | |
| 7 | Library | "No lectures yet." + Record | |

## J2 · Record a lecture

| Step | The student | The screen says |
|---|---|---|
| 1 | Taps **Record a lecture** | Sheet: title suggested from folder and date ("Thermodynamics — 14 Nov"), folder picker (last used), **Start recording**. |
| 2 | Taps **Start recording** | Full-screen recording: title, folder, "00:00", live level, Mark, Pause, Stop. "Recording · keeps going when you lock the phone." |
| 3 | Locks the phone, pockets it | Lock Screen Live Activity: red dot, "Recording · 23:14" (private, default) or the lecture name (if chosen), level, **Mark**. |
| 4 | Lecturer says "this is on the exam"; student taps **Mark** on the Lock Screen without unlocking | Mark count increments; a haptic confirms. Lock Screen marks are always just a tap. |
| 4a | In the app with "add a word" on, taps **Mark** | "Marked 32:10" + "Add a word (optional)" for 5 seconds; types "exam" or ignores it. |
| 5 | A phone call arrives | Recording pauses for the call; on return: "Recording resumed. 2 min 05 s were not recorded during the call." The gap is a visible break in the meter track. |
| 6 | Unlocks and taps **Stop** | Recording closes; Library shows the lecture at the top with its first step done: Saved on this phone. |
| 6a | Taps More → **Discard recording…** instead | "Discard 23 minutes of recording?" / "Nothing has been saved yet: the audio is deleted from this phone straight away… Nothing brings it back." **Discard recording** / **Keep recording**. |

## J3 · After Stop (the phone goes back in the pocket)

| Step | System | Student sees |
|---|---|---|
| 1 | Recording written to the outbox | Library row: "Saved on this phone". |
| 2 | Transcription starts | Live Activity / Dynamic Island, state only: "Saved · Transcribing on this iPhone" (private: "Your recording"). No progress bar. |
| 2a | Task refused | Transcribes in the foreground with a progress line: "Transcribing on this phone — 64%". If the phone is locked the pass stops and the row says "Transcribing did not finish" + **Finish transcribing**. |
| 3 | Transcript uploaded | Row: "Transcript uploaded. The audio stayed on this phone." |
| 4 | Notes generated on the server | Row: "Writing science notes…" then "Notes ready", lit until opened. |
| 4a | Notes fail three times | Row: "Notes did not generate — transcript kept". Detail: failure block, **Try again**, **Read the transcript**, transcript below. |

## J4 · Revise on the bus

| Step | The student | The screen says |
|---|---|---|
| 1 | Opens Murmur, taps a folder chip | Library filtered to Linear Algebra. |
| 2 | Opens "Eigenvalues and eigenvectors" | Note: Summary, Results, Worked examples, Watch out for, Practice questions; the mark at 27:41 quoted with its transcript passage. |
| 3 | Taps an outline timestamp | Transcript opens scrolled to that moment. |
| 4 | Taps **Marks (1)** | List of marks with times and the sentence around each. |
| 5 | Offline on the Underground | Everything already opened is readable; a quiet banner says what is waiting. |

## J5 · Recover

| Situation | What the student does | Where |
|---|---|---|
| Speech model missing | **Get the speech model** | On this phone section, Settings |
| Transcribing did not finish | **Finish transcribing** | On this phone section |
| Upload did not succeed | **Try uploading again**; otherwise it retries by itself | On this phone section |
| Notes did not generate | **Try again** (online only), **Read the transcript** | Lecture detail |
| A recording only on this phone must go | **Discard recording** with the "only on this phone… Nothing brings it back" confirmation | On this phone row, swipe |

## J6 · Start from the Action Button, mark from the Lock Screen (D)

| Step | iOS 18+ | iOS 17 |
|---|---|---|
| 1 · Press the Action Button, phone locked | Recording starts; no Face ID; Live Activity appears | Face ID; Murmur opens already recording |
| 2 · Pick the folder | Tap the folder button to cycle recent folders; in Private, glance with Face ID to see names; tap the card for Other folder… | The folder menu on the recording card, or the same Live Activity after locking |
| 3 · Pocket the phone | Live Activity stays on the Lock Screen | Same |
| 4 · Mark | Tap Mark on the Lock Screen, or press the Action Button again; "Marked · 32:10" | Same |
| 5 · Stop | Open Murmur (Face ID) and tap Stop | Same |
