import { googleDeps } from '@/google/deps'
import { handleStartConnect } from '@/google/routes'

/** `200 { sessionId, authorizeUrl, callbackScheme: "murmur" }` for a connect trip to Google. */
export function POST(request: Request): Promise<Response> {
  return handleStartConnect(request, googleDeps)
}
