import { and, eq, inArray, sql } from 'drizzle-orm'
import type { DbClient } from '@/db/client'
import {
  captures, folders, folderMappings, exportRuns, exportItems,
  type ExportRunPlan, type ExportRunRow,
} from '@/db/schema'
import { redactSecrets } from '@/google/crypto'
import { accessTokenFor, settleLostConnection } from '@/google/connection'
import { withUserFence, lockRun, type Fenced } from '@/google/fence'
import { ensureChildFolder, resolveFolder, type FolderGuard } from '@/google/folders'
import { AccountMismatchError, ConnectionLostError, type ExportDeps } from '@/export/deps'
import { classifyDriveError, type ExportErrorCode } from '@/export/failure'
import { resolveDefaultFolder, resolvePairing, type ResolvedFolder } from '@/export/destinations'
import { userCapture, userCaptureIds, type ExportRequest } from '@/export/runs'

/*
 * Locking: see `google/fence.ts`. Prepare's two transactions (the pairing save, and the items with
 * the move to `running`) are fenced; its other writes to the run are single-row compare-and-sets
 * on the run's `version`, which every fenced change of a run bumps.
 */

export type PrepareOutcome = 'running' | 'failed' | 'paused_reconnect' | 'pending' | 'lost'

/** `describe()`-style operator text: the error's message, redacted, never a Google body verbatim. */
export function describeError(error: unknown): string {
  const text = error instanceof Error ? `${error.name}: ${error.message}` : String(error)
  return redactSecrets(text).slice(0, 500)
}

type RunStatus = ExportRunRow['status']

/** A folder write found that this prepare no longer owns the run (cancelled, paused, re-claimed). */
class PrepareStoppedError extends Error {}

/**
 * A compare-and-set on the run's `version`, as `note_jobs` writes are: a write that matches no
 * row means the run has changed since this prepare claimed it (a cancel, a pause, a resume and a
 * re-claim all bump `version`), and this one's view is stale. Also on its status (`from`, by
 * default `preparing`).
 */
async function fencedRun(
  db: DbClient, run: ExportRunRow, set: Partial<ExportRunRow>, from: readonly RunStatus[] = ['preparing'],
): Promise<ExportRunRow | null> {
  const [row] = await db.update(exportRuns)
    .set({ ...set, version: run.version + 1, updatedAt: new Date() })
    .where(and(eq(exportRuns.id, run.id), eq(exportRuns.userId, run.userId), eq(exportRuns.version, run.version),
      inArray(exportRuns.status, [...from])))
    .returning()
  return row ?? null
}

/**
 * Whether this prepare still owns the run: same `version`, still `preparing`. A cancel (or a
 * pause) changes both, and prepare then stops before its next Drive write. An unlocked look, for
 * use before a Drive call; a database write decides with `ownedRun` instead.
 */
async function stillPreparing(db: DbClient, run: ExportRunRow): Promise<boolean> {
  const [row] = await db.select({ id: exportRuns.id }).from(exportRuns).where(and(
    eq(exportRuns.id, run.id), eq(exportRuns.userId, run.userId), eq(exportRuns.version, run.version),
    eq(exportRuns.status, 'preparing'),
  )).limit(1)
  return Boolean(row)
}

/** The same question inside the fence, answered from the run's row locked FOR UPDATE. */
async function ownedRun(tx: Fenced, run: ExportRunRow): Promise<boolean> {
  const locked = await lockRun(tx, run.userId, run.id)
  return Boolean(locked && locked.version === run.version && locked.status === 'preparing')
}

async function failRun(deps: ExportDeps, run: ExportRunRow, code: ExportErrorCode, detail: string): Promise<PrepareOutcome> {
  const row = await fencedRun(deps.db, run, {
    status: 'failed', errorCode: code, lastError: redactSecrets(detail).slice(0, 500), finishedAt: new Date(),
  })
  return row ? 'failed' : 'lost'
}

/**
 * The run's one preparing step (spec "Prepare"): resolve the root, list the captures, work out
 * where each Murmur folder goes, insert one item per capture, and set the run `running`.
 *
 * Idempotent and re-runnable. Folder creation is W1-7's deduplicated `ensureChildFolder`, items
 * are inserted `on conflict do nothing`, and a transient Drive failure puts the run back to
 * `pending` so the next drain prepares it again from the top. Every Drive call carries this run's
 * user's token.
 */
export async function prepareRun(deps: ExportDeps, run: ExportRunRow): Promise<PrepareOutcome> {
  const claimed = await fencedRun(deps.db, run, { status: 'preparing' }, ['pending', 'preparing'])
  if (!claimed) return 'lost'
  run = claimed
  const userId = run.userId
  const req = run.request as unknown as ExportRequest

  try {
    const token = await accessTokenFor(deps, userId)
    if (!token.ok) throw new ConnectionLostError(token.code)
    const connection = token.connection
    // The run writes to the account it was started against. A different account connected since
    // must not receive it: checked here, and again on every Drive call (`account`).
    if (connection.googleAccountId !== run.googleAccountId) {
      return failRun(deps, run, 'account_mismatch', 'connected account differs from the run\'s')
    }
    const account = run.googleAccountId
    const claimedRun = run
    // Each folder write (rename, create) checks, inside its token callback, that this prepare
    // still owns the run; a cancel stops the next one.
    const folderGuard: FolderGuard = {
      account,
      beforeWrite: async () => { if (!await stillPreparing(deps.db, claimedRun)) throw new PrepareStoppedError() },
    }

    // 1. The root: the request's destination; for a single lecture, then its folder's pairing;
    //    then the default folder.
    let root: ResolvedFolder | null
    let ids: string[]
    if (req.kind === 'single') {
      const capture = await userCapture(deps.db, userId, req.captureId)
      if (!capture) return failRun(deps, run, 'capture_deleted', 'capture is gone')
      ids = [capture.id]
      if (req.destination) {
        root = await resolveFolder(deps, userId, req.destination, { account })
      } else {
        const paired = capture.folderId ? await resolvePairing(deps, userId, connection, capture.folderId, account) : null
        root = paired?.mapped && paired.resolved.ok
          ? paired.resolved
          : await resolveDefaultFolder(deps, userId, connection, account)
      }
    } else {
      root = req.destination
        ? await resolveFolder(deps, userId, req.destination, { account })
        : await resolveDefaultFolder(deps, userId, connection, account)
      ids = await userCaptureIds(deps.db, userId)
    }
    if (!root) return failRun(deps, run, 'no_default_folder', 'no destination and no default folder')
    if (!root.ok) {
      const code = root.code === 'not_found' ? 'destination_missing' : root.code
      return failRun(deps, run, code, `root: ${root.code}`)
    }
    const rootId = root.driveFolderId

    // 2. Where each Murmur folder goes. Unfiled lectures always go to the root, in both modes.
    const plan: ExportRunPlan = { rootDriveFolderId: rootId, folders: {}, unfiled: rootId }
    const warnings: string[] = []
    const rows = ids.length === 0 ? [] : await deps.db.select({ id: captures.id, folderId: captures.folderId })
      .from(captures).where(inArray(captures.id, ids))
    const byId = new Map(rows.map((r) => [r.id, r.folderId]))

    if (req.kind === 'bulk') {
      const folderIds = [...new Set(rows.map((r) => r.folderId).filter((f): f is string => !!f))]
      const folderRows = folderIds.length === 0 ? []
        : await deps.db.select().from(folders).where(inArray(folders.id, folderIds))
      // A fixed order, so a re-run prepare makes the same calls in the same order.
      for (const folder of folderRows.sort((a, b) => (a.id < b.id ? -1 : 1))) {
        // A cancel stops prepare before its next folder: a folder already being made may land,
        // and no other is started. Checked per folder, since each one is Drive calls.
        if (!await stillPreparing(deps.db, run)) return 'lost'
        if (req.mode === 'mirror') {
          const child = await ensureChildFolder(deps, userId, {
            parentDriveFolderId: rootId, name: folder.name, murmurFolderId: folder.id,
          }, folderGuard)
          plan.folders[folder.id] = child.driveFolderId
          continue
        }
        const paired = await resolvePairing(deps, userId, connection, folder.id, account)
        if (paired.mapped && paired.resolved.ok) {
          // Directly into the paired folder: no subfolder.
          plan.folders[folder.id] = paired.resolved.driveFolderId
          continue
        }
        // A pairing that no longer resolves is treated as unmapped: a warning, not a failure.
        if (paired.mapped) warnings.push(`pairing for folder ${folder.id} no longer resolves`)
        const unmapped = req.unmapped ?? 'default'
        if (unmapped === 'skip') {
          plan.folders[folder.id] = 'skip'
        } else if (unmapped === 'create') {
          const child = await ensureChildFolder(deps, userId, {
            parentDriveFolderId: rootId, name: folder.name, murmurFolderId: folder.id,
          }, folderGuard)
          plan.folders[folder.id] = child.driveFolderId
          // Saved as the pairing, so the next export reuses it; not once the run is cancelled.
          // (The folder itself is recorded in `drive_folders`, so a later export finds it.)
          // Check and insert in one fenced transaction, so a cancel or a disconnect cannot land
          // between them, and the pairing is saved only on the connection the folder was made in.
          const saved = await withUserFence(deps.db, userId, async (tx, current) => {
            if (!current || current.id !== connection.id || !await ownedRun(tx, run)) return false
            await tx.insert(folderMappings).values({
              userId, connectionId: connection.id, folderId: folder.id, driveFolderRef: child.id,
            }).onConflictDoUpdate({
              target: [folderMappings.connectionId, folderMappings.folderId],
              set: { driveFolderRef: child.id, updatedAt: sql`now()` },
            })
            return true
          })
          if (!saved) return 'lost'
        } else {
          plan.folders[folder.id] = rootId
        }
      }
    }
    if (warnings.length) plan.warnings = warnings

    // 3. One item per capture. A re-run prepare adds nothing twice.
    const values = ids.map((captureId) => {
      const folderId = byId.get(captureId) ?? null
      const parent = req.kind === 'single' ? rootId
        : folderId ? (plan.folders[folderId] ?? rootId) : plan.unfiled
      return parent === 'skip'
        ? { runId: run.id, userId, captureId, parentDriveFolderId: null, status: 'skipped' as const, errorCode: 'folder_not_exported' }
        : { runId: run.id, userId, captureId, parentDriveFolderId: parent }
    })
    // 4. Items and the move to `running` together, fenced and under the run's row lock: a cancel
    //    either lands first (nothing is inserted) or waits and then sweeps these items as it
    //    would any pending ones. Either way no item is left pending under a cancelled run.
    return await withUserFence(deps.db, userId, async (tx): Promise<PrepareOutcome> => {
      if (!await ownedRun(tx, run)) return 'lost'
      if (values.length) await tx.insert(exportItems).values(values).onConflictDoNothing()
      const done = await fencedRun(tx, run, { status: 'running', plan, errorCode: null })
      return done ? 'running' : 'lost'
    })
  } catch (error) {
    if (error instanceof PrepareStoppedError) return 'lost'
    if (error instanceof AccountMismatchError) {
      return failRun(deps, run, 'account_mismatch', 'connected account differs from the run\'s')
    }
    if (error instanceof ConnectionLostError) {
      // What this means is decided from the connection as it is now, under the fence, not from
      // what the token read saw: needing a reconnect pauses the user's runs (this one with them);
      // none fails them; and one that has been reconnected since changes nothing, so the run goes
      // back to `pending` and the next drain prepares it.
      const now = await settleLostConnection(deps.db, userId)
      if (now === 'active') {
        const row = await fencedRun(deps.db, run, { status: 'pending', lastError: error.message })
        return row ? 'pending' : 'lost'
      }
      const [after] = await deps.db.select({ status: exportRuns.status }).from(exportRuns)
        .where(and(eq(exportRuns.id, run.id), eq(exportRuns.userId, userId))).limit(1)
      return after?.status === 'paused_reconnect' || after?.status === 'failed' ? after.status : 'lost'
    }
    const failure = classifyDriveError(error)
    if (failure.transient) {
      const row = await fencedRun(deps.db, run, { status: 'pending', lastError: describeError(error) })
      return row ? 'pending' : 'lost'
    }
    return failRun(deps, run, failure.code, describeError(error))
  }
}
