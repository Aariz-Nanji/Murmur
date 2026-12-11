import { and, eq, inArray, sql } from 'drizzle-orm'
import type { Database, DbClient } from '@/db/client'
import {
  googleConnections, driveFolders, exportRuns, exportItems,
  type GoogleConnectionRow, type DriveFolderRow,
} from '@/db/schema'
import type { GoogleConfig } from '@/google/config'
import type { DriveClient } from '@/google/drive'
import { DriveError } from '@/google/drive'
import { GoogleOAuthError, type GoogleOAuth } from '@/google/oauth'
import { decryptRefreshToken, encryptRefreshToken, redactSecrets, TokenDecryptError } from '@/google/crypto'

export { connectionJson, type ConnectionJson } from '@/google/json'

/**
 * Everything a Google-touching function needs, passed in rather than reached for, so tests hand
 * in `FakeGoogleOAuth` and `FakeDriveClient` and production hands in the real clients
 * (`google/deps.ts`).
 */
export type GoogleDeps = { db: Database; oauth: GoogleOAuth; drive: DriveClient; config: GoogleConfig }

/**
 * A cached access token is treated as expired this long before Google says it is, so a call
 * started just before expiry does not arrive just after it. A Drive 401 is still handled
 * (`withDriveRetryOn401`); this only makes it rare.
 */
export const ACCESS_TOKEN_EARLY_EXPIRY_MS = 60_000

/**
 * The run statuses an `invalid_grant` pauses and a disconnect cancels. `paused_reconnect` is not
 * here because it is already paused; disconnect adds it (see `cancelActiveRuns`).
 */
const PAUSABLE_RUN_STATUSES = ['pending', 'preparing', 'running'] as const
const ACTIVE_RUN_STATUSES = [...PAUSABLE_RUN_STATUSES, 'paused_reconnect'] as const

/**
 * Access tokens, in this instance's memory only, never in the database (spec: "Access tokens are
 * never stored"). Keyed by connection id, and each entry remembers the ciphertext it was minted
 * from: if another instance has since replaced the refresh token (a reconnect, a pick), the
 * ciphertext differs and the entry is ignored, so a token can never outlive the grant it came
 * from.
 */
const accessTokens = new Map<string, { token: string; expiresAtMs: number; enc: string }>()

/** Thrown by `withDriveRetryOn401` when there is no usable connection to get a token from. */
export class ConnectionUnavailableError extends Error {
  code: 'not_connected' | 'needs_reconnect'
  constructor(code: 'not_connected' | 'needs_reconnect') {
    super(`Google connection unavailable: ${code}`)
    this.name = 'ConnectionUnavailableError'
    this.code = code
  }
}

export async function getConnection(db: DbClient, userId: string): Promise<GoogleConnectionRow | null> {
  const [row] = await db.select().from(googleConnections)
    .where(eq(googleConnections.userId, userId)).limit(1)
  return row ?? null
}

/** The connection's default folder row, or null if none is set (or it is somehow gone). */
export async function defaultFolderFor(db: DbClient, connection: GoogleConnectionRow): Promise<DriveFolderRow | null> {
  if (!connection.defaultDriveFolderId) return null
  const [row] = await db.select().from(driveFolders).where(and(
    eq(driveFolders.userId, connection.userId),
    eq(driveFolders.connectionId, connection.id),
    eq(driveFolders.driveFolderId, connection.defaultDriveFolderId),
  )).limit(1)
  return row ?? null
}

/** Remembers a token just obtained (from an exchange or a refresh) for this connection. */
export function cacheAccessToken(connectionId: string, enc: string, token: string, expiresInS: number): void {
  accessTokens.set(connectionId, { token, enc, expiresAtMs: Date.now() + expiresInS * 1000 })
}

/** W2 calls this on a Drive 401, so the next `accessTokenFor` refreshes. */
export function invalidateAccessToken(connectionId: string): void {
  accessTokens.delete(connectionId)
}

function keysOf(config: GoogleConfig) {
  return { current: config.tokenKey, previous: config.previousTokenKey }
}

/**
 * Decrypts the stored refresh token. `rotated` says it was under the previous key, so the caller
 * re-encrypts it under the current one and the rotation finishes itself one refresh at a time.
 */
function readRefreshToken(config: GoogleConfig, connection: GoogleConnectionRow): { token: string; rotated: boolean } {
  try {
    return { token: decryptRefreshToken(connection.refreshTokenEnc, connection.userId, { current: config.tokenKey, previous: null }), rotated: false }
  } catch (e) {
    if (!(e instanceof TokenDecryptError) || !config.previousTokenKey) throw e
    return { token: decryptRefreshToken(connection.refreshTokenEnc, connection.userId, keysOf(config)), rotated: true }
  }
}

/**
 * Google has stopped honouring this connection's refresh token. Mark it, and pause the user's
 * active runs with their items exactly as they are — no attempts are counted, because nothing
 * about the items failed. Reconnecting the same account resumes them (`resumePausedRuns`).
 */
async function markNeedsReconnect(db: Database, connection: GoogleConnectionRow, reason: string): Promise<void> {
  invalidateAccessToken(connection.id)
  await db.transaction(async (tx) => {
    await tx.update(googleConnections)
      .set({ status: 'needs_reconnect', lastError: redactSecrets(reason).slice(0, 500), updatedAt: new Date() })
      .where(and(eq(googleConnections.id, connection.id), eq(googleConnections.userId, connection.userId)))
    await tx.update(exportRuns)
      .set({ status: 'paused_reconnect', updatedAt: new Date() })
      .where(and(eq(exportRuns.userId, connection.userId), inArray(exportRuns.status, [...PAUSABLE_RUN_STATUSES])))
  })
}

/**
 * Moves the user's paused runs back to work after a reconnect with the same account. A run that
 * had a plan goes back to `running`; one paused before it prepared goes back to `pending`, so it
 * prepares rather than running with no plan. (The spec's state machine says "previous state";
 * this is that, reconstructed from the one column that distinguishes them.)
 */
export async function resumePausedRuns(db: DbClient, userId: string): Promise<number> {
  const rows = await db.update(exportRuns)
    .set({
      status: sql`(case when ${exportRuns.plan} is null then 'pending' else 'running' end)::export_run_status`,
      updatedAt: new Date(),
    })
    .where(and(eq(exportRuns.userId, userId), eq(exportRuns.status, 'paused_reconnect')))
    .returning({ id: exportRuns.id })
  return rows.length
}

/**
 * Cancels the user's active runs (paused ones included) and marks their pending items
 * `skipped/cancelled`, the same as an explicit cancel. A running item keeps its current Drive call.
 */
export async function cancelActiveRuns(db: DbClient, userId: string): Promise<number> {
  const now = new Date()
  const runs = await db.update(exportRuns)
    .set({ status: 'cancelled', finishedAt: now, updatedAt: now })
    .where(and(eq(exportRuns.userId, userId), inArray(exportRuns.status, [...ACTIVE_RUN_STATUSES])))
    .returning({ id: exportRuns.id })
  if (runs.length > 0) {
    await db.update(exportItems)
      .set({ status: 'skipped', errorCode: 'cancelled', updatedAt: now })
      .where(and(
        eq(exportItems.userId, userId),
        inArray(exportItems.runId, runs.map((r) => r.id)),
        eq(exportItems.status, 'pending'),
      ))
  }
  return runs.length
}

/**
 * A usable access token for the user's connection.
 *
 * Cached per connection until `ACCESS_TOKEN_EARLY_EXPIRY_MS` before it expires. On
 * `invalid_grant` — or a stored token that will not decrypt, which is just as unusable and
 * just as fixable by connecting again (spec test 5) — the connection becomes `needs_reconnect`
 * and the user's active runs `paused_reconnect`. Any other OAuth failure (Google unreachable)
 * is thrown as the `GoogleOAuthError` it is, so the runner treats it as transient and nothing is
 * paused for a blip.
 */
export async function accessTokenFor(deps: GoogleDeps, userId: string): Promise<
  | { ok: true; token: string; connection: GoogleConnectionRow }
  | { ok: false; code: 'not_connected' | 'needs_reconnect' }
> {
  const connection = await getConnection(deps.db, userId)
  if (!connection) return { ok: false, code: 'not_connected' }
  if (connection.status !== 'active') return { ok: false, code: 'needs_reconnect' }

  const hit = accessTokens.get(connection.id)
  if (hit && hit.enc === connection.refreshTokenEnc && hit.expiresAtMs - ACCESS_TOKEN_EARLY_EXPIRY_MS > Date.now()) {
    return { ok: true, token: hit.token, connection }
  }

  let stored: { token: string; rotated: boolean }
  try {
    stored = readRefreshToken(deps.config, connection)
  } catch (e) {
    await markNeedsReconnect(deps.db, connection, e instanceof Error ? e.message : 'refresh token unreadable')
    return { ok: false, code: 'needs_reconnect' }
  }

  let refreshed: Awaited<ReturnType<GoogleOAuth['refresh']>>
  try {
    refreshed = await deps.oauth.refresh(stored.token)
  } catch (e) {
    if (e instanceof GoogleOAuthError && e.kind === 'invalid_grant') {
      await markNeedsReconnect(deps.db, connection, e.message)
      return { ok: false, code: 'needs_reconnect' }
    }
    throw e
  }

  let enc = connection.refreshTokenEnc
  if (refreshed.refreshToken || stored.rotated) {
    enc = encryptRefreshToken(refreshed.refreshToken ?? stored.token, userId, deps.config.tokenKey)
    await deps.db.update(googleConnections)
      .set({ refreshTokenEnc: enc, updatedAt: new Date() })
      .where(and(eq(googleConnections.id, connection.id), eq(googleConnections.userId, userId)))
  }
  cacheAccessToken(connection.id, enc, refreshed.accessToken, refreshed.expiresInS)
  return { ok: true, token: refreshed.accessToken, connection: { ...connection, refreshTokenEnc: enc } }
}

/** Thrown before a Drive call whose token belongs to another account than the caller's work. */
export class AccountMismatchError extends Error {
  constructor(readonly expected: string, readonly actual: string) {
    super('Google connection is for a different account')
    this.name = 'AccountMismatchError'
  }
}

/**
 * What a caller binds a Drive call to. Both are checked immediately before **each** attempt, after
 * its token has been obtained (which may have meant a refresh, a network round trip), so the
 * retry after a 401 is checked again too.
 *
 * - `account`: the Google account (`permissionId`) the work was started against. A token for any
 *   other account is refused with `AccountMismatchError`, so a connection replaced mid-run never
 *   has the run's calls made in the new account's Drive.
 * - `beforeCall`: throws to stop the call. The export runner passes it for writes: is the run
 *   still going, and does this worker still own the item?
 */
export type DriveCallGuard = { account?: string; beforeCall?: () => Promise<void> }

/**
 * Runs one Drive call with the user's token; on a Drive 401 (a token that expired mid-call, or
 * was revoked a moment ago), drops the cached token, refreshes once and retries once. A second
 * 401 is thrown: at that point the token is not the problem.
 */
export async function withDriveRetryOn401<T>(
  deps: GoogleDeps,
  userId: string,
  call: (token: string) => Promise<T>,
  guard: DriveCallGuard = {},
): Promise<T> {
  const attempt = async (): Promise<{ result: T } | { unauthorized: GoogleConnectionRow; error: DriveError }> => {
    const got = await accessTokenFor(deps, userId)
    if (!got.ok) throw new ConnectionUnavailableError(got.code)
    if (guard.account !== undefined && got.connection.googleAccountId !== guard.account) {
      throw new AccountMismatchError(guard.account, got.connection.googleAccountId)
    }
    await guard.beforeCall?.()
    try {
      return { result: await call(got.token) }
    } catch (e) {
      if (!(e instanceof DriveError) || e.kind !== 'unauthorized') throw e
      return { unauthorized: got.connection, error: e }
    }
  }
  const first = await attempt()
  if ('result' in first) return first.result
  invalidateAccessToken(first.unauthorized.id)
  const second = await attempt()
  if ('result' in second) return second.result
  throw second.error
}

/**
 * Forget the user's Google account (spec, "Disconnect").
 *
 * In order: cancel active runs; ask Google to revoke the refresh token; delete the connection,
 * which cascades to picked and created folders and to pairings. `capture_exports` stays, keyed on
 * the account, so reconnecting the same account later updates the same Docs. No Drive file is
 * touched.
 *
 * A failed revoke — Google unreachable, or a stored token that will not even decrypt — does not
 * stop the disconnect: the person asked Murmur to forget the account, and it does. `revoked:
 * false` tells the app to say they can also remove access from their Google account.
 */
export async function disconnect(deps: GoogleDeps, userId: string): Promise<{
  disconnected: boolean; revoked: boolean; cancelledRuns: number
}> {
  const connection = await getConnection(deps.db, userId)
  if (!connection) return { disconnected: false, revoked: false, cancelledRuns: 0 }

  const cancelledRuns = await cancelActiveRuns(deps.db, userId)

  let revoked = false
  try {
    const { token } = readRefreshToken(deps.config, connection)
    revoked = await deps.oauth.revoke(token)
  } catch {
    revoked = false
  }

  invalidateAccessToken(connection.id)
  await deps.db.delete(googleConnections)
    .where(and(eq(googleConnections.id, connection.id), eq(googleConnections.userId, userId)))

  return { disconnected: true, revoked, cancelledRuns }
}
