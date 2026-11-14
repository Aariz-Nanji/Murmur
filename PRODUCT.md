# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Users

**Primary: students.** The first user is a student who records in-person lectures on the iPhone and
online classes delivered through Teams or Zoom on the Mac, files them into subject folders, and
revises in NotebookLM. They also use Mac dictation daily.

**Secondary: professionals, later.** Work meetings are a real second use case. The `meeting` capture
type already exists alongside `lecture` and `dictation` (`backend/src/db/schema.ts`), and a meeting
gets its own note shape (owners, commitments) rather than a lecture's.

**v1 is single-user.** There is no signup, no session and no password reset; each device holds a
bearer key issued once at registration (`backend/README.md`,
`docs/superpowers/specs/2026-08-17-ai-notes-platform-design.md`). The data model leaves room for
real accounts later.

## Product Purpose

Never lose what was said in a room. Murmur records a lecture on the phone or an online class on the
Mac, transcribes it on the device, writes structured notes from the transcript, and keeps everything
filed and findable afterwards (platform spec, section 1).

Priority order is **AI notes first, dictation second**. Dictation is the original Mac app: hold a key,
speak, and the text is inserted in whatever app has focus. It stays first-class because the first
user relies on it.

What success means is written down per feature rather than for the product as a whole. The macOS
spec's criteria are typical: a Teams class recorded on the Mac appears on the phone with a transcript
and notes, the user's own spoken question is in the transcript, killing the app mid-recording costs
seconds rather than the recording, and a missing speech model is visible and retryable, never a
silent loss.

## Positioning

Two claims, held as equals.

**Private by construction.** Transcription runs on the device: Parakeet TDT v3 through FluidAudio on
the Neural Engine, with WhisperKit (Whisper `base.en`) as a second engine in the shared `MurmurKit`
package, so that where two differently trained engines disagree is where the transcript is likely
wrong (`Package.swift`, `Sources/MurmurKit/Transcription/WhisperKitTranscriber.swift`). Recording
works offline. Only the transcript syncs, never the audio. See *Capabilities and Constraints* for the
exact data flow today.

**Notes shaped to the subject.** A folder can carry one of six subjects: maths, science, history,
english, economics or computer science (`FOLDER_SUBJECTS` in `backend/src/db/schema.ts`). Lectures
filed there get a subject template in place of generic bullet points. Maths gets results, worked
examples, things to watch out for and exam questions; history gets a chronology, cause and effect,
interpretations and figures; and so on (`backend/README.md`, "Per-subject note templates";
`docs/superpowers/specs/2026-10-02-subject-notes-on-the-phone-design.md`). A subject shapes lectures
only, never meetings or memos. A folder without a subject gets the general template unchanged.

**Into NotebookLM, designed but not yet built.** The plan is one Google Doc per Murmur folder,
created by the server, added to NotebookLM by hand once, and rewritten in full from the database on
every push (`docs/superpowers/specs/2026-10-02-notes-to-google-docs-design.md`, plan
`docs/superpowers/plans/2026-10-02-notes-to-google-docs.md`). There is no Drive code in `backend/src`
yet.

No competitor is named for the notes product. For **dictation only**, the root README positions
Murmur as a free, open-source, local-first alternative to Wispr Flow and superwhisper. That still
holds for the dictation feature, which runs with no network and no account.

## Operating Context

- **In a lecture hall,** the student records on the iPhone, often with no wifi, and pockets the
  phone. They can add timestamped bookmarks while recording. Recording is batch (record, stop,
  transcribe), not live.
- **In an online class,** the Mac captures system audio through ScreenCaptureKit and mixes in the
  microphone by default, so the student's own questions are in the transcript. When a call starts,
  the Mac notices (microphone in use by another process, confirmed by a known meeting app) and
  offers to record through the existing floating HUD, without stealing focus. The offer times out,
  and it separates "Not now" from "Never for this app"
  (`docs/superpowers/specs/2026-09-22-macos-meeting-capture-design.md`).
- **Filing:** recordings go into user-made folders, which correspond to the student's subjects. The
  server never infers a folder's subject from its name; a person chooses it.
- **Revision** happens in NotebookLM, which has no public write API on a personal Google account. That
  is why the Google Doc projection is designed the way it is.
- **Daily dictation** on the Mac, into any app, from the menu bar.
- **Microphone permission strings make a privacy promise today.** `ios/MurmurNotes/Info.plist` says
  "Audio stays on the device." `Resources/Info.plist` (Mac) says speech "is transcribed on this Mac
  and the audio never leaves the device." Any change to where audio goes must update both strings.

## Capabilities and Constraints

### Targets

- **iPhone app.** Xcode target `MurmurNotes` (`ios/MurmurNotes.xcodeproj`). iPhone only
  (`TARGETED_DEVICE_FAMILY = 1`), portrait only. Deployment target is **iOS 17.0** in both
  configurations. Declares the `audio` background mode, so recording survives a locked screen.
- **Mac app.** A menu-bar app (`LSUIElement`) for macOS 14 or later on Apple Silicon. It holds
  dictation, the meeting offer, Settings and onboarding. A three-pane Library window (folders,
  lectures, note) is in progress (`docs/superpowers/specs/2026-10-17-mac-library-window-design.md`),
  and the app shows a Dock icon only while one of its windows is open. Ad-hoc signed, not signed with
  a paid Developer ID.
- **Android:** none.
- **Web front end:** planned in the platform spec (library, capture detail, search, settings) and
  **not built**. The backend (`backend/`, Next.js on Vercel, Postgres) has API routes only: `captures`,
  `devices`, `folders`, `health`, `jobs`.
- **One system, native views.** Each platform's views are written natively against a shared design
  system and shared models. Views are deliberately not shared across platforms; the cost, that a
  change to a card is made twice, is accepted (macOS spec, "Architecture"). Platform-neutral logic
  lives in `Sources/MurmurKit`, and Mac-only code in `Sources/MurmurCore`.

### Recording and transcripts

- **A recording is made durable at Stop, before transcription.** The outbox entry is written first,
  marked `needsTranscription`, and only then do the fallible steps run (model download, decode,
  inference) (`Sources/MurmurKit/Capture/CaptureFinisher.swift`). The rule exists because the iPhone
  once lost four lectures when transcription ran before the first durable write.
- **The transcript is sacred; notes are disposable.** Every failure path keeps the transcript. When
  note generation exhausts its retries, the capture becomes transcript-only with a visible
  regenerate action. Regeneration adds a new note version rather than overwriting one.
- **Sync** is a persistent local queue with backoff. Nothing in the capture flow assumes a network.
- **Prompt injection:** the transcript is treated as untrusted input, and instructions spoken inside
  it are never followed.

### Dictation

Needs no network and no account, and refuses to type into password fields
(`Sources/MurmurCore/Output/`).

### Data flow today (a current fact, open to change)

Audio stays on the device. Transcripts go to the Vercel backend, which sends them to an AI provider
to generate notes. The provider is configurable on the server: OpenAI by default for both the
automatic and the regenerate path according to `backend/README.md`, and Anthropic when either model
variable names a `claude-*` model. The platform spec designs an opt-in, per-capture audio backup to
Vercel Blob; it is not built. The `audio_blob_url` column exists, but nothing writes it. This is a
description of the current architecture, **not a commitment**.

### Terminology

- The product is **Murmur** on every surface.
- **MurmurNotes** is only the iPhone build target's name. Known gap: the iOS `Info.plist` sets
  `CFBundleName` to `$(PRODUCT_NAME)` and sets no display name, so the home-screen label currently
  derives from the target name.
- The UI says **lecture**. The code and API say **capture**, with types `lecture`, `meeting` and
  `dictation`.

### Open decisions

- **iOS 26 deployment target.** `docs/superpowers/specs/2026-10-02-transcribing-with-the-screen-off-design.md`
  proposes raising the app target to iOS 26 for `BGContinuedProcessingTask`, so that transcription
  can finish with the screen off. This has not been done; the target is still 17.0.
- **Privacy: commitment or architecture.** Undecided whether "audio stays on the device" becomes a
  product commitment, or whether audio goes server-side later (server-side transcription, or the
  opt-in audio backup).
- **The root README is stale.** It still markets Murmur as a zero-network dictation app with "no
  history" and "no windows", and says WhisperKit is not compiled in. The platform spec retired the
  zero-network rule for the platform (it still holds for dictation), and WhisperKit is now a
  dependency of `MurmurKit`. Recorded here, not edited.
- **The web front end** is unbuilt, and its scope beyond the platform spec's outline is undecided.
- **Retention:** transcripts and notes are currently kept indefinitely; whether they should ever
  expire is open (platform spec, section 9).

## Brand Commitments

1. **The Paper design file is the source of truth for visuals.** The file is cited as "Murmur Ui" in
   `Sources/MurmurCore/UI/MurmurPalette.swift` and the Mac library spec, and as `Murmur-UI` in
   `ios/MurmurNotes/Design/MurmurPalette.swift`. Both palette files take their values from it. Its
   look is not described here.
2. **Nothing ever starts recording by itself.** The app may notice a meeting and offer to record, but
   only a tap by the user starts one, and an offer must never imply that recording has begun.
3. **"Murmur" is the product name on every surface.** "MurmurNotes" is the iPhone build target only.
   The UI says "lecture", and the code says "capture".

## Evidence on Hand

- **Design specs**, `docs/superpowers/specs/`:
  - `2026-08-17-ai-notes-platform-design.md`: the platform, its locked decisions and build order
  - `2026-09-22-macos-meeting-capture-design.md`: Mac meeting capture, noticing a meeting, native views over a shared system
  - `2026-10-01-model-selection-design.md`: choosing the notes model from the app (not built)
  - `2026-10-02-notes-to-google-docs-design.md`: one Google Doc per folder for NotebookLM (not built)
  - `2026-10-02-subject-notes-on-the-phone-design.md`: subject-shaped notes reaching the phone
  - `2026-10-02-transcribing-with-the-screen-off-design.md`: background transcription and the iOS 26 question
  - `2026-10-17-mac-library-window-design.md`: the three-pane Mac Library window
- **Implementation plans**, `docs/superpowers/plans/`: backend skeleton, iPhone capture app, notes
  pipeline, macOS meeting capture phase 1, notes to Google Docs, subject notes on the phone, and the
  Mac library window.
- **Paper file** "Murmur Ui" (id `01M353GQHX19G6Z7J57G3YEZC1`, cited in the Mac library spec), the
  visual source of truth.
- **`backend/README.md`**: the API, environment, model routing and per-subject templates.
- **`LICENSE`**: MIT.
- **Absences that must not be invented:** there are no user testimonials, press, pricing, user
  research or distribution plan for the notes product. No customers or usage figures exist beyond
  the first user.

## Product Principles

1. **The transcript is sacred; notes are disposable.** A recording happens once. Every failure path
   keeps the transcript, and notes can always be regenerated.
2. **Durable before fallible.** A recording is written to disk and queued at Stop, before anything
   that can fail. A missing model or a failed download is a visible, retryable state, never a silent
   loss.
3. **The user starts every recording.** Noticing is allowed, and offering is allowed. Starting takes
   a tap.
4. **Shape to the subject, never beyond the transcript.** A subject template is a strong prior, so
   every section is filled only from what was said, and an empty section is a correct answer
   (`backend/README.md`, "Guarding against over-fitting").
5. **Native on each platform, one system underneath.** The models, the design system and the
   language are shared. The views are written per platform.

## Accessibility & Inclusion

**Committed standard:** WCAG 2.2 AA for contrast and target size, full Dynamic Type and VoiceOver
support on both platforms, and respect for Reduce Motion.

**Current state (fact):**

- iOS text follows Dynamic Type, with a per-style maximum size
  (`ios/MurmurNotes/Design/MurmurTypography.swift`). For example, the screen title is capped so that
  the content below it stays reachable at the largest accessibility sizes.
- Accessibility labels are used in iOS views (six files under `ios/MurmurNotes`). On the Mac they
  currently appear only in `Sources/MurmurCore/MurmurApp.swift`.
- The iPhone recording screen and library cards read `accessibilityReduceMotion`.
- Mac type is set at literal point sizes with no Dynamic Type scaling
  (`Sources/MurmurCore/UI/MurmurType.swift`).

**Open question:** whether the iOS size caps fully meet the Dynamic Type commitment, and how the
Mac's fixed sizes and sparse labels will be brought up to it.
