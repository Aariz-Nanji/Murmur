import { and, asc, desc, eq, inArray, lt, lte, ne, or, sql } from 'drizzle-orm'
import type { Database, DbClient } from '@/db/client'
import {
  captures, exportItems, exportRuns, folders, notes, transcripts, driveFolders, googleConnections,
  type ExportItemRow, type ExportOutcome, type ExportRunRow,
} from '@/db/schema'
import { STRANDED_AFTER_MS } from '@/notes/job'
import { docUrl, folderUrl } from '@/google/drive'
import { isUuid } from '@/api/ids'
import { AccountMismatchError, ConnectionLostError, type ExportDeps } from '@/export/deps'
import { settleLostConnection } from '@/google/connection'
import { withUserFence, lockRun, lockUserRuns } from '@/google/fence'
import {
  classifyDriveError, driveBackoffMs, exportErrorJson, isExportErrorCode, MAX_ITEM_ATTEMPTS,
  type ExportErrorCode,
} from '@/export/failure'
import { contentHash, docName, renderCaptureHtml } from '@/export/render'
import { exportOne } from '@/export/records'
import { describeError, prepareRun } from '@/export/plan'
import { driveFolderRefJson, ROOT_REF } from '@/export/destinations'
import { activeBulkRun, userCapture, type ExportRequest } from '@/export/runs'

/*
 * Locking: see `google/fence.ts`. Every change of a run's status, and every write that depends on
 * one (cancel, retry, finish, settling, handing an item back, failing a run), is a fenced
 * transaction that locks the run's row and decides from it. The only writes outside the fence are
 * single-row compare-and-sets on an item's `version` (`claimNextItem`, `fencedItem`), which
 * record what a worker did and never decide anything about a run.
 */

/**
 * Each `POST /api/exports/run` works for at most this long. The route's `maxDuration` is 60s:
 * no model call is involved, and a step that cannot finish in a minute is a fault to report.
 */
export const EXPORT_DRAIN_BUDGET_MS = 25_000
/** Reserved before claiming an item, so an item is never cut off mid-upload by the platform. */
export const ITEM_RESERVE_MS = 15_000
/** How often the progress screen polls while a run is active. */
export const ACTIVE_POLL_MS = 2_000

/** Runs the drain advances. `paused_reconnect` is active but waits for a person, not a drain. */
const WORKABLE_RUN_STATUSES = ['pending', 'preparing', 'running'] as const
/** Runs whose summary carries `nextPollMs`: the workable ones, and a run waiting for a reconnect. */
const POLLED_RUN_STATUSES = [...WORKABLE_RUN_STATUSES, 'paused_reconnect'] as const
/** Capture states that mean "notes are on their way" rather than "there will be none". */
const NOTES_IN_PROGRESS = ['transcribing', 'syncing', 'generating']

class LostOwnershipError extends Error {}

/** The item's run stopped being `running` before a Drive write started; `status` is what it is now. */
class RunStoppedError extends Error {
  constructor(readonly status: ExportRunRow['status'] | null) {
    super(`export run is ${status ?? 'gone'}`)
  }
}

/**
 * Claim one item of `userId`'s running runs: due `pending`, or `running` and stranded for longer
 * than the note pipeline's lease. Oldest capture first. The claim is a `version`
 * compare-and-set, the same fence `claimNextJob` uses, so two drains never work one item.
 */
export async function claimNextItem(db: Database, userId: string): Promise<ExportItemRow | null> {
  const now = new Date()
  const [candidate] = await db.select({ item: exportItems }).from(exportItems)
    .innerJoin(exportRuns, eq(exportItems.runId, exportRuns.id))
    .innerJoin(captures, eq(exportItems.captureId, captures.id))
    .where(and(
      eq(exportItems.userId, userId),
      eq(exportRuns.userId, userId),
      eq(exportRuns.status, 'running'),
      or(
        and(eq(exportItems.status, 'pending'), lte(exportItems.nextAttemptAt, now)),
        and(eq(exportItems.status, 'running'),
          lt(exportItems.updatedAt, new Date(now.getTime() - STRANDED_AFTER_MS))),
      ),
    ))
    .orderBy(asc(exportRuns.createdAt), asc(captures.startedAt), asc(captures.id))
    .limit(1)
  if (!candidate) return null
  const item = candidate.item
  const [claimed] = await db.update(exportItems)
    .set({ status: 'running', version: item.version + 1, updatedAt: new Date() })
    .where(and(eq(exportItems.id, item.id), eq(exportItems.userId, userId), eq(exportItems.version, item.version)))
    .returning()
  return claimed ?? null
}

async function fencedItem(db: DbClient, item: ExportItemRow, set: Partial<ExportItemRow>): Promise<ExportItemRow> {
  const [row] = await db.update(exportItems)
    .set({ ...set, version: item.version + 1, updatedAt: new Date() })
    .where(and(eq(exportItems.id, item.id), eq(exportItems.userId, item.userId), eq(exportItems.version, item.version)))
    .returning()
  if (!row) throw new LostOwnershipError()
  return row
}

/**
 * `fencedItem` for a write that leaves the item open (`pending`): the run's row is locked in the
 * same fenced transaction, and if the run has been cancelled (or is gone) the item is closed as
 * `skipped/cancelled` instead. A cancel only sweeps the items that are pending when it runs, so
 * without this an item handed back after the sweep would stay pending for good.
 */
async function reopenItem(db: DbClient, item: ExportItemRow, set: Partial<ExportItemRow> & { status: 'pending' }): Promise<'open' | 'cancelled'> {
  return withUserFence(db, item.userId, async (tx) => {
    const run = await lockRun(tx, item.userId, item.runId)
    if (!run || run.status === 'cancelled') {
      await fencedItem(tx, item, { status: 'skipped', errorCode: 'cancelled' })
      return 'cancelled'
    }
    await fencedItem(tx, item, set)
    return 'open'
  })
}

/**
 * Called inside every Drive write's token callback. Throws `LostOwnershipError` if another worker
 * has claimed the item since (its `version` moved on, or it is no longer `running`), and
 * `RunStoppedError` unless the run is still `running`.
 */
async function assertStillOwned(db: DbClient, item: ExportItemRow): Promise<void> {
  const [row] = await db.select({ version: exportItems.version, status: exportItems.status, runStatus: exportRuns.status })
    .from(exportItems)
    .innerJoin(exportRuns, eq(exportRuns.id, exportItems.runId))
    .where(and(eq(exportItems.id, item.id), eq(exportItems.userId, item.userId), eq(exportRuns.userId, item.userId)))
    .limit(1)
  if (!row || row.version !== item.version || row.status !== 'running') throw new LostOwnershipError()
  if (row.runStatus !== 'running') throw new RunStoppedError(row.runStatus)
}

/**
 * Fails the item and, if it is still active, its run with `code`, in one fenced transaction under
 * the run's row lock (taken FOR UPDATE at once: the run may be written). A cancelled run stays
 * cancelled, and its item is closed as `skipped/cancelled` like any other.
 */
async function failItemAndRun(db: DbClient, item: ExportItemRow, code: ExportErrorCode, lastError: string): Promise<ItemOutcome> {
  return withUserFence(db, item.userId, async (tx) => {
    const run = await lockRun(tx, item.userId, item.runId)
    if (!run || run.status === 'cancelled') {
      await fencedItem(tx, item, { status: 'skipped', errorCode: 'cancelled' })
      return 'skipped'
    }
    await fencedItem(tx, item, { status: 'failed', errorCode: code, lastError })
    if ((POLLED_RUN_STATUSES as readonly string[]).includes(run.status)) {
      await tx.update(exportRuns).set({
        status: 'failed', errorCode: code, finishedAt: new Date(), updatedAt: new Date(),
        version: sql`${exportRuns.version} + 1`,
      }).where(and(eq(exportRuns.id, run.id), eq(exportRuns.userId, item.userId)))
    }
    return 'failed'
  })
}

/**
 * The token is for another Google account than the run was started against. By I1
 * (`google/fence.ts`) that means the connection was replaced, and the replace cancelled this run;
 * if the run is somehow still active it cannot go on in either account, and fails.
 */
async function failForAccount(db: DbClient, item: ExportItemRow): Promise<ItemOutcome> {
  return failItemAndRun(db, item, 'account_mismatch', 'connected account differs from the run\'s')
}

/** The item's run stopped before a write: close the item if it was cancelled, else hand it back. */
async function stopItem(db: DbClient, item: ExportItemRow): Promise<ItemOutcome> {
  return (await reopenItem(db, item, { status: 'pending' })) === 'cancelled' ? 'skipped' : 'paused'
}

type ItemOutcome = 'done' | 'skipped' | 'failed' | 'retry' | 'paused'

/**
 * Work one claimed item (spec "Advance one item"): load the lecture and its latest note, render,
 * upload idempotently, record. A failure is this item's alone unless it is a full Drive, which
 * stops the run, or a lost connection, which pauses it without spending an attempt.
 *
 * Nothing here reads or writes `note_jobs` or `captures.status`.
 */
export async function advanceItem(deps: ExportDeps, item: ExportItemRow): Promise<ItemOutcome> {
  const db = deps.db
  try {
    const [run] = await db.select().from(exportRuns)
      .where(and(eq(exportRuns.id, item.runId), eq(exportRuns.userId, item.userId))).limit(1)
    // Cancelled (or gone): closed as skipped. Paused or failed under us: handed back untouched for
    // whenever the run resumes.
    if (!run || run.status !== 'running') return stopItem(db, item)
    const req = run.request as unknown as ExportRequest

    const capture = await userCapture(db, item.userId, item.captureId)
    if (!capture) {
      await fencedItem(db, item, { status: 'skipped', errorCode: 'capture_deleted' })
      return 'skipped'
    }
    if (!item.parentDriveFolderId) {
      await fencedItem(db, item, { status: 'skipped', errorCode: 'folder_not_exported' })
      return 'skipped'
    }

    // The latest note only: by generated_at, then id.
    const [note] = await db.select().from(notes).where(eq(notes.captureId, capture.id))
      .orderBy(desc(notes.generatedAt), desc(notes.id)).limit(1)
    const includeTranscript = req.includeTranscript === true
    let transcript: string | null = null
    if (includeTranscript || !note) {
      const [t] = await db.select().from(transcripts).where(eq(transcripts.captureId, capture.id)).limit(1)
      transcript = t?.fullText ?? null
    }
    if (!note) {
      if (NOTES_IN_PROGRESS.includes(capture.status)) {
        await fencedItem(db, item, { status: 'skipped', errorCode: 'notes_not_ready' })
        return 'skipped'
      }
      if (!(includeTranscript && transcript && transcript.trim())) {
        await fencedItem(db, item, { status: 'skipped', errorCode: 'no_notes' })
        return 'skipped'
      }
    }

    const [folder] = capture.folderId
      ? await db.select().from(folders).where(eq(folders.id, capture.folderId)).limit(1)
      : []
    const input = {
      capture: {
        id: capture.id, title: capture.title, type: capture.type, startedAt: capture.startedAt,
        durationSeconds: capture.durationSeconds, status: capture.status,
      },
      folder: folder ? { name: folder.name, subject: folder.subject } : null,
      note: note ? { id: note.id, sections: note.sections, model: note.model, generatedAt: note.generatedAt } : null,
      transcript,
      includeTranscript,
      timeZone: req.timeZone ?? 'UTC',
    }
    const name = docName(input)
    const html = renderCaptureHtml(input)
    const result = await exportOne(deps, {
      userId: item.userId, googleAccountId: run.googleAccountId, captureId: capture.id,
      parentDriveFolderId: item.parentDriveFolderId, name, html, hash: contentHash(name, html),
      noteId: note?.id ?? null, exportItemId: item.id,
      // The status read above is stale by now (the reads, a Drive search, a token refresh): look
      // again inside each write's token callback, so a cancel, or another worker's reclaim, stops
      // any write that has not started. One already sent finishes, and the item is recorded
      // `done` below, truthfully: the Doc is there. The run stays cancelled.
      beforeWrite: () => assertStillOwned(db, item),
    })
    await fencedItem(db, item, {
      status: 'done', outcome: result.outcome, driveFileId: result.fileId, errorCode: null,
      lastError: result.duplicates.length ? `duplicates left in Drive: ${result.duplicates.join(', ')}` : null,
    })
    return 'done'
  } catch (error) {
    if (error instanceof LostOwnershipError) return 'retry'
    if (error instanceof RunStoppedError || error instanceof AccountMismatchError) {
      try {
        return error instanceof RunStoppedError ? await stopItem(db, item) : await failForAccount(db, item)
      } catch (inner) {
        if (inner instanceof LostOwnershipError) return 'retry'
        throw inner
      }
    }
    return recordItemFailure(deps, item, error)
  }
}

async function recordItemFailure(deps: ExportDeps, item: ExportItemRow, error: unknown): Promise<ItemOutcome> {
  const db = deps.db
  try {
    if (error instanceof ConnectionLostError) {
      // The connection, not the item, so no attempt is counted. Whether the user's runs pause is
      // decided from the connection as it is now, not as this worker saw it: after a reconnect
      // nothing is paused, and the item simply goes back to be tried again.
      await settleLostConnection(db, item.userId)
      return (await reopenItem(db, item, { status: 'pending' })) === 'cancelled' ? 'skipped' : 'paused'
    }
    const failure = classifyDriveError(error)
    const lastError = describeError(error)
    // A full Drive stops the run. Only a run that is still active fails: a cancel that landed
    // during the write stands.
    if (failure.stopRun) return await failItemAndRun(db, item, failure.code, lastError)
    const attempts = item.attempts + 1
    if (failure.transient && attempts < MAX_ITEM_ATTEMPTS) {
      const reopened = await reopenItem(db, item, {
        status: 'pending', attempts, errorCode: failure.code, lastError,
        nextAttemptAt: new Date(Date.now() + driveBackoffMs(item.attempts)),
      })
      return reopened === 'cancelled' ? 'skipped' : 'retry'
    }
    await fencedItem(db, item, { status: 'failed', attempts, errorCode: failure.code, lastError })
    return 'failed'
  } catch (inner) {
    if (inner instanceof LostOwnershipError) return 'retry'
    throw inner
  }
}

/**
 * Settles items no worker will ever finish, under this user's terminal runs (all of them, or the
 * one named). A drain only reclaims a stranded item under a `running` run, and once a run is
 * terminal the apps stop polling, so nothing else would:
 *
 * - under a **cancelled** run, a `pending` item (a cancel outside `cancelRun` missed it: a
 *   disconnect's) and a `running` one whose lease has expired become `skipped/cancelled`;
 * - under a **failed** run, a `running` item whose lease has expired becomes `failed/unknown`, so
 *   "Try again" picks it up (idempotency finds a Doc the dead worker did make).
 *
 * An item whose lease is current is left alone: its worker may still be writing, and will record
 * what it did. Called by every drain and by every read of a run (summary, list, items, retry), so
 * what the apps are shown is settled even when no drain comes again.
 *
 * Reads call this every couple of seconds, so it first looks, without locking, for anything to
 * settle. Only then does it take the fence, lock the terminal runs and decide again from them: a
 * `failed` run that "Try again" reopened in between is no longer among them.
 */
export async function settleStrandedItems(db: DbClient, userId: string, runId?: string): Promise<void> {
  const strandedBefore = new Date(Date.now() - STRANDED_AFTER_MS)
  const stranded = and(eq(exportItems.status, 'running'), lt(exportItems.updatedAt, strandedBefore))
  const [candidate] = await db.select({ id: exportItems.id }).from(exportItems)
    .innerJoin(exportRuns, eq(exportItems.runId, exportRuns.id))
    .where(and(
      eq(exportItems.userId, userId), eq(exportRuns.userId, userId), runId ? eq(exportRuns.id, runId) : undefined,
      or(
        and(eq(exportRuns.status, 'cancelled'), or(eq(exportItems.status, 'pending'), stranded)),
        and(eq(exportRuns.status, 'failed'), stranded),
      ),
    )).limit(1)
  if (!candidate) return

  await withUserFence(db, userId, async (tx) => {
    const runs = (await lockUserRuns(tx, userId, ['cancelled', 'failed'])).filter((r) => !runId || r.id === runId)
    const idsIn = (status: 'cancelled' | 'failed') => runs.filter((r) => r.status === status).map((r) => r.id)
    const cancelled = idsIn('cancelled')
    if (cancelled.length > 0) {
      await tx.update(exportItems).set({
        status: 'skipped', errorCode: 'cancelled', updatedAt: new Date(), version: sql`${exportItems.version} + 1`,
      }).where(and(
        eq(exportItems.userId, userId), or(eq(exportItems.status, 'pending'), stranded), inArray(exportItems.runId, cancelled),
      ))
    }
    const failed = idsIn('failed')
    if (failed.length > 0) {
      await tx.update(exportItems).set({
        status: 'failed', errorCode: 'unknown', lastError: 'the worker stopped before recording this item',
        updatedAt: new Date(), version: sql`${exportItems.version} + 1`,
      }).where(and(eq(exportItems.userId, userId), stranded, inArray(exportItems.runId, failed)))
    }
  })
}

/**
 * Runs of this user's with nothing left to do become `finished`. Fenced, with the running runs
 * locked (in id order) before their items are checked in a later statement, so the check sees
 * whatever a `retryRun` or `reopenItem` committed before this transaction got the fence.
 */
async function finishIdleRuns(db: DbClient, userId: string): Promise<void> {
  await withUserFence(db, userId, async (tx) => {
    const ids = (await lockUserRuns(tx, userId, ['running'])).map((r) => r.id)
    if (ids.length === 0) return
    await tx.update(exportRuns).set({
      status: 'finished', finishedAt: new Date(), updatedAt: new Date(), version: sql`${exportRuns.version} + 1`,
    }).where(and(
      eq(exportRuns.userId, userId), inArray(exportRuns.id, ids),
      sql`not exists (select 1 from ${exportItems} where ${exportItems.runId} = ${exportRuns.id}
        and ${exportItems.status} in ('pending', 'running'))`,
    ))
  })
}

async function workableCount(db: DbClient, userId: string): Promise<number> {
  const [row] = await db.select({ n: sql<number>`count(*)::int` }).from(exportRuns)
    .where(and(eq(exportRuns.userId, userId), inArray(exportRuns.status, [...WORKABLE_RUN_STATUSES])))
  return row?.n ?? 0
}

/**
 * Work `userId`'s exports until there is nothing due or the budget cannot fit another item.
 * Pending runs are prepared first (each at most once per drain, so a run whose prepare keeps
 * failing transiently cannot spin), then items one at a time, oldest capture first.
 *
 * Only this user's runs and items are ever claimed, and every Drive call carries this user's
 * token. `active` counts runs a drain can still advance; 0 means the client can stop calling.
 */
export async function drainExports(
  deps: ExportDeps, userId: string, opts: { budgetMs?: number; itemReserveMs?: number } = {},
): Promise<{ steps: number; active: number }> {
  const deadline = Date.now() + (opts.budgetMs ?? EXPORT_DRAIN_BUDGET_MS)
  const reserve = opts.itemReserveMs ?? ITEM_RESERVE_MS
  let steps = 0

  const now = new Date()
  const toPrepare = await deps.db.select().from(exportRuns).where(and(
    eq(exportRuns.userId, userId),
    or(
      eq(exportRuns.status, 'pending'),
      and(eq(exportRuns.status, 'preparing'), lt(exportRuns.updatedAt, new Date(now.getTime() - STRANDED_AFTER_MS))),
    ),
  )).orderBy(asc(exportRuns.createdAt))
  for (const run of toPrepare) {
    if (deadline - Date.now() < reserve) break
    await prepareRun(deps, run)
    steps += 1
  }

  let misses = 0
  while (deadline - Date.now() >= reserve) {
    const item = await claimNextItem(deps.db, userId)
    if (!item) {
      // A lost claim race looks like an empty queue; re-check a couple of times before stopping.
      misses += 1
      if (misses >= 3) break
      continue
    }
    misses = 0
    await advanceItem(deps, item)
    steps += 1
  }

  await settleStrandedItems(deps.db, userId)
  await finishIdleRuns(deps.db, userId)
  return { steps, active: await workableCount(deps.db, userId) }
}

/**
 * The scheduled sweep: what `drainExports` does when an app asks, for every user who has work,
 * with no app asking. It exists for one case the apps cannot cover. A run is advanced only by
 * `POST /api/exports/run`, which an open app calls in a loop; if the function working an item is
 * killed and no app of that user's is open, the item stays `running` and the run `running` (and
 * holding the user's one bulk slot) until an app next opens. Nothing is lost or duplicated in the
 * meantime, but nothing finishes either. The sweep reclaims such items once their lease
 * (`STRANDED_AFTER_MS`) has expired, exactly as the next drain would have, and settles the
 * leftovers of cancelled and failed runs nobody is reading.
 *
 * Fairness. A pass is a round-robin of single steps: each user in turn gets one step (one run
 * prepared, or one item exported), then goes to the back of the queue, until the time is used up
 * or nobody has anything due. So no user can take more than one step more than another in a
 * pass, however large their export. The queue starts with the user whose export was worked
 * least recently (the latest `updated_at` among their workable runs and those runs' items, which
 * every prepare and every claim moves forward), so when a pass is too short to reach everyone,
 * the next pass starts with those it missed. One user's failure is logged, ends that user's
 * turns for this pass, and does not stop the others.
 *
 * Budget. No step starts with less than `itemReserveMs` left, so a pass overruns `budgetMs` by
 * at most the part of one step that the reserve does not cover, as a drain does.
 *
 * Returns how many users got a turn, the steps done, the workable runs left, the users whose
 * step threw, and the users with work that this pass did not reach at all.
 *
 * Nothing schedules this yet: see `handleSweepExports`.
 */
export async function sweepExports(
  deps: ExportDeps, opts: { budgetMs?: number; itemReserveMs?: number } = {},
): Promise<{ users: number; steps: number; active: number; errors: number; unreached: number }> {
  const db = deps.db
  const deadline = Date.now() + (opts.budgetMs ?? EXPORT_DRAIN_BUDGET_MS)
  const reserve = opts.itemReserveMs ?? ITEM_RESERVE_MS

  const lastWorked = sql`greatest(max(${exportRuns.updatedAt}), max(${exportItems.updatedAt}))`
  const workable = await db.select({ userId: exportRuns.userId }).from(exportRuns)
    .leftJoin(exportItems, eq(exportItems.runId, exportRuns.id))
    .where(inArray(exportRuns.status, [...WORKABLE_RUN_STATUSES]))
    .groupBy(exportRuns.userId).orderBy(lastWorked, asc(exportRuns.userId))
  const unsettled = await db.selectDistinct({ userId: exportItems.userId }).from(exportItems)
    .innerJoin(exportRuns, eq(exportItems.runId, exportRuns.id))
    .where(and(inArray(exportRuns.status, ['cancelled', 'failed']), inArray(exportItems.status, ['pending', 'running'])))

  const result = { users: 0, steps: 0, active: 0, errors: 0, unreached: 0 }
  const guarded = async <T>(userId: string, work: () => Promise<T>): Promise<T | 'threw'> => {
    try {
      return await work()
    } catch (error) {
      result.errors += 1
      console.error(`export sweep: user ${userId}: ${describeError(error)}`)
      return 'threw'
    }
  }
  // Settling touches the database only, so it is done for everyone before any Drive work.
  const queue = workable.map((r) => r.userId)
  const queued = new Set(queue)
  for (const { userId } of unsettled) {
    if (!queued.has(userId)) await guarded(userId, () => settleStrandedItems(db, userId))
  }

  const reached = new Set<string>()
  // A run whose prepare fails transiently goes back to `pending`; it is tried once per pass.
  const prepared = new Set<string>()
  while (queue.length > 0 && deadline - Date.now() >= reserve) {
    const userId = queue.shift()!
    reached.add(userId)
    const stepped = await guarded(userId, () => sweepStep(deps, userId, prepared))
    if (stepped === true) {
      result.steps += 1
      queue.push(userId)
    }
  }
  for (const userId of reached) {
    await guarded(userId, async () => {
      await settleStrandedItems(db, userId)
      await finishIdleRuns(db, userId)
    })
  }
  result.users = reached.size
  result.unreached = queued.size - reached.size
  const [left] = await db.select({ n: sql<number>`count(*)::int` }).from(exportRuns)
    .where(inArray(exportRuns.status, [...WORKABLE_RUN_STATUSES]))
  result.active = left?.n ?? 0
  return result
}

/** One step of one user's exports: a run prepared, else an item exported. False when nothing is due. */
async function sweepStep(deps: ExportDeps, userId: string, prepared: Set<string>): Promise<boolean> {
  const now = new Date()
  const toPrepare = await deps.db.select().from(exportRuns).where(and(
    eq(exportRuns.userId, userId),
    or(
      eq(exportRuns.status, 'pending'),
      and(eq(exportRuns.status, 'preparing'), lt(exportRuns.updatedAt, new Date(now.getTime() - STRANDED_AFTER_MS))),
    ),
  )).orderBy(asc(exportRuns.createdAt))
  const run = toPrepare.find((r) => !prepared.has(r.id))
  if (run) {
    prepared.add(run.id)
    await prepareRun(deps, run)
    return true
  }
  const item = await claimNextItem(deps.db, userId)
  if (!item) return false
  await advanceItem(deps, item)
  return true
}

// --- JSON -------------------------------------------------------------------------------------

export type ExportErrorJson = { code: ExportErrorCode; message: string }
export type DriveFolderRefJson = ReturnType<typeof driveFolderRefJson>

export type ExportRunSummaryJson = {
  id: string
  kind: 'bulk' | 'single'
  mode: 'mirror' | 'map' | 'single'
  status: ExportRunRow['status']
  createdAt: string
  finishedAt: string | null
  destination: DriveFolderRefJson | null
  counts: { total: number; pending: number; running: number; done: number; unchanged: number; skipped: number; failed: number }
  error: ExportErrorJson | null
  nextPollMs: number | null
}

export type ExportItemSummaryJson = {
  id: string
  captureId: string
  title: string
  folderName: string | null
  status: ExportItemRow['status']
  outcome: ExportOutcome | null
  error: ExportErrorJson | null
  docUrl: string | null
}

/** A folder's name as last seen, for `{name}` in a message. Our database's, never Google's text. */
async function folderNameFor(db: DbClient, run: ExportRunRow, driveFolderId: string | null): Promise<string | undefined> {
  if (!driveFolderId) return undefined
  if (driveFolderId === ROOT_REF) return 'My Drive'
  const [row] = await db.select().from(driveFolders).where(and(
    eq(driveFolders.userId, run.userId), eq(driveFolders.driveFolderId, driveFolderId),
  )).limit(1)
  return row?.name
}

async function runDestination(db: DbClient, run: ExportRunRow): Promise<DriveFolderRefJson | null> {
  const req = run.request as unknown as ExportRequest
  let driveFolderId: string | null = run.plan?.rootDriveFolderId ?? null
  if (!driveFolderId && req.destination) {
    if (req.destination === ROOT_REF) return driveFolderRefJson(null)
    const [row] = await db.select().from(driveFolders)
      .where(and(eq(driveFolders.id, req.destination), eq(driveFolders.userId, run.userId))).limit(1)
    return row ? driveFolderRefJson(row) : null
  }
  if (!driveFolderId && run.connectionId) {
    const [c] = await db.select().from(googleConnections)
      .where(and(eq(googleConnections.id, run.connectionId), eq(googleConnections.userId, run.userId))).limit(1)
    driveFolderId = c?.defaultDriveFolderId ?? null
  }
  if (!driveFolderId) return null
  if (driveFolderId === ROOT_REF) return driveFolderRefJson(null)
  const [row] = await db.select().from(driveFolders).where(and(
    eq(driveFolders.userId, run.userId), eq(driveFolders.driveFolderId, driveFolderId),
  )).limit(1)
  // A folder with no row (it was forgotten after a disconnect): its id and link, with a plain name.
  return row ? driveFolderRefJson(row)
    : { id: driveFolderId, driveFolderId, name: 'Google Drive', url: folderUrl(driveFolderId), origin: 'picked' }
}

function errorJson(code: string | null, fill: { name?: string } = {}): ExportErrorJson | null {
  if (!code) return null
  return exportErrorJson(isExportErrorCode(code) ? code : 'unknown', fill)
}

async function summarise(db: DbClient, run: ExportRunRow): Promise<ExportRunSummaryJson> {
  const rows = await db.select({
    status: exportItems.status, outcome: exportItems.outcome, n: sql<number>`count(*)::int`,
  }).from(exportItems)
    .where(and(eq(exportItems.runId, run.id), eq(exportItems.userId, run.userId)))
    .groupBy(exportItems.status, exportItems.outcome)
  const counts = { total: 0, pending: 0, running: 0, done: 0, unchanged: 0, skipped: 0, failed: 0 }
  for (const r of rows) {
    counts.total += r.n
    counts[r.status] += r.n
    if (r.status === 'done' && r.outcome === 'unchanged') counts.unchanged += r.n
  }
  const destination = await runDestination(db, run)
  // A paused run is still active (it holds the bulk slot, and `GET /api/exports?active=true`
  // lists it), so it keeps a poll interval: the app goes on polling it and sees the moment a
  // reconnect sets it running again. Only finished, failed and cancelled runs answer null.
  const active = (POLLED_RUN_STATUSES as readonly string[]).includes(run.status)
  return {
    id: run.id,
    kind: run.kind,
    mode: run.mode,
    status: run.status,
    createdAt: run.createdAt.toISOString(),
    finishedAt: run.finishedAt?.toISOString() ?? null,
    destination,
    counts,
    error: run.status === 'paused_reconnect'
      ? errorJson('needs_reconnect')
      : errorJson(run.errorCode, { name: destination?.name }),
    nextPollMs: active ? ACTIVE_POLL_MS : null,
  }
}

async function runFor(db: DbClient, userId: string, runId: string): Promise<ExportRunRow | null> {
  if (!isUuid(runId)) return null
  await settleStrandedItems(db, userId, runId)
  const [run] = await db.select().from(exportRuns)
    .where(and(eq(exportRuns.id, runId), eq(exportRuns.userId, userId))).limit(1)
  return run ?? null
}

export async function runSummary(db: DbClient, userId: string, runId: string): Promise<ExportRunSummaryJson | null> {
  const run = await runFor(db, userId, runId)
  return run ? summarise(db, run) : null
}

export async function listRuns(db: DbClient, userId: string, opts: { active?: boolean; limit?: number } = {}) {
  const where = opts.active
    ? and(eq(exportRuns.userId, userId),
      inArray(exportRuns.status, ['pending', 'preparing', 'running', 'paused_reconnect']))
    : eq(exportRuns.userId, userId)
  await settleStrandedItems(db, userId)
  const runs = await db.select().from(exportRuns).where(where)
    .orderBy(desc(exportRuns.createdAt), desc(exportRuns.id)).limit(Math.min(Math.max(opts.limit ?? 20, 1), 100))
  return Promise.all(runs.map((r) => summarise(db, r)))
}

export async function runItems(
  db: DbClient, userId: string, runId: string, filter: 'failed' | 'skipped' | 'all', limit = 500,
): Promise<ExportItemSummaryJson[] | null> {
  const run = await runFor(db, userId, runId)
  if (!run) return null
  const rows = await db.select({ item: exportItems, title: captures.title, folderName: folders.name })
    .from(exportItems)
    .innerJoin(captures, eq(exportItems.captureId, captures.id))
    .leftJoin(folders, eq(captures.folderId, folders.id))
    .where(and(
      eq(exportItems.runId, run.id), eq(exportItems.userId, userId),
      filter === 'all' ? undefined : eq(exportItems.status, filter),
    ))
    .orderBy(asc(captures.startedAt), asc(captures.id))
    .limit(Math.min(Math.max(limit, 1), 500))
  const out: ExportItemSummaryJson[] = []
  for (const { item, title, folderName } of rows) {
    const showError = item.status === 'failed' || item.status === 'skipped'
    out.push({
      id: item.id, captureId: item.captureId, title, folderName: folderName ?? null,
      status: item.status, outcome: item.outcome ?? null,
      error: showError ? errorJson(item.errorCode ?? 'unknown', { name: await folderNameFor(db, run, item.parentDriveFolderId) }) : null,
      docUrl: item.driveFileId ? docUrl(item.driveFileId) : null,
    })
  }
  return out
}

type Refusal = { ok: false; status: 404 | 409; error: string; runId?: string }
/** Thrown inside `retryRun`'s transaction to roll it back and answer with `refusal`. */
class RetryRefused extends Error {
  constructor(readonly refusal: Refusal) { super(refusal.error) }
}

/**
 * "Try these again": reset failed items (or the named ones) to `pending` with `attempts = 0`.
 * Idempotency makes it safe; a Doc that did land is found again rather than made twice. A run
 * that failed before it had a plan (a missing destination) prepares again from the top.
 *
 * One fenced transaction (`google/fence.ts`), deciding from the connection as it is now and from
 * the run's locked row; the reset and the reopen commit together or not at all.
 *
 * - A cancelled run is final: its failed items stay failed.
 * - A run that is over (`failed`, `finished`) is reopened only into a connection it can run in,
 *   the same test `createRun` applies, plus the account: with none it is `409 not_connected`,
 *   with one that needs reconnecting `409 needs_reconnect`, and with one for another Google
 *   account than the run was started against `409 account_mismatch`. Otherwise a retry after a
 *   disconnect would put an active run where nothing can work it. Reopened, the run is bound to
 *   the current connection.
 * - Reopening a bulk run while another is active is `409 export_in_progress`, and the reset is
 *   rolled back, so no item is left pending under a run nothing will work.
 */
export async function retryRun(db: DbClient, userId: string, runId: string, itemIds?: string[]): Promise<
  { ok: true; run: ExportRunSummaryJson } | Refusal
> {
  const run = await runFor(db, userId, runId)
  if (!run) return { ok: false, status: 404, error: 'not_found' }
  if (itemIds && !itemIds.every(isUuid)) return { ok: false, status: 404, error: 'not_found' }

  try {
    await withUserFence(db, userId, async (tx, connection) => {
      const locked = await lockRun(tx, userId, run.id)
      if (!locked || locked.status === 'cancelled') return
      const over = locked.status === 'failed' || locked.status === 'finished'
      if (over) {
        const refusal = !connection ? 'not_connected'
          : connection.status === 'needs_reconnect' ? 'needs_reconnect'
            : connection.googleAccountId !== locked.googleAccountId ? 'account_mismatch' : null
        if (refusal) throw new RetryRefused({ ok: false, status: 409, error: refusal })
      }
      await tx.update(exportItems).set({
        status: 'pending', attempts: 0, errorCode: null, nextAttemptAt: new Date(), updatedAt: new Date(),
        version: sql`${exportItems.version} + 1`,
      }).where(and(
        eq(exportItems.runId, run.id), eq(exportItems.userId, userId), eq(exportItems.status, 'failed'),
        itemIds && itemIds.length ? inArray(exportItems.id, itemIds) : undefined,
      ))
      const [open] = await tx.select({ n: sql<number>`count(*)::int` }).from(exportItems).where(and(
        eq(exportItems.runId, run.id), eq(exportItems.userId, userId), inArray(exportItems.status, ['pending', 'running']),
      ))
      let next: ExportRunRow['status'] | null = null
      if (locked.status === 'failed' && !locked.plan) next = 'pending'
      else if (over && (open?.n ?? 0) > 0) next = 'running'
      if (!next || !connection) return
      if (locked.kind === 'bulk') {
        // Under the fence no other bulk run of this user's can start or reopen meanwhile, so this
        // look is the answer; the one-active-bulk index stays as the backstop behind it.
        const other = await activeBulkRun(tx, userId)
        if (other) throw new RetryRefused({ ok: false, status: 409, error: 'export_in_progress', runId: other.id })
      }
      await tx.update(exportRuns).set({
        status: next, errorCode: null, finishedAt: null, connectionId: connection.id, updatedAt: new Date(),
        version: sql`${exportRuns.version} + 1`,
      }).where(and(eq(exportRuns.id, run.id), eq(exportRuns.userId, userId)))
    })
  } catch (error) {
    if (error instanceof RetryRefused) return error.refusal
    const e = error as { code?: string; cause?: { code?: string } }
    if (e?.code === '23505' || e?.cause?.code === '23505') {
      const [other] = await db.select({ id: exportRuns.id }).from(exportRuns).where(and(
        eq(exportRuns.userId, userId), eq(exportRuns.kind, 'bulk'), ne(exportRuns.id, run.id),
        inArray(exportRuns.status, [...POLLED_RUN_STATUSES]),
      )).limit(1)
      return { ok: false, status: 409, error: 'export_in_progress', runId: other?.id }
    }
    throw error
  }
  const fresh = await runFor(db, userId, run.id)
  return { ok: true, run: await summarise(db, fresh!) }
}

/**
 * Cancel: the run becomes `cancelled` and its pending items `skipped/cancelled`, in one fenced
 * transaction, decided from the run's locked row. Nothing in Drive is deleted. An item already
 * running starts no further Drive write (`advanceItem` checks the run before each one); a write
 * already sent finishes and its item is recorded `done`, since the Doc does exist. An item that
 * would go back to `pending` after this is closed as `skipped/cancelled` instead (`reopenItem`),
 * so none stays pending under the run. Only an active run is cancelled: one that finished or
 * failed meanwhile is left as it is.
 */
export async function cancelRun(db: DbClient, userId: string, runId: string): Promise<ExportRunSummaryJson | null> {
  const run = await runFor(db, userId, runId)
  if (!run) return null
  await withUserFence(db, userId, async (tx) => {
    const locked = await lockRun(tx, userId, run.id)
    if (!locked || !(POLLED_RUN_STATUSES as readonly string[]).includes(locked.status)) return
    const now = new Date()
    await tx.update(exportRuns).set({
      status: 'cancelled', finishedAt: now, updatedAt: now, version: sql`${exportRuns.version} + 1`,
    }).where(and(eq(exportRuns.id, run.id), eq(exportRuns.userId, userId)))
    await tx.update(exportItems).set({
      status: 'skipped', errorCode: 'cancelled', updatedAt: now, version: sql`${exportItems.version} + 1`,
    }).where(and(eq(exportItems.runId, run.id), eq(exportItems.userId, userId), eq(exportItems.status, 'pending')))
  })
  const fresh = await runFor(db, userId, run.id)
  return summarise(db, fresh!)
}
