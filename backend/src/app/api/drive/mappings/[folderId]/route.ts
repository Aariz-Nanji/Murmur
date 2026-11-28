import { googleDeps } from '@/google/deps'
import { handleSetMapping, handleRemoveMapping } from '@/google/routes'

type Context = { params: Promise<{ folderId: string }> }

/** `{ driveFolderRef }` → `200 { folderId, driveFolder }`. */
export function PUT(request: Request, context: Context): Promise<Response> {
  return handleSetMapping(request, googleDeps, context)
}

/** `200 { folderId, removed }`. */
export function DELETE(request: Request, context: Context): Promise<Response> {
  return handleRemoveMapping(request, googleDeps, context)
}
