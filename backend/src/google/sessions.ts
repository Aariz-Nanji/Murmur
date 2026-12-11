import { createHash, randomBytes } from 'node:crypto'
import { and, eq, gt, isNull } from 'drizzle-orm'
import {
  oauthSessions, googleConnections, folderMappings, folders,
  type PickTarget, type OAuthSessionRow, type OAuthSessionResult,
} from '@/db/schema'
import { encryptRefreshToken } from '@/google/crypto'
import { DriveError, FOLDER_MIME, type DriveFile } from '@/google/drive'
import { GoogleOAuthError } from '@/google/oauth'
import type { ExportErrorCode } from '@/google/errors'
import {
  getConnection, cacheAccessToken, invalidateAccessToken, resumeRunsIn, cancelRunsIn,
  type GoogleDeps,
} from '@/google/connection'
import { withUserFence, lockUserRuns } from '@/google/fence'
import { recordPickedFolder } from '@/google/folders'

/**
 * One Google browser trip at a time: `startSession` makes the authorize URL and the row that will
 * recognise its callback; `completeCallback` does the callback's work (spec, "The callback's work,
 * in order").
 */

/** How long a person has to get through Google's consent and Picker. */
export const OAUTH_SESSION_TTL_MS = 600_000

const sha256Hex = (s: string) => createHash('sha256').update(s).digest('hex')

export async function startSession(deps: GoogleDeps, a: {
  userId: string; deviceId: string; purpose: 'connect' | 'pick'; target: PickTarget; multiple?: boolean
}): Promise<{ sessionId: string; authorizeUrl: string }> {
  // 32 random bytes each. The state is the only credential the unauthenticated callback carries,
  // so only its hash is stored; the verifier is useless without the code Google sends the browser.
  const state = randomBytes(32).toString('base64url')
  const codeVerifier = randomBytes(32).toString('base64url')
  const codeChallenge = createHash('sha256').update(codeVerifier).digest('base64url')

  // A pick happens inside an existing connection, so Google is told which account to show.
  const loginHint = a.purpose === 'pick'
    ? (await getConnection(deps.db, a.userId))?.googleEmail
    : undefined

  const [row] = await deps.db.insert(oauthSessions).values({
    userId: a.userId,
    deviceId: a.deviceId,
    stateHash: sha256Hex(state),
    codeVerifier,
    purpose: a.purpose,
    target: a.purpose === 'pick' ? a.target : {},
    expiresAt: new Date(Date.now() + OAUTH_SESSION_TTL_MS),
  }).returning()

  const authorizeUrl = deps.oauth.authorizeUrl({
    state,
    codeChallenge,
    ...(a.purpose === 'pick' ? { pick: { multiple: Boolean(a.multiple) } } : {}),
    ...(loginHint ? { loginHint } : {}),
  })
  return { sessionId: row.id, authorizeUrl }
}

type CallbackOutcome = { sessionId: string | null; result: 'ok' | 'cancelled' | 'error'; code?: ExportErrorCode }

/** A failure partway through the callback, carrying the code the app will be shown. */
class CallbackFailure extends Error {
  constructor(readonly code: ExportErrorCode) { super(code) }
}

function codeForOAuthError(e: unknown): ExportErrorCode {
  if (e instanceof GoogleOAuthError) {
    // An authorization code that will not exchange has expired or been used: start again.
    if (e.kind === 'invalid_grant') return 'session_expired'
    if (e.kind === 'unavailable') return 'drive_unavailable'
  }
  return 'unknown'
}

function codeForDriveError(e: unknown): ExportErrorCode {
  if (e instanceof DriveError && (e.kind === 'unavailable' || e.kind === 'rate_limited')) return 'drive_unavailable'
  return 'unknown'
}

/**
 * Does the work of `GET /api/google/oauth/callback`. Never throws for anything Google or the
 * browser sent; every outcome is a result the route turns into a `murmur://` redirect.
 *
 * Every row written belongs to the **session's** user, which was fixed when the session was
 * started by an authenticated device. Nothing in the query can name a user, so a callback for
 * B's session writes only B's rows, whichever browser completes it (spec test 4).
 */
export async function completeCallback(deps: GoogleDeps, query: URLSearchParams): Promise<CallbackOutcome> {
  const state = query.get('state')
  if (!state) return { sessionId: null, result: 'error', code: 'session_expired' }
  const stateHash = sha256Hex(state)

  // Claim: one conditional UPDATE. Zero rows is a replay, an expired session or an unknown state.
  const [claimed] = await deps.db.update(oauthSessions)
    .set({ consumedAt: new Date() })
    .where(and(
      eq(oauthSessions.stateHash, stateHash),
      isNull(oauthSessions.consumedAt),
      gt(oauthSessions.expiresAt, new Date()),
    ))
    .returning()

  if (!claimed) {
    const [known] = await deps.db.select().from(oauthSessions).where(eq(oauthSessions.stateHash, stateHash)).limit(1)
    if (!known) return { sessionId: null, result: 'error', code: 'session_expired' }
    if (!known.consumedAt) {
      // Expired and never used: record why, so the app's `GET /sessions/:id` says so too.
      await deps.db.update(oauthSessions)
        .set({ consumedAt: new Date(), result: { status: 'error', errorCode: 'session_expired' } })
        .where(and(eq(oauthSessions.id, known.id), isNull(oauthSessions.consumedAt)))
    }
    // A replay leaves the first callback's result exactly as it was.
    return { sessionId: known.id, result: 'error', code: 'session_expired' }
  }

  const finish = async (result: OAuthSessionResult): Promise<CallbackOutcome> => {
    await deps.db.update(oauthSessions).set({ result })
      .where(and(eq(oauthSessions.id, claimed.id), eq(oauthSessions.userId, claimed.userId)))
    return {
      sessionId: claimed.id,
      result: result.status,
      ...(result.errorCode ? { code: result.errorCode as ExportErrorCode } : {}),
    }
  }

  // Any `error` from Google (`access_denied` is the person pressing Cancel) is a cancel. Its value
  // is not stored or echoed: it is Google's text, not ours.
  if (query.get('error')) return finish({ status: 'cancelled' })

  const code = query.get('code')
  if (!code) return finish({ status: 'error', errorCode: 'unknown' })

  try {
    const grant = await deps.oauth.exchangeCode(code, claimed.codeVerifier).catch((e) => {
      throw new CallbackFailure(codeForOAuthError(e))
    })
    // UNVERIFIED until W1-0 (Q2): that about.get answers under drive.file alone.
    const account = await deps.drive.about(grant.accessToken).catch((e) => {
      throw new CallbackFailure(codeForDriveError(e))
    })
    const folders = claimed.purpose === 'connect'
      ? await completeConnect(deps, claimed, grant, account)
      : await completePick(deps, claimed, grant, account, query.get('picked_file_ids'))
    return finish({ status: 'ok', folders })
  } catch (e) {
    if (e instanceof CallbackFailure) return finish({ status: 'error', errorCode: e.code })
    throw e
  }
}

type Grant = { refreshToken: string; accessToken: string; expiresInS: number; scope: string }
type Account = { email: string; permissionId: string }

/**
 * Connect: create the user's connection, refresh it for the same account, or replace it.
 *
 * - **Same account:** new token, email and scopes; `active`; paused runs resume.
 * - **No connection:** insert.
 * - **A different account, over an active connection:** replace it. The old connection is
 *   deleted, and its picked folders and pairings go with it, because their ids mean nothing in
 *   the new account. Active runs are cancelled: they were planned against the old account's
 *   folders. `capture_exports` stays (keyed on the account), so connecting the old account again
 *   later updates the old Docs.
 * - **A different account, over a `needs_reconnect` connection:** `account_mismatch`, and
 *   nothing changes. "Connect again" is a promise to pick up where the paused runs stopped, and
 *   only the same account can keep it; to switch accounts, the person disconnects first, which
 *   is exactly what the `account_mismatch` sentence tells them (spec test 17).
 *
 * The unwanted grant in the mismatch case is **not** revoked: revoking a token revokes the
 * account's whole grant to this client, which could be another Murmur user's working connection.
 */
async function completeConnect(deps: GoogleDeps, session: OAuthSessionRow, grant: Grant, account: Account): Promise<string[]> {
  const { userId } = session
  const enc = encryptRefreshToken(grant.refreshToken, userId, deps.config.tokenKey)
  const fields = {
    googleAccountId: account.permissionId,
    googleEmail: account.email,
    refreshTokenEnc: enc,
    scopes: grant.scope,
    status: 'active' as const,
    lastError: null,
    updatedAt: new Date(),
  }

  // One fenced transaction (`google/fence.ts`). Which of the four cases this is is decided from
  // the connection as it is now, under its lock, not from a read made before the token exchange.
  const { row, replaced } = await withUserFence(deps.db, userId, async (tx, existing) => {
    if (existing && existing.googleAccountId === account.permissionId) {
      const [updated] = await tx.update(googleConnections).set(fields)
        .where(and(eq(googleConnections.id, existing.id), eq(googleConnections.userId, userId))).returning()
      await resumeRunsIn(tx, updated)
      return { row: updated, replaced: null }
    }
    if (existing && existing.status === 'needs_reconnect') throw new CallbackFailure('account_mismatch')
    if (existing) {
      // Runs before the delete, in id order: the delete nulls `connection_id` on every run that
      // names this connection (ON DELETE SET NULL), and must find those rows already locked.
      await lockUserRuns(tx, userId)
      await cancelRunsIn(tx, userId)
      await tx.delete(googleConnections)
        .where(and(eq(googleConnections.id, existing.id), eq(googleConnections.userId, userId)))
    }
    const [inserted] = await tx.insert(googleConnections)
      .values({ userId, ...fields, connectedAt: new Date() }).returning()
    return { row: inserted, replaced: existing?.id ?? null }
  })
  if (replaced) invalidateAccessToken(replaced)
  cacheAccessToken(row.id, enc, grant.accessToken, grant.expiresInS)
  return []
}

/**
 * Pick: record the picked folders and apply the session's target. Requires a connection to the
 * same account; a folder from another account would be one the connection's token cannot
 * write to. The new refresh token replaces the stored one (Google issues one per consent). A
 * pick over a `needs_reconnect` connection with the same account is a reconnect as well.
 */
async function completePick(
  deps: GoogleDeps, session: OAuthSessionRow, grant: Grant, account: Account, pickedRaw: string | null,
): Promise<string[]> {
  const { userId } = session
  const connection = await getConnection(deps.db, userId)
  if (!connection) throw new CallbackFailure('not_connected')
  if (connection.googleAccountId !== account.permissionId) throw new CallbackFailure('account_mismatch')

  // UNVERIFIED until W1-0 (Q1): that the redirect carries `picked_file_ids`, comma-separated.
  const pickedIds = (pickedRaw ?? '').split(',').map((s) => s.trim()).filter(Boolean)

  // Check every pick before storing anything, so a refused pick leaves no trace.
  const accepted: DriveFile[] = []
  let refusal: ExportErrorCode | null = null
  for (const id of pickedIds) {
    try {
      const file = await deps.drive.getFile(grant.accessToken, id)
      if (file.mimeType === FOLDER_MIME && !file.trashed && file.canAddChildren) accepted.push(file)
      else refusal ??= 'destination_no_access'
    } catch (e) {
      refusal ??= e instanceof DriveError && (e.kind === 'unavailable' || e.kind === 'rate_limited')
        ? 'drive_unavailable' : 'destination_no_access'
    }
  }
  if (accepted.length === 0) throw new CallbackFailure(refusal ?? 'unknown')

  const target = session.target as PickTarget
  if (target.kind === 'mapping') {
    const [folder] = await deps.db.select({ id: folders.id }).from(folders).where(eq(folders.id, target.folderId)).limit(1)
    if (!folder) throw new CallbackFailure('unknown')
  }

  // Everything stored, in one fenced transaction, against the connection as it is now. The
  // checks above were made before the Drive calls; a disconnect or a replace may have landed
  // since, and a folder of this account must never be recorded on another account's connection.
  const enc = encryptRefreshToken(grant.refreshToken, userId, deps.config.tokenKey)
  const stored = await withUserFence(deps.db, userId, async (tx, current) => {
    if (!current) throw new CallbackFailure('not_connected')
    if (current.googleAccountId !== account.permissionId) throw new CallbackFailure('account_mismatch')
    const [active] = await tx.update(googleConnections)
      .set({ refreshTokenEnc: enc, scopes: grant.scope, googleEmail: account.email, status: 'active', lastError: null, updatedAt: new Date() })
      .where(and(eq(googleConnections.id, current.id), eq(googleConnections.userId, userId))).returning()
    // A pick over a `needs_reconnect` connection is a reconnect: its paused runs resume. Over an
    // active one there is none to resume.
    await resumeRunsIn(tx, active)

    const rows = []
    for (const file of accepted) rows.push(await recordPickedFolder(tx, active, file))

    if (target.kind === 'default') {
      await tx.update(googleConnections)
        .set({ defaultDriveFolderId: rows[0].driveFolderId, updatedAt: new Date() })
        .where(and(eq(googleConnections.id, active.id), eq(googleConnections.userId, userId)))
    } else if (target.kind === 'mapping') {
      await tx.insert(folderMappings)
        .values({ userId, connectionId: active.id, folderId: target.folderId, driveFolderRef: rows[0].id })
        .onConflictDoUpdate({
          target: [folderMappings.connectionId, folderMappings.folderId],
          set: { driveFolderRef: rows[0].id, updatedAt: new Date() },
        })
    }
    return { connectionId: active.id, rows }
  })
  invalidateAccessToken(stored.connectionId)
  cacheAccessToken(stored.connectionId, enc, grant.accessToken, grant.expiresInS)
  return stored.rows.map((r) => r.id)
}
