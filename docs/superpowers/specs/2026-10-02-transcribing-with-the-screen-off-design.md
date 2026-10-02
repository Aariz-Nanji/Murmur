# Transcribing with the screen off

Written 2026-10-02.

## What this is

A 90-minute lecture takes minutes of Neural Engine to transcribe, and the user locks his phone and
puts it in his pocket the moment he presses Stop. iOS suspends the app, the pass stops where it
stood, and the transcript appears only when he next opens the app and taps "Finish transcribing" —
by which time he is in the next lecture.

"Phone off" here means **screen off and locked, in a pocket**. Not powered down; nothing survives
that, and nothing in this document pretends to.

Recording already survives a locked screen, because `UIBackgroundModes` declares `audio`.
Transcription does not, because nothing in the app asks the system for time to do it. The only
background work the app performs today is `NoteQueueNudger`'s `beginBackgroundTask` assertion, worth
about thirty seconds — enough to let one HTTP request land, three orders of magnitude short of a
lecture.

## The invariant this must not move

**The outbox entry is written at Stop, before any transcription, background or not. The background
task must never be the thing that makes a recording durable.**

On 2026-09-22 this app lost four real lectures — 18, 92, 45 and 26 minutes — because `finish()` ran
model preparation and transcription *before* the first durable write. Every failure in between left
an audio file in `Documents/Recordings/` with no queue entry beside it: not in the library (which
lists what the server has), not in "Waiting to upload" (which reads the outbox), reachable by no
screen in the app.

Submitting a background task is one more thing that can fail after Stop. It therefore sits strictly
**below** the durable write, on the same side of the line as the model download and the decode:

```
queue.enqueueAwaitingTranscription(payload, filing:)   ← durable. Cannot be moved.
submit the continued-processing task                   ← may fail. Failure costs latency, not a lecture.
prepare / decode / transcribe                          ← may fail. Already below the line today.
```

Every failure branch in this document is checked against one question: does the recording remain a
visible, named, retryable row? If the answer is ever no, the branch is wrong.

## What already exists — verified, not assumed

The design rests on claims about the current code, so each was read rather than remembered.

| Claim | Verified where | Verdict |
|---|---|---|
| The durable write precedes everything fallible | `CaptureFinisher.finish` — `enqueueAwaitingTranscription` then `transcribe`, two statements in that order | **True** |
| A failed or cancelled pass leaves the entry awaiting transcription | `CaptureFinisher.transcribe`'s `catch` calls `markTranscriptionFailed`, which sets `isParked` and `transcriptionFailure` and **leaves `needsTranscription` true** | **True** |
| `resumeUnfinished` picks those up | `SyncQueue.awaitingTranscription()` is `pending().filter(\.needsTranscription)` and **deliberately includes parked items** — its own comment says a resume that skipped them "would skip precisely the lectures it exists to rescue" | **True** |
| Cancellation propagates out of a long pass | `ChunkedTranscriber` calls `try Task.checkCancellation()` at the top of each 30-second chunk, and deliberately does not swallow it | **True** |
| Two things cannot transcribe one recording at once | `CaptureFinisher.inFlight`, held in the actor; `adoptOrphans` unions it into its exclusion set | **True** |
| `UIBackgroundModes` declares `audio` | `ios/MurmurNotes/Info.plist` | **True** |
| `BGTaskSchedulerPermittedIdentifiers` is absent | same file — so no long background task can be registered at all today | **True** |
| The app target is iOS 17.0 | `IPHONEOS_DEPLOYMENT_TARGET = 17.0`, both configurations, `project.pbxproj:326,347` | **True** |
| `Package.swift` must keep its iOS floor | `platforms: [.macOS(.v14), .iOS(.v17)]`, and SwiftPM applies `platforms` **package-wide** — MurmurCore and the Mac app are in the same package | **True, and load-bearing** |

So the interruption story is already written. **That is the main finding, and it is what makes this
work small:** there is no new recovery path to design, no new state to persist, and no new way for a
recording to go missing. What is missing is only the ability to keep running. (Piece 4 does change
one existing function, and it is worth being clear that the change is not to recovery: it is so a
recording stopped *during* a run gets picked up by that run.)

**One thing this does *not* already do, which the testing section returns to:** a resume is a resume
at *recording* granularity, not chunk granularity. An interruption 80 minutes into a 90-minute pass
throws away all 80 minutes of inference, because `ChunkedTranscriber` accumulates its segments in
memory and `CaptureFinisher` only writes on success. That is a cost in battery and time, never in
data. Chunk-level checkpointing is named under "Not building".

## Five pieces

### 1. Raise the app target to iOS 26.0 — the app target only

`BGContinuedProcessingTask` is iOS 26+. The user's iPhone 15 Pro Max runs iOS 27, and he has chosen
to raise the floor rather than maintain a fallback path, accepting that older devices drop off
TestFlight. A fallback would mean two transcription lifecycles, and the one that could not be tested
on the only device in use is the one that would rot.

`IPHONEOS_DEPLOYMENT_TARGET = 26.0` in both configurations of the app target in `project.pbxproj`.

**`Package.swift` keeps `.iOS(.v17)`, and this is not tidiness — SwiftPM applies `platforms` to the
whole package.** Raising the package's iOS floor would raise it for MurmurCore and the Mac
executable too, which share the package with MurmurKit, and would commit the Mac app to a constraint
that has nothing to do with it. MurmurKit is also what the Mac compiles against, and its iOS floor
exists for the iPhone app's *dependency resolution* (FluidAudio is iOS 17+, WhisperKit iOS 16+), not
for the app bundle's minimum OS. The two numbers answer different questions and are allowed to
disagree. The consequence is the constraint in piece 3: **no iOS-26-only symbol may appear in
MurmurKit.**

### 2. Two Info.plist keys

```xml
<key>UIBackgroundModes</key>
<array>
    <string>audio</string>
    <string>processing</string>
</array>
<key>BGTaskSchedulerPermittedIdentifiers</key>
<array>
    <string>com.aariznanji.murmurnotes.transcribe</string>
</array>
```

`audio` stays. The two are independent: `audio` keeps the microphone alive during a recording,
`processing` plus the permitted identifier is what lets a registered task run after Stop. Neither
substitutes for the other.

**One fixed identifier, not a wildcard family.** The obvious alternative — register
`…transcribe.*` and submit one task per recording — was rejected because piece 4 decides the work is
serial anyway. A single identifier makes "is a run already in progress?" answerable without
consulting the scheduler, and removes a dependence on wildcard prefix-matching behaviour that would
be discovered only on device.

### 3. Which side of the MurmurKit line everything lives on

`BackgroundTasks` must not be imported by MurmurKit. Not because of the framework's own
availability, but because the symbols this design needs are iOS 26+ and MurmurKit compiles for
macOS 14 and iOS 17 — and because the Mac has no Dynamic Island, so even an availability-gated
version would be dead code on half its build targets.

So the split follows the pattern `TranscriptionPipeline` already set: the decisions go in MurmurKit
where a test can reach them, the platform call goes in the app target where no decision lives.

| Piece | Where | Why |
|---|---|---|
| `ContinuedTranscriptionHost` — a protocol with one method, `submit(_:) throws` | MurmurKit | A seam. A fake that throws is how "submission failure does not lose a lecture" becomes a unit test. |
| `TranscriptionTaskPresentation` — pure functions producing title, subtitle and progress units from outbox entries | MurmurKit | The only interesting thing about the system UI is which words it gets, and that is arithmetic and string formatting. |
| The ordering: durable write, then submit, then transcribe | MurmurKit, in `CaptureFinisher` | This is the invariant. It is on the testable side **because** it is the invariant — the same reasoning that moved it out of the app target in the first place. |
| `BGTaskScheduler.register`, `BGContinuedProcessingTaskRequest`, `task.progress`, `expirationHandler`, `setTaskCompleted` | iOS app target, one new file, ~60 lines | Needs a phone. Contains no branch a test would want to assert on. |

Swift 6 strict concurrency: the launch handler is delivered on the main thread, so the new type is
`@MainActor` like `NoteQueueNudger`, and the expiration handler uses `MainActor.assumeIsolated` for
exactly the reason the existing one documents — the isolation is real but untyped.

### 4. Submit at Stop; the task's body is `resumeUnfinished`

`CaptureFinisher.finish` becomes three statements instead of two:

1. `enqueueAwaitingTranscription` — durable, unchanged, still first.
2. Ask the host to submit a continued-processing task.
3. If submission threw, transcribe inline on the spot, exactly as today.

The task's body is **`resumeUnfinished`, not "transcribe this one recording"**, and that choice does
most of the work in this design:

- It is the path that already exists and is already tested.
- First attempt and retry stay the same code, which `CaptureFinisher.transcribe`'s own comment
  already names as the reason they share a function: "the app was killed" and "the download threw"
  must land in the same visible state.
- The just-stopped recording is in the outbox *by the time the task starts*, so it is in
  `awaitingTranscription()` and needs no special handling.
- A backlog gets drained for free. If two earlier lectures are untranscribed, the walk to the next
  class clears all three.

"Finish transcribing" in the library submits a task the same way, for the same reason: it is also a
foreground tap, and a user who taps it and pockets the phone wants the same outcome.

**`resumeUnfinished` gains a loop, and this is the one behavioural change to an existing MurmurKit
function.** Today it takes one snapshot of `awaitingTranscription()` and walks it. A recording
stopped *during* a run is not in that snapshot, so it would sit untranscribed until the next tap —
the exact failure this feature exists to remove, reintroduced at a smaller scale. So the loop
repeats while the outbox contains an id awaiting transcription that **this call has not already
attempted**. Tracking attempted ids rather than looping until the list is empty is what makes it
terminate: a parked failure stays in `awaitingTranscription()` for ever by design, so "until empty"
would re-run a 90-minute pass that just failed, on a loop, in the user's pocket.

### 5. Serial, never concurrent

A second recording stopped while one is still transcribing **queues**. It does not run concurrently,
and submission is skipped entirely when a run is already in progress.

The reason is memory, and it is not marginal. `CaptureCoordinator.decode` loads the entire recording
into one `[Float]`: ~353 MB for a 92-minute lecture at 16 kHz, on top of a primary model of roughly
460–470 MB (the code's own comments give both figures) and a ~150 MB secondary. One pass is already
a large resident set for a backgrounded app. Two
simultaneous decodes is ~700 MB of audio alone, and the thing that kills an app over its memory
limit does not ask first — it jetsams the process, which here means losing the in-flight inference
for *both* lectures and depending on `resumeUnfinished` to start them again from zero.

Serial costs latency on a day with two back-to-back lectures. Concurrency costs the pass. The
existing `inFlight` set in the actor already prevents the degenerate case of two passes over the
*same* recording; this extends the same reasoning to two passes over different ones.

## What the user sees

`BGContinuedProcessingTask` is **deliberately user-visible and cannot run silently.** The system
takes the request's title and subtitle and presents them with a progress bar in the Dynamic Island,
expandable, visible from the lock screen, with a way to stop the work.

**For this app that is a feature, not a cost, and it is worth being explicit about why.** The
failure that defines this codebase is not work that failed; it is work that failed *invisibly* —
four lectures lost behind a 600 MB download that reported nothing, over five days, while the user
believed his notes were coming. Half of what has been built since is the app saying out loud what it
is doing. An API that refuses to transcribe a lecture without showing a progress bar the user cannot
miss is aligned with that, not merely tolerated by it.

The genuine cost is that this API cannot be used for routine invisible upkeep — draining the outbox,
nudging the note queue. Those stay where they are, on `beginBackgroundTask`. This design claims the
Dynamic Island for exactly one thing: minutes of compute the user explicitly asked for by pressing
Stop.

**Title: the lecture's own name.** Subtitle: `Transcribing · 1 of 3`, or just `Transcribing` when
there is one. Progress: 1000 units per recording awaiting transcription, advanced by the per-chunk
fraction `ChunkedTranscriber` already reports; the total is raised when a run picks up a recording
stopped after it began.

The name goes in the title rather than the subtitle because the system truncates from the end, and
the distinguishing text must survive truncation. `Transcribing "Thermodynamics 3 — 2 Oct"` was
rejected for putting fourteen characters of the same word in front of the one thing that differs
between three queued lectures.

**The name is shown even though the lock screen is visible to whoever is nearby.** The titles are
the user's own, typed before the microphone opened, and they are lecture names. The alternative —
"Transcribing a recording" — makes a progress bar that cannot tell you which of three lectures is
being worked on, which defeats the only reason to show a title at all. If a title ever needs hiding,
that is a per-recording setting, not a reason to tell every user less.

**Submission strategy is `.fail`, not `.queue`.** A queued-but-not-started task is the worst
available outcome: the user pockets the phone believing work is happening and nothing is. Failing at
the moment of submission means the app still has the foreground, and the existing progress pill
still works — so the fallback is to transcribe right there, which is precisely today's behaviour.

The task declares the compute resources it needs, including GPU, where the device reports support
for them. CoreML, not this app, picks the compute unit for each model, and a pass that fell back to
the GPU without declaring it would be terminated mid-chunk and surface as a transcription failure
with no cause a user could act on.

## Failure behaviour

- **Submission fails** (no permitted identifier, resources unavailable, `.fail` strategy firing) →
  the entry is already durable, and the app transcribes inline in the foreground exactly as it does
  today, progress pill and all. The user loses the screen-off benefit for that lecture and nothing
  else. If he locks the phone anyway, the pass stops and the entry is parked with
  `.transcriptionFailed` — "Transcribing did not finish. The recording is saved on this phone and
  you can try again."
- **The task expires** (system reclaims resources, user stops it from the system UI) → the
  expiration handler cancels the `Task` and calls `setTaskCompleted(success: false)`. Cancellation
  lands at the next 30-second chunk boundary, well inside the grace period. `CaptureFinisher`'s
  existing `catch` parks the entry with `needsTranscription` still true, so the card reads
  "Transcribing did not finish" with a "Finish transcribing" button. **No new code is needed for
  this; it is the path verified in the table above.**
- **The user force-quits the app mid-task** → iOS does not run the expiration handler, so nothing
  writes `transcriptionFailure`. The entry keeps `needsTranscription` from the write at Stop and no
  failure reason, which `WaitingSectionText.untranscribed(nil)` already renders as "Not transcribed
  yet" — a case its comment introduces as "the app was killed mid-transcription". The next
  "Finish transcribing" resumes it. A force-quit also forfeits the task: the system does not revive
  it, and nothing in this design re-submits without a user action.
- **The device is unenrolled** → `CaptureCoordinator.finish` returns early at `guard let finisher`
  before any of this, because there is no queue to write to. Unchanged, still the one case the
  ordering cannot make safe, still answered by `adoptOrphans` once a key exists.
- **A second recording is stopped during a run** → no second submission; the running loop picks it
  up (piece 4). If the run has already ended, Stop submits a fresh task in the ordinary way.
- **The transcript lands but the upload fails** → untouched by any of this.
  `needsTranscription == false`, so it is not in `awaitingTranscription()` and a retry re-sends
  rather than re-transcribing 90 minutes.

### `adoptOrphans` at the next launch

**Nothing changes, and that is the point of the invariant.** A recording that went through Stop has
an outbox entry from its first durable instant, so rule 1 of the orphan definition — "it has a queue
entry → not an orphan" — excludes it permanently, whatever happened to the background task
afterwards. A recording being transcribed by a live task is excluded twice over: by its entry, and
by `inFlight`, which `adoptOrphans` unions into `busy` itself rather than trusting the caller.

The set of things adoption still exists for is unchanged: audio recorded before enrolment, and files
left by the build that wrote the entry last. A background task adds no new way for a file to exist
without an entry, because it does not run until after the entry is written.

**Nothing here starts a recording.** The task transcribes what is already on disk and submits
nothing to the recorder. That is the project's standing rule and this design does not come near it:
`resumeUnfinished` reads the outbox and the recordings directory, and has no reference to
`AudioRecorderService`.

## Testing

`BGTaskScheduler` cannot be unit-tested — it needs a real app bundle, a real identifier list and a
real system scheduler — so the seam is `ContinuedTranscriptionHost`, and a fake implementation of it
is what the suite drives. Both runners must stay green: `swift test` and
`MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`.

1. **`finish` writes the outbox entry before it calls `submit`.** A host that throws leaves a
   `needsTranscription` entry on disk. This is the invariant, pinned directly.
2. A host that throws still produces a transcript by the inline path — the entry ends with
   `needsTranscription == false`.
3. **Both routes failing is still not a lost lecture:** a host that throws *and* a pipeline that
   throws from `prepare` leave the entry awaiting transcription with `.speechModelUnavailable` —
   present, parked, retryable, never removed.
4. `submit` is called exactly once for a Stop, and **not at all** when a run is already in flight.
5. A recording enqueued while `resumeUnfinished` is mid-loop is transcribed by that same call — the
   loop added in piece 4.
6. `resumeUnfinished` **terminates** when every remaining entry is parked, rather than re-attempting
   one it just failed. The non-termination trap, pinned.
7. A cancelled pass leaves `needsTranscription` true and `transcriptionFailure == .transcriptionFailed`,
   and a subsequent `resumeUnfinished` attempts it again. This asserts the existing behaviour the
   whole design rests on, so a future change cannot quietly remove it.
8. `TranscriptionTaskPresentation` gives the lecture's title as the task title, and
   `1 of 3` / no position for a single recording.
9. Progress units: 1000 per awaiting recording; a recording added mid-run raises the total rather
   than making the bar go backwards.
10. An untitled adopted orphan still produces a non-empty task title.

**What is left to manual verification, honestly.** Every claim about the Dynamic Island is
manual — the view-level behaviour has no test in this repo, and the iOS app target is in neither
test runner, which is the standing reason decisions do not live there. On the device:

- Stop a recording, lock the phone immediately, confirm the progress bar appears in the Dynamic
  Island and advances with the screen off.
- Confirm the transcript is present when the app is next opened, with no tap required.
- Stop the task from the system UI and confirm the card reads "Transcribing did not finish" with a
  working "Finish transcribing".
- Force-quit mid-pass and confirm "Not transcribed yet", then resume.
- Stop a second recording during a run and confirm both transcripts arrive, one after the other,
  and that the app is not jetsammed.
- Confirm a 92-minute lecture completes with the screen off, which is the actual success condition
  and the only one no shorter test substitutes for.

## Not building

- **Chunk-level checkpointing.** An interruption still discards the inference done so far for the
  recording in progress. Worth doing, costs a transcript format that can hold a partial result and a
  resume point, and is a change to `ChunkedTranscriber` and `SyncQueue` rather than to this feature.
  It would make this feature better; it is not what makes it work.
- **Streaming decode.** `decode` holding ~353 MB is the reason this design is serial. Fixing it
  means decoding chunk-by-chunk from `AVAudioFile`, which is why serial is a decision here rather
  than a limitation to be removed in passing.
- **Automatic resume at launch.** Deliberately still absent, for the reason
  `CaptureCoordinator.resumeUnfinished` already documents: on a phone with no speech model it is
  five timed-out 600 MB downloads on every launch, for ever. A task is submitted in response to a
  tap, never on its own.
- **A fallback path for iOS 17–25.** The explicit trade for raising the floor.
- **Using continued processing for uploads or note nudges.** Those are seconds of network, they
  belong on `beginBackgroundTask`, and they do not deserve a progress bar on the user's lock screen.
- **Per-recording title privacy.** Named as the right shape if it is ever wanted; nobody has asked.

## Success criteria

1. A 92-minute lecture stopped on the way out of a lecture theatre finishes transcribing with the
   phone locked in a pocket, and the transcript is there when the app is next opened — no tap.
2. The Dynamic Island names the lecture being transcribed and advances to completion.
3. Three untranscribed lectures clear in one run, one at a time, with no memory-pressure
   termination.
4. **Every failure in this document — submission refused, task expired, task stopped by the user,
   app force-quit — leaves a named, visible, retryable row in "Waiting to upload".** No path
   produces an audio file with no entry beside it.
5. With a fake host that always throws, the app behaves exactly as it does today: foreground
   transcription, the same progress pill, the same errors.
6. `swift test` and `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh` both pass, and the Mac app still
   builds — `Package.swift`'s iOS floor is untouched.
