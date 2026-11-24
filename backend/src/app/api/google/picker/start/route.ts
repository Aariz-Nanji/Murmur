import { googleDeps } from '@/google/deps'
import { handleStartPicker } from '@/google/routes'

/** `{ target, multiple? }` → `200 { sessionId, authorizeUrl, callbackScheme }`; `409 not_connected`. */
export function POST(request: Request): Promise<Response> {
  return handleStartPicker(request, googleDeps)
}
