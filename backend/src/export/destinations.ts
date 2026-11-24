import { and, eq } from 'drizzle-orm'
import type { DbClient } from '@/db/client'
import { driveFolders, type DriveFolderRow } from '@/db/schema'
import { DriveError, FOLDER_MIME, folderUrl } from '@/google/drive'
import { withDrive, type ExportDeps } from '@/export/deps'

/**
 * The Drive folders an export resolves and creates.
 *
 * **Interim, and W2's own.** These follow the semantics of W1-7's frozen `resolveFolder` and
 * `ensureChildFolder` (plan, W1-7 "Interfaces"), which had not merged when W2 was built. They
 * use the same table, the same unique indexes and the same `appProperties` keys, so the two
 * agree row for row; once W1-7 lands, `plan.ts` should call W1-7's and this file should go.
 */

export const ROOT_REF = 'root'
const ROOT_NAME = 'My Drive'

export type ResolvedFolder =
  | { ok: true; row: DriveFolderRow | null; driveFolderId: string; name: string }
  | { ok: false; code: 'not_found' | 'destination_missing' | 'destination_no_access'; name: string }

/** A `drive_folders` row of this user's connection, by its own id. Others' ids are not found. */
export async function driveFolderByRef(
  db: DbClient, userId: string, connectionId: string, ref: string,
): Promise<DriveFolderRow | null> {
  const [row] = await db.select().from(driveFolders).where(and(
    eq(driveFolders.id, ref), eq(driveFolders.userId, userId), eq(driveFolders.connectionId, connectionId),
  )).limit(1)
  return row ?? null
}

/** A `drive_folders` row of this user's connection, by Drive's id. */
export async function driveFolderByDriveId(
  db: DbClient, userId: string, connectionId: string, driveFolderId: string,
): Promise<DriveFolderRow | null> {
  const [row] = await db.select().from(driveFolders).where(and(
    eq(driveFolders.driveFolderId, driveFolderId), eq(driveFolders.userId, userId),
    eq(driveFolders.connectionId, connectionId),
  )).limit(1)
  return row ?? null
}

/**
 * Check a folder the export is about to write into: `files.get`, then 404 or trashed is
 * `destination_missing` and not writable is `destination_no_access`. A successful check
 * refreshes the stored name, which is what error messages quote.
 */
export async function checkFolder(
  deps: ExportDeps, userId: string, target: { row: DriveFolderRow | null; driveFolderId: string },
): Promise<ResolvedFolder> {
  const knownName = target.row?.name ?? (target.driveFolderId === ROOT_REF ? ROOT_NAME : 'that folder')
  try {
    const file = await withDrive(deps, userId, (t) => deps.drive.getFile(t, target.driveFolderId))
    if (file.trashed) return { ok: false, code: 'destination_missing', name: knownName }
    if (file.mimeType !== FOLDER_MIME || !file.canAddChildren) {
      return { ok: false, code: 'destination_no_access', name: knownName }
    }
    if (target.row && target.row.name !== file.name && target.driveFolderId !== ROOT_REF) {
      await deps.db.update(driveFolders).set({ name: file.name, updatedAt: new Date() })
        .where(and(eq(driveFolders.id, target.row.id), eq(driveFolders.userId, userId)))
    }
    return {
      ok: true, row: target.row, driveFolderId: target.driveFolderId,
      name: target.driveFolderId === ROOT_REF ? ROOT_NAME : file.name,
    }
  } catch (error) {
    if (error instanceof DriveError && error.kind === 'not_found') {
      return { ok: false, code: 'destination_missing', name: knownName }
    }
    if (error instanceof DriveError && error.kind === 'no_access') {
      return { ok: false, code: 'destination_no_access', name: knownName }
    }
    throw error
  }
}

/** `ref` is a `drive_folders.id` of this user's connection, or `'root'` for My Drive. */
export async function resolveFolderRef(
  deps: ExportDeps, userId: string, connectionId: string, ref: string,
): Promise<ResolvedFolder> {
  if (ref === ROOT_REF) return checkFolder(deps, userId, { row: null, driveFolderId: ROOT_REF })
  const row = await driveFolderByRef(deps.db, userId, connectionId, ref)
  if (!row) return { ok: false, code: 'not_found', name: 'that folder' }
  return checkFolder(deps, userId, { row, driveFolderId: row.driveFolderId })
}

/**
 * Find or create the Drive folder `name` for Murmur folder `murmurFolderId` under
 * `parentDriveFolderId`, deduplicated three ways: the `drive_folders` row (unique on connection,
 * Murmur folder and parent), then an `appProperties` search for a folder an earlier attempt
 * created before crashing, then a create. A found folder whose name no longer matches the Murmur
 * folder is renamed, keeping its id. A recorded folder that was deleted in Drive is made again.
 */
export async function ensureChildFolder(deps: ExportDeps, userId: string, connectionId: string, a: {
  parentDriveFolderId: string; name: string; murmurFolderId: string
}): Promise<DriveFolderRow> {
  const where = and(
    eq(driveFolders.userId, userId), eq(driveFolders.connectionId, connectionId),
    eq(driveFolders.origin, 'created'), eq(driveFolders.murmurFolderId, a.murmurFolderId),
    eq(driveFolders.parentDriveFolderId, a.parentDriveFolderId),
  )
  const [existing] = await deps.db.select().from(driveFolders).where(where).limit(1)
  if (existing) {
    try {
      const file = await withDrive(deps, userId, (t) => deps.drive.getFile(t, existing.driveFolderId))
      if (!file.trashed) {
        if (file.name !== a.name) {
          await withDrive(deps, userId, (t) => deps.drive.renameFile(t, existing.driveFolderId, a.name))
        }
        if (existing.name !== a.name) {
          await deps.db.update(driveFolders).set({ name: a.name, updatedAt: new Date() })
            .where(eq(driveFolders.id, existing.id))
        }
        return { ...existing, name: a.name }
      }
    } catch (error) {
      if (!(error instanceof DriveError && error.kind === 'not_found')) throw error
    }
    // Gone from Drive: forget the row so the unique index lets the replacement be recorded.
    await deps.db.delete(driveFolders).where(eq(driveFolders.id, existing.id))
  }

  const props = { murmurUserId: userId, murmurFolderId: a.murmurFolderId, murmurParentId: a.parentDriveFolderId }
  const [found] = await withDrive(deps, userId, (t) =>
    deps.drive.findByAppProperties(t, props, { mimeType: FOLDER_MIME }))
  let file = found
  if (file) {
    if (file.name !== a.name) {
      file = await withDrive(deps, userId, (t) => deps.drive.renameFile(t, found.id, a.name))
    }
  } else {
    file = await withDrive(deps, userId, (t) => deps.drive.createFolder(t, {
      name: a.name, parentId: a.parentDriveFolderId, appProperties: props,
    }))
  }

  const [row] = await deps.db.insert(driveFolders).values({
    userId, connectionId, driveFolderId: file.id, name: a.name, origin: 'created',
    murmurFolderId: a.murmurFolderId, parentDriveFolderId: a.parentDriveFolderId,
  }).onConflictDoNothing().returning()
  if (row) return row
  // Another worker recorded it first; theirs is the same Drive folder or an earlier one.
  const [winner] = await deps.db.select().from(driveFolders).where(where).limit(1)
  return winner
}

/** The spec's `DriveFolderRef`. My Drive has no row, so it is described by its alias. */
export function driveFolderRefJson(row: DriveFolderRow | null, driveFolderId?: string) {
  if (!row) {
    const id = driveFolderId ?? ROOT_REF
    return { id, driveFolderId: id, name: ROOT_NAME, url: folderUrl(id), origin: 'picked' as const }
  }
  return {
    id: row.id, driveFolderId: row.driveFolderId, name: row.name, url: folderUrl(row.driveFolderId),
    origin: row.origin,
  }
}
