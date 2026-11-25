# Murmur for Mac — state inventory

Rows cover the states that change what the student sees or can do. "Drawn" names the Paper artboard that shows the state; blank means specified here only.

## Menu-bar popover

| State | Badge / header | Body | Actions | Drawn |
|---|---|---|---|---|
| Ready | "Ready" (green) | Dictation hotkey, offer explanation, two recent lectures with status | Open library ⌘L, Settings… ⌘,, Quit Murmur ⌘Q | Popover artboards, Idle |
| Speech model downloading | "Getting the speech model" | Download progress from `ModelManager` with size | Settings… | |
| Speech model failed | "Speech model missing" (hollow-ring badge in D; no amber) | Reason; dictation and transcription unavailable; recordings still saved | "Try again", Settings… | D · Popover & offer: not connected, model missing, disk, no permission |
| Recording a class | "Recording" (red) | Source, inputs, elapsed, live level, durability line | "Stop and save" | Popover artboards, Recording |
| Recording, writes failing | "Recording" (red) plus panel | "This recording is not reaching the disk" | "Stop and keep what was saved" | D · Popover & offer: not connected, model missing, disk, no permission |
| Dictating | Unchanged badge | HUD carries the state | — | |
| Writing up N classes | "Writing up N classes" | Per class: four stages, current one named | Action only when the user must act (see J5) | Popover artboards, Processing |
| Not connected | "Not connected" (hollow-ring badge in D; no amber) | "This Mac is not connected to Murmur yet" and that recordings wait on this Mac | "Connect this Mac…" | D · Popover & offer: not connected, model missing, disk, no permission |

## Meeting offer

| State | Copy | Actions |
|---|---|---|
| Offer | "{App} call started" / "Record it and write up notes?" | Record, Not now, Never for {App} |
| Timed out (30 s) | Panel fades | — |
| No Screen Recording | "Murmur needs permission to hear the call" plus path; "Nothing has been recorded." | Open System Settings, Dismiss (drawn: D · Popover & offer: not connected, model missing, disk, no permission) |
| Not enough room | "Not enough disk space" plus minutes | Start anyway, Dismiss |
| Start failed | "Could not start recording" plus reason | Dismiss |

## Library — sidebar

| State | Shows |
|---|---|
| Loaded | All lectures, Unfiled with count, folders with server `captureCount` |
| Folder list failed | Error with reason and Retry in place of folders; All lectures still works |
| Empty (no folders) | All lectures and Unfiled; "Make folders on your phone" line |

## Library — lecture list

| State | Row shows | Direction marks |
|---|---|---|
| Notes ready | Opening line of the summary | A solid stamp · B plain · C filled station |
| Making notes… | "Making notes…" | A dashed stamp · B italic status · C hollow station |
| New version coming | "New version coming" | as Making notes, previous note readable |
| New version failed | "New version failed · earlier notes kept" (amber) | A amber text · B amber text · C amber ring |
| Notes did not generate | "Notes did not generate" (amber), transcript readable | as above |
| Transcript only | "Transcript only" | A italic · B outlined pill · C square station |
| Transcribing / Syncing | "Transcribing" / "Syncing" | hollow mark |
| Unknown status | Status string verbatim | plain |
| Folder empty | "No lectures in Calculus yet." with "Record one on this Mac or on your phone and it will show up here." | — |
| List failed | Pane-level error with reason and Retry; sidebar and note keep what they had | — |
| Loading | Skeleton rows at row height | — |

## Library — note pane

| State | Shows | Drawn |
|---|---|---|
| Home (nothing selected) | `HomePaneText` headline and subhead, still-working list, recent; C adds the week map | Library: home ×3 |
| Note | Sections in catalogue order; unknown keys under a derived heading | Library: lecture note ×3 |
| Transcript toggled | Transcript text in the same column; header and toolbar unchanged | D · Library: transcript while notes are written |
| No transcript | Transcript control disabled with "No transcript for this lecture yet" as its help | |
| Notes not written yet | "Notes haven't been written yet." plus transcript if present | D · Library: transcript while notes are written |
| New version failed | Banner above the kept note: reason, date of kept note, "the transcript is safe"; Try again, Read the transcript | Library: failed + writing up ×3 |
| Regenerate already running | Button reads "Already regenerating" and is disabled ("Already writing notes" while the first version is still being written) | D · Library: transcript while notes are written |
| Fetch failed | Pane-level error with reason and Retry | |
| Dark appearance | All of the above in the dark palette | Library: lecture note (dark) ×3 |

## Settings — Recording pane

| Control | Default | Note |
|---|---|---|
| Offer to record | On | "It never starts recording on its own." |
| Never offered for | Empty list | "Offer again" restores |
| Include my microphone | On | Explains why: your questions land in the transcript |
| Recording indicator | Top right of the screen | Popup menu |
| Where it goes | Statement, not a control | Exact current data flow |

## Motion

| Moment | Motion | Reduce Motion |
|---|---|---|
| Popover state change | 150 ms cross-fade of the badge | Instant |
| Recording level | Live bars at 20 fps | Static mid bar |
| C recording line | The "now" station's halo breathes at 1.6 s | Static halo |
| Offer timeout | Rule shrinks over 30 s | Text "Closes in 30 s" |
| Processing stage advance | Mark fills over 200 ms | Instant |

## Direction D · Pastel Cards — card states

| State | Card treatment | Words |
|---|---|---|
| Notes ready | Filled folder pastel, ink `#1C1C1C`, date `#333333` | Title, date, folder · duration |
| Making notes / transcribing / syncing | Dashed 2px outline in the folder pastel on charcoal, white title, four stage segments (done segments in the pastel, the current one dimmed, upcoming `#4A4A4A`) | Status line in the pastel ("Making notes…", "Transcribing here…", "Waiting to upload") |
| New version failed, earlier note kept | Filled pastel card plus a dark `#1C1C1C` chip; reading pane shows a `#3B3B3B` banner above the kept note | "New version failed"; banner names the reason, the date of the kept note and that the transcript is safe |
| Notes did not generate | Charcoal card, pastel rim, dark chip | "Notes did not generate" |
| Transcript only | Charcoal `#333333` card, 1.5px pastel rim, dark chip | "Transcript only" |
| Selected | White 2px ring outside a 3px charcoal gap | — |
| Recording (popover) | Lilac (unfiled) or folder-pastel panel with timer and level; white chip with a red dot | "Recording" |
| Light variant | Ground `#F4F4F2`, white outline cards, outlines darkened within their hue | Same words |

## Search (C and D) — brought into scope by the user

The library spec still excludes search and needs updating.

| State | Shows | Drawn |
|---|---|---|
| Resting | C: field "Search lectures and notes ⌘F" at the top of the lecture column. D: search square in the header with a "Search ⌘F" tooltip | Search: entry board ×2 |
| Typing | Live grouped results: Folders, Lecture titles, In notes (section), In transcripts (timestamp); count line | Search: typing ×2 |
| Match highlight | C: bold underline in the folder's line colour. D: semibold near-black underline on the card's pastel | same |
| Opened result | Note scrolled to the passage, which sits in a highlight panel; find bar with "1 of N", previous, next, Done; a transcript match opens the Transcript view at its timestamp | Search: result opened ×2 |
| Still being written up | Transcript matches show, with "Notes still being written up. They're searched once ready." | Search: typing ×2 |
| Still on this Mac | Matched by title only, with that said in the row | Search: entry board ×2 |
| No results | "Nothing matches “…”." plus what was searched and Clear search | Search: entry board ×2 |
| Offline | Banner "Can't reach Murmur", local matches only (titles, folders, summary lines), Try again | Search: entry board ×2 |
| Scoped to a folder | Results from the folder first, then "Search all lectures" | |
| Server search failed | Banner with the reason and Try again; local matches stay | |

## D · additions on 2026-11-20

- Idle popover gained a manual **Start recording** row (red dot, "Mac audio + mic") under the
  call-detection line, per the user's decision that the detector misses some calls.
- D has no amber: "Not connected" and "Speech model missing" use a hollow white ring in the badge
  and a neutral `#6B6B6B` rim, because lilac means "No folder" and must not mark Mac-level states.
- Recording red is `#FF6B5E` everywhere, with a 1.5pt `#1C1C1C` ring on white or pastel (the
  recording popover had used `#D93A3A`; fixed).
- Card dates use each pastel's own muted ink (cyan `#435C60`, lime `#66674B`, peach `#655742`,
  salmon `#5B463E`, teal `#3E514D`, lilac `#423645`), each about 4.6:1 on its card, replacing the
  single `#333333`.
- Every D Mac board now sets Google Sans Flex; about 190 text nodes had been `system-ui`.
- Privacy copy: "Audio never leaves this Mac" replaced with "Transcribed on this Mac" (banned
  phrase, decision of 2026-11-14).
