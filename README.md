# Murmur

Murmur is an AI notetaker for students. You press record on your iPhone at the start of a lecture,
put the phone in your pocket, and press stop at the end. The phone turns the recording into a
transcript by itself, with no upload and no internet connection needed, and a small backend then
writes structured notes from that transcript. If you file the lecture under a subject, the notes
follow that subject: a maths lecture gets results, worked examples and likely exam questions, and
a history lecture gets a timeline, causes and effects, and the people involved.

It's built for the student who sits through hours of lectures a week and would rather listen than
type. Tap **Mark** when the lecturer says "this will be on the exam" and that moment is pinned in
the notes with the quote around it. Lectures go into folders, one per course, and can be searched
and exported to Google Drive for revision in tools like NotebookLM.

<p align="center">
  <img src="docs/screenshots/library.png" width="250" alt="The lecture library: recent lectures as colour-coded cards, one still having its notes written">
  &nbsp;
  <img src="docs/screenshots/recording.png" width="250" alt="Recording a lecture: a running timer, a waveform, and two marks added so far">
  &nbsp;
  <img src="docs/screenshots/lecture-notes.png" width="250" alt="A lecture's notes: a summary, and the two moments the student marked, quoted from the transcript">
</p>

<p align="center"><sub>Library, recording, and a lecture's notes. The screenshots use the app's built-in demo data.</sub></p>

---

## What the iPhone app does

- **Records a whole lecture, screen off.** Recording keeps going with the phone locked. You can
  start and stop it with the Action Button or a Control Center control, and add marks from the
  Live Activity. The audio is saved to the phone as it records, so a crash doesn't cost you the
  lecture.
- **Transcribes on the phone.** Speech recognition runs on the device with
  [Parakeet TDT v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (via FluidAudio) on the
  Neural Engine, with Whisper (`base.en`, via WhisperKit) as a second engine. On iOS 26 the
  transcription can carry on after you stop and lock the phone.
- **Syncs the transcript, not the audio.** Only the text goes to the backend. Captures queue up
  locally and sync when there's a connection, so recording in a basement lecture hall with no
  signal is fine.
- **Writes notes per subject.** The backend turns each transcript into a summary, an outline,
  action items and, for a subject folder, a subject-specific template (maths, science, history,
  English, economics or computer science). If note generation fails, the transcript stays and you
  can regenerate the notes later. A regeneration adds a new version rather than overwriting the
  old one.
- **Marks.** Bookmark a moment while recording, optionally labelled (for example "exam"). The notes
  show each mark with the words spoken around it.
- **Folders, search and Drive export.** File lectures by course, search titles and summaries, and
  export notes to Google Drive.

## How the pieces fit

| Part | Where | What it is |
|---|---|---|
| iPhone app | `ios/MurmurNotes` | SwiftUI app (iOS 17+, iPhone). Recording, on-device transcription, library, notes. |
| Widgets | `ios/MurmurWidgets` | The recording Live Activity and the Control Center / Action Button control. |
| Shared Swift code | `Sources/MurmurKit` | Transcription engines, capture models, the offline outbox and sync, shared by the iPhone and Mac apps. |
| Backend | `backend/` | Next.js API on Vercel with Postgres (Drizzle). Stores transcripts, generates notes with an LLM, runs the Drive export. See [backend/README.md](backend/README.md). |
| Mac app | `Sources/Murmur`, `Sources/MurmurCore` | The companion app: dictation, plus recording online classes. See [below](#macos-companion-app-dictation-and-class-capture). |

## Building the iPhone app

You need Xcode 26 and an Apple Silicon Mac.

```sh
git clone https://github.com/Aariz-Nanji/Murmur-App.git
cd Murmur-App
open ios/MurmurNotes.xcodeproj      # scheme: MurmurNotes
```

From the command line, name a simulator explicitly. A generic "any simulator" destination fails
because one native dependency ships for arm64 only.

```sh
xcodebuild -project ios/MurmurNotes.xcodeproj -scheme MurmurNotesTests \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test   # iPhone app tests
swift test                                                         # MurmurKit and Mac tests
```

Debug builds include a design gallery that shows the real screens with sample data and no server:
launch with `-MurmurGallery` for the list, or `-MurmurGallery library` (or `recording`,
`detailNotes`, and so on) for a single screen. That's how the screenshots above were taken.

The backend has its own setup and test instructions in [backend/README.md](backend/README.md).

---

# macOS companion app: dictation and class capture

The Mac app came first, and it's still the one you'd use every day at a desk. It lives in the menu
bar and does two things. **Dictation:** hold a key, talk, and your words appear in whatever app
you're using, with no account, no API key and no network. **Class capture:** when an online class
starts in Teams or Zoom, it offers to record it, captures the call audio plus your microphone, and
sends the transcript into the same library as your iPhone lectures.

Dictation is a free, open-source alternative to Wispr Flow and superwhisper. Speech is transcribed
on-device by Parakeet TDT v3 on the Apple Neural Engine, so it's fast and works on a plane.

Requires **macOS 14 or later** on **Apple Silicon** (M1 or newer).


### What dictation does

- **Hold to talk.** Hold Right ⌘ anywhere in macOS, speak, release. The text is inserted at
  your cursor in the app you were already typing in.
- **Hands-free mode.** Double-tap the key to keep recording without holding. Tap again — or
  press Escape — to stop.
- **Everything on-device.** After a one-time ~600 MB model download, Murmur makes zero network
  requests. Verify it yourself with `Scripts/check-network.sh`.
- **Stays out of the way.** A menu bar icon and a small recording HUD. No dock icon, no windows.
- **Refuses password fields.** Murmur detects secure text fields and will not type into them.

---

### Install

#### From a release

1. Download `Murmur.zip`, unzip it, and drag `Murmur.app` to `/Applications`.
2. **Right-click the app → Open**, then click Open in the dialog.

   This step matters. Murmur is *ad-hoc signed* — signed with a self-generated identity rather
   than a paid Apple Developer certificate — so Gatekeeper shows "Apple could not verify
   Murmur is free of malware" on a normal double-click. Right-click → Open is macOS's built-in
   way to say "I trust this anyway", and it only has to be done once.

   If you'd rather not click through the dialog:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Murmur.app
   ```

3. Murmur appears in the menu bar and walks you through setup.

#### From source

```sh
git clone https://github.com/Aariz-Nanji/Murmur-App.git
cd Murmur-App
make run
```

That's the whole thing — `make run` resolves dependencies, builds, assembles a signed
`Murmur.app` in `build/`, and launches it. No Xcode required (see
[Building without Xcode](#building-without-xcode)).

| Command | What it does |
|---|---|
| `make run` | Build the app bundle and launch it |
| `make build` | Compile only |
| `make test` | Run the unit tests |
| `make bundle` | Build and ad-hoc sign `build/Murmur.app` |
| `make install` | Copy the app to `/Applications` |
| `make zip` | Package `build/Murmur.zip` for distribution |
| `make logs` | Stream Murmur's live logs |
| `make reset-permissions` | Revoke all TCC grants, to re-test onboarding |
| `make clean` | Remove build products |

#### Updates

Release builds update themselves with [Sparkle 2](https://sparkle-project.org). Murmur checks
once a day (Settings › General › Updates turns this off), and **Check for Updates…** is in the
menu-bar menu and the app menu. 0.1.0 shipped without the updater, so anyone on 0.1.0 installs
the first updater build (0.1.1 or later) by hand once; from then on updates arrive by themselves.

An update keeps the same bundle identifier and the same Developer ID team, so the designated
requirement is unchanged. macOS ties Microphone, Accessibility and Input Monitoring to that
requirement, so permissions carry over. Settings (UserDefaults) and `~/Library/Application
Support/Murmur` are not touched.

**What Sparkle trusts.** Each build carries an EdDSA public key (`SUPublicEDKey`). Sparkle
installs an update when its EdDSA signature verifies against that key **or** the new app's
Apple code signature meets the old app's designated requirement. Either one is enough, which is
how Sparkle lets you rotate one of them at a time. It also means the EdDSA private key is as
sensitive as the Developer ID certificate: keep it in the keychain and back it up offline.

**Feed hosting: a public releases-only repo.** The source repo (`Aariz-Nanji/Murmur-App`) was
private when this was set up, and private release assets return 404 to anyone not signed in. So
the DMGs and the feed live in a separate public repo, [`Aariz-Nanji/murmur-releases`](https://github.com/Aariz-Nanji/murmur-releases),
which holds no source code. The defaults point there:

- Feed (`SUFeedURL`, written by `Scripts/bundle.sh`):
  `https://github.com/Aariz-Nanji/murmur-releases/releases/latest/download/appcast.xml`.
- DMG (the appcast's enclosure, written by `Scripts/make-appcast.sh`):
  `https://github.com/Aariz-Nanji/murmur-releases/releases/download/v<version>/<dmg>`.
- Release notes: `https://github.com/Aariz-Nanji/murmur-releases/releases/tag/v<version>`.

`MURMUR_RELEASES_REPO` changes the repo for all three; `MURMUR_APPCAST_URL`,
`MURMUR_DOWNLOAD_URL` and `MURMUR_RELEASE_NOTES_URL` override each one. `releases/latest` is
whichever release GitHub marks latest, so every release in `murmur-releases` must carry
`appcast.xml`. Changing the feed later needs an update served from the *old* feed that carries
the new URL, so keep this URL.

**Keys (once, on the release Mac).** The production key is yours. Nothing in this repo creates
it. Sparkle's tools come with the package (`.build/artifacts/sparkle/Sparkle/bin` after
`swift package resolve`); a copy that outlives any checkout is kept in `~/Developer/SparkleTools`.
The release scripts look in `MURMUR_SPARKLE_BIN`, then `.build/artifacts`, then
`~/Developer/SparkleTools` (`Scripts/sparkle-bin.sh`).

```sh
BIN=~/Developer/SparkleTools
$BIN/generate_keys --account murmur           # stores the private key in the login keychain
$BIN/generate_keys --account murmur -p        # prints the public key again at any time
$BIN/generate_keys --account murmur -x ~/murmur-sparkle-private.key   # offline backup; keep it safe
```

Put the public key in `Resources/SparklePublicKey.txt` and commit it. It is public. Or pass it
as `MURMUR_SPARKLE_PUBLIC_KEY`. `make release` refuses to build without one, because a release
with no key can never be updated.

**Each release.**

```sh
MURMUR_VERSION=0.1.2 MURMUR_BUILD=3 \
MURMUR_SIGN_IDENTITY="Developer ID Application: Ameer Ali (8G3H3PA9XJ)" make release
```

`MURMUR_BUILD` must be higher than the previous release's, because it is what Sparkle compares.
The script notarizes and staples the DMG, then signs the final DMG with the keychain key
(`MURMUR_SPARKLE_KEY_FILE` uses a key file instead) and writes `build/release/appcast.xml`. The
appcast has `sparkle:version` (the build), `sparkle:shortVersionString`,
`sparkle:minimumSystemVersion`, the release-notes link, and the enclosure URL, length and
`sparkle:edSignature`. Create the release `v<version>` in `Aariz-Nanji/murmur-releases` and attach both files. The
appcast's enclosure URL must match the DMG's asset URL exactly. Don't edit the DMG after
signing, because the signature covers its exact bytes.

---

### Permissions

Murmur needs three separate macOS permissions. They are granted independently, and each one
fails in its own way. The onboarding window walks through all three with a button that opens
the exact settings pane for each — you shouldn't have to go hunting.

| Permission | Why Murmur needs it | Where it lives |
|---|---|---|
| **Microphone** | To hear you | Privacy & Security → Microphone |
| **Accessibility** | To type text into other apps, and to detect password fields | Privacy & Security → Accessibility |
| **Input Monitoring** | To notice your hotkey when Murmur isn't the front app | Privacy & Security → Input Monitoring |

#### Why you may have to relaunch

macOS checks Accessibility and Input Monitoring at the moment a process creates its keyboard
event tap. Granting them to an already-running app doesn't retroactively bless it. Murmur tries
to rebuild the tap in place first, and offers a **Relaunch Murmur** button when that isn't
enough.

#### Resetting permissions

If Murmur ends up in a confused state — usually after rebuilding from source, which changes the
code signature and makes macOS treat it as a different app:

```sh
tccutil reset Accessibility com.aariznanji.murmur
tccutil reset Microphone com.aariznanji.murmur
tccutil reset ListenEvent com.aariznanji.murmur     # Input Monitoring
```

or just `make reset-permissions`. Then relaunch and walk through onboarding again.

---

### Troubleshooting

#### The hotkey does nothing

Open **Permissions & Setup** from the menu bar and go to the last step. It shows, live, whether
Murmur is receiving key presses and releases. That single screen distinguishes the two
completely different problems below.

**If no key press is received at all:** something else has claimed the key, or Input Monitoring
isn't granted.

- **Raycast** can bind bare modifiers and double-taps. Check Raycast → Settings → Extensions and
  Hotkeys for anything bound to Right ⌘.
- **Alfred** and **Karabiner-Elements** do the same thing.
- Easiest fix: switch Murmur to **Right ⌥** in Settings → Dictation. Two clicks.

**If presses are received but nothing is inserted:** that's Accessibility, not the hotkey. Check
the Accessibility step in onboarding.

#### It worked, then it stopped

macOS disables event taps when a callback takes too long, and after some sleep/wake and screen
lock transitions. Murmur listens for those events and re-enables itself, plus polls every 50 ms
as a backstop. If it ever does get stuck, Settings → Dictation shows a live "Event tap:
Listening / Not listening" indicator, and quitting and relaunching always fixes it. Please file
an issue with your log if you hit this — it shouldn't happen.

#### Pasting comes out empty

Some apps (Slack and VS Code especially) are slow to read the clipboard after receiving ⌘V.
Raise **Settings → Advanced → Clipboard restore delay** from 150 ms to 250–300 ms.

#### Nothing is transcribed / "Didn't catch that"

Check that the right microphone is selected in System Settings → Sound → Input. Then run
**Settings → Advanced → Run Diagnostics**, which reports the input device Murmur is actually
using, along with every other piece of state worth knowing.

#### Filing an issue

Run **Settings → Advanced → Run Diagnostics**, click Copy, and paste that into the issue. Attach
the log file too — **Open Log** in the menu bar reveals it. Logs are plain text, kept for 7
days, and contain no transcribed text.

---

### Privacy: what exists, where, and for how long

Murmur is built so this section can be short.

- **Your speech** is held in memory as raw audio samples only while you're recording, and is
  discarded as soon as it has been transcribed. It is never written to disk. (The one exception
  is the debug "Save Last Recording to Downloads" menu item, which writes a WAV where you can
  see it.)
- **Transcribed text** goes to your clipboard for a fraction of a second during insertion, and
  your previous clipboard contents are restored immediately afterwards. Murmur keeps the most
  recent transcript in memory for the menu bar; nothing is written to disk. There is no history
  feature in this version.
- **Logs** live in `~/Library/Application Support/Murmur/Logs`, are kept for 7 days, and record
  timings and state changes — not what you said.
- **The speech model** lives in `~/Library/Application Support/Murmur/Models` (~600 MB).
- **Network:** exactly one network operation exists in this app — downloading the model on first
  run. After that, nothing. Verify with `Scripts/check-network.sh 60` while you dictate, or
  point Little Snitch at it.

---

### How it works

```
Right ⌘ held
     │
     ▼
CGEventTap ──► HotkeyStateMachine ──► DictationEngine ──► RecordingHUD
(sees the key                        (@MainActor state       (non-activating
 system-wide)                         machine)                NSPanel)
                                          │
                        ┌─────────────────┼─────────────────┐
                        ▼                 ▼                 ▼
                  AudioRecorder     ParakeetTranscriber   ClipboardInjector
                  AVAudioEngine      CoreML on the ANE     save clipboard,
                  → 16 kHz mono      → punctuated text     paste, restore
```

A few details that turned out to matter:

- **The HUD must never take focus.** If it did, your caret would leave the text field and the
  synthetic ⌘V would land in Murmur's own window. It's a `.nonactivatingPanel` that returns
  `false` from `canBecomeKey`, shown with `orderFrontRegardless()`.
- **Audio is buffered from the first key-down**, before Murmur knows whether you're tapping,
  holding, or double-tapping. That's what stops your first syllable being clipped while the
  gesture is still ambiguous.
- **The model is loaded once at launch and warmed with a dummy inference.** CoreML defers a lot
  of work to the first prediction; without the warm-up, your first dictation would take seconds
  and every one after it would be fast.
- **The clipboard is saved with every representation of every item**, not just the string, so
  copying an image and then dictating doesn't destroy your clipboard. The restore is skipped if
  you copied something new during the paste window.

---

### Building without Xcode

Murmur builds with SwiftPM and the Command Line Tools alone — no Xcode, no project file. The
`.app` bundle is assembled and ad-hoc signed by `Scripts/bundle.sh`, and the icon (Icon 4, "Four
Stages") is generated from code by `Scripts/make-icon.sh`, so the Mac side has no binary icon
assets and nothing to compile with `actool`. The same generator writes the iPhone app's icon sets
(`Scripts/make-icon.sh ios`) and SVG masters (`docs/design/app-icon/`).

If you do have Xcode and prefer it, `swift build` works there too; open the folder as a Swift
package.

**Requirements:** macOS 14+, Apple Silicon, Command Line Tools 26.6 or newer
(`sudo softwareupdate -i "Command Line Tools for Xcode 26.6"`). Earlier 26.x releases shipped a
`PackageDescription` module that doesn't match its own dylib, which breaks SwiftPM entirely.

---

### Decisions

Deviations from the original PRD, and why.

**SwiftPM + a Makefile instead of XcodeGen.** The PRD specified XcodeGen generating an Xcode
project built with `xcodebuild`. That requires Xcode, which this project doesn't otherwise need —
the Command Line Tools ship the same compiler and the same SDK. Building with SwiftPM and
assembling the bundle in a script removes a dependency, makes `make run` work on a machine with
no Xcode at all, and keeps the build definition to one readable file. Nothing is lost:
`codesign` and the resulting bundle are identical either way.

**No KeyboardShortcuts dependency.** The PRD suggested Sindre Sorhus's KeyboardShortcuts for the
custom-combination recorder. That's one UI control, and it's about 20 lines with a local
`NSEvent` monitor (`ShortcutRecorder` in `SettingsView.swift`). Skipping it avoids a package
whose resource bundle would have to be copied into the app bundle by hand.

**Dictation uses Parakeet only.** The PRD names WhisperKit as a swappable alternative behind the
`Transcriber` protocol. WhisperKit is now a dependency of the shared `MurmurKit` package, where it
runs as the second engine for recorded lectures; dictation keeps Parakeet for speed.

**FluidAudio 0.15.x, not 0.12.4.** The PRD's version predates several ASR API changes. 0.15.5
was current at build time and is what the code targets. Pinned `.upToNextMinor` because this is
a pre-1.0 package whose API does move.

**Secure-field detection uses the Accessibility API only.** `IsSecureEventInputEnabled()` would
be a useful second signal, but it's a legacy Carbon symbol with no header in the current SDK, so
calling it would mean a dlsym shim. The AX subrole check (`AXSecureTextField`) plus a role
description check covers the cases that matter.

---

### Status

MVP milestones from the PRD. "Built" means the code exists and compiles clean under Swift 6
strict concurrency. "Verified" means the PRD's acceptance test was actually run on hardware —
not reasoned about.

| Milestone | Built | Verified |
|---|---|---|
| **M0** Scaffold — menu bar app, no dock icon, `make run` | ✅ | ✅ launches as a `UIElement` accessory process, no Dock tile, ad-hoc signed |
| **M1** Permissions — all three, with onboarding | ✅ | partial — microphone grant confirmed working; Accessibility and Input Monitoring not yet granted |
| **M2** Hotkey — state machine + unit tests, tap disable-recovery | ✅ | unit tests ✅ (20 cases, §7.1); the event tap needs Input Monitoring, so the live hotkey is untested |
| **M3** Audio — 16 kHz capture, level metering, WAV output | ✅ | ❌ needs the hotkey |
| **M4** Transcription — Parakeet, download, launch warm-up | ✅ | model downloads (471 MB), loads in 0.17 s from cache, warm-up inference 86 ms, stays resident. Transcription accuracy/latency untested — needs audio |
| **M5** Insertion — clipboard round-trip, secure-field refusal | ✅ | ❌ needs Accessibility |
| **M6** HUD & polish — all states, Settings, launch at login | ✅ | ❌ needs a dictation to run |
| **M7** Ship — ad-hoc signed bundle, this README | ✅ | bundle builds, signs and verifies; second-machine install untested |

#### Known issues

- **A button press in onboarding crashed once** (`EXC_BREAKPOINT` inside SwiftUI's own
  main-actor assertion, no Murmur frames on the stack). Not reproduced since; a headless probe
  replicating the app's SwiftUI structure does not crash. The most likely contributor is
  `AudioRecorder.prewarm()` being called synchronously from a button action — audio-device
  setup can block the main thread for a long time. Moving audio engine setup off the main actor
  is the fix if it recurs.
- **Rebuilding revokes permissions.** Each build produces a different ad-hoc signature, and
  macOS keys TCC grants to the signature. Expect to re-grant after `make install`. This is
  inherent to ad-hoc signing, not a bug.

Phase 2 (specced in the PRD, not built): AI cleanup pass, custom vocabulary, history,
app-aware formatting.

---

---

## License

MIT. See [LICENSE](LICENSE).

The Mac dictation app was written with reference to the approach taken by
[VoiceInk](https://github.com/Beingpax/VoiceInk), which is GPL-3.0. No code was copied.
