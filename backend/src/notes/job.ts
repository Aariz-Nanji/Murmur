import { and, eq, or, lte, lt, asc, inArray, sql } from 'drizzle-orm'
import {
  captures, transcripts, notes, noteJobs, vocabularyTerms, folders,
} from '@/db/schema'
import type { Database, DbClient } from '@/db/client'
import type { ChunkSummary } from '@/db/types'
import { chunkTranscript, type Chunk } from '@/notes/chunking'
import { PROMPT_VERSION, type NoteCaptureType, type NoteSubject } from '@/notes/prompts'
import { validateNoteSections } from '@/notes/validate'
import {
  GenerationError, MAX_GENERATION_MS, GENERATION_PROFILES,
  type NoteGenerator, type GenerationProfile,
} from '@/notes/generator'

/**
 * A budget of three *consecutive* failures at whatever step the job is currently stuck on, not
 * three failures across the job's whole lifetime. `advanceJob` resets `attempts` to 0 on every
 * successful step (chunk-count, per-chunk summarise, terminal synthesis), so a transient failure
 * that is later recovered from does not spend down the same budget a later, unrelated transient
 * failure also draws on. Without that reset, a long chunked job — the ones most expensive to
 * redo — would be the likeliest to be abandoned, since it makes the most model calls and so has
 * the most chances to hit an unlucky, individually-recoverable 429/529 blip. This matters more
 * now that `anthropic.ts` sets `MAX_RETRIES = 0`: the SDK no longer absorbs any of those blips
 * before the job machine sees them.
 */
export const MAX_ATTEMPTS = 3

/**
 * A worker that dies mid-step leaves a `running` row; after this it is fair game again.
 *
 * Exported because it is no longer slack. Under Vercel Hobby a whole step was `MAX_STEP_MS` =
 * 40,000ms against this 300,000ms window and the relationship never needed stating. Under Pro the
 * function ceiling is itself 300,000ms, so "what is left of the ceiling" and "what stays safely
 * inside this window" are different answers and this one binds first — see the chain comment on
 * `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`. A step reserve that approached this number would
 * let a worker that is merely slow be declared dead and its row reclaimed while it is still
 * working, producing two workers generating the same note. `tests/jobRoutes.test.ts` asserts the
 * margin, now once per path.
 *
 * As of 2026-09-17 this is what caps the longest budget the pipeline has. The premium path's
 * `MAX_STEP_MS` is 205,000ms, which is this number less one whole automatic step — the margin
 * floor the chain comment derives — so a premium budget any larger would have to raise *this*
 * constant first. Which is not free in the other direction: it is also how long a genuinely dead
 * worker's row stays unclaimable, and lengthening it lengthens the worst case for every job behind
 * the one that died.
 */
export const STRANDED_AFTER_MS = 5 * 60_000

/**
 * What one step costs in database round trips, on top of its model call: the claim, loading the
 * capture, transcript and vocabulary, and the fenced write (or, on the last step, the transaction
 * that inserts the note, flips the capture and checks the fence together).
 *
 * Unchanged by the move to Vercel Pro, and deliberately so: it measures Postgres, not the
 * platform's patience. A bigger function ceiling does not make a round trip slower.
 */
export const STEP_DB_OVERHEAD_MS = 5_000

/**
 * Build a per-profile record by mapping over `GENERATION_PROFILES`, so a path added to the seam
 * cannot be silently left out of one of the job machine's budgets.
 *
 * A literal `{ automatic: …, premium: … }` annotated `Record<GenerationProfile, number>` would
 * also fail to compile on a new path, which is the right forcing function for a number somebody
 * has to *decide* — `MAX_GENERATION_MS` is written that way for exactly that reason. It is the
 * wrong shape for a number that is *derived*: there is nothing to decide about a new path's step
 * reserve, and making someone retype the same addition is how the two entries drift apart.
 */
function byProfile(of: (profile: GenerationProfile) => number): Record<GenerationProfile, number> {
  return Object.fromEntries(
    GENERATION_PROFILES.map((profile) => [profile, of(profile)]),
  ) as Record<GenerationProfile, number>
}

/**
 * The worst case for one whole step, model call included — **per path**, because
 * `MAX_GENERATION_MS` is per path.
 *
 * `drainNoteJobs` reserves this much before it starts a step, so a step that runs its full
 * length finishes inside the budget rather than being cut off by the platform halfway through —
 * which would strand the claimed row in `running` for `STRANDED_AFTER_MS`, the exact outcome the
 * budget exists to prevent. Checking only that the deadline has not *already* passed is not
 * enough, because the budget is checked between steps and never during one.
 *
 * Because the drain reserves it *per step*, this number is also the drain's granularity: an
 * invocation fits `⌊DRAIN_BUDGET_MS / MAX_STEP_MS[p]⌋` steps of path `p` in the worst case —
 * three for `automatic` (six to eight at measured step cost) and one for `premium`. That is the
 * second reason it is not simply "whatever is left of the budget" — sized that way it would fit
 * exactly one step per invocation on every path, which is what Hobby's 60s ceiling forced and what
 * Pro's 300s exists to stop forcing.
 *
 * **A drain cannot know which of these applies until it has claimed a row**, and by then it has
 * already committed. That is the whole difficulty two budgets create, and the loop below resolves
 * it by making the claim itself refuse rows it cannot afford rather than reserving one number for
 * everything. See `claimNextJob` and `drainNoteJobs`.
 *
 * Derived, not chosen: see the arithmetic on `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`, which
 * runs from the function ceiling to `DRAIN_BUDGET_MS`, and separately up through each entry of
 * `MAX_GENERATION_MS` to this. The numbers only make sense together.
 */
export const MAX_STEP_MS = byProfile((profile) => MAX_GENERATION_MS[profile] + STEP_DB_OVERHEAD_MS)

/**
 * How long one request may spend working the queue, measured from the top of the handler.
 *
 * A caller that has already spent part of the request on something else subtracts what it has
 * spent, so the deadline is always `startedAt + DRAIN_BUDGET_MS` no matter where in the handler
 * the drain begins. The gap between this and `MAX_STEP_MS` is therefore not slack — it is a
 * budget in its own right, and since 2026-09-17 there are two of them:
 *
 *   DRAIN_BUDGET_MS − MAX_STEP_MS.automatic = 195_000ms
 *   DRAIN_BUDGET_MS − MAX_STEP_MS.premium   =  85_000ms
 *
 * is exactly how long a caller may take before the drain can no longer fit a step *of that kind*
 * and stops claiming that kind of row. 195_000 is the one that describes a caller's real deadline,
 * because a drain that can no longer afford a premium step can still work the automatic queue and
 * usually will; 85_000 only decides whether one particular row is claimable this time round.
 *
 * `/api/jobs/run` spends only an auth query and is never near either. The `after()` drain on
 * `/api/captures` spends a whole sync first — for a 90-minute lecture, a transaction carrying a
 * multi-hundred-KB transcript against a pool that may have to cold-connect. On Vercel Hobby this
 * gap was ten seconds and that sync could genuinely exceed it, which made the eager drain a fast
 * path rather than the mechanism. At 195 seconds it is no longer a plausible limit; the eager
 * drain now runs, and runs several steps. When it still cannot, claiming nothing is the *correct*
 * answer rather than a missed opportunity — the alternative is starting a step the platform will
 * kill halfway through, which strands the row — and the next `/api/jobs/run` picks the job up. See
 * the note on `after()` in `app/api/captures/route.ts`.
 *
 * Derived from the function ceiling: 300_000 (Vercel Pro's kill; 60_000 on Hobby until
 * 2026-09-16) less 5_000 of cold start and 5_000 of response-flush margin. The full chain is on
 * `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`.
 */
export const DRAIN_BUDGET_MS = 290_000

/**
 * How many times in a row `drainNoteJobs` will retry after `claimNextJob` returns null before
 * concluding the queue is actually empty. See the comment on the loop for why one null is not
 * enough to conclude that.
 */
const MAX_CONSECUTIVE_MISSES = 3

/**
 * What to tell a caller to wait when the only work left is held by another worker.
 *
 * There is no way to know when that worker will release the row: its step is bounded by
 * `MAX_STEP_MS`, but a typical model call finishes in a fraction of that and the row goes back to
 * `pending` immediately. So the honest answer is "soon, ask again" rather than a derived number,
 * and the cost of asking is an auth query and this count — no model call, no money.
 *
 * Sized at about `MAX_STEP_MS.automatic / 8`, which is the ratio it has always had (5,000 against
 * a 40,000ms step under Vercel Hobby): short enough to pick the job up promptly when the holder
 * finishes early, long enough that waiting out a full-length step costs single-digit requests.
 * Holding the *number* at 5,000 while the step went to 95,000 on 2026-09-16 would have quietly
 * turned that into nineteen, and the phone spends an iteration of `NoteQueueBounds.maxIterations`
 * on each one — so this constant is part of the chain even though it never touches the function
 * ceiling directly.
 *
 * **Keyed to the automatic step, not the premium one**, now that the two differ. `queueOutlook`
 * cannot see which path the held row is on — it counts rows, and adding a per-row answer here
 * would tell the phone how long to wait for work it has no other business knowing about. The
 * automatic step is the right one to key to because it is the step a caller is overwhelmingly
 * likely to be waiting out: every recording produces one, a regenerate happens when somebody taps.
 * Waiting out a full-length *premium* step at this interval costs ⌈205,000 / 12,000⌉ = 18 polls,
 * which the phone's 24 iterations cover — asserted in `NotesAPITests`, because that margin is the
 * one thing the two-budget split spends on the client. At measured premium step cost (19.2s–42.9s
 * on `claude-opus-5`, 2026-09-16) it is two to four.
 */
export const HELD_JOB_POLL_MS = 12_000

/** What is left in the queue once a drain has done what it can. */
export type QueueOutlook = {
  /** Jobs neither done nor abandoned, whoever currently holds them. */
  outstanding: number
  /** How long before the earliest of them could be worked. Null when nothing is outstanding. */
  retryInMs: number | null
}

/**
 * Look at what the queue still owes, independently of what this drain managed to do.
 *
 * This exists because the counts a drain returns cannot answer the question its caller actually
 * has. `{steps:0, done:0, failed:0}` is returned both when the queue is empty and when every
 * claim attempt lost a race to another worker — and losing that race is the *ordinary* case on
 * this deployment, because `/api/captures` fires an eager drain that holds a row `running` for up
 * to `MAX_STEP_MS` while the phone is nudging at the same moment. A client timing around that
 * ambiguity has to guess a delay; a client told `outstanding` does not have to guess at all.
 *
 * `running` rows count as outstanding. They are work that is not finished, and whether this
 * worker or another one finishes them makes no difference to a caller deciding whether to ask
 * again.
 */
export async function queueOutlook(db: Database): Promise<QueueOutlook> {
  const rows = await db.select({
    status: noteJobs.status,
    nextAttemptAt: noteJobs.nextAttemptAt,
  }).from(noteJobs).where(inArray(noteJobs.status, ['pending', 'running']))

  if (rows.length === 0) return { outstanding: 0, retryInMs: null }

  const now = Date.now()
  const waits = rows.map((row) => row.status === 'running'
    // Held by someone. `nextAttemptAt` says nothing about when they will be done with it.
    ? HELD_JOB_POLL_MS
    // Pending: `nextAttemptAt` is the backoff gate, and zero means claimable right now.
    : Math.max(0, row.nextAttemptAt.getTime() - now))

  return { outstanding: rows.length, retryInMs: Math.min(...waits) }
}

export type NoteJobRow = typeof noteJobs.$inferSelect

/**
 * Resolves a job's stored model and path to a generator. A null model means "use the configured
 * default".
 *
 * The drain takes this rather than a ready-made generator because both arguments are properties
 * of the job, not of the worker draining the queue: an ordinary sync and a user's regenerate can
 * sit in the same queue and share neither a model nor an effort level.
 *
 * `profile` is a second parameter rather than something the factory infers from `model`, and that
 * is the whole point — see `GenerationProfile` in `notes/generator.ts`. Passing the row's two
 * fields through separately is also what keeps a third path from needing this signature changed.
 */
export type GeneratorFactory = (
  model: string | null, profile: GenerationProfile,
) => NoteGenerator

/**
 * Thrown when a fenced write matches no row: this worker's view of the job (`job.version`,
 * captured at its last claim or its last successful write) is no longer the current one, so
 * some other write — a fresher claim, a reclaim, or a re-sync's reset — has already changed the
 * row. This is a lost-race signal, not a model or generation failure: the worker that actually
 * owns the row now has already decided, or is deciding, its fate, so this worker must not also
 * consume a retry attempt or move the capture to `transcript_only` on top of that.
 */
class LostOwnershipError extends Error {}

/** Exponential with a fifteen-minute ceiling: 30s, 60s, 120s, … */
export function backoffMs(attempts: number): number {
  return Math.min(30_000 * 2 ** Math.max(0, attempts - 1), 15 * 60_000)
}

/**
 * Why a note job is being queued. There is no default, because the two answers behave
 * differently and picking the wrong one silently destroys either work or correctness.
 *
 * `transcript-changed` — a sync (first or repeat) has just written a transcript. Whatever a
 * job already knew about this capture describes a document that may no longer exist, so the job
 * is reset unconditionally: chunk count cleared, banked chunk summaries discarded, attempts and
 * backoff rewound, model pin cleared. A running worker's belief about the row is exactly what is
 * being invalidated, so this path deliberately ignores the job's current state.
 *
 * `user-requested` — somebody pressed regenerate. The transcript is unchanged, so an unfinished
 * job is *already doing the thing being asked for*, only on a different model. Resetting it
 * would throw away chunk summaries that have already been paid for, on a lecture that may be six
 * calls in, and restart from zero. So this path leaves a `pending`/`running` job alone and says
 * so. Once that job reaches `done` or `failed` the same request resets it, which is the moment a
 * user asking for "better notes" can be honoured without destroying anything.
 */
export type EnqueueReason = 'transcript-changed' | 'user-requested'

/**
 * What `enqueueNoteJob` did.
 *
 * `already-queued` is not a failure and not a no-op to be papered over: it is the answer that
 * lets the regenerate route tell the user "a version is already on its way" instead of silently
 * charging them for a restart they did not ask for.
 */
export type EnqueueOutcome =
  | { outcome: 'queued' }
  | { outcome: 'reset' }
  | { outcome: 'already-queued'; model: string | null }

/** Statuses that mean a job is unfinished and something will still work on it. */
const UNFINISHED: readonly ('pending' | 'running')[] = ['pending', 'running']

/**
 * Queue note generation for a capture.
 *
 * Takes `DbClient` rather than `Database` because it is called from inside `syncCapture`'s
 * transaction, so a capture can never be left in `generating` with nothing that will ever
 * generate it — and also called standalone (tests, an explicit regenerate). `DbClient` is the
 * base type both a top-level `Database` and a `db.transaction(...)` callback's handle extend,
 * so either can be passed here with no cast.
 *
 * Re-running it resets the job rather than inserting a second one: the unique index would reject
 * the insert, and a stale half-finished job is not what a re-sync means. Whether it resets at all
 * depends on `options.reason` — see `EnqueueReason`, which is required precisely so that a future
 * call site has to decide rather than inherit whichever behaviour happened to be the default.
 *
 * `options.model` pins the job to one model; omitting it means "whatever the default is when
 * this runs", and a reset without it deliberately clears a previous pin. `options.profile` says
 * which path queued it and so how hard the model is asked to think; omitting it means the
 * automatic pass, and a reset without it deliberately clears a previous premium pin for the same
 * reason.
 *
 * The reset write is deliberately unguarded by the optimistic fence the rest of this module uses
 * (see `fencedUpdate`): a re-sync must always be able to reset the job regardless of what a
 * running worker currently believes about it. It still *bumps* `version`, because invalidating
 * that belief is precisely what makes any in-flight worker's next write no-op instead of
 * resurrecting the state this reset just cleared.
 *
 * The `user-requested` path's read-then-write is not fenced either, and does not need to be. The
 * worst a lost race can do is reset a job that became unfinished between the read and the write —
 * i.e. behave exactly as this function did before the distinction existed — and the window is one
 * statement wide against a button a human presses. The expensive case this exists to prevent is
 * the *steady* state: a job that is visibly six chunks into a 90-minute lecture, which is
 * minutes long, not milliseconds.
 */
export async function enqueueNoteJob(
  db: DbClient,
  captureId: string,
  options: { model?: string; profile?: GenerationProfile; reason: EnqueueReason },
): Promise<EnqueueOutcome> {
  if (options.reason === 'user-requested') {
    const [existing] = await db.select({
      status: noteJobs.status,
      model: noteJobs.model,
    }).from(noteJobs).where(eq(noteJobs.captureId, captureId)).limit(1)

    if (existing && UNFINISHED.includes(existing.status as 'pending' | 'running')) {
      return { outcome: 'already-queued', model: existing.model }
    }
  }

  const fresh = {
    status: 'pending' as const,
    attempts: 0,
    nextAttemptAt: new Date(),
    chunksTotal: 0,
    chunkSummaries: [] as ChunkSummary[],
    model: options.model ?? null,
    // Defaulted rather than required, and the default is the cheap path on purpose: a reset must
    // put the row back to what an *unasked-for* generation is worth. A `transcript-changed` reset
    // of a job a user had queued as premium is not still premium — the notes that person rejected
    // no longer exist, and the transcript underneath them has been replaced.
    profile: options.profile ?? 'automatic',
    lastError: null,
    updatedAt: new Date(),
  }

  const [row] = await db.insert(noteJobs)
    .values({ captureId, ...fresh })
    .onConflictDoUpdate({
      target: noteJobs.captureId,
      set: { ...fresh, version: sql`${noteJobs.version} + 1` },
    })
    .returning({ version: noteJobs.version })

  // `version` is only ever zero on a row this statement just inserted; the conflict path always
  // increments it. Cheaper and more truthful than a second round trip to ask.
  return { outcome: row && row.version === 0 ? 'queued' : 'reset' }
}

/**
 * Take ownership of one job the caller has room to finish, or return null if there is none.
 *
 * This is a plain select followed by a guarded update rather than `FOR UPDATE SKIP LOCKED` —
 * not because PGlite cannot run that (it is a real Postgres and honours the lock hint fine),
 * but because PGlite cannot hold two concurrent sessions, so neither approach can actually be
 * exercised as a concurrency test here regardless of which is chosen. The guarded update is
 * used because it is the same optimistic-fencing idiom the rest of this module uses (see
 * `fencedUpdate`): a losing claim's update simply matches no row, exactly like a losing write
 * later in the job's life does.
 *
 * **`affordable` is what makes two step budgets safe**, and it is a parameter rather than
 * something the caller filters afterwards because there is no afterwards: by the time a row has
 * been claimed it is `running`, and a caller that then discovered it could not afford the step
 * would have to either run it anyway past its deadline or put the row back — and putting it back
 * means a write, a version bump, and a job that looks like it failed at something.
 *
 * Since `MAX_STEP_MS` became one number per path, "is there room for a step?" has no answer until
 * the row's `profile` is known, and the row's profile is known only *from* the claim. Pushing the
 * question into the claim's own `WHERE` is what breaks that circle: the caller says which paths it
 * can still afford, and a row outside that set is not a candidate at all. The ordering is
 * unchanged within the set, so a queue holding both kinds is still worked oldest-first among the
 * rows this caller can actually finish.
 *
 * Defaults to every path, for a caller with no deadline — the tests, and anything that claims
 * outside a drain. Passing an empty set is answered null rather than by an empty `IN ()`, which is
 * not valid SQL and which drizzle would otherwise have to be trusted to special-case.
 */
export async function claimNextJob(
  db: Database,
  affordable: readonly GenerationProfile[] = GENERATION_PROFILES,
): Promise<NoteJobRow | null> {
  if (affordable.length === 0) return null

  const now = new Date()

  const [candidate] = await db.select().from(noteJobs)
    .where(and(
      inArray(noteJobs.profile, [...affordable]),
      or(
        and(eq(noteJobs.status, 'pending'), lte(noteJobs.nextAttemptAt, now)),
        and(
          eq(noteJobs.status, 'running'),
          // `updatedAt` is the liveness signal — "when did a worker last touch this?" — which is
          // all it is used for now that `version` is the ownership fence. An inexact comparison is
          // fine here: this is a `lt` against a five-minute-old moment, not an equality test.
          lt(noteJobs.updatedAt, new Date(now.getTime() - STRANDED_AFTER_MS)),
        ),
      ),
    ))
    .orderBy(asc(noteJobs.createdAt))
    .limit(1)

  if (!candidate) return null

  const [claimed] = await db.update(noteJobs)
    .set({ status: 'running', version: candidate.version + 1, updatedAt: new Date() })
    .where(and(eq(noteJobs.id, candidate.id), eq(noteJobs.version, candidate.version)))
    .returning()

  return claimed ?? null
}

/**
 * Perform exactly one step of a claimed job.
 *
 * One step is one bounded unit of work — computing chunks, summarising a single chunk, or the
 * final synthesis — so no invocation runs long enough to be cut off by a serverless timeout,
 * and a job that is interrupted resumes at the next unfinished step rather than from scratch.
 *
 * Every write to `noteJobs` below goes through `fencedUpdate`, gated on the `job.version`
 * this call started with. This function enforces no clock of its own: a step's ceiling is
 * `MAX_GENERATION_MS[job.profile]`, which the generator imposes on its own call — it was built
 * for that path, by `generatorFor` — and which `drainNoteJobs` reserved before it claimed this
 * row at all, so a step cannot outlive either the function or `claimNextJob`'s stranded-job
 * window. Both halves are keyed to the same profile, which is the property that makes the two
 * budgets safe: a generator built for one path can never be handed a step reserved for the other.
 * The fence does not depend on any of that holding — a
 * worker that stalls past that window and gets reclaimed would otherwise overwrite
 * whatever the reclaiming worker did in the meantime with stale data when it finally returns;
 * with the fence, that late write simply matches no row.
 */
export async function advanceJob(
  db: Database,
  job: NoteJobRow,
  generator: NoteGenerator,
): Promise<'progressed' | 'done' | 'retry' | 'failed'> {
  const context = await loadContext(db, job.captureId)
  if (!context) {
    const abandoned = await tryAbandon(db, job, 'capture or transcript is missing')
    return abandoned ? 'failed' : 'progressed'
  }

  const { type, subject, chunks, vocabulary } = context

  if (chunks.length === 0) {
    const abandoned = await tryAbandon(db, job, 'transcript is empty')
    return abandoned ? 'failed' : 'progressed'
  }

  try {
    // A re-sync can replace the transcript while this job is mid-flight — `enqueueNoteJob`
    // resets the row when that happens, but a step already holding an older `job` snapshot has
    // no way to know that from its own fields. A stored chunk count that disagrees with a fresh
    // chunking of the *current* transcript means the summaries already banked on this job
    // describe a document that is gone: cheaper to restart the per-chunk phase than to
    // synthesise notes about a transcript the user no longer has. This is a read-side check,
    // not a write race, so it catches the mismatch even when nothing else is currently
    // contending for this row.
    if (job.chunksTotal !== 0 && job.chunksTotal !== chunks.length) {
      await fencedUpdate(db, job, {
        chunksTotal: 0,
        chunkSummaries: [] as ChunkSummary[],
        status: 'pending',
      })
      return 'progressed'
    }

    // Step 1 — count the chunks. No model call, so it is free and always runs first.
    if (job.chunksTotal === 0) {
      await fencedUpdate(db, job, {
        chunksTotal: chunks.length,
        status: 'pending',
        // Progress resets the attempt budget — see the comment on `MAX_ATTEMPTS`. This step
        // never fails on its own (no model call), but it can still run right after a retry from
        // a later step, and that retry's `attempts`/`lastError` must not survive past the point
        // where the job has moved on.
        attempts: 0,
        lastError: null,
      })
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
      await fencedUpdate(db, job, {
        chunkSummaries: [...job.chunkSummaries, summary],
        status: 'pending',
        // See the chunk-count step above: a successful step resets the attempt budget rather
        // than letting it accumulate across the job's whole lifetime.
        attempts: 0,
        lastError: null,
      })
      return 'progressed'
    }

    // Step 3 — produce the notes.
    const produced = chunks.length > 1
      ? await generator.synthesise(type, job.chunkSummaries, vocabulary, subject)
      : await generator.singlePass(type, chunks[0], vocabulary, subject)

    const validated = validateNoteSections(produced.sections)
    if (!validated.ok) {
      // A malformed result is worth one more roll of the dice; the model is not deterministic.
      throw new GenerationError(validated.error, true)
    }

    await db.transaction(async (tx) => {
      await tx.insert(notes).values({
        captureId: job.captureId,
        sections: validated.value,
        // What answered, not what was asked. A provider can serve the request on a different
        // model than the one requested (`anthropic.ts` opts into server-side fallback), and the
        // iOS detail screen renders this string as "Generated by {model}" — an attribution that
        // says Sonnet when Opus answered, or the reverse, makes the whole cheap-by-default /
        // premium-on-regenerate distinction unverifiable to the user. `generator.model` is the
        // fallback for providers that do not report a model at all.
        model: produced.model ?? generator.model,
        promptVersion: PROMPT_VERSION,
      })
      await tx.update(captures)
        .set({ status: 'ready', updatedAt: new Date() })
        .where(eq(captures.id, job.captureId))

      // The fence is checked last, inside the same transaction as the note insert and the
      // capture update, and *after* both — so that if it fails, throwing rolls all three back
      // together. Checking the fence first and skipping the writes on failure would still leave
      // a window: the fence and the writes would not be atomic with each other, only each with
      // itself. Fencing only the job update and letting the note insert stand regardless is
      // exactly the gap that produces an orphan `notes` row (there is no unique index on
      // `notes.captureId` — versioning is deliberate — so nothing else would catch it).
      const landed = await fencedUpdate(tx, job, { status: 'done', attempts: 0, lastError: null })
      if (!landed) {
        throw new LostOwnershipError('lost ownership of the note job before it could be marked done')
      }
    })
    return 'done'
  } catch (error) {
    if (error instanceof LostOwnershipError) {
      // Nothing of this worker's actually landed — the fence guarantees that — so there is
      // nothing to report beyond "someone else has this now, move on." Falling through to the
      // generic retryable-error handling below would still be *safe* (its own write is fenced
      // the same way, so it would also no-op), but it would misreport the outcome as `retry` or
      // `failed` and, on the failed path, spend a real attempt this worker never made.
      return 'progressed'
    }

    return recordStepFailure(db, job, error)
  }
}

/**
 * What a claimed job's failure costs it: one attempt and a backoff, or abandonment once the
 * budget is spent or the failure is one retrying cannot fix.
 *
 * Extracted from `advanceJob`'s catch block — unchanged, and still its only failure path — so
 * that `drainNoteJobs` can put a *pre*-step failure through the identical policy. The alternative
 * was a second, subtly different set of rules for jobs that fail before the model is ever called,
 * which is exactly how a codebase ends up with two retry policies that disagree about the same
 * row. Whatever writes here, the row leaves `running`, under the fence.
 */
async function recordStepFailure(
  db: Database, job: NoteJobRow, error: unknown,
): Promise<'progressed' | 'retry' | 'failed'> {
  const retryable = error instanceof GenerationError ? error.retryable : true
  const attempts = job.attempts + 1

  if (!retryable || attempts >= MAX_ATTEMPTS) {
    const abandoned = await tryAbandon(db, job, describe(error))
    return abandoned ? 'failed' : 'progressed'
  }

  const retried = await fencedUpdate(db, job, {
    status: 'pending',
    attempts,
    nextAttemptAt: new Date(Date.now() + backoffMs(attempts)),
    lastError: describe(error),
  })
  return retried ? 'retry' : 'progressed'
}

/**
 * Work the queue until it is empty or the budget runs out.
 *
 * The budget exists because this runs inside an HTTP request on a platform that kills functions
 * at a fixed wall clock. Returning early with work left is correct — the next caller picks it
 * up — while being killed mid-step is not, because the job would sit in `running` until the
 * stranded-job timeout.
 *
 * Which is why the budget is not merely "has the deadline passed?": it is checked between steps
 * and never during one, so a step started with a second to spare would run to whatever length it
 * likes past the deadline. A step is started only when there is room to *finish* one —
 * `options.stepMs`, defaulting to `MAX_STEP_MS` — which bounds the whole drain by `budgetMs`
 * however long an individual step turns out to take.
 *
 * `options.stepMs` is an option rather than a constant because the worst case belongs to the
 * generator, not to the queue: a test double that makes no network call finishes a step in
 * microseconds and has no reason to reserve half a minute for one. Production callers omit it
 * and get the real ceiling. A number given here applies to every path — a fake generator is as
 * fast on one as on the other.
 *
 * **How the reservation survives two step budgets.** `MAX_STEP_MS` is per path, and a drain does
 * not learn a job's path until it has claimed the job, at which point the row is already `running`
 * and the decision is already made. Three ways out, and only one of them is honest about both
 * paths:
 *
 *   - *Reserve the largest for everything.* Simple, and it costs the automatic path its whole
 *     reason for being on Vercel Pro: at a 205,000ms reserve an invocation fits one step instead of
 *     three, so a 90-minute lecture goes back to needing a nudge per model call. Paying that on
 *     every recording to accommodate a path that runs when somebody taps is the wrong way round.
 *   - *Peek at the head of the queue, then reserve, then claim.* Racy in a way that is invisible
 *     until it matters: between the peek and the claim another worker can take that row, and this
 *     one then claims a *different* row under a reserve chosen for the row it did not get. The
 *     failure is a premium step started with an automatic step's worth of time — precisely the
 *     stranding the reserve exists to prevent, now with a read that looked like a safeguard.
 *   - *Let the claim refuse what the caller cannot afford*, which is what this does. The loop
 *     computes which paths still fit in the time left and passes them to `claimNextJob`, whose
 *     `WHERE` excludes the rest. There is no window: the set is part of the same statement that
 *     takes ownership.
 *
 * What that costs is strict queue order *across* paths, and it is worth being explicit about it: a
 * drain with 150,000ms left skips a premium job at the head and works an automatic one behind it,
 * rather than idling for 150 seconds and claiming nothing. The premium job is not starved — every
 * `/api/jobs/run` begins with the whole `DRAIN_BUDGET_MS`, so the very next invocation can afford
 * it and, being oldest, takes it first. Starvation would need every invocation to arrive late,
 * which only the eager `after()` drain can do and only behind an unusually slow sync.
 */
export async function drainNoteJobs(
  db: Database,
  generatorFor: GeneratorFactory,
  options: { budgetMs?: number; maxSteps?: number; stepMs?: number } = {},
): Promise<{ steps: number; done: number; failed: number } & QueueOutlook> {
  const deadline = Date.now() + (options.budgetMs ?? DRAIN_BUDGET_MS)
  const maxSteps = options.maxSteps ?? 200
  const stepMs = options.stepMs === undefined
    ? MAX_STEP_MS
    : byProfile(() => options.stepMs as number)

  let steps = 0
  let done = 0
  let failed = 0
  let consecutiveMisses = 0

  while (steps < maxSteps) {
    // Recomputed every pass rather than hoisted, because the answer changes as the drain spends
    // its budget: an invocation that could afford anything on its first step routinely affords
    // only automatic work by its third. An empty set is the loop's real stopping condition — it
    // says there is no longer room to finish a step of *any* kind, which is the generalisation of
    // the old `Date.now() + stepMs <= deadline`.
    const remaining = deadline - Date.now()
    const affordable = GENERATION_PROFILES.filter((profile) => stepMs[profile] <= remaining)
    if (affordable.length === 0) break

    const job = await claimNextJob(db, affordable)
    if (!job) {
      // `claimNextJob` returning null conflates three different things: the queue is genuinely
      // empty, its one candidate was claimed by another worker between its select and its update,
      // or everything left is on a path this drain can no longer afford. Treating every null as
      // "queue empty" would let a lost race here silently strand other pending jobs behind it for
      // the rest of this drain. Retrying is bounded rather than unconditional so a queue that
      // really is empty does not spin re-checking itself — and the third case, which cannot
      // resolve itself inside this invocation, costs at most `MAX_CONSECUTIVE_MISSES` selects
      // before the loop gives up. Not worth a fourth branch: the third case is rare, the selects
      // are indexed and free next to a model call, and a bounded re-check is the *right* answer
      // anyway, since another worker can enqueue something affordable in the meantime.
      consecutiveMisses += 1
      if (consecutiveMisses >= MAX_CONSECUTIVE_MISSES) break
      continue
    }
    consecutiveMisses = 0

    // Per job, not per drain: an ordinary sync and a user's regenerate can sit in the same
    // queue and must not end up sharing one model — or one effort level. Both come off the row,
    // written when the job was queued, because the request that made the choice is long gone.
    //
    // The factory can throw, and the row is already `running` by the time it does. With two
    // providers that is no longer a "this deployment was never configured" edge case the
    // endpoints' pre-check covers: both keys can be present when a job is queued and one of them
    // gone by the time it runs — a rotation typo'd, a `vercel env rm`, a preview deployment
    // missing the variable. The pre-check at `/api/jobs/run` asks about the *default* path and
    // truthfully reports ready, because that path is; it is this job's pinned model that has no
    // client. Letting the throw escape would take the whole drain with it (its contract is to
    // return counts), leave this row `running` for the five-minute stranded window, and do it
    // again on every poll — and, because the eager `after()` drain works the same queue, an
    // unrelated user's sync would claim the same poisoned job and strand on it too.
    //
    // So it is caught and put through the same failure policy a failed *step* gets: one attempt
    // and a backoff, then abandonment. Retrying is right because the fault is a deployment's and
    // not the job's — a key restored within the backoff is picked up with nothing lost — and
    // bounding it is right because nothing here can fix itself: after `MAX_ATTEMPTS` the capture
    // becomes `transcript_only` with the missing variable named in `last_error`, and the user
    // gets the regenerate button back. Terminal-and-visible beats queued-forever-and-silent.
    let generator: NoteGenerator
    try {
      generator = generatorFor(job.model, job.profile)
    } catch (error) {
      // Counted as a step: it consumed a claim and a write, and counting it is what keeps
      // `maxSteps` bounding the loop when every job in the queue is poisoned the same way.
      const failure = await recordStepFailure(db, job, error)
      steps += 1
      if (failure === 'failed') failed += 1
      continue
    }

    const outcome = await advanceJob(db, job, generator)
    steps += 1
    if (outcome === 'done') done += 1
    if (outcome === 'failed') failed += 1
  }

  // Asked after the loop, so it describes what is left rather than what was there on arrival.
  // One extra query per drain, and it is what makes a caller's "should I ask again?" a fact
  // rather than a guess — see `queueOutlook`.
  return { steps, done, failed, ...(await queueOutlook(db)) }
}

// --- internals -------------------------------------------------------------

interface JobContext {
  type: NoteCaptureType
  /**
   * What is taught in the folder this recording is filed in, or null for none.
   *
   * **A capture's subject is its folder's subject at the moment the notes are generated** — read
   * here, on the job's own run, rather than copied onto the capture when it was filed. That is the
   * whole of the rule, and both halves of it matter: a folder set to maths *after* a lecture was
   * recorded shapes that lecture's next generation, and a folder whose subject changes after notes
   * exist changes nothing at all, because `notes` is append-only and this function is never
   * reached again unless somebody asks for a regeneration.
   */
  subject: NoteSubject | null
  chunks: Chunk[]
  vocabulary: string[]
}

async function loadContext(db: Database, captureId: string): Promise<JobContext | null> {
  const [capture] = await db.select().from(captures)
    .where(eq(captures.id, captureId)).limit(1)
  if (!capture) return null

  // A second query rather than a join, and only when the capture is actually filed. An unfiled
  // recording — the state every capture starts in — has no folder to ask, so the common case pays
  // nothing, and a left join would have had to be spelled out column by column to avoid dragging
  // two whole rows back for one nullable enum.
  const folder = capture.folderId
    ? (await db.select({ subject: folders.subject }).from(folders)
      .where(eq(folders.id, capture.folderId)).limit(1))[0]
    : undefined

  const [transcript] = await db.select().from(transcripts)
    .where(eq(transcripts.captureId, captureId)).limit(1)
  if (!transcript) return null

  const terms = await db.select().from(vocabularyTerms)
    .where(eq(vocabularyTerms.enabled, true))

  return {
    type: capture.type,
    // `?? null`, so "no folder" and "a folder with no subject" reach the generator as the same
    // thing — which they are: both mean the general note template.
    subject: folder?.subject ?? null,
    chunks: chunkTranscript(transcript.segments, transcript.fullText),
    vocabulary: terms.map((t) => t.term),
  }
}

/**
 * Update the note-job row, but only if it is still owned by the worker that read `job` — i.e.
 * only if nothing has written to this row since. Every write in this module goes through this,
 * so a worker whose step outlives the stranded-job window and gets reclaimed mid-step can never
 * clobber the reclaiming worker's progress with stale data: its update matches no row instead.
 *
 * The fence is `job.version`, the counter `claimNextJob` (or this worker's own previous fenced
 * write) left on the row at the moment its view of it was last known-current. Every write here
 * matches on that value and sets `version + 1`, so exactly one of any set of writers holding the
 * same view can win, and a worker that lost the row learns so on its very next write.
 *
 * The fence was once `job.updatedAt`, which was wrong twice over — a row whose `updated_at` came
 * from the column default stores microseconds that Drizzle's millisecond `toISOString()` can
 * never match, making the row permanently unfenceable and, at the head of the queue, stalling
 * every drain; and two writes inside one millisecond both satisfied it. See the `version` column
 * in `db/schema.ts`. An integer counter has neither problem. `updatedAt` is still written on
 * every call below because `claimNextJob` needs it to detect a stranded worker.
 *
 * Takes `DbClient` rather than `Database` so it can be called with a `db.transaction(...)`
 * handle too — the success path needs the fence check to share a transaction with the `notes`
 * insert it must be able to roll back.
 *
 * Returns whether the write landed. Most callers can treat `false` as a no-op: it means some
 * other write already changed this row, which is exactly the condition the fence exists to
 * detect, and this worker's remaining state is already moot as a result.
 */
async function fencedUpdate(
  db: DbClient,
  job: NoteJobRow,
  values: Partial<typeof noteJobs.$inferInsert>,
): Promise<boolean> {
  const [updated] = await db.update(noteJobs)
    .set({ ...values, version: job.version + 1, updatedAt: new Date() })
    .where(and(eq(noteJobs.id, job.id), eq(noteJobs.version, job.version)))
    .returning()
  return !!updated
}

/**
 * Terminal failure. The capture keeps its transcript rather than becoming `failed`: a lecture
 * whose notes did not generate is still a lecture the user recorded, and the app offers a
 * regenerate action from this state.
 *
 * Which state it keeps depends on whether the capture already has notes, and that distinction is
 * the difference between a truthful screen and a silent one. A *first* generation that gives up
 * leaves a capture with a transcript and nothing else, which is what `transcript_only` means. A
 * failed **re**generation leaves a capture whose existing notes are untouched and perfectly good
 * — calling that `transcript_only` is simply false, and it is false in the direction that hides
 * the failure: the row reads exactly as it did before the button was pressed, notes badge and
 * all, so nothing anywhere says the attempt happened. It goes back to `ready`, and the reason is
 * carried separately by `describeNoteFailure` (notes/failure.ts) off this job's `last_error`,
 * which `getCapture` and `listCaptures` surface as `noteFailure`.
 *
 * The job update is fenced, and the capture update is inside the same transaction and after it,
 * so a stale worker that has already lost ownership of the job can never flip a capture that a
 * fresher worker is still legitimately working on (or has already finished) underneath it.
 * Throws `LostOwnershipError` on a lost fence, rather than silently skipping the capture update,
 * so the whole transaction — including whatever the caller already decided to do with the
 * failure — rolls back cleanly; see `tryAbandon`.
 */
async function abandon(db: Database, job: NoteJobRow, reason: string): Promise<void> {
  await db.transaction(async (tx) => {
    const landed = await fencedUpdate(tx, job, {
      status: 'failed',
      attempts: job.attempts + 1,
      lastError: reason,
    })
    if (!landed) {
      throw new LostOwnershipError('lost ownership of the note job before it could be marked failed')
    }

    // Read inside the transaction, after the fence: a note inserted by the worker that took this
    // row away would otherwise be missed, and the capture demoted out from under it.
    const [existingNote] = await tx.select({ id: notes.id }).from(notes)
      .where(eq(notes.captureId, job.captureId)).limit(1)

    await tx.update(captures)
      .set({
        status: existingNote ? 'ready' : 'transcript_only',
        updatedAt: new Date(),
      })
      .where(and(
        eq(captures.id, job.captureId),
        inArray(captures.status, ['generating', 'syncing']),
      ))
  })
}

/**
 * `abandon`, but absorbing a lost-ownership race into a plain `false` instead of letting it
 * escape as an exception. `advanceJob` calls this from inside its own `catch` block in one
 * branch (exhausted retries); a raw `abandon` throwing there would propagate a `LostOwnershipError`
 * out of `advanceJob` itself, which no caller expects.
 */
async function tryAbandon(db: Database, job: NoteJobRow, reason: string): Promise<boolean> {
  try {
    await abandon(db, job, reason)
    return true
  } catch (error) {
    if (error instanceof LostOwnershipError) return false
    throw error
  }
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
