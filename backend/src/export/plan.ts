import { and, eq, inArray, sql } from 'drizzle-orm'
import {
  captures, folders, folderMappings, exportRuns, exportItems,
  type ExportRunPlan, type ExportRunRow,
} from '@/db/schema'
import { redactSecrets } from '@/google/crypto'
import { accessTokenFor } from '@/google/connection'
import { ensureChildFolder, resolveFolder } from '@/google/folders'
import { ConnectionLostError, type ExportDeps } from '@/export/deps'
import { classifyDriveError, type ExportErrorCode } from '@/export/failure'
import { resolveDefaultFolder, resolvePairing, type ResolvedFolder } from '@/export/destinations'
import { userCapture, userCaptureIds, type ExportRequest } from '@/export/runs'

export type PrepareOutcome = 'running' | 'failed' | 'paused_reconnect' | 'pending' | 'lost'

/** `describe()`-style operator text: the error's message, redacted, never a Google body verbatim. */
export function describeError(error: unknown): string {
  const text = error instanceof Error ? `${error.name}: ${error.message}` : String(error)
  return redactSecrets(text).slice(0, 500)
}

/**
 * Fenced on the run's `version`, as `note_jobs` writes are fenced: a write that matches no row
 * means another worker has since claimed the run, and this one's view is stale.
 */
async function fencedRun(deps: ExportDeps, run: ExportRunRow, set: Partial<ExportRunRow>): Promise<ExportRunRow | null> {
  const [row] = await deps.db.update(exportRuns)
    .set({ ...set, version: run.version + 1, updatedAt: new Date() })
    .where(and(eq(exportRuns.id, run.id), eq(exportRuns.userId, run.userId), eq(exportRuns.version, run.version)))
    .returning()
  return row ?? null
}

async function failRun(deps: ExportDeps, run: ExportRunRow, code: ExportErrorCode, detail: string): Promise<PrepareOutcome> {
  const row = await fencedRun(deps, run, {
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
  const claimed = await fencedRun(deps, run, { status: 'preparing' })
  if (!claimed) return 'lost'
  run = claimed
  const userId = run.userId
  const req = run.request as unknown as ExportRequest

  try {
    const token = await accessTokenFor(deps, userId)
    if (!token.ok) throw new ConnectionLostError(token.code)
    const connection = token.connection
    // The run writes to the account it was started against. A different account connected since
    // must not receive it.
    if (connection.googleAccountId !== run.googleAccountId) {
      return failRun(deps, run, 'account_mismatch', 'connected account differs from the run\'s')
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
        root = await resolveFolder(deps, userId, req.destination)
      } else {
        const paired = capture.folderId ? await resolvePairing(deps, userId, connection, capture.folderId) : null
        root = paired?.mapped && paired.resolved.ok
          ? paired.resolved
          : await resolveDefaultFolder(deps, userId, connection)
      }
    } else {
      root = req.destination
        ? await resolveFolder(deps, userId, req.destination)
        : await resolveDefaultFolder(deps, userId, connection)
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
        if (req.mode === 'mirror') {
          const child = await ensureChildFolder(deps, userId, {
            parentDriveFolderId: rootId, name: folder.name, murmurFolderId: folder.id,
          })
          plan.folders[folder.id] = child.driveFolderId
          continue
        }
        const paired = await resolvePairing(deps, userId, connection, folder.id)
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
          })
          plan.folders[folder.id] = child.driveFolderId
          // Saved as the pairing, so the next export reuses it.
          await deps.db.insert(folderMappings).values({
            userId, connectionId: connection.id, folderId: folder.id, driveFolderRef: child.id,
          }).onConflictDoUpdate({
            target: [folderMappings.connectionId, folderMappings.folderId],
            set: { driveFolderRef: child.id, updatedAt: sql`now()` },
          })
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
    if (values.length) await deps.db.insert(exportItems).values(values).onConflictDoNothing()

    const done = await fencedRun(deps, run, { status: 'running', plan, errorCode: null })
    return done ? 'running' : 'lost'
  } catch (error) {
    if (error instanceof ConnectionLostError) {
      if (error.code === 'not_connected') return failRun(deps, run, 'not_connected', error.message)
      // `accessTokenFor` has already paused the user's runs; this fenced write is for the case
      // where the connection was already marked before this drain started.
      const row = await fencedRun(deps, run, { status: 'paused_reconnect', lastError: error.message })
      return row ? 'paused_reconnect' : 'lost'
    }
    const failure = classifyDriveError(error)
    if (failure.transient) {
      const row = await fencedRun(deps, run, { status: 'pending', lastError: describeError(error) })
      return row ? 'pending' : 'lost'
    }
    return failRun(deps, run, failure.code, describeError(error))
  }
}
