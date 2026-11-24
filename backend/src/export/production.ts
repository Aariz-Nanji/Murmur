import { getDb } from '@/db/client'
import { missingGoogleConfig } from '@/google/config'
import { GoogleDriveClient } from '@/google/drive'
import type { ExportDeps, ExportTokenSource } from '@/export/deps'

/**
 * Production `ExportTokenSource`: W1-5's `accessTokenFor` and `invalidateAccessToken`.
 *
 * **Not wired yet.** W1-5 (`src/google/connection.ts`) had not merged when W2 shipped, so this
 * throws a named error instead. Nothing reaches it in practice: without W1-5 there is no route
 * that can create a `google_connections` row, so `createRun` answers `not_connected` first. If
 * a run did get here, prepare would record the error in `last_error` and retry, never write.
 */
const tokensPendingW1: ExportTokenSource = {
  async accessTokenFor() {
    throw new Error('export token source is not wired: W1-5 accessTokenFor has not merged')
  },
  invalidate() {},
}

/**
 * The deps every export route uses, or the `503 not_configured` response naming the first
 * missing variable (never its value). Checked before anything is read or claimed.
 */
export function exportDeps(): ExportDeps | Response {
  const missing = missingGoogleConfig()
  if (missing) return Response.json({ error: 'not_configured', detail: missing }, { status: 503 })
  return { db: getDb(), drive: new GoogleDriveClient(), tokens: tokensPendingW1 }
}
