import { and, eq, inArray, sql } from 'drizzle-orm'
import {
  captures, folders, folderMappings, exportRuns, exportItems,
  type ExportRunPlan, type ExportRunRow, type GoogleConnectionRow,
} from '@/db/schema'
import { redactSecrets } from '@/google/crypto'
import { ConnectionLostError, type ExportDeps } from '@/export/deps'
import { classifyDriveError, type ExportErrorCode } from '@/export/failure'
import {
  checkFolder, driveFolderByDriveId, driveFolderByRef, ensureChildFolder, resolveFolderRef,
  type ResolvedFolder,
} from '@/export/destinations'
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

/** The pairing for a Murmur folder, if its Drive folder still resolves. */
async function pairedFolder(
  deps: ExportDeps, userId: string, connection: GoogleConnectionRow, folderId: string,
): Promise<{ mapped: boolean; resolved: ResolvedFolder | null }> {
  const [mapping] = await deps.db.select().from(folderMappings).where(and(
    eq(folderMappings.userId, userId), eq(folderMappings.connectionId, connection.id),
    eq(folderMappings.folderId, folderId),
  )).limit(1)
  if (!mapping) return { mapped: false, resolved: null }
  const row = await driveFolderByRef(deps.db, userId, connection.id, mapping.driveFolderRef)
  if (!row) return { mapped: true, resolved: null }
  return { mapped: true, resolved: await checkFolder(deps, userId, { row, driveFolderId: row.driveFolderId }) }
}

/** The connection's default folder, checked. */
async function defaultFolder(deps: ExportDeps, userId: string, connection: GoogleConnectionRow): Promise<ResolvedFolder | null> {
  if (!connection.defaultDriveFolderId) return null
  const row = await driveFolderByDriveId(deps.db, userId, connection.id, connection.defaultDriveFolderId)
  return checkFolder(deps, userId, { row, driveFolderId: connection.defaultDriveFolderId })
}

/**
 * The run's one preparing step (spec "Prepare"): resolve the root, list the captures, work out
 * where each Murmur folder goes, insert one item per capture, and set the run `running`.
 *
 * Idempotent and re-runnable. Folder creation is deduplicated, items are inserted
 * `on conflict do nothing`, and a transient Drive failure puts the run back to `pending` so the
 * next drain prepares it again from the top. Every Drive call carries this run's user's token.
 */
export async function prepareRun(deps: ExportDeps, run: ExportRunRow): Promise<PrepareOutcome> {
  const claimed = await fencedRun(deps, run, { status: 'preparing' })
  if (!claimed) return 'lost'
  run = claimed
  const userId = run.userId
  const req = run.request as unknown as ExportRequest

  try {
    const token = await deps.tokens.accessTokenFor(userId)
    if (!token.ok) throw new ConnectionLostError(token.code)
    const connection = token.connection
    // The run writes to the account it was started against. A different account connected since
    // must not receive it.
    if (connection.googleAccountId !== run.googleAccountId) {
      return failRun(deps, run, 'account_mismatch', 'connected account differs from the run\'s')
    }

    // 1. The root: the request's destination; for a single lecture, then its folder's pairing;
    //    then the default folder.
    let root: ResolvedFolder | null = null
    let ids: string[]
    if (req.kind === 'single') {
      const capture = await userCapture(deps.db, userId, req.captureId)
      if (!capture) return failRun(deps, run, 'capture_deleted', 'capture is gone')
      ids = [capture.id]
      if (req.destination) {
        root = await resolveFolderRef(deps, userId, connection.id, req.destination)
      } else {
        const paired = capture.folderId ? await pairedFolder(deps, userId, connection, capture.folderId) : null
        root = paired?.resolved?.ok ? paired.resolved : await defaultFolder(deps, userId, connection)
      }
    } else {
      root = req.destination
        ? await resolveFolderRef(deps, userId, connection.id, req.destination)
        : await defaultFolder(deps, userId, connection)
      ids = await userCaptureIds(deps.db, userId)
    }
    if (!root) return failRun(deps, run, 'no_default_folder', 'no destination and no default folder')
    if (!root.ok) {
      const code = root.code === 'not_found' ? 'destination_missing' : root.code
      return failRun(deps, run, code, `root ${root.name}: ${root.code}`)
    }

    // 2. Where each Murmur folder goes. Unfiled lectures always go to the root, in both modes.
    const plan: ExportRunPlan = { rootDriveFolderId: root.driveFolderId, folders: {}, unfiled: root.driveFolderId }
    const warnings: string[] = []
    const rows = ids.length === 0 ? [] : await deps.db.select({ id: captures.id, folderId: captures.folderId })
      .from(captures).where(inArray(captures.id, ids))
    const byId = new Map(rows.map((r) => [r.id, r.folderId]))

    if (req.kind === 'bulk') {
      const folderIds = [...new Set(rows.map((r) => r.folderId).filter((f): f is string => !!f))].sort()
      const folderRows = folderIds.length === 0 ? [] : await deps.db.select().from(folders).where(inArray(folders.id, folderIds))
      for (const folder of folderRows.sort((a, b) => (a.id < b.id ? -1 : 1))) {
        if (req.mode === 'mirror') {
          const child = await ensureChildFolder(deps, userId, connection.id, {
            parentDriveFolderId: root.driveFolderId, name: folder.name, murmurFolderId: folder.id,
          })
          plan.folders[folder.id] = child.driveFolderId
          continue
        }
        const paired = await pairedFolder(deps, userId, connection, folder.id)
        if (paired.resolved?.ok) {
          plan.folders[folder.id] = paired.resolved.driveFolderId
          continue
        }
        // A pairing that no longer resolves is treated as unmapped: a warning, not a failure.
        if (paired.mapped) warnings.push(`pairing for folder ${folder.id} no longer resolves`)
        const unmapped = req.unmapped ?? 'default'
        if (unmapped === 'skip') {
          plan.folders[folder.id] = 'skip'
        } else if (unmapped === 'create') {
          const child = await ensureChildFolder(deps, userId, connection.id, {
            parentDriveFolderId: root.driveFolderId, name: folder.name, murmurFolderId: folder.id,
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
          plan.folders[folder.id] = root.driveFolderId
        }
      }
    }
    if (warnings.length) plan.warnings = warnings

    // 3. One item per capture. A re-run prepare adds nothing twice.
    const values = ids.map((captureId) => {
      const folderId = byId.get(captureId) ?? null
      const parent = req.kind === 'single' ? root.driveFolderId
        : folderId ? (plan.folders[folderId] ?? root.driveFolderId) : plan.unfiled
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
