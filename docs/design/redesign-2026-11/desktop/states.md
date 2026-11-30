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

## D · gap fill on 2026-11-30

An audit of the shipped Mac UI (`origin/main` 9e6c8cc) against the D boards found that only
onboarding ships in D, and that many states in this file had no D board. A new section on the
"Desktop — macOS" page, from y 4400 down, adds 25 boards. Each board's notes say which strings are
shipped (`*Text` types) and which are new.

| # | Board | States drawn |
|---|---|---|
| 00 | Audit: surface × state | Gap matrix: has a D board / docs only / missing |
| 01 | Popover: model downloading, offline, you must act, mic unavailable | "Getting the speech model" with a byte count; "Offline" (hollow ring, `#6B6B6B` rim); "Writing up 2" with one class needing "Get the speech model" (J5); recording with the mic gone |
| 02 | Popover: update available, Check for Updates…, overflow menu | Update row ("Murmur 1.4 is available", Update…); gear menu with Settings…, Check for Updates…, Permissions…, Export All to Google Drive…, Open Log, Quit |
| 03 | Meeting offer | Timing out ("Closes in 4 s"), no Screen Recording with **Take me there**, not enough room, start failed, not connected after Stop |
| 04 | Recording HUD | Dictation: holding, hands-free ("tap to stop", 40pt Stop), Transcribing…, Didn't catch that, no microphone. Class: recording, paused (no call audio), Mac audio only, disk nearly full |
| 05 | Card states | Notes ready, Making notes…, Transcribing here…, Waiting to upload, New version coming, New version failed, Notes did not generate, Transcript only, Selected, unknown status verbatim |
| 06 | Library: first run | "No lectures yet.", no folders ("Make folders on your phone") |
| 07 | Library: empty folder | "No lectures in Linear Algebra yet." |
| 08 | Library: loading | Skeleton masonry, no headline |
| 09 | Library: offline | Home grid with "You're offline." banner and Try again |
| 10 | Library: can't reach Murmur | Folder list failed (sidebar) and list failed (pane), Retry |
| 11 | Library: Mac not connected | `LibraryModel.notConnected` as a pane, Connect this Mac… |
| 12 | Note: new version coming | "A new version is coming." banner with stages, "Already regenerating" |
| 13 | Note: marks + Export to Drive | Marks section (3 marks, jump to transcript); Export toolbar button and single-lecture popover ("In Drive: Calculus", Include transcripts) |
| 14 | Note: not synced yet | Syncing from iPhone, stage strip at Uploaded, Transcript disabled with its help text |
| 15 | Note: couldn't open | Pane-level fetch failure with Retry; the column keeps its cards |
| 16 | Settings: General | Launch at login, sound, **Show Murmur in the Dock**, App icon picker (eight colourways), Updates (Automatically check for updates, version, Check for Updates…) |
| 17 | Settings: Permissions | Allowed / Not allowed / Needs restart rows, **Take me there**, **Quit & Reopen Murmur** |
| 18 | Settings: This Mac (not connected) | Name, setup key, Connect this Mac, failed key |
| 19 | Settings: This Mac (connected) | Status, name, what's waiting, Where it goes, Disconnect |
| 20 | Settings: Drive (connected) | Account, default folder, Folders in Drive mapping table, export in progress, privacy footnote |
| 21 | Settings › Drive: other states | "Google Drive export isn't set up on this server yet.", not connected, can't reach Drive |
| 22 | Settings: Dictation, Speech model, Advanced | Hotkey, modes, limits; model downloading and failed; text insertion and diagnostics |
| 23 | Drive export sheets | Export all, progress (37 of 214, named stages), finished, finished with failures, sidebar footer |
| 24 | Search | Scoped to a folder with "Search all lectures"; server search failed with local matches |

### Assumptions (Claude, unconfirmed)

- The popover's gear opens a small native menu holding the shipped menu's extra items, including
  Check for Updates…; the update row appears only after Sparkle's scheduled check finds a version.
- Sparkle's own windows cover release notes, download and install; Murmur draws only the row, the
  menu item and the Settings section.
- A class recording can detect that the call went silent or the output changed, and says
  "Paused · no call audio" with a hollow red ring. No such state exists in code yet.
- Losing the microphone mid-class keeps recording Mac audio and says so.
- A disk-nearly-full warning fires before writes fail, reusing the offer's minutes arithmetic.
- The meeting offer's "Start failed" panel offers Try again.
- Marks show on the Mac as a section after the outline, each jumping to the transcript.
- The Drive "Finished" summary is a charcoal panel: pastels stay reserved for folders.
- The meeting controls move from General to the Recording pane; General gains a "Murmur on this
  Mac" group title.
- `notConnectedBody` says "Settings → This Mac" once the Account tab is renamed.
- App icon tiles are stand-ins drawn from the colourway names, not the Logo concepts artwork.
