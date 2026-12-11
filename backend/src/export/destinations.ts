import { and, eq } from 'drizzle-orm'
import type { DbClient } from '@/db/client'
import { driveFolders, folderMappings, type DriveFolderRow, type GoogleConnectionRow } from '@/db/schema'
import { folderUrl } from '@/google/drive'
import { defaultFolderFor } from '@/google/connection'
import { resolveFolder, driveFolderJson, type DriveFolderRefJson } from '@/google/folders'
import type { ExportDeps } from '@/export/deps'

/**
 * The Drive folders an export writes into, over W1-7's `resolveFolder` and
 * `ensureChildFolder` (which `plan.ts` calls directly). What is here is only what the export
 * adds: the default folder and a pairing, each resolved the same way, and the JSON for My Drive,
 * which has no `drive_folders` row.
 */

export const ROOT_REF = 'root'
const ROOT_NAME = 'My Drive'

export type ResolvedFolder = Awaited<ReturnType<typeof resolveFolder>>

/** A `drive_folders` row of this user's connection, by its own id. Others' ids are not found. */
export async function driveFolderByRef(
  db: DbClient, userId: string, connectionId: string, ref: string,
): Promise<DriveFolderRow | null> {
  const [row] = await db.select().from(driveFolders).where(and(
    eq(driveFolders.id, ref), eq(driveFolders.userId, userId), eq(driveFolders.connectionId, connectionId),
  )).limit(1)
  return row ?? null
}

/** The connection's default folder, checked in Drive; null when none is set. */
export async function resolveDefaultFolder(
  deps: ExportDeps, userId: string, connection: GoogleConnectionRow, account?: string,
): Promise<ResolvedFolder | null> {
  const row = await defaultFolderFor(deps.db, connection)
  return row ? resolveFolder(deps, userId, row.id, { account }) : null
}

/**
 * The pairing for a Murmur folder, checked in Drive. `mapped` is false when there is no pairing;
 * a pairing whose Drive folder no longer resolves comes back mapped with a failed `resolved`, so
 * the caller can treat it as unmapped and say so.
 */
export async function resolvePairing(
  deps: ExportDeps, userId: string, connection: GoogleConnectionRow, folderId: string, account?: string,
): Promise<{ mapped: false } | { mapped: true; resolved: ResolvedFolder }> {
  const [mapping] = await deps.db.select().from(folderMappings).where(and(
    eq(folderMappings.userId, userId), eq(folderMappings.connectionId, connection.id),
    eq(folderMappings.folderId, folderId),
  )).limit(1)
  if (!mapping) return { mapped: false }
  return { mapped: true, resolved: await resolveFolder(deps, userId, mapping.driveFolderRef, { account }) }
}

/** The spec's `DriveFolderRef`. My Drive has no row, so it is described by its alias. */
export function driveFolderRefJson(row: DriveFolderRow | null): DriveFolderRefJson {
  if (row) return driveFolderJson(row)
  return { id: ROOT_REF, driveFolderId: ROOT_REF, name: ROOT_NAME, url: folderUrl(ROOT_REF), origin: 'picked' }
}
