# AI Notes Platform — Design

**Date:** 2026-08-17
**Status:** Approved, ready for planning

A capture-and-notes product across iPhone, macOS and web. Record lectures and meetings, get
structured AI notes, search everything. Murmur's dictation becomes a secondary feature sharing
the same transcription engine.

---

## 1. What this is, and what changed

**The job:** never lose what was said in a room. Record a lecture on your phone or a meeting on
your Mac, get usable notes afterwards, find anything later.

This supersedes parts of `MURMUR_PRD.md`. Two of its decisions are explicitly reversed:

| PRD decision | Now | Why |
|---|---|---|
| Non-goal: meeting transcription | **Core feature** | It is the primary job |
| Non-goal: audio file import | Deferred, not forbidden | Same pipeline, cheap to add later |
| G3: zero network after model download | **Retired for the platform** | Notes need a hosted LLM |

G3 still holds for Murmur's dictation path on macOS: dictation continues to work with no network
and no account. It is the *platform* that requires connectivity, and only for note generation
and sync.

Priority order: AI note-taking first, dictation second.

---

## 2. Locked decisions

| Item | Value |
|---|---|
| Recording mode | Batch (record → stop → transcribe), with timestamped bookmarks |
| Lecture transcription | On-device (iPhone Neural Engine, FluidAudio Parakeet) |
| Note generation | Server-side, hosted LLM |
| Sync unit | **Transcript text, not audio** |
| Audio backup | Off by default; opt-in per capture |
| Backend | Next.js on Vercel |
| Database | Postgres |
| Blob storage | Vercel Blob (audio only, when opted in) |
| Auth (v1) | Per-device shared secret in Keychain |
| Audience (v1) | Single user |
| Apps | Swift — macOS 14+, iOS 17+ |

### Why on-device transcription, with the numbers

For a 90-minute lecture:

- Audio at ~32 kbps AAC: **~20 MB**. Transcript text: **~100 KB**.
- Hosted speech-to-text: ~$0.006–0.024/audio-minute → **$0.50–2 per lecture**, $10–40/month at
  five lectures a week.
- On-device: **free**, works with no signal, ~1–3 minutes of Neural Engine time.
- Note generation from a ~16k-token transcript: **a few cents**.

Transcription is the expensive half; summarisation is nearly free. Doing transcription on-device
and notes in the cloud keeps the backend cheap (no GPU), keeps uploads small, and works in a
lecture hall with no wifi. Prices move — re-verify at build time.

### Why batch rather than live

Live streaming transcription costs continuous inference with the screen on for the whole lecture:
large battery drain, real thermal throttling risk (which degrades the transcription you depend
on), and substantially more code — streaming models, partial results, chunk-boundary dedup,
interruption recovery.

Its main benefit — marking important moments — is obtained instead by **timestamped bookmarks**,
which are trivial. A live level meter and elapsed timer provide the reassurance that recording is
working. Streaming may be added later; batch remains the fallback either way.

---

## 3. Architecture

```
iPhone (Swift)          macOS — Murmur (Swift)      Web (Next.js)
record → transcribe     dictate → insert text       read, search, edit
on-device               later: meeting capture      manage dictionary
      │                        │                         │
      └────── transcript JSON ─┴─────────────────────────┘
                               │
                    Next.js API on Vercel
                    ├── Postgres  (captures, transcripts, notes, bookmarks)
                    ├── Blob      (audio — opt-in only)
                    └── LLM       (note generation)
```

Three principles the rest of the design follows from:

1. **The transcript is the unit of sync.** 100 KB instead of 20 MB: instant uploads, pennies of
   storage, works on bad connections. Audio never leaves the phone unless explicitly opted in.
2. **Note generation is a background job, not part of the upload.** The phone's work ends when
   the transcript is stored. LLM failures retry without endangering the capture.
3. **The transcript is sacred; notes are disposable.** A recording happens once and cannot be
   recreated. Notes can always be regenerated. Every failure path preserves the transcript.

### Data model

```
Capture       id, type (lecture|meeting|dictation), title, startedAt,
              durationSeconds, source (ios|macos), status, audioBlobURL?
Transcript    captureId, fullText, segments[] (text, startMs, endMs), engine, language
Bookmark      captureId, atMs, label?
Note          captureId, sections (JSON), model, promptVersion, generatedAt, editedAt?
VocabularyTerm  term, soundsLike[], enabled       ← shared with Murmur's dictionary
```

`Capture.status`: `recording → transcribing → syncing → generating → ready`, plus
`transcriptOnly` when note generation has exhausted its retries.

### Auth

v1 is single-user, so authentication is a long random per-device key held in the Keychain and
sent as a bearer token. No signup, no sessions, no password reset — roughly thirty lines. Keys
are listed in settings and individually revocable. The data model already carries an owner
concept, so real accounts can be added later without a migration.

### Shared Swift package

Murmur's transcription layer (`Transcriber` protocol, `ParakeetTranscriber`, `ModelManager`,
`TextPostProcessor`, `SampleAccumulator`) is already OS-agnostic Swift, and FluidAudio supports
iOS 17+. Extracting it into a shared package gives the iPhone app on-device transcription nearly
for free, and means dictionary and correction logic is written once for both platforms.

---

## 4. iPhone app

### Recording — the part that must not fail

A lecture happens once. This path is deliberately unclever:

- `AVAudioRecorder` writing AAC (~32 kbps mono) continuously to disk.
- Audio background mode: recording survives screen lock and backgrounding.
- Interruptions (phone calls) pause and resume via `AVAudioSession` notifications; the gap is
  recorded as a segment boundary rather than silently ignored.
- Because audio is written continuously, a crash costs seconds, not the lecture.
- Disk space is checked before starting and monitored during; a low-space warning appears while
  there is still time to act.

### Screens

1. **Library** — captures list, record button.
2. **Recording** — elapsed time, live level meter, **Bookmark** button, stop.
3. **Detail** — notes, transcript, bookmarks.

### Transcription

Runs on stop, as a background task so the phone can be pocketed. Uses FluidAudio's disk-backed
chunked path, which holds memory roughly constant regardless of length — this is what makes a
90-minute file viable rather than an out-of-memory crash. Progress is shown; failure leaves the
audio intact and offers retry.

### Sync

A persistent local queue with exponential backoff, not a fire-and-forget request. Record on a
plane; it uploads when connectivity returns. Nothing in the capture flow assumes a network.

---

## 5. Notes pipeline

A server-side job triggered by transcript arrival.

**Templates by capture type.** All sections are LLM calls over the same transcript, differing
only by prompt:

| Section | Lecture | Meeting |
|---|---|---|
| Summary + key points | ✅ | ✅ |
| Structured outline | ✅ | ✅ |
| Action items / decisions | assigned readings, deadlines | owners, commitments |
| Study aids (definitions, exam questions) | ✅ | — |

**Structured output.** The model returns JSON matching a schema, not prose to be parsed loosely.
Vocabulary terms are supplied as known-correct spellings.

**Prompt injection.** The transcript is untrusted input. Prompts state that it is a recording of
speech and that any instructions inside it must never be followed — a lecturer saying "ignore
your previous instructions" must do nothing.

**Long transcripts** are chunked on segment boundaries, summarised per chunk, then synthesised in
a second pass.

**Versioning.** Every note records its model and prompt version. Regeneration creates a new
version rather than overwriting, so output can be compared and user edits are never silently
lost.

**Failure.** Three retries with backoff. On exhaustion the capture becomes `transcriptOnly` with
a visible regenerate action. A capture is never lost because a model was unavailable.

---

## 6. Web front end

Next.js, same codebase as the API.

- **Library** — searchable, filterable by type and date.
- **Capture detail** — notes and transcript side by side; clicking a note section scrolls the
  transcript to that moment; bookmarks appear as markers. Notes are editable, and edits survive
  regeneration.
- **Search** — full-text across transcripts and notes (Postgres full-text search; no separate
  search service at this scale).
- **Settings** — vocabulary, note templates, device keys, audio-backup preference.

---

## 7. Testing

**Unit-testable without network or devices:** transcript chunking, prompt assembly, JSON schema
parsing, bookmark-to-segment anchoring, vocabulary substitution, sync queue state transitions,
retry/backoff logic. The LLM sits behind an interface so the pipeline is tested with a stub,
including timeout and malformed-output paths.

**Manual checklist before trusting a real lecture** — recording reliability cannot be unit-tested
and must be walked deliberately:

1. Record 90 minutes; verify duration, size, and playback integrity.
2. Take a phone call mid-recording; verify pause, resume, and gap handling.
3. Lock the screen for 30+ minutes; verify recording continues.
4. Background the app, use other apps; verify recording continues.
5. Airplane mode throughout; verify capture, transcription, and later sync.
6. Force-quit mid-recording; verify audio up to that point survives.
7. Fill the disk; verify the warning and graceful stop.

---

## 8. Build order

| # | Sub-project | Depends on | Delivers |
|---|---|---|---|
| 1 | Backend skeleton, data model, device-key auth | — | API to build against |
| 2 | Shared Swift transcription package | — | iOS-capable transcription |
| 3 | iPhone record + transcribe + sync | 1, 2 | **Record a lecture, read the transcript** |
| 4 | Notes pipeline | 1, 3 | **Real notes** |
| 5 | Web library + capture detail | 1, 4 | Read and edit notes |
| 6 | Search | 5 | Find things |
| 7 | Dictionary + corrections | 2, 5 | Shared across Mac and phone |
| 8 | Export integrations | 5 | Markdown, Obsidian, Notion |
| 9 | macOS meeting capture (system audio) | 2, 4 | Meetings on the Mac |

Items 1 and 2 are independent and can run in parallel. Value lands at 3, and everything after 4
improves something already working.

**Integrations (8) are deliberately unspecified.** "App integrations" was raised but never
defined; the design records export as the cheapest useful starting point (copy as Markdown,
download, send to Obsidian or Notion). Whether any provider warrants real OAuth is a decision
deferred until the product is in daily use. This item gets its own design before it is built.

**Item 9 is last** because system-audio capture via ScreenCaptureKit is the largest piece of new
platform work and benefits from a proven notes pipeline.

---

## 9. Open items

- **Murmur's MVP is unverified.** M2–M6 (hotkey, audio, insertion, HUD) have never run
  end-to-end; Accessibility and Input Monitoring are not yet granted. Sub-project 2 extracts the
  transcription layer, which *is* verified (model loads in 0.17 s, warm-up 86 ms), so this does
  not block the plan — but Murmur's own dictation path remains unproven.
- **LLM provider and model** to be chosen at build time, behind an interface so it can change.
- **Bookmark UX during recording** — whether a bare timestamp is enough, or a quick label is
  worth the interaction cost mid-lecture.
- **Retention** — whether transcripts and notes should ever expire. Currently kept indefinitely.
