import { missingGoogleConfig } from '@/google/config'
import { googleDeps } from '@/google/deps'
import type { ExportDeps } from '@/export/deps'

/**
 * The deps every export route uses (W1's production `GoogleDeps`), or the `503 not_configured`
 * response naming the first missing variable, never its value. Checked before anything is read
 * or claimed, because `googleDeps()` throws on an incomplete configuration.
 */
export function exportDeps(): ExportDeps | Response {
  const missing = missingGoogleConfig()
  if (missing) return Response.json({ error: 'not_configured', detail: missing }, { status: 503 })
  return googleDeps()
}
