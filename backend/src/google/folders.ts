import { and, asc, eq, sql } from 'drizzle-orm'
import type { DbClient } from '@/db/client'
import { driveFolders, folderMappings, folders, type DriveFolderRow, type GoogleConnectionRow } from '@/db/schema'
import { isUuid } from '@/api/ids'
import { DriveError, FOLDER_MIME, type DriveFile } from '@/google/drive'
import {
  getConnection, withDriveRetryOn401, ConnectionUnavailableError, type DriveCallGuard, type GoogleDeps,
} from '@/google/connection'
import { withUserFence, type Fenced } from '@/google/fence'

/**
 * What a caller binds a folder operation's Drive calls to: every call to `account`, and each
 * write (rename, create) also to `beforeWrite`, run inside the write's token callback. See
 * `DriveCallGuard`.
 */
export type FolderGuard = { account?: string; beforeWrite?: () => Promise<void> }

export { driveFolderJson, type DriveFolderRefJson } from '@/google/json'

/**
 * The Drive folders a user's connection may write into, and map mode's pairings.
 *
 * Under `drive.file` the app cannot list the person's Drive, so `drive_folders` is the app's
 * entire view of it. Every function here takes `userId` and filters on it; another user's ids
 * are `not_found`, never a different error that would confirm they exist.
 */

/** What `resolveFolder` calls My Drive. The root is not a `drive_folders` row; it needs no pick. */
const ROOT_NAME = 'My Drive'

export async function listDriveFolders(db: DbClient, userId: string): Promise<DriveFolderRow[]> {
  return db.select().from(driveFolders)
    .where(eq(driveFolders.userId, userId))
    .orderBy(asc(driveFolders.createdAt), asc(driveFolders.id))
}

/** One of the user's folders on their current connection, by `drive_folders.id`. */
async function ownFolder(db: DbClient, userId: string, connectionId: string, ref: string): Promise<DriveFolderRow | null> {
  if (!isUuid(ref)) return null
  const [row] = await db.select().from(driveFolders).where(and(
    eq(driveFolders.id, ref), eq(driveFolders.userId, userId), eq(driveFolders.connectionId, connectionId),
  )).limit(1)
  return row ?? null
}

/**
 * Records a folder the person picked, so the app may write into it from now on. Picking the same
 * folder again refreshes its name and keeps its row (and therefore every pairing that points at
 * it). A folder the app created and the person later picked stays `created`: how the app first
 * came to hold it is what decides how mirror mode dedupes it. Runs in the pick's fenced transaction,
 * against the connection that transaction was handed.
 */
export async function recordPickedFolder(tx: Fenced, connection: GoogleConnectionRow, file: DriveFile): Promise<DriveFolderRow> {
  const [row] = await tx.insert(driveFolders)
    .values({ userId: connection.userId, connectionId: connection.id, driveFolderId: file.id, name: file.name, origin: 'picked' })
    .onConflictDoUpdate({
      target: [driveFolders.connectionId, driveFolders.driveFolderId],
      set: { name: sql`excluded.name`, updatedAt: new Date() },
    })
    .returning()
  return row
}

/**
 * A destination, checked against Drive right now: `files.get`, then the verdict.
 *
 * `ref` is a `drive_folders.id` of this user's, or `'root'` for My Drive. A 404 or a trashed
 * folder is `destination_missing`; a folder the app may not add to (no `canAddChildren`, a 403,
 * or not a folder at all) is `destination_no_access`. A transient Drive failure is **thrown**,
 * not reported as either: "Google didn't answer" is not "your folder is gone", and the runner
 * retries the one and fails the run on the other. The stored name is refreshed on success, so
 * error copy names the folder as the person last saw it.
 *
 * Throws `ConnectionUnavailableError` when there is no usable connection.
 */
export async function resolveFolder(deps: GoogleDeps, userId: string, ref: string, guard: FolderGuard = {}): Promise<
  | { ok: true; row: DriveFolderRow | null; driveFolderId: string; name: string }
  | { ok: false; code: 'not_found' | 'destination_missing' | 'destination_no_access' }
> {
  let row: DriveFolderRow | null = null
  let driveFolderId = 'root'
  if (ref !== 'root') {
    const connection = await getConnection(deps.db, userId)
    row = connection ? await ownFolder(deps.db, userId, connection.id, ref) : null
    if (!row) return { ok: false, code: 'not_found' }
    driveFolderId = row.driveFolderId
  }

  let file: DriveFile
  try {
    // UNVERIFIED until W1-0: that `files.get('root')` answers under `drive.file`.
    file = await withDriveRetryOn401(deps, userId, (token) => deps.drive.getFile(token, driveFolderId),
      { account: guard.account })
  } catch (e) {
    if (e instanceof DriveError && e.kind === 'not_found') return { ok: false, code: 'destination_missing' }
    if (e instanceof DriveError && e.kind === 'no_access') return { ok: false, code: 'destination_no_access' }
    throw e
  }
  if (file.trashed) return { ok: false, code: 'destination_missing' }
  if (file.mimeType !== FOLDER_MIME || !file.canAddChildren) return { ok: false, code: 'destination_no_access' }

  if (!row) return { ok: true, row: null, driveFolderId: file.id, name: ROOT_NAME }
  if (row.name !== file.name) {
    const [renamed] = await deps.db.update(driveFolders)
      .set({ name: file.name, updatedAt: new Date() })
      .where(and(eq(driveFolders.id, row.id), eq(driveFolders.userId, userId)))
      .returning()
    row = renamed
  }
  return { ok: true, row, driveFolderId: row.driveFolderId, name: row.name }
}

/**
 * Find or create a child folder, without ever making two (spec, "Folder creation is deduplicated
 * the same way").
 *
 * The dedupe key is `murmurFolderId` (mirror mode: one Drive folder per Murmur folder per parent)
 * or `requestId` ("Create folder" from the export screen: one per tap, however often it is
 * retried). In order:
 *
 *   1. `drive_folders`, by that key. A mirror folder found there is checked in Drive: renamed if
 *      the Murmur folder's name changed (same id, so links keep working), and forgotten if the
 *      person deleted it, so it is made again. A `requestId` hit is returned as it is — it is a
 *      retried tap, and the first answer stands.
 *   2. Drive, by `appProperties` (`murmurUserId`, the key, `murmurParentId`): an earlier attempt
 *      that created the folder and died before step 4. The oldest match is adopted.
 *   3. `files.create`, carrying those `appProperties`.
 *   4. The `drive_folders` row, immediately. If a concurrent call won the race to the unique
 *      index, its row is returned instead.
 *
 * With neither key there is nothing to dedupe on, so it always creates.
 */
export async function ensureChildFolder(deps: GoogleDeps, userId: string, a: {
  parentDriveFolderId: string; name: string; murmurFolderId?: string; requestId?: string
}, guard: FolderGuard = {}): Promise<DriveFolderRow> {
  return (await ensureChildFolderDetailed(deps, userId, a, guard)).row
}

/** `ensureChildFolder`, also saying whether this call recorded the folder (`POST` answers 201). */
export async function ensureChildFolderDetailed(deps: GoogleDeps, userId: string, a: {
  parentDriveFolderId: string; name: string; murmurFolderId?: string; requestId?: string
}, guard: FolderGuard = {}): Promise<{ row: DriveFolderRow; created: boolean }> {
  const read: DriveCallGuard = { account: guard.account }
  const write: DriveCallGuard = { account: guard.account, beforeCall: guard.beforeWrite }
  const connection = await getConnection(deps.db, userId)
  if (!connection) throw new Error('ensureChildFolder: user has no Google connection')
  const { parentDriveFolderId: parent, name } = a

  const findRecorded = async (): Promise<DriveFolderRow | null> => {
    const base = [eq(driveFolders.userId, userId), eq(driveFolders.connectionId, connection.id)]
    let where
    if (a.requestId) where = and(...base, eq(driveFolders.requestId, a.requestId))
    else if (a.murmurFolderId) {
      where = and(...base, eq(driveFolders.origin, 'created'),
        eq(driveFolders.murmurFolderId, a.murmurFolderId), eq(driveFolders.parentDriveFolderId, parent))
    } else return null
    const [row] = await deps.db.select().from(driveFolders).where(where).limit(1)
    return row ?? null
  }

  // 1. Our own record.
  const recorded = await findRecorded()
  if (recorded && a.requestId) return { row: recorded, created: false }
  if (recorded) {
    let live: DriveFile | null = null
    try {
      live = await withDriveRetryOn401(deps, userId, (t) => deps.drive.getFile(t, recorded.driveFolderId), read)
    } catch (e) {
      if (!(e instanceof DriveError && e.kind === 'not_found')) throw e
    }
    if (live && !live.trashed) {
      if (live.name === name && recorded.name === name) return { row: recorded, created: false }
      if (live.name !== name) await withDriveRetryOn401(deps, userId, (t) => deps.drive.renameFile(t, recorded.driveFolderId, name), write)
      const [renamed] = await deps.db.update(driveFolders).set({ name, updatedAt: new Date() })
        .where(and(eq(driveFolders.id, recorded.id), eq(driveFolders.userId, userId))).returning()
      return { row: renamed, created: false }
    }
    // Deleted or binned in Drive: forget it, and make it again below. Fenced, because the delete
    // cascades to the pairings that point at the row (`google/fence.ts`).
    await withUserFence(deps.db, userId, (tx) =>
      tx.delete(driveFolders).where(and(eq(driveFolders.id, recorded.id), eq(driveFolders.userId, userId))))
  }

  // 2. A folder an earlier attempt created but never recorded.
  const appProperties: Record<string, string> = { murmurUserId: userId, murmurParentId: parent }
  if (a.murmurFolderId) appProperties.murmurFolderId = a.murmurFolderId
  else if (a.requestId) appProperties.murmurRequestId = a.requestId
  const hasKey = Boolean(a.murmurFolderId || a.requestId)

  let file: DriveFile | undefined
  if (hasKey) {
    const matches = await withDriveRetryOn401(deps, userId,
      (t) => deps.drive.findByAppProperties(t, appProperties, { mimeType: FOLDER_MIME }), read)
    file = matches.find((m) => m.parents.includes(parent)) ?? matches[0]
    if (file && file.name !== name) {
      file = await withDriveRetryOn401(deps, userId, (t) => deps.drive.renameFile(t, file!.id, name), write)
    }
  }

  // 3. Create.
  file ??= await withDriveRetryOn401(deps, userId,
    (t) => deps.drive.createFolder(t, { name, parentId: parent, appProperties }), write)

  // 4. Record, straight away.
  //    Fenced: the row references the connection, which must still be the one read at the top (a
  //    disconnect or a replace since then means this folder belongs to no current connection).
  const recordedFile = file
  const [inserted] = await withUserFence(deps.db, userId, async (tx, current) => {
    if (!current || current.id !== connection.id) throw new ConnectionUnavailableError('not_connected')
    return tx.insert(driveFolders).values({
      userId, connectionId: connection.id, driveFolderId: recordedFile.id, name, origin: 'created',
      murmurFolderId: a.murmurFolderId ?? null, parentDriveFolderId: parent, requestId: a.requestId ?? null,
    }).onConflictDoNothing().returning()
  })
  if (inserted) return { row: inserted, created: true }

  const winner = (await findRecorded()) ?? (await deps.db.select().from(driveFolders).where(and(
    eq(driveFolders.userId, userId), eq(driveFolders.connectionId, connection.id), eq(driveFolders.driveFolderId, file.id),
  )).limit(1))[0]
  if (!winner) throw new Error('ensureChildFolder: insert conflicted but no row was found')
  return { row: winner, created: false }
}

/** Pair a Murmur folder with one of the user's Drive folders (replacing any earlier pairing). */
export async function setMapping(db: DbClient, userId: string, folderId: string, driveFolderRef: string): Promise<
  | { ok: true; folderId: string; driveFolder: DriveFolderRow }
  | { ok: false; code: 'not_found' | 'not_connected' }
> {
  // Fenced: the pairing references the connection and one of its folders, so both are read and
  // the pairing written under the connection's lock (`google/fence.ts`).
  return withUserFence(db, userId, async (tx, connection) => {
    if (!connection) return { ok: false, code: 'not_connected' }
    if (!isUuid(folderId)) return { ok: false, code: 'not_found' }
    const [folder] = await tx.select({ id: folders.id }).from(folders).where(eq(folders.id, folderId)).limit(1)
    if (!folder) return { ok: false, code: 'not_found' }
    const driveFolder = await ownFolder(tx, userId, connection.id, driveFolderRef)
    if (!driveFolder) return { ok: false, code: 'not_found' }

    await tx.insert(folderMappings)
      .values({ userId, connectionId: connection.id, folderId, driveFolderRef: driveFolder.id })
      .onConflictDoUpdate({
        target: [folderMappings.connectionId, folderMappings.folderId],
        set: { driveFolderRef: driveFolder.id, updatedAt: new Date() },
      })
    return { ok: true, folderId, driveFolder }
  })
}

export async function removeMapping(db: DbClient, userId: string, folderId: string): Promise<boolean> {
  if (!isUuid(folderId)) return false
  const rows = await db.delete(folderMappings)
    .where(and(eq(folderMappings.userId, userId), eq(folderMappings.folderId, folderId)))
    .returning({ folderId: folderMappings.folderId })
  return rows.length > 0
}

export async function listMappings(db: DbClient, userId: string): Promise<{
  folderId: string; folderName: string; driveFolder: DriveFolderRow
}[]> {
  const rows = await db.select({ folderId: folders.id, folderName: folders.name, driveFolder: driveFolders })
    .from(folderMappings)
    .innerJoin(folders, eq(folders.id, folderMappings.folderId))
    .innerJoin(driveFolders, and(eq(driveFolders.id, folderMappings.driveFolderRef), eq(driveFolders.userId, userId)))
    .where(eq(folderMappings.userId, userId))
    .orderBy(asc(folders.name), asc(folders.id))
  return rows
}
