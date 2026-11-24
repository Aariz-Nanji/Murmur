import type { Database } from '@/db/client'
import type { GoogleConnectionRow } from '@/db/schema'
import { DriveError, type DriveClient } from '@/google/drive'

/**
 * Where the export gets an access token. The shape of W1-5's `accessTokenFor` and
 * `invalidateAccessToken` (plan, "Interfaces (frozen)") with `GoogleDeps` curried in, so the
 * runner can be built and tested before the OAuth module exists and so a test never needs a real
 * refresh token. Production wires W1-5's functions in `export/production.ts`.
 *
 * `accessTokenFor` is user-scoped: it answers for `userId`'s connection only.
 */
export interface ExportTokenSource {
  accessTokenFor(userId: string): Promise<
    | { ok: true; token: string; connection: GoogleConnectionRow }
    | { ok: false; code: 'not_connected' | 'needs_reconnect' }>
  invalidate(connectionId: string): void
}

/** Everything the export runner and its routes touch. Tests pass fakes for `drive` and `tokens`. */
export type ExportDeps = {
  db: Database
  drive: DriveClient
  tokens: ExportTokenSource
}

/**
 * The connection cannot give a token any more (`invalid_grant`, or it was disconnected
 * mid-call). Not an item failure: the run pauses and no attempt is counted (spec "Rate limits").
 */
export class ConnectionLostError extends Error {
  constructor(readonly code: 'not_connected' | 'needs_reconnect') {
    super(`google connection unavailable: ${code}`)
  }
}

/**
 * Run one Drive call with the user's token, refreshing once and retrying once on a 401.
 *
 * The same contract as W1-5's `withDriveRetryOn401`. The token cache expires a minute early, so
 * a 401 is rare; when it happens the cached token is dropped and a fresh one fetched, and a
 * second 401 is thrown to the caller as an ordinary Drive error.
 */
export async function withDrive<T>(
  deps: ExportDeps,
  userId: string,
  call: (token: string) => Promise<T>,
): Promise<T> {
  const first = await deps.tokens.accessTokenFor(userId)
  if (!first.ok) throw new ConnectionLostError(first.code)
  try {
    return await call(first.token)
  } catch (error) {
    if (!(error instanceof DriveError) || error.kind !== 'unauthorized') throw error
    deps.tokens.invalidate(first.connection.id)
    const second = await deps.tokens.accessTokenFor(userId)
    if (!second.ok) throw new ConnectionLostError(second.code)
    return call(second.token)
  }
}
