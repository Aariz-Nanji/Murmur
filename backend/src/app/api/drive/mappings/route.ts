import { googleDeps } from '@/google/deps'
import { handleListMappings } from '@/google/routes'

/** `200 { items: [{ folderId, folderName, driveFolder }] }`: map mode's pairings. */
export function GET(request: Request): Promise<Response> {
  return handleListMappings(request, googleDeps)
}
