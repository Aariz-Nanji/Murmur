import { googleDeps } from '@/google/deps'
import { handleOAuthCallback } from '@/google/routes'

/**
 * Where Google sends the browser back. No bearer key: the `state` is the credential. Always a 302
 * to `murmur://google/done`; see `handleOAuthCallback`.
 */
export function GET(request: Request): Promise<Response> {
  return handleOAuthCallback(request, googleDeps)
}
