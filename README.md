# Murmur

**Free, local-first voice dictation for macOS.** Hold a key, talk, and your words appear in
whatever app you're using. No account, no API key, no subscription, no network.

Murmur is an open-source alternative to Wispr Flow and superwhisper. Speech is transcribed
on-device by [Parakeet TDT v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) running on
the Apple Neural Engine, so it's fast, private, and works on a plane.

Requires **macOS 14 or later** on **Apple Silicon** (M1 or newer). MIT licensed.

---

## What it does

- **Hold to talk.** Hold Right ⌘ anywhere in macOS, speak, release. The text is inserted at
  your cursor in the app you were already typing in.
- **Hands-free mode.** Double-tap the key to keep recording without holding. Tap again — or
  press Escape — to stop.
- **Everything on-device.** After a one-time ~600 MB model download, Murmur makes zero network
  requests. Verify it yourself with `Scripts/check-network.sh`.
- **Stays out of the way.** A menu bar icon and a small recording HUD. No dock icon, no windows.
- **Refuses password fields.** Murmur detects secure text fields and will not type into them.

---

## Install

### From a release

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

### From source

```sh
git clone https://github.com/aariz-nanji/murmur.git
cd murmur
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

### Updates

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

**Feed hosting: a public releases-only repo.** The source repo (`Aariz-Nanji/Murmur-App`) stays
private, and private release assets return 404 to anyone not signed in. So the DMGs and the feed
live in a separate public repo, [`Aariz-Nanji/murmur-releases`](https://github.com/Aariz-Nanji/murmur-releases),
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

## Permissions

Murmur needs three separate macOS permissions. They are granted independently, and each one
fails in its own way. The onboarding window walks through all three with a button that opens
the exact settings pane for each — you shouldn't have to go hunting.

| Permission | Why Murmur needs it | Where it lives |
|---|---|---|
| **Microphone** | To hear you | Privacy & Security → Microphone |
| **Accessibility** | To type text into other apps, and to detect password fields | Privacy & Security → Accessibility |
| **Input Monitoring** | To notice your hotkey when Murmur isn't the front app | Privacy & Security → Input Monitoring |

### Why you may have to relaunch

macOS checks Accessibility and Input Monitoring at the moment a process creates its keyboard
event tap. Granting them to an already-running app doesn't retroactively bless it. Murmur tries
to rebuild the tap in place first, and offers a **Relaunch Murmur** button when that isn't
enough.

### Resetting permissions

If Murmur ends up in a confused state — usually after rebuilding from source, which changes the
code signature and makes macOS treat it as a different app:

```sh
tccutil reset Accessibility com.aariznanji.murmur
tccutil reset Microphone com.aariznanji.murmur
tccutil reset ListenEvent com.aariznanji.murmur     # Input Monitoring
```

or just `make reset-permissions`. Then relaunch and walk through onboarding again.

---

## Troubleshooting

### The hotkey does nothing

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

### It worked, then it stopped

macOS disables event taps when a callback takes too long, and after some sleep/wake and screen
lock transitions. Murmur listens for those events and re-enables itself, plus polls every 50 ms
as a backstop. If it ever does get stuck, Settings → Dictation shows a live "Event tap:
Listening / Not listening" indicator, and quitting and relaunching always fixes it. Please file
an issue with your log if you hit this — it shouldn't happen.

### Pasting comes out empty

Some apps (Slack and VS Code especially) are slow to read the clipboard after receiving ⌘V.
Raise **Settings → Advanced → Clipboard restore delay** from 150 ms to 250–300 ms.

### Nothing is transcribed / "Didn't catch that"

Check that the right microphone is selected in System Settings → Sound → Input. Then run
**Settings → Advanced → Run Diagnostics**, which reports the input device Murmur is actually
using, along with every other piece of state worth knowing.

### Filing an issue

Run **Settings → Advanced → Run Diagnostics**, click Copy, and paste that into the issue. Attach
the log file too — **Open Log** in the menu bar reveals it. Logs are plain text, kept for 7
days, and contain no transcribed text.

---

## Privacy: what exists, where, and for how long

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

## How it works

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

Full architecture is in `MURMUR_PRD.md`.

---

## Building without Xcode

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

## Decisions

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

**WhisperKit is not compiled in.** The PRD names it as a swappable alternative behind the
`Transcriber` protocol, and notes it should be optional if it adds meaningful build weight. It
does. The protocol seam is in place and `TranscriptionEngine.whisperKit` exists; adding it is a
package dependency and one new file implementing `Transcriber`.

**FluidAudio 0.15.x, not 0.12.4.** The PRD's version predates several ASR API changes. 0.15.5
was current at build time and is what the code targets. Pinned `.upToNextMinor` because this is
a pre-1.0 package whose API does move.

**Secure-field detection uses the Accessibility API only.** `IsSecureEventInputEnabled()` would
be a useful second signal, but it's a legacy Carbon symbol with no header in the current SDK, so
calling it would mean a dlsym shim. The AX subrole check (`AXSecureTextField`) plus a role
description check covers the cases that matter.

---

## Status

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

### Known issues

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

## License

MIT. See [LICENSE](LICENSE).

Murmur was written with reference to the approach taken by
[VoiceInk](https://github.com/Beingpax/VoiceInk), which is GPL-3.0. No code was copied.
