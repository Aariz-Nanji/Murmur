import { sql } from 'drizzle-orm'
import { driveFolders, type DriveFolderRow } from '@/db/schema'
import type { DriveFile } from '@/google/drive'
import { getConnection, type GoogleDeps } from '@/google/connection'

export { driveFolderJson, type DriveFolderRefJson } from '@/google/json'

/**
 * Records a folder the person picked, so the app may write into it from now on. Picking the same
 * folder again refreshes its name and keeps its row (and therefore every pairing that points at
 * it). A folder the app created and the person later picked stays `created`: how the app first
 * came to hold it is what decides how mirror mode dedupes it.
 */
export async function recordPickedFolder(deps: GoogleDeps, userId: string, file: DriveFile): Promise<DriveFolderRow> {
  const connection = await getConnection(deps.db, userId)
  if (!connection) throw new Error('recordPickedFolder: user has no Google connection')
  const [row] = await deps.db.insert(driveFolders)
    .values({ userId, connectionId: connection.id, driveFolderId: file.id, name: file.name, origin: 'picked' })
    .onConflictDoUpdate({
      target: [driveFolders.connectionId, driveFolders.driveFolderId],
      set: { name: sql`excluded.name`, updatedAt: new Date() },
    })
    .returning()
  return row
}
