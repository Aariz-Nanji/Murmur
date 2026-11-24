import { googleDeps } from '@/google/deps'
import { handleGetSession } from '@/google/routes'

/** How one browser trip ended, for the device that started it. `404` for anyone else's. */
export function GET(request: Request, context: { params: Promise<{ id: string }> }): Promise<Response> {
  return handleGetSession(request, googleDeps, context)
}
