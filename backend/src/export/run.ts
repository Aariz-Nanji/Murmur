import { and, asc, desc, eq, inArray, lt, lte, ne, notInArray, or, sql } from 'drizzle-orm'
import type { Database, DbClient } from '@/db/client'
import {
  captures, exportItems, exportRuns, folders, notes, transcripts, driveFolders, googleConnections,
  type ExportItemRow, type ExportOutcome, type ExportRunRow,
} from '@/db/schema'
import { STRANDED_AFTER_MS } from '@/notes/job'
import { docUrl, folderUrl } from '@/google/drive'
import { isUuid } from '@/api/ids'
import { ConnectionLostError, type ExportDeps } from '@/export/deps'
import {
  classifyDriveError, driveBackoffMs, exportErrorJson, isExportErrorCode, MAX_ITEM_ATTEMPTS,
  type ExportErrorCode,
} from '@/export/failure'
import { contentHash, docName, renderCaptureHtml } from '@/export/render'
import { exportOne } from '@/export/records'
import { describeError, prepareRun } from '@/export/plan'
import { driveFolderRefJson, ROOT_REF } from '@/export/destinations'
import { userCapture, type ExportRequest } from '@/export/runs'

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
    if (!run || run.status === 'cancelled') {
      await fencedItem(db, item, { status: 'skipped', errorCode: 'cancelled' })
      return 'skipped'
    }
    if (run.status !== 'running') {
      // Paused or failed under us: hand the item back untouched for whenever the run resumes.
      await fencedItem(db, item, { status: 'pending' })
      return 'paused'
    }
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
    })
    await fencedItem(db, item, {
      status: 'done', outcome: result.outcome, driveFileId: result.fileId, errorCode: null,
      lastError: result.duplicates.length ? `duplicates left in Drive: ${result.duplicates.join(', ')}` : null,
    })
    return 'done'
  } catch (error) {
    if (error instanceof LostOwnershipError) return 'retry'
    return recordItemFailure(deps, item, error)
  }
}

async function recordItemFailure(deps: ExportDeps, item: ExportItemRow, error: unknown): Promise<ItemOutcome> {
  const db = deps.db
  try {
    if (error instanceof ConnectionLostError) {
      // The connection is gone, not the item: pause every active run of this user's, count nothing.
      await db.update(exportRuns).set({ status: 'paused_reconnect', updatedAt: new Date() })
        .where(and(eq(exportRuns.userId, item.userId), inArray(exportRuns.status, [...WORKABLE_RUN_STATUSES])))
      await fencedItem(db, item, { status: 'pending' })
      return 'paused'
    }
    const failure = classifyDriveError(error)
    const lastError = describeError(error)
    if (failure.stopRun) {
      await fencedItem(db, item, { status: 'failed', errorCode: failure.code, lastError })
      await db.update(exportRuns).set({
        status: 'failed', errorCode: failure.code, finishedAt: new Date(), updatedAt: new Date(),
        version: sql`${exportRuns.version} + 1`,
      }).where(and(eq(exportRuns.id, item.runId), eq(exportRuns.userId, item.userId)))
      return 'failed'
    }
    const attempts = item.attempts + 1
    if (failure.transient && attempts < MAX_ITEM_ATTEMPTS) {
      await fencedItem(db, item, {
        status: 'pending', attempts, errorCode: failure.code, lastError,
        nextAttemptAt: new Date(Date.now() + driveBackoffMs(item.attempts)),
      })
      return 'retry'
    }
    await fencedItem(db, item, { status: 'failed', attempts, errorCode: failure.code, lastError })
    return 'failed'
  } catch (inner) {
    if (inner instanceof LostOwnershipError) return 'retry'
    throw inner
  }
}

/** Runs of this user's with nothing left to do become `finished`. */
async function finishIdleRuns(db: DbClient, userId: string): Promise<void> {
  await db.update(exportRuns).set({
    status: 'finished', finishedAt: new Date(), updatedAt: new Date(), version: sql`${exportRuns.version} + 1`,
  }).where(and(
    eq(exportRuns.userId, userId), eq(exportRuns.status, 'running'),
    sql`not exists (select 1 from ${exportItems} where ${exportItems.runId} = ${exportRuns.id}
      and ${exportItems.status} in ('pending', 'running'))`,
  ))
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

  await finishIdleRuns(deps.db, userId)
  return { steps, active: await workableCount(deps.db, userId) }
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

/**
 * "Try these again": reset failed items (or the named ones) to `pending` with `attempts = 0`.
 * Idempotency makes it safe; a Doc that did land is found again rather than made twice. A run
 * that failed before it had a plan (a missing destination) prepares again from the top.
 */
export async function retryRun(db: DbClient, userId: string, runId: string, itemIds?: string[]): Promise<
  { ok: true; run: ExportRunSummaryJson } | { ok: false; status: 404 | 409; error: string; runId?: string }
> {
  const run = await runFor(db, userId, runId)
  if (!run) return { ok: false, status: 404, error: 'not_found' }
  if (itemIds && !itemIds.every(isUuid)) return { ok: false, status: 404, error: 'not_found' }

  await db.update(exportItems).set({
    status: 'pending', attempts: 0, errorCode: null, nextAttemptAt: new Date(), updatedAt: new Date(),
    version: sql`${exportItems.version} + 1`,
  }).where(and(
    eq(exportItems.runId, run.id), eq(exportItems.userId, userId), eq(exportItems.status, 'failed'),
    itemIds && itemIds.length ? inArray(exportItems.id, itemIds) : undefined,
  ))

  const [open] = await db.select({ n: sql<number>`count(*)::int` }).from(exportItems).where(and(
    eq(exportItems.runId, run.id), eq(exportItems.userId, userId), inArray(exportItems.status, ['pending', 'running']),
  ))
  let next: ExportRunRow['status'] | null = null
  if (run.status === 'failed' && !run.plan) next = 'pending'
  else if ((run.status === 'failed' || run.status === 'finished') && (open?.n ?? 0) > 0) next = 'running'
  if (next) {
    try {
      await db.update(exportRuns).set({
        status: next, errorCode: null, finishedAt: null, updatedAt: new Date(), version: sql`${exportRuns.version} + 1`,
      }).where(and(eq(exportRuns.id, run.id), eq(exportRuns.userId, userId)))
    } catch (error) {
      // Reopening a bulk run while another bulk run is active trips the one-active-bulk index.
      const e = error as { code?: string; cause?: { code?: string } }
      if (e?.code === '23505' || e?.cause?.code === '23505') {
        const [other] = await db.select({ id: exportRuns.id }).from(exportRuns).where(and(
          eq(exportRuns.userId, userId), eq(exportRuns.kind, 'bulk'), ne(exportRuns.id, run.id),
          notInArray(exportRuns.status, ['finished', 'failed', 'cancelled']),
        )).limit(1)
        return { ok: false, status: 409, error: 'export_in_progress', runId: other?.id }
      }
      throw error
    }
  }
  const fresh = await runFor(db, userId, run.id)
  return { ok: true, run: await summarise(db, fresh!) }
}

/**
 * Cancel: pending items become `skipped/cancelled`; an item already running finishes its current
 * Drive call and is then marked skipped by `advanceItem`. Nothing in Drive is deleted.
 */
export async function cancelRun(db: DbClient, userId: string, runId: string): Promise<ExportRunSummaryJson | null> {
  const run = await runFor(db, userId, runId)
  if (!run) return null
  if (['pending', 'preparing', 'running', 'paused_reconnect'].includes(run.status)) {
    await db.update(exportRuns).set({
      status: 'cancelled', finishedAt: new Date(), updatedAt: new Date(), version: sql`${exportRuns.version} + 1`,
    }).where(and(eq(exportRuns.id, run.id), eq(exportRuns.userId, userId)))
    await db.update(exportItems).set({
      status: 'skipped', errorCode: 'cancelled', updatedAt: new Date(), version: sql`${exportItems.version} + 1`,
    }).where(and(eq(exportItems.runId, run.id), eq(exportItems.userId, userId), eq(exportItems.status, 'pending')))
  }
  const fresh = await runFor(db, userId, run.id)
  return summarise(db, fresh!)
}

