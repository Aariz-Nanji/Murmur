import { and, eq, or, lte, lt, asc, inArray } from 'drizzle-orm'
import {
  captures, transcripts, notes, noteJobs, vocabularyTerms,
} from '@/db/schema'
import type { Database, DbClient } from '@/db/client'
import type { ChunkSummary } from '@/db/types'
import { chunkTranscript, type Chunk } from '@/notes/chunking'
import { PROMPT_VERSION, type NoteCaptureType } from '@/notes/prompts'
import { validateNoteSections } from '@/notes/validate'
import { GenerationError, type NoteGenerator } from '@/notes/generator'

export const MAX_ATTEMPTS = 3

/** A worker that dies mid-step leaves a `running` row; after this it is fair game again. */
const STRANDED_AFTER_MS = 5 * 60_000

export type NoteJobRow = typeof noteJobs.$inferSelect

/**
 * Resolves a job's stored model to a generator. Null means "use the configured default".
 *
 * The drain takes this rather than a ready-made generator because which model to use is a
 * property of the job, not of the worker draining the queue.
 */
export type GeneratorFactory = (model: string | null) => NoteGenerator

/** Exponential with a fifteen-minute ceiling: 30s, 60s, 120s, … */
export function backoffMs(attempts: number): number {
  return Math.min(30_000 * 2 ** Math.max(0, attempts - 1), 15 * 60_000)
}

/**
 * Queue note generation for a capture.
 *
 * Takes `DbClient` rather than `Database` because it is called from inside `syncCapture`'s
 * transaction, so a capture can never be left in `generating` with nothing that will ever
 * generate it — and also called standalone (tests, an explicit regenerate). `DbClient` is the
 * base type both a top-level `Database` and a `db.transaction(...)` callback's handle extend,
 * so either can be passed here with no cast.
 *
 * Re-running it (a sync retry, or an explicit regenerate) resets the job rather than inserting
 * a second one: the unique index would reject the insert, and a stale half-finished job is not
 * what a regenerate means.
 *
 * `options.model` pins the job to one model; omitting it means "whatever the default is when
 * this runs", and a re-queue without it deliberately clears a previous pin.
 */
export async function enqueueNoteJob(
  db: DbClient,
  captureId: string,
  options: { model?: string } = {},
): Promise<void> {
  const fresh = {
    status: 'pending' as const,
    attempts: 0,
    nextAttemptAt: new Date(),
    chunksTotal: 0,
    chunkSummaries: [] as ChunkSummary[],
    model: options.model ?? null,
    lastError: null,
    updatedAt: new Date(),
  }

  await db.insert(noteJobs)
    .values({ captureId, ...fresh })
    .onConflictDoUpdate({ target: noteJobs.captureId, set: fresh })
}

/**
 * Take ownership of one job, or return null if there is nothing to do.
 *
 * Claiming is a select followed by a guarded update rather than `FOR UPDATE SKIP LOCKED`,
 * because the guarded update behaves identically on PGlite and on Neon while the lock hint does
 * not — and a concurrency primitive that only works in production is one the tests cannot
 * check. If two workers race, the second's update matches no row and it simply finds no work.
 */
export async function claimNextJob(db: Database): Promise<NoteJobRow | null> {
  const now = new Date()

  const [candidate] = await db.select().from(noteJobs)
    .where(or(
      and(eq(noteJobs.status, 'pending'), lte(noteJobs.nextAttemptAt, now)),
      and(
        eq(noteJobs.status, 'running'),
        lt(noteJobs.updatedAt, new Date(now.getTime() - STRANDED_AFTER_MS)),
      ),
    ))
    .orderBy(asc(noteJobs.createdAt))
    .limit(1)

  if (!candidate) return null

  const [claimed] = await db.update(noteJobs)
    .set({ status: 'running', updatedAt: new Date() })
    .where(and(eq(noteJobs.id, candidate.id), eq(noteJobs.updatedAt, candidate.updatedAt)))
    .returning()

  return claimed ?? null
}

/**
 * Perform exactly one step of a claimed job.
 *
 * One step is one bounded unit of work — computing chunks, summarising a single chunk, or the
 * final synthesis — so no invocation runs long enough to be cut off by a serverless timeout,
 * and a job that is interrupted resumes at the next unfinished step rather than from scratch.
 */
export async function advanceJob(
  db: Database,
  job: NoteJobRow,
  generator: NoteGenerator,
): Promise<'progressed' | 'done' | 'retry' | 'failed'> {
  const context = await loadContext(db, job.captureId)
  if (!context) {
    await abandon(db, job, 'capture or transcript is missing')
    return 'failed'
  }

  const { type, chunks, vocabulary } = context

  if (chunks.length === 0) {
    await abandon(db, job, 'transcript is empty')
    return 'failed'
  }

  try {
    // Step 1 — count the chunks. No model call, so it is free and always runs first.
    if (job.chunksTotal === 0) {
      await db.update(noteJobs)
        .set({ chunksTotal: chunks.length, status: 'pending', updatedAt: new Date() })
        .where(eq(noteJobs.id, job.id))
      return 'progressed'
    }

    // Step 2 — one chunk per step, but only when there is more than one chunk. A transcript
    // that fits in a single call is better summarised whole than summarised then re-summarised.
    if (chunks.length > 1 && job.chunkSummaries.length < chunks.length) {
      const chunk = chunks[job.chunkSummaries.length]
      const result = await generator.summariseChunk(chunk, vocabulary)
      const summary: ChunkSummary = {
        index: chunk.index,
        startMs: chunk.startMs,
        endMs: chunk.endMs,
        summary: result.summary,
        points: result.points,
      }
      await db.update(noteJobs)
        .set({
          chunkSummaries: [...job.chunkSummaries, summary],
          status: 'pending',
          updatedAt: new Date(),
        })
        .where(eq(noteJobs.id, job.id))
      return 'progressed'
    }

    // Step 3 — produce the notes.
    const sections = chunks.length > 1
      ? await generator.synthesise(type, job.chunkSummaries, vocabulary)
      : await generator.singlePass(type, chunks[0], vocabulary)

    const validated = validateNoteSections(sections)
    if (!validated.ok) {
      // A malformed result is worth one more roll of the dice; the model is not deterministic.
      throw new GenerationError(validated.error, true)
    }

    await db.transaction(async (tx) => {
      await tx.insert(notes).values({
        captureId: job.captureId,
        sections: validated.value,
        model: generator.model,
        promptVersion: PROMPT_VERSION,
      })
      await tx.update(captures)
        .set({ status: 'ready', updatedAt: new Date() })
        .where(eq(captures.id, job.captureId))
      await tx.update(noteJobs)
        .set({ status: 'done', lastError: null, updatedAt: new Date() })
        .where(eq(noteJobs.id, job.id))
    })
    return 'done'
  } catch (error) {
    const retryable = error instanceof GenerationError ? error.retryable : true
    const attempts = job.attempts + 1

    if (!retryable || attempts >= MAX_ATTEMPTS) {
      await abandon(db, job, describe(error))
      return 'failed'
    }

    await db.update(noteJobs)
      .set({
        status: 'pending',
        attempts,
        nextAttemptAt: new Date(Date.now() + backoffMs(attempts)),
        lastError: describe(error),
        updatedAt: new Date(),
      })
      .where(eq(noteJobs.id, job.id))
    return 'retry'
  }
}

/**
 * Work the queue until it is empty or the budget runs out.
 *
 * The budget exists because this runs inside an HTTP request on a platform that kills functions
 * at a fixed wall clock. Returning early with work left is correct — the next caller picks it
 * up — while being killed mid-step is not, because the job would sit in `running` until the
 * stranded-job timeout.
 */
export async function drainNoteJobs(
  db: Database,
  generatorFor: GeneratorFactory,
  options: { budgetMs?: number; maxSteps?: number } = {},
): Promise<{ steps: number; done: number; failed: number }> {
  const deadline = Date.now() + (options.budgetMs ?? 40_000)
  const maxSteps = options.maxSteps ?? 200

  let steps = 0
  let done = 0
  let failed = 0

  while (steps < maxSteps && Date.now() < deadline) {
    const job = await claimNextJob(db)
    if (!job) break

    // Per job, not per drain: an ordinary sync and a user's regenerate can sit in the same
    // queue and must not end up sharing one model.
    const outcome = await advanceJob(db, job, generatorFor(job.model))
    steps += 1
    if (outcome === 'done') done += 1
    if (outcome === 'failed') failed += 1
  }

  return { steps, done, failed }
}

// --- internals -------------------------------------------------------------

interface JobContext {
  type: NoteCaptureType
  chunks: Chunk[]
  vocabulary: string[]
}

async function loadContext(db: Database, captureId: string): Promise<JobContext | null> {
  const [capture] = await db.select().from(captures)
    .where(eq(captures.id, captureId)).limit(1)
  if (!capture) return null

  const [transcript] = await db.select().from(transcripts)
    .where(eq(transcripts.captureId, captureId)).limit(1)
  if (!transcript) return null

  const terms = await db.select().from(vocabularyTerms)
    .where(eq(vocabularyTerms.enabled, true))

  return {
    type: capture.type,
    chunks: chunkTranscript(transcript.segments, transcript.fullText),
    vocabulary: terms.map((t) => t.term),
  }
}

/**
 * Terminal failure. The capture keeps its transcript and becomes `transcript_only` rather than
 * `failed`: a lecture whose notes did not generate is still a lecture the user recorded, and
 * the app offers a regenerate action from this state.
 */
async function abandon(db: Database, job: NoteJobRow, reason: string): Promise<void> {
  await db.transaction(async (tx) => {
    await tx.update(noteJobs)
      .set({
        status: 'failed',
        attempts: job.attempts + 1,
        lastError: reason,
        updatedAt: new Date(),
      })
      .where(eq(noteJobs.id, job.id))
    await tx.update(captures)
      .set({ status: 'transcript_only', updatedAt: new Date() })
      .where(and(
        eq(captures.id, job.captureId),
        inArray(captures.status, ['generating', 'syncing']),
      ))
  })
}

/**
 * A short, operator-facing reason.
 *
 * Truncated and stripped of anything key-shaped, because this string is stored in the database
 * and returned to the device: an SDK error message that happened to quote a header must not
 * become a durable copy of the API key.
 */
function describe(error: unknown): string {
  const raw = error instanceof Error ? error.message : String(error)
  return raw.replace(/sk-[A-Za-z0-9_-]+/g, '[redacted]').slice(0, 400)
}
