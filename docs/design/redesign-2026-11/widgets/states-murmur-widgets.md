# Murmur widgets — state inventory

Strings in quotes come from MurmurKit (`CaptureCardText`, `HomePaneText`, `WaitingSectionText`)
or from the iPhone state inventory [ios/states-murmur-ios.md]; strings marked (new) are written
for the widgets.

## Which state wins

A widget shows the highest row that is true: needs you → recording → still being written up →
latest note → empty.

## States

| State | Trigger | Small | Medium | Lock Screen | Action |
|---|---|---|---|---|---|
| Empty, first run | No captures | "Record your first lecture" (new) + Record | "No lectures yet." / "Record one on your phone and it will show up here." | Rectangular: "No lectures yet" / "Record one and it shows up here" (new); circular: REC | Record; if the microphone was never asked, opens the first-run microphone step |
| Recording | A RecordingSession is capturing | "Recording", live timer, mark count, Mark | Timer, folder · marks, "Audio stays on this phone. Stop in Murmur." (new), Mark | Rectangular: "Recording 23:14" / folder · marks; circular: minutes | Mark (App Intent); body opens the recording screen |
| Starting | Before the first audio buffer | "Starting…", Mark disabled | Same | Same | — |
| Still being written up, one | One capture transcribing, syncing or generating | Title, step, step words ("Transcribing", "Syncing", "Making notes…") | "One lecture is still being written up." + row | Rectangular: title, step, words; inline: "1 still being written up" (new) | Opens the lecture |
| Still being written up, several | Two or more working | Newest working lecture | "Two lectures are still being written up." + two rows | "+1 waiting to upload" (new) | Opens the library |
| Waiting to upload | Outbox holds a transcribed capture; offline or server unreachable | "Waiting to upload" / "Saved on this phone" | Row: "Waiting to upload, saved on this phone" | Same words | Opens the lecture |
| Regenerating | `generating` with notes already present | Latest note stays; badge "New version coming" | Same | — | Opens the lecture |
| Notes did not generate | `noteFailure` set, no notes | "Notes did not generate" + title + Try again | Same + "The transcript is saved. Read it now, or try the notes again." (new) + Try again + Transcript | "Notes did not generate" / "Transcript saved" (new) | Try again (App Intent, regenerate); Transcript deep link |
| New version failed | `noteFailure` set, older notes kept | Latest note with "New version failed" | Same | — | Opens the lecture |
| Did not finish | status `failed` | "Did not finish" + title | Same | — | Opens the lecture |
| Microphone off | AVAudioApplication permission denied | "Microphone is off" / "Murmur can't record without the microphone" + Open Settings | Record button becomes Open Settings | Rectangular: "Microphone is off" / "Open Settings to turn it on" (new); circular: crossed microphone | Opens Settings for Murmur; never re-prompts |
| Microphone restricted | Screen Time or MDM | "The microphone is turned off on this iPhone by a restriction." | Same | Same | No action |
| Speech model missing | Outbox item `needsTranscription`, model not downloaded | Title + "Not transcribed — the speech model is not on this phone" | Same + "Get the speech model" | — | Opens Settings → Speech model |
| Notes unavailable | `NoteQueueHealth` refuses (server not set up, device not authorised) | "Notes unavailable — server not set up" or "— device not authorised" | Same | — | Opens Settings → This iPhone |
| Latest note | Newest ready capture | (StandBy pair only, B and C) | Title, folder, time, first line or marked passage, marks, Record | Circular: notes ready today, or marks today | Opens the lecture |
| Revise | Folder configured, has ready lectures | — | — | — | Large: three newest lectures and one practice question; rows open lectures, question opens `#practice` |
| Revise, no practice questions | Newest note has no `examQuestions` section | — | — | — | Large shows four lectures and no question block |
| Revise, empty folder | Folder has no lectures | — | — | — | "Nothing in Linear Algebra yet." + Record into this folder |

## Renderings checked per state

Light, dark, tinted (iOS 18), clear (iOS 26), StandBy day and night, Lock Screen vibrant.
Every state reads in monochrome because each carries words beside its shape.

## D · Pastel Cards: how each state is drawn

| State | Small | Medium / large | Monochrome (Lock Screen, tinted, clear, StandBy night) |
|---|---|---|---|
| Empty | Charcoal tile, "Record your first lecture", microphone control | Charcoal tray with a dashed empty card slot | Dashed outline tile |
| Recording | The card itself, in the folder's colour: recording-red dot #FF6B5E with a 1.5 pt ink ring, "Recording", timer, Mark on a charcoal control; the Control Center control's bullet is the same red | Same card, wide | Dot falls back to ink; translucent tile, "Recording 23:14" |
| Ready | Filled card | Tray of filled cards + microphone control | White tiles; date line gains the folder name |
| Being written up | Outline card in the folder's colour, four pips, step in words ("Writing science notes…") | Tray with outline cards | Outline tile, white pips |
| Only on this phone / waiting to upload | Dashed outline card | Same | Dashed outline tile |
| Notes did not generate | Card desaturated, dark chip "Notes did not generate", Try again | Same + Transcript | Solid white outline tile with "!" |
| Microphone off | Charcoal tile, crossed microphone, Open Settings | — | Crossed microphone |
| Speech model missing | — | Dashed outline card + "Get the speech model" | — |
