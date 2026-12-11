import { and, asc, eq, sql } from 'drizzle-orm'
import type { DbClient } from '@/db/client'
import { captureExports, type CaptureExportRow, type ExportOutcome } from '@/db/schema'
import { DOC_MIME, DriveError, type DriveFile } from '@/google/drive'
import { withUserFence } from '@/google/fence'
import { withDrive, type DriveCallGuard, type ExportDeps } from '@/export/deps'

export type ExportOneInput = {
  userId: string
  googleAccountId: string
  captureId: string
  parentDriveFolderId: string
  name: string
  html: string
  hash: string
  noteId: string | null
  exportItemId: string
  /**
   * Called immediately before each attempt of each Drive write (create or update), after its
   * token is in hand. It throws to stop the write: the runner uses it to start no new write for a
   * run that was cancelled or paused meanwhile, or for an item another worker has reclaimed.
   */
  beforeWrite?: () => Promise<void>
}

export type ExportOneResult = {
  fileId: string
  outcome: ExportOutcome
  /** Other Murmur-made Docs for the same key, found by search and left alone. Operator log only. */
  duplicates: string[]
}

/**
 * The `appProperties` every Doc carries: who, which lecture, which destination. Together they are
 * the search key that finds a Doc an earlier attempt created and then crashed before recording.
 */
export function docAppProperties(a: { userId: string; captureId: string; parentDriveFolderId: string }) {
  return { murmurUserId: a.userId, murmurCaptureId: a.captureId, murmurParentId: a.parentDriveFolderId }
}

const isGone = (e: unknown) => e instanceof DriveError && e.kind === 'not_found'

/**
 * Put one lecture's Doc in one destination, exactly once (spec "Idempotency" and "Advance one
 * item", step 3).
 *
 * 1. **A record exists:** fetch the Doc. Live and the hash unchanged is `unchanged`, with no
 *    write. Live and changed is updated in place, keeping its id, wherever the person has moved
 *    it. Deleted or in the bin (404 or `trashed`) falls through to step 2 and reports
 *    `recreated`. Any other error (403, 5xx) is thrown: a Doc that cannot be read right now is not
 *    a Doc that is gone, and recreating it would make a second copy.
 * 2. **No live record:** search `appProperties`. A match means an earlier attempt uploaded and
 *    crashed before the record write; the oldest is adopted and updated. Otherwise create.
 * 3. **Record immediately** after the Drive call, so the crash window is milliseconds.
 *
 * Every Drive call is bound to `googleAccountId`; `beforeWrite` runs inside each write's token
 * callback, after the reads that decide which write it is and after any refresh or 401.
 *
 * More than one search match is the residual window the spec admits (search lag plus a stalled
 * worker). The oldest is kept, the rest are logged and returned, and nothing is deleted.
 */
export async function exportOne(deps: ExportDeps, a: ExportOneInput): Promise<ExportOneResult> {
  // Every call is bound to the account the run was started against; writes are also checked.
  const read: DriveCallGuard = { account: a.googleAccountId }
  const write: DriveCallGuard = { account: a.googleAccountId, beforeCall: a.beforeWrite }
  const [record] = await deps.db.select().from(captureExports).where(and(
    eq(captureExports.userId, a.userId),
    eq(captureExports.googleAccountId, a.googleAccountId),
    eq(captureExports.captureId, a.captureId),
    eq(captureExports.parentDriveFolderId, a.parentDriveFolderId),
  )).limit(1)

  let recreating = false
  if (record) {
    let live: DriveFile | null = null
    try {
      live = await withDrive(deps, a.userId, (t) => deps.drive.getFile(t, record.driveFileId), read)
    } catch (error) {
      if (!isGone(error)) throw error
    }
    if (live && !live.trashed) {
      if (record.contentHash === a.hash) {
        return { fileId: live.id, outcome: 'unchanged', duplicates: [] }
      }
      await withDrive(deps, a.userId, (t) => deps.drive.updateDoc(t, live.id, { name: a.name, html: a.html }), write)
      await writeRecord(deps.db, a, live.id)
      return { fileId: live.id, outcome: 'updated', duplicates: [] }
    }
    recreating = true
  }

  const props = docAppProperties(a)
  const found = await withDrive(deps, a.userId, (t) =>
    deps.drive.findByAppProperties(t, props, { mimeType: DOC_MIME }), read)
  if (found.length > 0) {
    const [oldest, ...rest] = found
    const duplicates = rest.map((f) => f.id)
    if (duplicates.length > 0) {
      // Operator-facing: ids only, never a token or a Google message.
      console.warn(`export ${a.exportItemId}: kept ${oldest.id}, duplicate Docs left in place: ${duplicates.join(', ')}`)
    }
    await withDrive(deps, a.userId, (t) => deps.drive.updateDoc(t, oldest.id, { name: a.name, html: a.html }), write)
    await writeRecord(deps.db, a, oldest.id)
    return { fileId: oldest.id, outcome: 'adopted', duplicates }
  }

  const created = await withDrive(deps, a.userId, (t) => deps.drive.createDoc(t, {
    name: a.name, parentId: a.parentDriveFolderId, html: a.html, appProperties: props,
  }), write)
  await writeRecord(deps.db, a, created.id)
  return { fileId: created.id, outcome: recreating ? 'recreated' : 'created', duplicates: [] }
}

/**
 * The durable "user, account, lecture, destination → Doc" record, upserted on its unique key.
 *
 * Fenced (`google/fence.ts`): the upsert locks an existing record and then checks its foreign
 * keys to the capture and the note, and a capture delete holds those and reaches for the record.
 * Under the user's fence, which that delete also takes, the two are serial. If the capture has
 * been deleted meanwhile the insert fails on its foreign key, as it always did.
 */
async function writeRecord(db: DbClient, a: ExportOneInput, driveFileId: string): Promise<void> {
  const now = new Date()
  await withUserFence(db, a.userId, (tx) => tx.insert(captureExports).values({
    userId: a.userId, googleAccountId: a.googleAccountId, captureId: a.captureId,
    parentDriveFolderId: a.parentDriveFolderId, driveFileId, noteId: a.noteId, contentHash: a.hash,
    exportedAt: now, updatedAt: now,
  }).onConflictDoUpdate({
    target: [captureExports.userId, captureExports.googleAccountId, captureExports.captureId,
      captureExports.parentDriveFolderId],
    set: { driveFileId, noteId: a.noteId, contentHash: a.hash, updatedAt: sql`now()` },
  }))
}

/** Every destination this user has exported one lecture to, oldest first. */
export async function exportsForCapture(db: DbClient, userId: string, captureId: string): Promise<CaptureExportRow[]> {
  return db.select().from(captureExports)
    .where(and(eq(captureExports.userId, userId), eq(captureExports.captureId, captureId)))
    .orderBy(asc(captureExports.exportedAt), asc(captureExports.id))
}
