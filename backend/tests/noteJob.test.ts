import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq, sql } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import {
  devices, captures, transcripts, notes, noteJobs, vocabularyTerms, folders,
} from '@/db/schema'
import {
  enqueueNoteJob, claimNextJob, advanceJob, drainNoteJobs, queueOutlook, MAX_ATTEMPTS, backoffMs,
} from '@/notes/job'
import { FakeNoteGenerator } from '@/notes/fake'
import { GenerationError, type GeneratedNote, type NoteGenerator } from '@/notes/generator'
import { CHUNK_MAX_CHARS, type Chunk } from '@/notes/chunking'
import type { Database } from '@/db/client'
import { PROMPT_VERSION, type NoteCaptureType } from '@/notes/prompts'
import type { NoteSections, TranscriptSegment, ChunkSummary } from '@/db/types'

let db: Database
let close: () => Promise<void>
let counter = 0

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

/** A capture and transcript with no job queued against it yet. Returns the capture id. */
async function seedCaptureWithoutJob(segments: TranscriptSegment[]): Promise<string> {
  counter += 1
  const [device] = await db.insert(devices)
    .values({ name: 'd', keyHash: `hash-${counter}` }).returning()
  const [capture] = await db.insert(captures).values({
    clientId: `00000000-0000-4000-8000-${String(counter).padStart(12, '0')}`,
    type: 'lecture',
    title: 'Cells',
    startedAt: new Date(),
    durationSeconds: 600,
    source: 'ios',
    deviceId: device.id,
    status: 'generating',
  }).returning()

  await db.insert(transcripts).values({
    captureId: capture.id,
    fullText: segments.map((s) => s.text).join(' '),
    segments,
    engine: 'parakeet',
  })
  return capture.id
}

/** A capture with a transcript, ready to generate. Returns the capture id. */
async function seedCapture(segments: TranscriptSegment[]): Promise<string> {
  const captureId = await seedCaptureWithoutJob(segments)
  await enqueueNoteJob(db, captureId, { reason: 'transcript-changed' })
  return captureId
}

const shortTranscript: TranscriptSegment[] = [
  { text: 'Cells make energy.', startMs: 0, endMs: 5000 },
]

/** Three segments that cannot share a chunk, forcing the chunk-then-synthesise path. */
const longTranscript: TranscriptSegment[] = [0, 1, 2].map((i) => ({
  text: 'w'.repeat(Math.floor(CHUNK_MAX_CHARS * 0.6)),
  startMs: i * 30_000,
  endMs: (i + 1) * 30_000,
}))

/**
 * Wraps a `FakeNoteGenerator` to fail the *first* `summariseChunk` call for each distinct chunk
 * index, then delegate to the wrapped generator on every call after that (the retry, and any
 * later chunk). Modelling "three transient blips, each individually recovered, spread across
 * three different steps" needs more precision than `FakeNoteGenerator`'s own `failWith`/
 * `failTimes` gives — that fails the next N calls regardless of which step they land on, so it
 * cannot fail-once-then-recover at three separate steps in a row. Wrapping rather than changing
 * the fake keeps every other test that depends on its existing behaviour untouched.
 */
class FlakyOnceGenerator implements NoteGenerator {
  readonly model: string
  private readonly failedOnce = new Set<number>()

  constructor(private readonly inner: FakeNoteGenerator) {
    this.model = inner.model
  }

  async summariseChunk(
    chunk: Chunk, vocabulary: string[],
  ): Promise<{ summary: string; points: string[] }> {
    if (!this.failedOnce.has(chunk.index)) {
      this.failedOnce.add(chunk.index)
      throw new GenerationError('transient blip', true)
    }
    return this.inner.summariseChunk(chunk, vocabulary)
  }

  synthesise(
    type: NoteCaptureType, summaries: ChunkSummary[], vocabulary: string[],
  ): Promise<GeneratedNote> {
    return this.inner.synthesise(type, summaries, vocabulary)
  }

  singlePass(
    type: NoteCaptureType, chunk: Chunk, vocabulary: string[],
  ): Promise<GeneratedNote> {
    return this.inner.singlePass(type, chunk, vocabulary)
  }
}

describe('enqueueNoteJob', () => {
  it('creates exactly one pending job for a capture', async () => {
    const captureId = await seedCapture(shortTranscript)
    const rows = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))

    expect(rows).toHaveLength(1)
    expect(rows[0].status).toBe('pending')
  })

  it('resets an existing job instead of creating a second one', async () => {
    const captureId = await seedCapture(shortTranscript)
    await db.update(noteJobs)
      .set({ status: 'failed', attempts: 3, chunksTotal: 5, lastError: 'boom' })
      .where(eq(noteJobs.captureId, captureId))

    await enqueueNoteJob(db, captureId, { reason: 'transcript-changed' })

    const rows = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(rows).toHaveLength(1)
    expect(rows[0].status).toBe('pending')
    expect(rows[0].attempts).toBe(0)
    expect(rows[0].chunksTotal).toBe(0)
    expect(rows[0].chunkSummaries).toEqual([])
    expect(rows[0].lastError).toBeNull()
  })

  it('records a requested model, and clears it when re-queued without one', async () => {
    const captureId = await seedCapture(shortTranscript)

    await enqueueNoteJob(db, captureId, { model: 'premium-model', reason: 'transcript-changed' })
    let [row] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(row.model).toBe('premium-model')

    await enqueueNoteJob(db, captureId, { reason: 'transcript-changed' })
    ;[row] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(row.model).toBeNull()
  })

  it('reports whether it created a job or reset one', async () => {
    const captureId = await seedCapture(longTranscript)   // `seedCapture` already enqueued one

    expect(await enqueueNoteJob(db, captureId, { reason: 'transcript-changed' }))
      .toEqual({ outcome: 'reset' })

    const fresh = await seedCaptureWithoutJob(shortTranscript)
    expect(await enqueueNoteJob(db, fresh, { reason: 'transcript-changed' }))
      .toEqual({ outcome: 'queued' })
  })

  it('leaves a part-finished job alone when a user asks for a regeneration', async () => {
    // The expensive bug. A 90-minute lecture is six or seven `summariseChunk` calls, each one
    // already billed and banked on the row. An unconditional re-enqueue cleared `chunkSummaries`
    // and `chunksTotal` — so pressing regenerate six chunks in threw all six away and restarted
    // at zero, on the premium model, which is the most expensive possible way to answer a
    // request the job was already most of the way through satisfying.
    const captureId = await seedCapture(longTranscript)
    const banked = [
      { index: 0, startMs: 0, endMs: 30_000, summary: 'one', points: ['a'] },
      { index: 1, startMs: 30_000, endMs: 60_000, summary: 'two', points: ['b'] },
    ]
    await db.update(noteJobs)
      .set({ status: 'running', chunksTotal: 3, chunkSummaries: banked, model: 'cheap-model' })
      .where(eq(noteJobs.captureId, captureId))
    const [before] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))

    const result = await enqueueNoteJob(db, captureId, {
      model: 'premium-model', reason: 'user-requested',
    })

    expect(result).toEqual({ outcome: 'already-queued', model: 'cheap-model' })

    const [after] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(after.chunkSummaries).toEqual(banked)
    expect(after.chunksTotal).toBe(3)
    expect(after.status).toBe('running')
    // Not silently upgraded to a model the user never chose. `premiumModel()` is what the
    // regenerate route passes, and the job keeps what it was queued with.
    expect(after.model).toBe('cheap-model')
    // Not even a version bump: nothing was written at all, so no in-flight worker's fence is
    // invalidated and its next step lands normally.
    expect(after.version).toBe(before.version)
  })

  it('leaves a pending job alone too, not just a running one', async () => {
    // `pending` is the state a job sits in between steps, which on this pipeline is most of its
    // life: one step per HTTP call means a six-chunk lecture is `pending` far more often than it
    // is `running`. Treating only `running` as "in flight" would miss almost every case.
    const captureId = await seedCapture(longTranscript)
    await db.update(noteJobs)
      .set({ status: 'pending', chunksTotal: 3, chunkSummaries: [
        { index: 0, startMs: 0, endMs: 30_000, summary: 'one', points: [] },
      ] })
      .where(eq(noteJobs.captureId, captureId))

    const result = await enqueueNoteJob(db, captureId, {
      model: 'premium-model', reason: 'user-requested',
    })

    expect(result.outcome).toBe('already-queued')
    const [after] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(after.chunkSummaries).toHaveLength(1)
  })

  it('does reset for a user when the job is finished, which is what regenerate is for', async () => {
    const captureId = await seedCapture(shortTranscript)
    await db.update(noteJobs)
      .set({ status: 'done', chunksTotal: 3, model: null })
      .where(eq(noteJobs.captureId, captureId))

    const result = await enqueueNoteJob(db, captureId, {
      model: 'premium-model', reason: 'user-requested',
    })

    expect(result).toEqual({ outcome: 'reset' })
    const [after] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(after.status).toBe('pending')
    expect(after.chunksTotal).toBe(0)
    expect(after.model).toBe('premium-model')
  })

  it('resets for a user when the job was abandoned', async () => {
    const captureId = await seedCapture(shortTranscript)
    await db.update(noteJobs)
      .set({ status: 'failed', attempts: 3, lastError: 'declined (safety)' })
      .where(eq(noteJobs.captureId, captureId))

    const result = await enqueueNoteJob(db, captureId, {
      model: 'premium-model', reason: 'user-requested',
    })

    expect(result).toEqual({ outcome: 'reset' })
    const [after] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(after.status).toBe('pending')
    expect(after.attempts).toBe(0)
    expect(after.lastError).toBeNull()
  })

  it('still resets an in-flight job when the transcript itself changed', async () => {
    // The case the distinction exists to protect. A re-sync replaced the transcript, so the
    // summaries banked on this row describe a document the user no longer has — keeping them
    // would synthesise notes about a deleted lecture. This path must stay unconditional.
    const captureId = await seedCapture(longTranscript)
    await db.update(noteJobs)
      .set({ status: 'running', chunksTotal: 3, chunkSummaries: [
        { index: 0, startMs: 0, endMs: 30_000, summary: 'about the old transcript', points: [] },
      ] })
      .where(eq(noteJobs.captureId, captureId))
    const [before] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))

    const result = await enqueueNoteJob(db, captureId, { reason: 'transcript-changed' })

    expect(result).toEqual({ outcome: 'reset' })
    const [after] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(after.status).toBe('pending')
    expect(after.chunkSummaries).toEqual([])
    expect(after.chunksTotal).toBe(0)
    // And the fence is bumped, which is what makes the worker currently holding the row no-op
    // on its next write instead of resurrecting the state this just cleared.
    expect(after.version).toBeGreaterThan(before.version)
  })
})

describe('claimNextJob', () => {
  it('returns a due pending job and marks it running', async () => {
    await seedCapture(shortTranscript)
    const job = await claimNextJob(db)

    expect(job).not.toBeNull()
    expect(job!.status).toBe('running')
  })

  it('does not return a job whose backoff has not elapsed', async () => {
    const captureId = await seedCapture(shortTranscript)
    await db.update(noteJobs)
      .set({ nextAttemptAt: new Date(Date.now() + 60_000) })
      .where(eq(noteJobs.captureId, captureId))

    expect(await claimNextJob(db)).toBeNull()
  })

  it('does not return a job another worker already claimed', async () => {
    await seedCapture(shortTranscript)
    expect(await claimNextJob(db)).not.toBeNull()
    expect(await claimNextJob(db)).toBeNull()
  })

  it('reclaims a job stranded in running by a crashed worker', async () => {
    const captureId = await seedCapture(shortTranscript)
    await db.update(noteJobs)
      .set({ status: 'running', updatedAt: new Date(Date.now() - 10 * 60_000) })
      .where(eq(noteJobs.captureId, captureId))

    expect(await claimNextJob(db)).not.toBeNull()
  })

  it('ignores jobs that are done or failed', async () => {
    const captureId = await seedCapture(shortTranscript)
    await db.update(noteJobs).set({ status: 'done' }).where(eq(noteJobs.captureId, captureId))
    expect(await claimNextJob(db)).toBeNull()
  })

  it('will not claim a job on a path the caller cannot afford', async () => {
    // The reservation, moved inside the claim. A drain learns a job's path only *from* the claim,
    // so "can I afford a step for this row?" cannot be asked afterwards without a row already
    // flipped to `running`. Here the caller says which paths still fit and the query does the
    // rest — atomically, so there is no window in which another worker's claim changes the answer.
    const captureId = await seedCaptureWithoutJob(shortTranscript)
    await enqueueNoteJob(db, captureId, { profile: 'premium', reason: 'transcript-changed' })

    expect(await claimNextJob(db, ['automatic'])).toBeNull()

    // Untouched, not merely unclaimed: a filter implemented after the update would show up as a
    // bumped version on a row nobody is working.
    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('pending')
    expect(job.version).toBe(0)

    expect(await claimNextJob(db, ['premium'])).not.toBeNull()
  })

  it('claims nothing when the caller can afford no path at all', async () => {
    await seedCapture(shortTranscript)

    // Answered without a query rather than by an `IN ()`, which is not valid SQL. The drain's loop
    // breaks on an empty set before it gets here, so this is the belt to that braces — but a
    // claim function whose contract is "these paths" has to have an answer for "none of them"
    // that is not a database error.
    expect(await claimNextJob(db, [])).toBeNull()
  })
})

describe('advanceJob — short transcript', () => {
  it('writes notes in a single pass and marks the capture ready', async () => {
    const captureId = await seedCapture(shortTranscript)
    const generator = new FakeNoteGenerator()

    const first = await advanceJob(db, (await claimNextJob(db))!, generator)
    expect(first).toBe('progressed')   // chunking step, no model call
    expect(generator.calls).toEqual([])

    const second = await advanceJob(db, (await claimNextJob(db))!, generator)
    expect(second).toBe('done')
    expect(generator.calls).toEqual(['singlePass:lecture'])

    const [note] = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(note.model).toBe('fake-model')
    // Compared against the constant, not a literal: what this test is for is that the version
    // in force reaches the row, and a literal here turns every deliberate prompt bump into an
    // unrelated failure. The literal that pins the version lives in `tests/prompts.test.ts`,
    // next to the fingerprint of the prompt text it is supposed to describe.
    expect(note.promptVersion).toBe(PROMPT_VERSION)
    expect(note.sections).toMatchObject({ summary: expect.stringContaining('Cells make energy') })

    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('ready')
  })
})

describe('advanceJob — note contents', () => {
  it('round-trips all six sections through the jsonb column intact', async () => {
    // The fake's default output is `{summary, keyPoints}`, so without an explicit payload four
    // of the six sections — the ones the app renders as structured UI — never traverse
    // generation → `jsonb` → read-back at all, and a serialisation regression on them would
    // pass the whole suite.
    const sections: NoteSections = {
      summary: 'A lecture on cellular respiration.',
      keyPoints: ['Glycolysis', 'The Krebs cycle'],
      outline: [
        { heading: 'Glycolysis', points: ['Glucose to pyruvate'], startMs: 0 },
        { heading: 'The Krebs cycle', points: ['In the mitochondria'], startMs: 425_000 },
      ],
      actionItems: [
        { text: 'Read chapter 4', owner: 'the class', dueDate: 'next Friday' },
        { text: 'Draw the cycle' },
      ],
      definitions: [{ term: 'ATP', definition: 'The cell’s energy currency.' }],
      examQuestions: [{ question: 'Where does the Krebs cycle occur?', answer: 'Mitochondria.' }],
    }

    const captureId = await seedCapture(shortTranscript)
    const generator = new FakeNoteGenerator({ sections })

    await advanceJob(db, (await claimNextJob(db))!, generator)   // chunking
    expect(await advanceJob(db, (await claimNextJob(db))!, generator)).toBe('done')

    const [note] = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(note.sections).toEqual(sections)
    // Called out individually because they are the two fields the iOS client decodes into
    // non-string types or optional values, and so the two most likely to be silently dropped.
    expect(note.sections.outline?.[1].startMs).toBe(425_000)
    expect(note.sections.actionItems?.[0].dueDate).toBe('next Friday')
  })

  it('records the model that answered, not the one the job asked for', async () => {
    // The provider can serve a request on a different model than the one requested (server-side
    // fallback), and the iOS detail screen renders this string verbatim as "Generated by {model}".
    const captureId = await seedCapture(shortTranscript)
    const generator = new FakeNoteGenerator({
      model: 'requested-model',
      respondingModel: 'model-that-actually-answered',
    })

    await advanceJob(db, (await claimNextJob(db))!, generator)   // chunking
    await advanceJob(db, (await claimNextJob(db))!, generator)

    const [note] = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(note.model).toBe('model-that-actually-answered')
  })

  it('falls back to the requested model when the provider reports none', async () => {
    const captureId = await seedCapture(shortTranscript)
    const generator = new FakeNoteGenerator({ model: 'requested-model' })

    await advanceJob(db, (await claimNextJob(db))!, generator)   // chunking
    await advanceJob(db, (await claimNextJob(db))!, generator)

    const [note] = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(note.model).toBe('requested-model')
  })
})

describe('advanceJob — long transcript', () => {
  it('summarises one chunk per step, then synthesises', async () => {
    const captureId = await seedCapture(longTranscript)
    const generator = new FakeNoteGenerator()

    const outcomes: string[] = []
    for (let i = 0; i < 10; i += 1) {
      const job = await claimNextJob(db)
      if (!job) break
      outcomes.push(await advanceJob(db, job, generator))
      if (outcomes.at(-1) === 'done') break
    }

    // chunking, then one call per chunk, then synthesis.
    expect(generator.calls).toEqual([
      'summariseChunk:0', 'summariseChunk:1', 'summariseChunk:2', 'synthesise:lecture',
    ])
    expect(outcomes.at(-1)).toBe('done')

    const [note] = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(note.sections).toMatchObject({ summary: 'Synthesised 3 parts of a lecture.' })
  })

  it('keeps chunk summaries already paid for when a later step fails', async () => {
    const captureId = await seedCapture(longTranscript)

    // Succeed for chunking + two chunks, then fail.
    const good = new FakeNoteGenerator()
    for (let i = 0; i < 3; i += 1) {
      await advanceJob(db, (await claimNextJob(db))!, good)
    }
    const [midway] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(midway.chunkSummaries).toHaveLength(2)

    const failing = new FakeNoteGenerator({
      failWith: new GenerationError('overloaded', true),
    })
    const outcome = await advanceJob(db, (await claimNextJob(db))!, failing)

    expect(outcome).toBe('retry')
    const [after] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(after.chunkSummaries).toHaveLength(2)   // not thrown away
    expect(after.attempts).toBe(1)
    expect(after.status).toBe('pending')
    expect(after.nextAttemptAt.getTime()).toBeGreaterThan(Date.now())
  })
})

describe('advanceJob — failure handling', () => {
  it('gives up after MAX_ATTEMPTS and leaves the capture as transcript_only', async () => {
    const captureId = await seedCapture(shortTranscript)
    const generator = new FakeNoteGenerator({
      failWith: new GenerationError('overloaded', true),
    })

    await advanceJob(db, (await claimNextJob(db))!, generator)   // chunking succeeds

    const outcomes: string[] = []
    for (let i = 0; i < MAX_ATTEMPTS; i += 1) {
      await db.update(noteJobs)
        .set({ nextAttemptAt: new Date(0) })
        .where(eq(noteJobs.captureId, captureId))
      outcomes.push(await advanceJob(db, (await claimNextJob(db))!, generator))
    }

    expect(outcomes.at(-1)).toBe('failed')

    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('transcript_only')

    const noteRows = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(noteRows).toHaveLength(0)
  })

  it('gives up immediately on a non-retryable failure', async () => {
    const captureId = await seedCapture(shortTranscript)
    const generator = new FakeNoteGenerator({ failWith: new GenerationError('refusal', false) })

    await advanceJob(db, (await claimNextJob(db))!, generator)   // chunking
    const outcome = await advanceJob(db, (await claimNextJob(db))!, generator)

    expect(outcome).toBe('failed')
    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('transcript_only')
  })

  it('leaves a capture that already has notes as ready, not transcript_only', async () => {
    // A failed *re*generation. `abandon` flipped the capture to `transcript_only` whenever its
    // status was `generating` — which, after a regenerate, it is, even for a capture whose
    // existing notes are untouched and perfectly good. That label is simply false, and false in
    // the direction that hides the failure: with notes present the library row and the detail
    // screen both render identically to `ready`, so there was nothing anywhere to say the
    // attempt had happened.
    const captureId = await seedCapture(shortTranscript)
    await db.insert(notes).values({
      captureId, sections: { summary: 'The notes from the automatic pass.' },
      model: 'gpt-5.6-luna', promptVersion: 'notes-v1',
    })
    const generator = new FakeNoteGenerator({ failWith: new GenerationError('refusal', false) })

    await advanceJob(db, (await claimNextJob(db))!, generator)   // chunking
    const outcome = await advanceJob(db, (await claimNextJob(db))!, generator)

    expect(outcome).toBe('failed')
    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('ready')

    // The notes it already had are untouched — that is the whole reason `ready` is the truthful
    // status here.
    const noteRows = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(noteRows).toHaveLength(1)

    // And the reason is durably recorded, which is what `getCapture` turns into `noteFailure`.
    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('failed')
    expect(job.lastError).toBeTruthy()
  })

  it('fails a capture whose transcript is missing rather than looping forever', async () => {
    const captureId = await seedCapture(shortTranscript)
    await db.delete(transcripts).where(eq(transcripts.captureId, captureId))

    const outcome = await advanceJob(db, (await claimNextJob(db))!, new FakeNoteGenerator())

    expect(outcome).toBe('failed')
    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('transcript_only')
  })

  it('never stores credential-shaped text in last_error', async () => {
    const captureId = await seedCapture(shortTranscript)
    const generator = new FakeNoteGenerator({
      failWith: new GenerationError('auth failed for sk-ant-secret-value', true),
    })

    await advanceJob(db, (await claimNextJob(db))!, generator)
    await advanceJob(db, (await claimNextJob(db))!, generator)

    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.lastError ?? '').not.toContain('sk-ant-')
  })
})

describe('advanceJob — attempt budget resets on progress', () => {
  it('completes a job that suffers three separate, individually-recovered transient failures', async () => {
    // Three chunks, each of which fails its first `summariseChunk` call and succeeds on retry.
    // Under the old "attempts counts failures of the job, not of a step" semantics, those three
    // recovered failures would still accumulate to `MAX_ATTEMPTS` and abandon the job on the
    // third one — even though every single failure was, on its own, transient and recovered one
    // step later. With the budget reset on every successful step, none of the three failures
    // ever meets a second failure at the same point, so the job runs to completion instead.
    const captureId = await seedCapture(longTranscript)
    const generator = new FlakyOnceGenerator(new FakeNoteGenerator())

    const outcomes: string[] = []
    for (let i = 0; i < 20; i += 1) {
      // A retry sets `nextAttemptAt` into the future (real exponential backoff); the test does
      // not want to wait on it, so it clears the gate before every claim attempt, exactly like
      // the existing MAX_ATTEMPTS test above does.
      await db.update(noteJobs)
        .set({ nextAttemptAt: new Date(0) })
        .where(eq(noteJobs.captureId, captureId))

      const job = await claimNextJob(db)
      if (!job) break
      outcomes.push(await advanceJob(db, job, generator))
      if (outcomes.at(-1) === 'done' || outcomes.at(-1) === 'failed') break
    }

    expect(outcomes).toContain('retry')   // sanity: the flakiness actually fired
    expect(outcomes.at(-1)).toBe('done')

    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('ready')
    const noteRows = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(noteRows).toHaveLength(1)
  })
})

describe('advanceJob — transcript replaced mid-job', () => {
  it('restarts the per-chunk phase rather than synthesising against a stale chunk count', async () => {
    const captureId = await seedCapture(longTranscript)
    const generator = new FakeNoteGenerator()

    // Chunking, then two of the three chunk summaries banked.
    for (let i = 0; i < 3; i += 1) {
      await advanceJob(db, (await claimNextJob(db))!, generator)
    }
    const job = (await claimNextJob(db))!
    expect(job.chunksTotal).toBe(3)
    expect(job.chunkSummaries).toHaveLength(2)
    const callsSoFar = generator.calls.length

    // The device re-syncs mid-flight with a much shorter corrected transcript. Nothing has
    // touched the job row itself yet — this is the window `advanceJob` has to notice on its
    // own, not a write racing another write.
    await db.update(transcripts).set({
      fullText: 'short now',
      segments: [{ text: 'short now', startMs: 0, endMs: 1000 }],
    }).where(eq(transcripts.captureId, captureId))

    const outcome = await advanceJob(db, job, generator)
    expect(outcome).toBe('progressed')
    expect(generator.calls).toHaveLength(callsSoFar)   // no model call spent on stale summaries

    const [after] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(after.chunksTotal).toBe(0)
    expect(after.chunkSummaries).toEqual([])
    expect(after.status).toBe('pending')
  })
})

describe('advanceJob — optimistic concurrency (the ownership fence)', () => {
  it('drops a stale worker\'s write instead of creating a duplicate note', async () => {
    const captureId = await seedCapture(shortTranscript)
    const generator = new FakeNoteGenerator()

    await advanceJob(db, (await claimNextJob(db))!, generator)   // chunking
    // Worker A claims the job to run the final step, but does not get to run it yet — modelling
    // a step that stalls past the stranded-job window.
    const staleJob = (await claimNextJob(db))!

    // The job is presumed dead, reclaimed, and completed for real by another worker while A is
    // still holding its now-stale claim.
    await db.update(noteJobs).set({ status: 'pending', nextAttemptAt: new Date(0) })
      .where(eq(noteJobs.captureId, captureId))
    await advanceJob(db, (await claimNextJob(db))!, generator)

    const [midway] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(midway.status).toBe('done')
    // The fence token, not the clock, is what has moved on underneath worker A. Asserted
    // explicitly so that a change to the fence mechanism has to come through this test.
    expect(midway.version).toBeGreaterThan(staleJob.version)

    // Worker A finally runs the step it started, unaware its claim is stale.
    const outcome = await advanceJob(db, staleJob, generator)
    expect(outcome).toBe('progressed')   // not `done` — nothing of A's write landed

    const noteRows = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(noteRows).toHaveLength(1)   // not two: the stale write must not create an orphan

    const [after] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(after.status).toBe('done')      // unchanged by the stale worker
    expect(after.version).toBe(midway.version)   // A's write bumped nothing either
  })

  it('advances a row whose timestamp columns came from the Postgres defaults', async () => {
    // The regression this whole mechanism exists for. When the fence was `updated_at`, a row
    // whose `updated_at` came from `DEFAULT now()` carried microsecond precision that Drizzle's
    // millisecond `toISOString()` could never match, so the row was permanently unclaimable —
    // and since `claimNextJob` picks the oldest candidate first, one such row at the head of the
    // queue burned all of `drainNoteJobs`'s misses and stalled every drain thereafter.
    //
    // PGlite's own `now()` happens to be millisecond-resolution, so a plain default insert
    // cannot reproduce it here; the microseconds are injected by hand, exactly as a real
    // Postgres would have produced them. Both `version` and `updated_at` are left to their
    // column defaults, as any seed script or operator requeue would leave them.
    const captureId = await seedCapture(shortTranscript)
    await db.delete(noteJobs).where(eq(noteJobs.captureId, captureId))
    await db.execute(sql`
      INSERT INTO note_jobs (capture_id, next_attempt_at, updated_at)
      VALUES (${captureId}, now(), '2020-01-01 12:00:20.492456+00')
    `)

    const [seeded] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(seeded.version).toBe(0)                       // the column default fired
    expect(seeded.updatedAt.getMilliseconds()).toBe(492) // …and the row truncates on read back

    const drained = await drainNoteJobs(db, () => new FakeNoteGenerator())
    expect(drained.done).toBe(1)
    expect(drained.failed).toBe(0)

    const [after] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(after.status).toBe('done')
    expect(after.version).toBeGreaterThan(0)
  })
})

describe('vocabulary', () => {
  it('passes enabled terms to the generator and skips disabled ones', async () => {
    await db.insert(vocabularyTerms).values([
      { term: 'Kubernetes', enabled: true },
      { term: 'Obsolete', enabled: false },
    ])
    await seedCapture(shortTranscript)

    let seen: string[] = []
    const generator = new FakeNoteGenerator()
    const original = generator.singlePass.bind(generator)
    generator.singlePass = async (type, chunk, vocabulary) => {
      seen = vocabulary
      return original(type, chunk, vocabulary)
    }

    await advanceJob(db, (await claimNextJob(db))!, generator)
    await advanceJob(db, (await claimNextJob(db))!, generator)

    expect(seen).toEqual(['Kubernetes'])
  })
})

describe('drainNoteJobs', () => {
  it('runs a capture to completion in one call', async () => {
    const captureId = await seedCapture(longTranscript)
    const result = await drainNoteJobs(db, () => new FakeNoteGenerator())

    expect(result.done).toBe(1)
    expect(result.failed).toBe(0)
    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('ready')
  })

  it('stops at maxSteps and leaves the rest for the next call', async () => {
    await seedCapture(longTranscript)
    const generator = new FakeNoteGenerator()

    const first = await drainNoteJobs(db, () => generator, { maxSteps: 2 })
    expect(first.steps).toBe(2)
    expect(first.done).toBe(0)

    const second = await drainNoteJobs(db, () => generator)
    expect(second.done).toBe(1)
  })

  it('returns zero work when there is nothing to do', async () => {
    expect(await drainNoteJobs(db, () => new FakeNoteGenerator()))
      .toEqual({ steps: 0, done: 0, failed: 0, outstanding: 0, retryInMs: null })
  })

  it('claims nothing at all when the budget cannot cover a whole step', async () => {
    const captureId = await seedCapture(shortTranscript)

    const result = await drainNoteJobs(db, () => new FakeNoteGenerator(), {
      budgetMs: 10_000, stepMs: 30_000,
    })

    // Nothing was done, but the job is still owed — which is exactly the distinction a looping
    // caller needs and the counts alone cannot make.
    expect(result).toEqual({ steps: 0, done: 0, failed: 0, outstanding: 1, retryInMs: 0 })
    // The row must be *untouched*, not merely un-advanced. Claiming a job and then running out
    // of time is the failure this guard exists for: the platform kills the function mid-step and
    // the row sits in `running`, unclaimable by anyone else, for the whole stranded window.
    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('pending')
    expect(job.version).toBe(0)
  })

  it('stops once the time left is less than a step, not once it has run out', async () => {
    const captureId = await seedCapture(longTranscript)

    // A step that takes real time, because the bug is invisible with an instant generator: the
    // budget is only ever checked between steps, so what matters is whether the *next* step is
    // allowed to begin knowing how long it may run.
    const generator = new FakeNoteGenerator()
    const summarise = generator.summariseChunk.bind(generator)
    generator.summariseChunk = async (chunk, vocabulary) => {
      await new Promise((resolve) => setTimeout(resolve, 400))
      return summarise(chunk, vocabulary)
    }

    // Room for the free chunk-count step and one 400ms summary; after that, 900ms of reserve no
    // longer fits in what is left of the 1000ms budget. Checking only "has the deadline passed?"
    // would have started two more steps and overshot by ~200ms — at production scale, ~35s past
    // a 60s ceiling.
    const result = await drainNoteJobs(db, () => generator, { budgetMs: 1_000, stepMs: 900 })

    expect(result.steps).toBe(2)
    expect(result.done).toBe(0)

    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('pending')       // left for the next caller, not abandoned
    expect(job.chunkSummaries).toHaveLength(1)
  })

  it("asks the factory for the job's pinned model, and writes that model onto the note", async () => {
    const captureId = await seedCapture(shortTranscript)
    await enqueueNoteJob(db, captureId, { model: 'premium-model', reason: 'transcript-changed' })

    const requested: (string | null)[] = []
    await drainNoteJobs(db, (model) => {
      requested.push(model)
      return new FakeNoteGenerator({ model: model ?? 'default-model' })
    })

    expect(requested).toContain('premium-model')
    const [note] = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(note.model).toBe('premium-model')
  })

  it('asks the factory for null when the job is not pinned', async () => {
    await seedCapture(shortTranscript)

    const requested: (string | null)[] = []
    await drainNoteJobs(db, (model) => {
      requested.push(model)
      return new FakeNoteGenerator()
    })

    expect(requested.every((m) => m === null)).toBe(true)
  })

  it("asks the factory for the job's path as well as its model", async () => {
    // Both come off the row and both are passed through, because the request that chose them is
    // long gone by the time a worker claims the job — the same argument that put `model` on the
    // row in the first place. They are asserted as a *pair* here: a drain that passed the model
    // but let the profile default would look correct in every other test in this file, and the
    // only symptom would be a user's regeneration quietly thinking as hard as the pass they
    // already rejected.
    const premium = await seedCapture(shortTranscript)
    // `transcript-changed` rather than `user-requested` only because `seedCapture` has already
    // left a pending job on the row, and `user-requested` deliberately declines to disturb one —
    // that distinction has its own tests. What is under test here is the pair of columns this
    // writes and the pair of arguments the drain reads them into.
    await enqueueNoteJob(db, premium, {
      model: 'premium-model', profile: 'premium', reason: 'transcript-changed',
    })

    const asked: { model: string | null; profile: string }[] = []
    await drainNoteJobs(db, (model, profile) => {
      asked.push({ model, profile })
      return new FakeNoteGenerator({ model: model ?? 'default-model' })
    })

    expect(asked).toContainEqual({ model: 'premium-model', profile: 'premium' })
    expect(asked.every((a) => a.profile === 'premium')).toBe(true)
  })

  // --- two step budgets, one queue ------------------------------------------
  //
  // `MAX_STEP_MS` is one number per path since 2026-09-17, and the drain has to reserve time for a
  // step *before* it claims one — i.e. before it knows which number applies. The resolution is
  // that `claimNextJob` takes the set of paths the caller can still afford and will not look at a
  // row outside it. These three tests are that mechanism: what it refuses, what it still takes,
  // and that it takes nothing when it can afford nothing. See the chain comment on
  // `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`.

  /** Put a job at the head of the queue by ageing its row, so ordering is not a race. */
  async function makeOldest(captureId: string): Promise<void> {
    await db.update(noteJobs)
      .set({ createdAt: new Date(Date.now() - 60 * 60_000) })
      .where(eq(noteJobs.captureId, captureId))
  }

  it('works a job it can afford rather than idling in front of one it cannot', async () => {
    const premium = await seedCaptureWithoutJob(shortTranscript)
    await enqueueNoteJob(db, premium, { profile: 'premium', reason: 'transcript-changed' })
    await makeOldest(premium)
    const automatic = await seedCapture(shortTranscript)

    // Room for a whole automatic step and not a premium one. This is the ordinary state of a drain
    // that has already done some work, and it is the state where reserving one number for
    // everything gets it wrong in whichever direction it is chosen: the larger reserve would leave
    // this invocation idle with 96 seconds in hand, and the smaller would start a premium step
    // with 96 seconds of room for a 205-second worst case — which is the platform killing the
    // function mid-call and the row sitting in `running` for the whole stranded window.
    const { MAX_STEP_MS } = await import('@/notes/job')
    const result = await drainNoteJobs(db, () => new FakeNoteGenerator(), {
      budgetMs: MAX_STEP_MS.automatic + 1_000,
    })

    // The affordable job ran to completion even though the unaffordable one is older. Losing
    // strict queue order across paths is the price, and it is the right price: the alternative is
    // doing nothing at all.
    expect(result.done).toBe(1)
    const [ready] = await db.select().from(captures).where(eq(captures.id, automatic))
    expect(ready.status).toBe('ready')

    // And the premium row is *untouched*, not merely un-advanced. A claim it could not finish
    // would show up here as `running` — or as a bumped `version` if it had been claimed and put
    // back — and either of those is a row nobody else can work for five minutes.
    const [held] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, premium))
    expect(held.status).toBe('pending')
    expect(held.version).toBe(0)
    // Still owed, and the caller is told so rather than being left to infer it from `done`.
    expect(result.outstanding).toBe(1)
  })

  it('takes the premium job first when it can afford one', async () => {
    const premium = await seedCaptureWithoutJob(shortTranscript)
    await enqueueNoteJob(db, premium, { profile: 'premium', reason: 'transcript-changed' })
    await makeOldest(premium)
    await seedCapture(shortTranscript)

    // The other half of the mechanism, and the one that proves the filter is a budget check rather
    // than a de-prioritisation: given the whole `DRAIN_BUDGET_MS` — which is what every
    // `/api/jobs/run` starts with — the premium row is affordable, so it is claimed first for the
    // ordinary reason that it is oldest. This is why a skipped premium job cannot starve: it is
    // only ever skipped by a drain that is already short of time, and the next invocation is not.
    const asked: string[] = []
    const result = await drainNoteJobs(db, (_model, profile) => {
      asked.push(profile)
      return new FakeNoteGenerator()
    })

    expect(asked[0]).toBe('premium')
    expect(result.done).toBe(2)
    expect(result.outstanding).toBe(0)
  })

  it('claims nothing at all when it can afford no path', async () => {
    const premium = await seedCaptureWithoutJob(shortTranscript)
    await enqueueNoteJob(db, premium, { profile: 'premium', reason: 'transcript-changed' })
    const automatic = await seedCapture(shortTranscript)

    // An empty affordable set is the loop's real stopping condition, and it has to leave both
    // rows alone rather than the cheaper one: "no room for the smallest step" is exactly when a
    // claim would be a stranded row.
    const result = await drainNoteJobs(db, () => new FakeNoteGenerator(), { budgetMs: 10 })

    expect(result).toEqual({ steps: 0, done: 0, failed: 0, outstanding: 2, retryInMs: 0 })
    for (const captureId of [premium, automatic]) {
      const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
      expect(job.status).toBe('pending')
      expect(job.version).toBe(0)
    }
  })

  it('asks the factory for the automatic path when nobody asked for anything else', async () => {
    await seedCapture(shortTranscript)

    const asked: string[] = []
    await drainNoteJobs(db, (_model, profile) => {
      asked.push(profile)
      return new FakeNoteGenerator()
    })

    // Not "premium unless proven otherwise": an automatic pass runs on every recording forever,
    // and a default that erred the other way would be an unasked-for bill on all of them.
    expect(asked.length).toBeGreaterThan(0)
    expect(asked.every((p) => p === 'automatic')).toBe(true)
  })

  it('survives a factory that throws, instead of stranding the row it just claimed', async () => {
    // With two providers this is not an unconfigured-deployment edge case. Both keys can be set
    // when a regenerate pins a job to `claude-opus-5`, and one of them gone by the time the job
    // runs — a rotation typo'd, a `vercel env rm`, a preview deployment missing the variable. The
    // endpoints' pre-check asks about the *default* path and truthfully reports ready, because
    // that path is fine; it is this job's pinned model that has no client.
    //
    // Left uncaught, the throw escapes `drainNoteJobs` — whose contract is to return counts —
    // with the row already flipped to `running`, where it sits for the whole stranded window and
    // is reclaimed and stranded again on every poll, forever. It also poisons the eager
    // `after()` drain, so an unrelated user's sync claims it and dies on it too.
    const captureId = await seedCapture(shortTranscript)
    await enqueueNoteJob(db, captureId, { model: 'claude-opus-5', reason: 'transcript-changed' })

    const result = await drainNoteJobs(db, () => {
      throw new Error('ANTHROPIC_API_KEY is not set')
    })

    // Counts, not an exception. Counted as a step, because it consumed a claim and a write —
    // which is also what keeps `maxSteps` bounding the loop when every job is poisoned alike.
    expect(result).toMatchObject({ steps: 1, done: 0, failed: 0 })

    // The row is out of `running`: that is the whole point.
    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('pending')
    expect(job.attempts).toBe(1)
    // Retried rather than abandoned on the first failure: the fault is the deployment's, not the
    // job's, so a key restored inside the backoff costs nothing. Named in `last_error` so an
    // operator reading the row learns which variable to fix.
    expect(job.lastError).toContain('ANTHROPIC_API_KEY')
    expect(job.nextAttemptAt.getTime()).toBeGreaterThan(Date.now())

    // …and the capture is untouched, because this is a retry and not yet a verdict.
    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('generating')
  })

  it('gives up on a job whose provider never comes back, rather than queueing it forever', async () => {
    // Bounded, because nothing about this job can fix itself: after MAX_ATTEMPTS the capture
    // becomes `transcript_only` with the missing variable recorded, and the app offers the
    // regenerate button again. Terminal and visible beats pending and silent.
    const captureId = await seedCapture(shortTranscript)
    await enqueueNoteJob(db, captureId, { model: 'claude-opus-5', reason: 'transcript-changed' })

    const throwing = () => { throw new Error('ANTHROPIC_API_KEY is not set') }

    for (let attempt = 1; attempt < MAX_ATTEMPTS; attempt += 1) {
      await drainNoteJobs(db, throwing)
      // Each drain gets one go, then the backoff puts the row out of reach; wind it back so the
      // next drain can claim it, exactly as the passage of time would.
      await db.update(noteJobs)
        .set({ nextAttemptAt: new Date(Date.now() - 1000) })
        .where(eq(noteJobs.captureId, captureId))
    }

    const last = await drainNoteJobs(db, throwing)
    expect(last).toMatchObject({ steps: 1, failed: 1 })

    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('failed')
    expect(job.attempts).toBe(MAX_ATTEMPTS)
    expect(job.lastError).toContain('ANTHROPIC_API_KEY')

    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('transcript_only')
  })

  it('keeps working the queue past a job whose factory throws', async () => {
    // The compounding failure, stated directly: one poisoned job must not take the drain down,
    // because the queue it is sitting in belongs to everybody. A sync's own job is behind it.
    const poisoned = await seedCapture(shortTranscript)
    await enqueueNoteJob(db, poisoned, { model: 'claude-opus-5', reason: 'transcript-changed' })
    const healthy = await seedCapture(shortTranscript)

    const result = await drainNoteJobs(db, (model) => {
      if (model === 'claude-opus-5') throw new Error('ANTHROPIC_API_KEY is not set')
      return new FakeNoteGenerator()
    })

    expect(result.done).toBe(1)
    const [note] = await db.select().from(notes).where(eq(notes.captureId, healthy))
    expect(note).toBeDefined()

    const [stuck] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, poisoned))
    expect(stuck.status).toBe('pending')      // not `running`
  })
})

describe('backoffMs', () => {
  it('grows with each attempt and is capped', () => {
    expect(backoffMs(1)).toBeLessThan(backoffMs(2))
    expect(backoffMs(2)).toBeLessThan(backoffMs(3))
    expect(backoffMs(50)).toBeLessThanOrEqual(15 * 60_000)
  })
})

describe('queueOutlook', () => {
  it('reports nothing outstanding on an empty queue', async () => {
    expect(await queueOutlook(db)).toEqual({ outstanding: 0, retryInMs: null })
  })

  it('reports a claimable job as outstanding and due now', async () => {
    await seedCapture(shortTranscript)
    expect(await queueOutlook(db)).toEqual({ outstanding: 1, retryInMs: 0 })
  })

  it('still reports a job another worker is holding', async () => {
    // The whole reason this function exists. A `running` row makes `claimNextJob` return null, so
    // a drain reports {0,0,0} within milliseconds — indistinguishable from an empty queue unless
    // something looks at the queue itself. A caller that stops here abandons the lecture.
    const captureId = await seedCapture(shortTranscript)
    await db.update(noteJobs).set({ status: 'running' })
      .where(eq(noteJobs.captureId, captureId))

    const outlook = await queueOutlook(db)
    expect(outlook.outstanding).toBe(1)
    expect(outlook.retryInMs).toBeGreaterThan(0)   // held: ask again shortly
  })

  it('reports the backoff gate of a job waiting to be retried', async () => {
    const captureId = await seedCapture(shortTranscript)
    await db.update(noteJobs)
      .set({ status: 'pending', nextAttemptAt: new Date(Date.now() + 30_000) })
      .where(eq(noteJobs.captureId, captureId))

    const outlook = await queueOutlook(db)
    expect(outlook.outstanding).toBe(1)
    // Telling a phone to retry immediately here would spin it against a gate it cannot open.
    expect(outlook.retryInMs).toBeGreaterThan(20_000)
  })

  it('ignores jobs that are done or abandoned', async () => {
    const captureId = await seedCapture(shortTranscript)
    await db.update(noteJobs).set({ status: 'failed' })
      .where(eq(noteJobs.captureId, captureId))

    expect(await queueOutlook(db)).toEqual({ outstanding: 0, retryInMs: null })
  })

  it('is what a drain that stopped early reports, so the caller knows to come back', async () => {
    await seedCapture(longTranscript)

    const result = await drainNoteJobs(db, () => new FakeNoteGenerator(), { maxSteps: 1 })

    expect(result.done).toBe(0)
    expect(result.outstanding).toBe(1)
    expect(result.retryInMs).toBe(0)      // more to do, and doable right now

    const finished = await drainNoteJobs(db, () => new FakeNoteGenerator())
    expect(finished.done).toBe(1)
    expect(finished.outstanding).toBe(0)  // …and now, and only now, the caller may stop
  })
})

// ---------------------------------------------------------------------------
// The folder's subject
//
// A capture's subject is its folder's subject *at the moment the notes are generated*. Nothing
// copies it onto the capture, and nothing rewrites a note that already exists.
// ---------------------------------------------------------------------------

/** Puts a capture in a folder, optionally one with a subject. Returns the folder id. */
async function fileCapture(
  captureId: string, subject: 'maths' | 'history' | null,
): Promise<string> {
  const [folder] = await db.insert(folders)
    .values({ name: 'Term 1', ...(subject ? { subject } : {}) }).returning()
  await db.update(captures).set({ folderId: folder.id }).where(eq(captures.id, captureId))
  return folder.id
}

describe("advanceJob and the folder's subject", () => {
  it('hands the generator the subject of the folder the recording is filed in', async () => {
    const captureId = await seedCapture(shortTranscript)
    await fileCapture(captureId, 'maths')
    const generator = new FakeNoteGenerator()

    await advanceJob(db, (await claimNextJob(db))!, generator)
    await advanceJob(db, (await claimNextJob(db))!, generator)

    expect(generator.calls).toEqual(['singlePass:lecture:maths'])
  })

  it('hands it no subject for an unfiled recording, or a folder nobody has set one on', async () => {
    // Two different states that must reach the generator as the same thing, because they mean
    // the same thing: the general note template. The call is byte-for-byte the call the pipeline
    // made before subjects existed.
    for (const file of [false, true]) {
      const captureId = await seedCapture(shortTranscript)
      if (file) await fileCapture(captureId, null)
      const generator = new FakeNoteGenerator()

      await advanceJob(db, (await claimNextJob(db))!, generator)
      await advanceJob(db, (await claimNextJob(db))!, generator)

      expect(generator.calls, file ? 'filed, no subject' : 'unfiled').toEqual(['singlePass:lecture'])
    }
  })

  it('reaches the synthesis pass on a lecture too long to read at once', async () => {
    // The path a real 90-minute lecture takes. A subject wired into the single pass alone would
    // apply to short recordings and silently not to long ones.
    const captureId = await seedCapture(longTranscript)
    await fileCapture(captureId, 'history')

    const generator = new FakeNoteGenerator()
    await drainNoteJobs(db, () => generator)

    expect(generator.calls.at(-1)).toBe('synthesise:lecture:history')
  })

  it('**changes nothing about notes that already exist**', async () => {
    // The rule the API documents: a folder switched to a different subject after notes were
    // written leaves those notes alone until somebody regenerates. `notes` is append-only and
    // the subject is read only when a job runs, so this is structural rather than a promise —
    // but it is the promise a user is relying on when they tidy their library, and a silent
    // rewrite would destroy notes that cannot be re-derived.
    const captureId = await seedCapture(shortTranscript)
    const folderId = await fileCapture(captureId, null)
    await drainNoteJobs(db, () => new FakeNoteGenerator())

    const [before] = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(before).toBeDefined()

    await db.update(folders).set({ subject: 'maths' }).where(eq(folders.id, folderId))

    const after = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(after).toHaveLength(1)
    expect(after[0].sections).toEqual(before.sections)
    expect(after[0].generatedAt).toEqual(before.generatedAt)

    // …and the new subject applies to the *next* generation, which is what makes "until
    // regenerated" a real answer rather than "never".
    const generator = new FakeNoteGenerator()
    await enqueueNoteJob(db, captureId, { reason: 'user-requested' })
    await drainNoteJobs(db, () => generator)
    expect(generator.calls).toContain('singlePass:lecture:maths')
    // A second note row, rather than the first one overwritten.
    expect(await db.select().from(notes).where(eq(notes.captureId, captureId))).toHaveLength(2)
  })
})
