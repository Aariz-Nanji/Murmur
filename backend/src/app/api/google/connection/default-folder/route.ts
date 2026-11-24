import { googleDeps } from '@/google/deps'
import { handleSetDefaultFolder } from '@/google/routes'

/** `{ driveFolderRef }` (one of the caller's `drive_folders.id`s) → `200 { connection }`. */
export function PUT(request: Request): Promise<Response> {
  return handleSetDefaultFolder(request, googleDeps)
}
