# Murmur for iPhone — journeys

## J1 · First run

| Step | The student | The screen says | Notes |
|---|---|---|---|
| 1 | Opens Murmur for the first time | "Never lose what was said in the room." Three facts: "Only you start a recording." · "Transcribed on this iPhone." · "Notes shaped to the subject." | Step 1 of 3 sits beside the buttons, not above the heading. |
| 2 | Taps **Allow microphone** | System alert: "“Murmur” Would Like to Access the Microphone" / "Murmur records the lectures you start. Audio stays on the device." | The alert's meaning matches `Info.plist`; any change to where audio goes changes both the plist and this screen. |
| 2a | Taps **Don’t Allow** | "Murmur can't record without the microphone. You can turn it on in Settings." + **Open Settings** | Asked once. No repeat prompt on later launches; the Record button explains instead. |
| 2b | Taps **Not now** | Library, empty: "No lectures yet." Record is still visible; tapping it asks for the microphone then. | |
| 3 | Continues | Speech model: "Murmur transcribes on this phone, so the speech model is downloaded once. About 600 MB — use Wi-Fi if you can." **Download** / **Later** | Recording works before the model exists; recordings wait, visibly, in On this phone. |
| 4 | Continues | Connect this iPhone: setup secret field. "It is used once and never stored on this device." | Recording works before connecting; uploads wait. |
| 5 | Lands in Library | "No lectures yet." + **Record a lecture** | |

## J2 · Record a lecture

| Step | The student | The screen says |
|---|---|---|
| 1 | Taps **Record a lecture** | Sheet: title suggested from folder and date ("Thermodynamics — 14 Nov"), folder picker (last used), **Start recording**. |
| 2 | Taps **Start recording** | Full-screen recording: title, folder, "00:00", live level, Mark, Pause, Stop. "Recording · keeps going when you lock the phone." |
| 3 | Locks the phone, pockets it | Lock Screen Live Activity: lecture name, red dot, running timer, level, **Mark**, "2 marks · Thermodynamics". |
| 4 | Lecturer says "this is on the exam"; student taps **Mark** on the Lock Screen without unlocking | Mark count increments; a haptic confirms. |
| 5 | A phone call arrives | Recording pauses for the call; on return: "Recording resumed. 2 min 05 s were not recorded during the call." The gap is a visible break in the meter track. |
| 6 | Unlocks and taps **Stop** | Recording closes; Library shows the lecture at the top with its first step done: Saved on this phone. |
| 6a | Taps More → **Discard recording…** instead | "Discard 23 minutes of recording?" / "Nothing has been saved yet: the audio is deleted from this phone straight away… Nothing brings it back." **Discard recording** / **Keep recording**. |

## J3 · After Stop (the phone goes back in the pocket)

| Step | System | Student sees |
|---|---|---|
| 1 | Recording written to the outbox | Library row: "Saved on this phone". |
| 2 | Continued-processing task submitted (iOS 26) | Dynamic Island / Lock Screen: "Thermodynamics 4 — Entropy" · "Transcribing · 1 of 1" · progress. |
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
