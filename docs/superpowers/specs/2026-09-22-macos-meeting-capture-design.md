# Murmur for macOS — meeting capture and library

Sub-project 9. Written 2026-09-22.

## What this is

The Mac gets two things it does not have: the ability to record an online class, and the
ability to read the notes afterwards.

There is already a Mac app — roughly 3,900 lines under `Sources/MurmurCore`, building cleanly
and dormant since sub-project 2. It is a **dictation tool**: hold a hotkey, speak, and the text
is injected into whatever app has focus. It has a menu bar, a floating HUD, global hotkeys, a
permissions manager, onboarding and settings. **This work adds to that app. It does not replace
it.** Dictation stays first-class; the user uses it.

## The job

**Online classes delivered through Teams or Zoom.** The audio arrives through the Mac's
speakers, so the microphone alone would produce a tinny room recording of the speakers — and
nothing at all when headphones are on. It needs system-audio capture.

Non-goals, decided rather than deferred:

- **Nothing ever starts recording on its own.** See *Noticing a meeting* below: the app may
  notice and offer, but only a tap begins a recording.
- **No separate Mac note format.** Subject templates are server-side, so the Mac inherits them.
- **No Catalyst port of the iPhone app.** It cannot capture system audio, it would abandon the
  dictation app, and it would look like a phone in a window.

## Architecture

**Share the design system and the models. Write the views natively.**

The rejected alternative was sharing SwiftUI views between platforms. Its seams — navigation,
sheets, context menus, lists — differ enough that the result is `#if os(iOS)` scattered through
views that then serve neither platform well. A lecture library also wants a genuinely different
shape on a 27-inch screen than on a phone: a sidebar rather than a chip row, three columns
rather than two.

**Promoted into MurmurKit**, most of which is already platform-neutral:

| Moving | Why it can move |
|---|---|
| `MurmurPalette`, `MurmurTypography`, `MurmurTheme` | Currently in the iOS app target. Pure values. |
| `FrostedBackdrop` | Needs review — may be genuinely iOS-flavoured. |
| `FolderTint`, `LibraryContents`, `CaptureCardText` | Already pure; already in MurmurKit. |
| `CaptureUpdate`, `FolderUpdate`, `MurmurAPIClient`, `SyncQueue` | Already neutral. |

The token-first rule enforced across the iPhone rewrite is what makes this cheap: **every colour
already resolves through `MurmurPalette`**, so the Mac inherits the whole visual language by
importing it, and a future theme feature applies to both platforms at once.

**The cost, stated plainly:** views are written twice. Changing how a card looks means changing
it in two places. That is the tax for each platform looking native, and it is accepted.

## Capture

`ScreenCaptureKit` for system audio (macOS 14 floor is already set in `Package.swift`), plus
`AVAudioEngine` for the microphone, mixed to one track.

**Both sources, mixed, defaulted on.** In an online class the user's own voice is *not* in the
system audio — the microphone goes out to Teams, and ScreenCaptureKit captures what comes out of
the Mac. System audio alone yields the answer to a question nobody asked, and the notes model
cannot recover what was never recorded. Room noise is a smaller cost than half a conversation.
It is a setting, because a lecture the user never speaks in is cleaner without the microphone.

Two permissions: **Screen Recording** (system audio) and **Microphone**. `PermissionsManager`
already exists and already handles the relaunch dance; extend it rather than writing a second one.

Output must match what the transcription pipeline expects: **16 kHz mono Float32**, the same as
`AudioFormat` on iOS. ScreenCaptureKit delivers `CMSampleBuffer`s at the device's rate, so the
conversion happens in capture, not in the pipeline.

## Noticing a meeting

The app notices a call has started and **offers** to record. It never starts by itself.

That distinction is the whole design. Auto-starting is unacceptable in both directions: a
recording that begins during something private is a serious failure, and one that silently does
not begin costs a lecture. A prompt makes being wrong cheap — a false positive is a dismissal.

**The signal is the microphone, confirmed by a meeting app.** CoreAudio's
`kAudioDevicePropertyDeviceIsRunningSomewhere` reports when another process holds the input
device. That is the strongest available evidence that a call is happening *right now*, and it is
app-agnostic — Zoom, Teams, Meet in a browser, anything. Confirming that a known meeting
application is running removes the obvious false positives (Voice Memos, a dictation tool, this
app's own dictation path).

Rejected alternatives:

- **Meeting app running, alone.** Teams is always running. Useless.
- **Calendar events.** What Granola leans on. Accurate for people who keep a calendar, useless
  otherwise, and it costs a Calendar permission this design otherwise does not need.
- **Audio playing from a meeting app.** Misses a class joined muted before anyone has spoken.

### What the prompt must do

- **Never steal focus.** The user is in a class. A modal that grabs the keyboard mid-lecture is
  worse than not having the feature. It reuses the existing floating HUD, which already knows
  how to be unobtrusive.
- **Time out.** Roughly 30 seconds, then it disappears. An unanswered prompt is an answer.
- **Distinguish "Not now" from "Never for this app".** Dismissing the same prompt every week for
  a recurring private call turns a feature into an irritation.
- **Never imply recording has started.** Nothing is captured until the user says so, and the
  wording must not suggest otherwise.

It will occasionally fire during a personal call. That is acceptable precisely because nothing
happens until a deliberate tap.

Belongs in **Phase 1**: it is the difference between a feature the user remembers to use and one
they forget until after the class.

### Durability, designed in rather than fixed later

**A recording must be durably recorded before anything that can fail.** On 2026-09-22 the iPhone
app lost four lectures — 18, 92, 45 and 26 minutes — because `finish()` ran model preparation,
decode and transcription *before* the first durable write. Every failure left audio in a folder
no screen read: not in the outbox, not on the server, invisible rather than deleted. The cause
was a missing speech model and a 461 MB download with no UI at all.

The Mac shares that pipeline and would reproduce the bug faithfully. So:

- The outbox entry is written **at Stop**, before transcription, carrying `needsTranscription`.
- The file format must survive a crash mid-recording. On iOS this meant LPCM in CAF, because an
  unfinished `.m4a` has no `moov` atom and decodes to nothing. The same applies here.
- Model state is **visible** — a missing model is the single likeliest failure and must never be
  silent.
- Orphaned audio is adopted, with the same exclusions the iPhone uses.

## Phases

Each phase is shippable on its own.

**Phase 1 — capture, and noticing.** System audio plus microphone, mixed, written durably,
synced to the same server. The meeting prompt ships here too: it is the difference between a
feature remembered and one discovered after the class. Uses the existing menu bar and HUD. No
library. This is the phase that delivers the value: record an online class on the Mac, read the
notes on the phone.

**Phase 2 — the library window.** Folder sidebar, lecture list, note detail pane. Reading only.

**Phase 3 — editing.** Folders, rename, delete, move, regenerate.

## Success criteria

1. A Teams class recorded on the Mac appears on the phone with a transcript and notes.
2. The user's own spoken question appears in the transcript.
3. Killing the app mid-recording costs seconds, not the recording — verified by actually killing it.
4. A missing speech model produces a visible, retryable state, never a silent loss.
5. Dictation continues to work exactly as it does now — including that its own use of the
   microphone never triggers the meeting prompt.
6. The Mac library is recognisably the same product as the phone, without sharing a view.
7. Joining a Teams call raises the prompt without stealing focus, and dismissing it records
   nothing at all.

## Open questions

- Is `FrostedBackdrop` portable, or does the Mac want a quieter treatment behind a window?
- Does the HUD need a different shape for a 90-minute class than for a 5-second dictation?
- Where does the Mac put audio, and does an 8× LPCM file change the disk-guard arithmetic?
- Which applications count as "a meeting app", and is that list user-editable or fixed?
