import { getDb } from '@/db/client'
import { googleConfig } from '@/google/config'
import { GoogleOAuthClient } from '@/google/oauth'
import { GoogleDriveClient } from '@/google/drive'
import type { GoogleDeps } from '@/google/connection'

/**
 * The production `GoogleDeps`: the real database, Google's real OAuth and Drive endpoints.
 *
 * The only place `GoogleOAuthClient` and `GoogleDriveClient` are built with the real `fetch`.
 * Tests never call this; they pass `fakeGoogleDeps()` straight to the `handle…` functions in
 * `google/routes.ts`. Throws if `missingGoogleConfig()` is non-null, which is why every route
 * checks that first and answers `503 not_configured` instead.
 */
export function googleDeps(): GoogleDeps {
  const config = googleConfig()
  return {
    db: getDb(),
    oauth: new GoogleOAuthClient(config),
    drive: new GoogleDriveClient(),
    config,
  }
}
