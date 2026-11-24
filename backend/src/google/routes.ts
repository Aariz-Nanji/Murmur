import { and, eq, inArray } from 'drizzle-orm'
import { driveFolders, folders, googleConnections, oauthSessions, type PickTarget } from '@/db/schema'
import { isUuid } from '@/api/ids'
import { redactSecrets } from '@/google/crypto'
import { exportErrorJson, isExportErrorCode } from '@/google/errors'
import {
  getConnection, defaultFolderFor, disconnect, connectionJson, type GoogleDeps,
} from '@/google/connection'
import { driveFolderJson } from '@/google/json'
import { startSession, completeCallback } from '@/google/sessions'
import {
  withAuthedGoogle, withGoogle, json, notFound, invalidPayload, invalidJson, readBody,
  type DepsSource,
} from '@/google/http'

/**
 * The connection, session and picker routes (spec, API → "Connection" and "Picker and Drive
 * folders"). Each `route.ts` under `app/api/google/` is one line that hands its request and the
 * production deps factory to one of these; tests call them with fakes.
 *
 * Every handler takes the user from authentication and from nowhere else. An id that is not the
 * caller's is `404 not_found`, the same as one that does not exist.
 */

const CALLBACK_SCHEME = 'murmur'

// --- Connection -----------------------------------------------------------------------------

export function handleGetConnection(request: Request, source: DepsSource): Promise<Response> {
  return withAuthedGoogle(request, source, async (deps, auth) => {
    const connection = await getConnection(deps.db, auth.userId)
    if (!connection) return json({ connection: null })
    return json({ connection: connectionJson(connection, await defaultFolderFor(deps.db, connection)) })
  })
}

export function handleDeleteConnection(request: Request, source: DepsSource): Promise<Response> {
  return withAuthedGoogle(request, source, async (deps, auth) => {
    const result = await disconnect(deps, auth.userId)
    if (!result.disconnected) return notFound()
    return json(result)
  })
}

export function handleStartConnect(request: Request, source: DepsSource): Promise<Response> {
  return withAuthedGoogle(request, source, async (deps, auth) => {
    const { sessionId, authorizeUrl } = await startSession(deps, {
      userId: auth.userId, deviceId: auth.deviceId, purpose: 'connect', target: { kind: 'default' },
    })
    return json({ sessionId, authorizeUrl, callbackScheme: CALLBACK_SCHEME })
  })
}

export function handleSetDefaultFolder(request: Request, source: DepsSource): Promise<Response> {
  return withAuthedGoogle(request, source, async (deps, auth) => {
    const body = await readBody(request)
    if (!body) return invalidJson()
    if (typeof body.driveFolderRef !== 'string') return invalidPayload('driveFolderRef must be a Drive folder id from GET /api/drive/folders.')

    const connection = await getConnection(deps.db, auth.userId)
    if (!connection) return json({ error: 'not_connected' }, 409)
    if (!isUuid(body.driveFolderRef)) return notFound()

    const [folder] = await deps.db.select().from(driveFolders).where(and(
      eq(driveFolders.id, body.driveFolderRef),
      eq(driveFolders.userId, auth.userId),
      eq(driveFolders.connectionId, connection.id),
    )).limit(1)
    if (!folder) return notFound()

    const [updated] = await deps.db.update(googleConnections)
      .set({ defaultDriveFolderId: folder.driveFolderId, updatedAt: new Date() })
      .where(and(eq(googleConnections.id, connection.id), eq(googleConnections.userId, auth.userId)))
      .returning()
    return json({ connection: connectionJson(updated, folder) })
  })
}

// --- The OAuth callback (no bearer: the state is the credential) ----------------------------

/**
 * Always a 302 to `murmur://google/done`, carrying our session id and result and nothing of
 * Google's: the app reads the real outcome from `GET /api/google/sessions/:id`, authenticated, so
 * this URL is a nudge and not an authority. An unknown state has no session to name, so the
 * redirect omits `session` and the app falls back to the session id it started with.
 */
export function handleOAuthCallback(request: Request, source: DepsSource): Promise<Response> {
  return withGoogle(source, async (deps) => {
    let outcome: Awaited<ReturnType<typeof completeCallback>>
    try {
      outcome = await completeCallback(deps, new URL(request.url).searchParams)
    } catch (e) {
      // Never a 500 to a browser mid-consent: the app would be left in a web view with nowhere to
      // go. Logged redacted for the operator; the session reports `pending` until it expires.
      console.error('google callback failed:', redactSecrets(e instanceof Error ? e.message : String(e)))
      outcome = { sessionId: null, result: 'error', code: 'unknown' }
    }
    const params = new URLSearchParams()
    if (outcome.sessionId) params.set('session', outcome.sessionId)
    params.set('result', outcome.result)
    if (outcome.code) params.set('code', outcome.code)
    return new Response(null, {
      status: 302,
      headers: { location: `${CALLBACK_SCHEME}://google/done?${params}`, 'cache-control': 'no-store' },
    })
  })
}

// --- Sessions -------------------------------------------------------------------------------

export function handleGetSession(
  request: Request,
  source: DepsSource,
  { params }: { params: Promise<{ id: string }> },
): Promise<Response> {
  return withAuthedGoogle(request, source, async (deps, auth) => {
    const { id } = await params
    if (!isUuid(id)) return notFound()
    const [session] = await deps.db.select().from(oauthSessions)
      .where(and(eq(oauthSessions.id, id), eq(oauthSessions.userId, auth.userId))).limit(1)
    if (!session) return notFound()

    const result = session.result
    if (!result) {
      // Nobody came back from Google in time: say so, rather than "pending" for ever.
      if (session.expiresAt.getTime() <= Date.now()) {
        return json({ status: 'error', error: exportErrorJson('session_expired'), folders: [] })
      }
      return json({ status: 'pending', error: null, folders: [] })
    }

    const ids = result.folders ?? []
    const rows = ids.length === 0 ? [] : await deps.db.select().from(driveFolders)
      .where(and(eq(driveFolders.userId, auth.userId), inArray(driveFolders.id, ids)))
    const ordered = ids.map((fid) => rows.find((r) => r.id === fid)).filter((r) => r !== undefined)

    let error = null
    if (result.status === 'error') {
      const code = isExportErrorCode(result.errorCode) ? result.errorCode : 'unknown'
      // `{email}` is the connected account, from our database; never anything Google sent.
      const connection = await getConnection(deps.db, auth.userId)
      error = exportErrorJson(code, { email: connection?.googleEmail })
    }
    return json({ status: result.status, error, folders: ordered.map(driveFolderJson) })
  })
}

// --- The Picker -----------------------------------------------------------------------------

function parsePickTarget(raw: unknown): { ok: true; target: PickTarget } | { ok: false; detail: string } {
  const t = raw as { kind?: unknown; folderId?: unknown } | null
  if (!t || typeof t !== 'object') return { ok: false, detail: 'target is required.' }
  if (t.kind === 'default' || t.kind === 'destination') return { ok: true, target: { kind: t.kind } }
  if (t.kind === 'mapping') {
    if (typeof t.folderId !== 'string') return { ok: false, detail: 'A mapping target needs folderId.' }
    return { ok: true, target: { kind: 'mapping', folderId: t.folderId } }
  }
  return { ok: false, detail: "target.kind must be 'default', 'mapping' or 'destination'." }
}

/**
 * Starts a pick: Google's one-pick Picker, inside the OAuth consent, returning to the same
 * callback as connecting (spec decision 14). UNVERIFIED until W1-0 (Q1) that a Web client may use
 * it; if not, this is where the hosted-Picker fallback's URL would be returned instead, behind the
 * same response shape.
 */
export function handleStartPicker(request: Request, source: DepsSource): Promise<Response> {
  return withAuthedGoogle(request, source, async (deps: GoogleDeps, auth) => {
    const body = await readBody(request)
    if (!body) return invalidJson()
    const parsed = parsePickTarget(body.target)
    if (!parsed.ok) return invalidPayload(parsed.detail)
    if (body.multiple !== undefined && typeof body.multiple !== 'boolean') return invalidPayload('multiple must be a boolean.')

    const connection = await getConnection(deps.db, auth.userId)
    if (!connection || connection.status !== 'active') return json({ error: 'not_connected' }, 409)

    if (parsed.target.kind === 'mapping') {
      if (!isUuid(parsed.target.folderId)) return notFound()
      const [folder] = await deps.db.select({ id: folders.id }).from(folders)
        .where(eq(folders.id, parsed.target.folderId)).limit(1)
      if (!folder) return notFound()
    }

    const { sessionId, authorizeUrl } = await startSession(deps, {
      userId: auth.userId, deviceId: auth.deviceId, purpose: 'pick', target: parsed.target,
      multiple: body.multiple === true,
    })
    return json({ sessionId, authorizeUrl, callbackScheme: CALLBACK_SCHEME })
  })
}
