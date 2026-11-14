# Murmur for Mac — journeys

Each step names the surface, what the student sees, and what they can do. Copy in quotes is the shipped string or the string drawn in Paper.

## J1 · Record an online class

Trigger: a Zoom, Teams or Meet call starts on this Mac.

| # | Surface | Sees | Does |
|---|---|---|---|
| 1 | Meeting offer (floating, top right, never key) | "Zoom call started" / "Record it and write up notes?" and a 30-second timeout rule | Record, Not now, or "Never for Zoom" |
| 2 | Offer, timed out | Panel fades | Nothing; no recording exists |
| 3 | Menu-bar icon | Icon switches to its recording form | Opens the popover if curious |
| 4 | Popover, recording | Red "Recording" badge, source ("Zoom call"), "This Mac's audio and your mic", elapsed time, a live level (or a static bar under Reduce Motion), "Written to disk as it records. If Murmur quits, you lose seconds, not the class." | "Stop and save" |
| 5 | Popover, processing | "Writing up 3 classes"; per class: saved, transcribed, uploaded, notes, with the current stage named in words | Open library, or close and carry on |
| 6 | Library, home | "One lecture is still being written up." with the class under "Still being written up" and "Read the transcript" once a transcript exists | Read the transcript now, or wait |
| 7 | Library, note | The note in the catalogue's reading order | Read, switch to Transcript, Regenerate |

Exit: the class has notes and appears on the phone with the same title, order and headings.

Failure branches:

- Screen Recording permission missing at step 1: the offer becomes "Murmur needs permission to hear the call" with the System Settings path and the relaunch instruction; "Nothing has been recorded."
- Not enough disk at step 1: "There is room for about N min, and a class usually needs 90." with "Start anyway" and "Dismiss".
- Writes failing during step 4: the floating panel reads "This recording is not reaching the disk" with "Stop and keep what was saved".
- Mac never connected: after Stop, "This Mac is not connected to Murmur yet" and the path to Settings → This Mac.

## J2 · Revise from a note

Trigger: the student opens the library from the popover (Open library, ⌘L) or Cmd-Tabs to it.

1. Sidebar: All lectures, Unfiled, then folders with count. Picks a folder.
2. List: newest first. Each row: date, duration, title, the note's opening line, or its status in words when there is no line yet.
3. Note: title, folder, date, duration, subject; sections in catalogue order (Summary, Outline, Action items, then the subject's sections, Practice questions last).
4. Transcript toggle swaps the body in place; header and toolbar stay. Disabled with a reason when there is no transcript.
5. Direction A's shoulder index and toolbar guide words, and direction C's outline route, give position inside a long note.

Exit: the student closes the window; the Dock icon goes unless Settings or onboarding is open.

## J3 · Recover from a failed note

Trigger: a regeneration or first generation fails after its retries.

1. List row reads "New version failed · earlier notes kept" (or "Notes did not generate" when there were none), in amber, with the station or stamp marked to match.
2. Note pane: banner above the kept note: "The new version of these notes didn't generate." with the reason in plain words, "These are the notes from 3 November, and the transcript is safe."
3. Actions: "Try again" (regenerate; reports "already running" instead of firing twice) and "Read the transcript".

Exit: a new version arrives on the next fetch, or the student reads the old note and moves on.

## J4 · Dictate

Trigger: the student holds the hotkey in any app.

1. The recording indicator appears where Settings put it; nothing takes focus.
2. Release: text is inserted; the popover's idle state already told them which key ("Hold Right ⌥ to dictate", "Into any app. Works with no network.").

Exit: text in the app. Dictation never triggers a meeting offer.

## J5 · A class stuck on this Mac

Trigger: a class owes a transcript or an upload (missing speech model, quit mid-transcription, no network).

1. Popover processing state names each class and its stage in words: "Transcribing here…", "Waiting to upload. Retries on its own."
2. When the user must act, one button names what they get: "Get the speech model" (opens Settings → Speech model), "Finish transcribing", or "Try uploading again". When the queue will retry by itself, no button.

Exit: the class reaches the library.
