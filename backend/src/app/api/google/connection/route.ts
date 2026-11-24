import { googleDeps } from '@/google/deps'
import { handleGetConnection, handleDeleteConnection } from '@/google/routes'

/** `200 { connection: Connection | null }`. The logic and its reasons are in `google/routes.ts`. */
export function GET(request: Request): Promise<Response> {
  return handleGetConnection(request, googleDeps)
}

/** Disconnect: cancel runs, revoke, forget the account. `404` if not connected. */
export function DELETE(request: Request): Promise<Response> {
  return handleDeleteConnection(request, googleDeps)
}
