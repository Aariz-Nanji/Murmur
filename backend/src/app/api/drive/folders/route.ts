import { googleDeps } from '@/google/deps'
import { handleListDriveFolders, handleCreateDriveFolder } from '@/google/routes'

/** `200 { items: DriveFolderRef[] }`: the caller's picked and created folders, names as last seen. */
export function GET(request: Request): Promise<Response> {
  return handleListDriveFolders(request, googleDeps)
}

/** "Create folder": `201 { folder }`, or `200` with the same folder on a repeated `requestId`. */
export function POST(request: Request): Promise<Response> {
  return handleCreateDriveFolder(request, googleDeps)
}
