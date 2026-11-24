import type { DriveFolderRow, GoogleConnectionRow } from '@/db/schema'
import { folderUrl } from '@/google/drive'

/**
 * The spec's shared JSON shapes for Google rows. One place, because W2's export summaries embed
 * `DriveFolderRef` too, and MurmurKit decodes exactly these keys.
 */

export type DriveFolderRefJson = {
  /** `drive_folders.id`: what every request that names a folder sends back. */
  id: string
  driveFolderId: string
  name: string
  url: string
  origin: 'picked' | 'created'
}

export type ConnectionJson = {
  status: 'active' | 'needs_reconnect'
  email: string
  connectedAt: string
  defaultFolder: DriveFolderRefJson | null
}

export function driveFolderJson(row: DriveFolderRow): DriveFolderRefJson {
  return {
    id: row.id,
    driveFolderId: row.driveFolderId,
    name: row.name,
    url: folderUrl(row.driveFolderId),
    origin: row.origin,
  }
}

/** Never carries the token, the account id or `last_error`: none of them is the device's business. */
export function connectionJson(row: GoogleConnectionRow, defaultFolder: DriveFolderRow | null): ConnectionJson {
  return {
    status: row.status,
    email: row.googleEmail,
    connectedAt: row.connectedAt.toISOString(),
    defaultFolder: defaultFolder ? driveFolderJson(defaultFolder) : null,
  }
}
