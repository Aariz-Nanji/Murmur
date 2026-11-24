import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import {
  fakeGoogleDeps, seedUser, seedConnection, seedDriveFolder, setTestGoogleEnv,
} from './helpers/google'
import { googleConnections, oauthSessions, exportRuns, folders } from '@/db/schema'
import type { Database } from '@/db/client'
import type { GoogleDeps } from '@/google/connection'
import type { FakeGoogleOAuth } from '@/google/fakeOAuth'
import type { FakeDriveClient } from '@/google/fakeDrive'
import {
  handleGetConnection, handleDeleteConnection, handleStartConnect, handleSetDefaultFolder,
  handleOAuthCallback, handleGetSession, handleStartPicker,
} from '@/google/routes'
import { EXPORT_ERROR_MESSAGES, isExportErrorMessage } from '@/google/errors'

let db: Database
let close: () => Promise<void>
let deps: GoogleDeps
let oauth: FakeGoogleOAuth
let drive: FakeDriveClient

vi.mock('@/db/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/db/client')>()),
  getDb: () => db,
}))

beforeEach(async () => {
  ;({ db, close } = await createTestDb())
  ;({ deps, oauth, drive } = fakeGoogleDeps(db))
})
afterEach(async () => { await close() })

function req(path: string, method = 'GET', key?: string, body?: unknown): Request {
  return new Request(`https://example.test${path}`, {
    method,
    headers: {
      ...(key ? { authorization: `Bearer ${key}` } : {}),
      ...(body === undefined ? {} : { 'content-type': 'application/json' }),
    },
    ...(body === undefined ? {} : { body: typeof body === 'string' ? body : JSON.stringify(body) }),
  })
}
const params = (id: string) => ({ params: Promise.resolve({ id }) })

describe('authentication', () => {
  it('every device-authenticated Google route refuses a missing key', async () => {
    const responses = await Promise.all([
      handleGetConnection(req('/api/google/connection'), deps),
      handleDeleteConnection(req('/api/google/connection', 'DELETE'), deps),
      handleStartConnect(req('/api/google/connection/start', 'POST'), deps),
      handleSetDefaultFolder(req('/api/google/connection/default-folder', 'PUT', undefined, { driveFolderRef: 'x' }), deps),
      handleGetSession(req('/api/google/sessions/x'), deps, params('x')),
      handleStartPicker(req('/api/google/picker/start', 'POST', undefined, { target: { kind: 'default' } }), deps),
    ])
    for (const r of responses) expect(r.status).toBe(401)
  })
})

describe('GET /api/google/connection', () => {
  it('is null with no connection', async () => {
    const a = await seedUser(db, 'A')
    const res = await handleGetConnection(req('/api/google/connection', 'GET', a.key), deps)
    expect(res.status).toBe(200)
    expect(await res.json()).toEqual({ connection: null })
  })

  it('shows only the caller\'s connection, with its default folder', async () => {
    const a = await seedUser(db, 'A')
    const b = await seedUser(db, 'B')
    const conn = await seedConnection(db, a.userId, { email: 'a@example.com', defaultDriveFolderId: 'drv-notes' })
    const df = await seedDriveFolder(db, conn, 'drv-notes', 'Murmur Notes')
    await seedConnection(db, b.userId, { email: 'b@example.com' })
    const body = await (await handleGetConnection(req('/api/google/connection', 'GET', a.key), deps)).json()
    expect(body).toEqual({
      connection: {
        status: 'active', email: 'a@example.com', connectedAt: conn.connectedAt.toISOString(),
        defaultFolder: { id: df.id, driveFolderId: 'drv-notes', name: 'Murmur Notes', url: 'https://drive.google.com/drive/folders/drv-notes', origin: 'picked' },
      },
    })
    expect(JSON.stringify(body)).not.toContain('b@example.com')
  })
})

describe('DELETE /api/google/connection', () => {
  it('disconnects, and is 404 when there is nothing to disconnect', async () => {
    const a = await seedUser(db, 'A')
    const b = await seedUser(db, 'B')
    const bConn = await seedConnection(db, b.userId)
    await seedConnection(db, a.userId)
    const res = await handleDeleteConnection(req('/api/google/connection', 'DELETE', a.key), deps)
    expect(res.status).toBe(200)
    expect(await res.json()).toEqual({ disconnected: true, revoked: true, cancelledRuns: 0 })
    const again = await handleDeleteConnection(req('/api/google/connection', 'DELETE', a.key), deps)
    expect(again.status).toBe(404)
    expect(await again.json()).toEqual({ error: 'not_found' })
    const [bAfter] = await db.select().from(googleConnections).where(eq(googleConnections.userId, b.userId))
    expect(bAfter.refreshTokenEnc).toBe(bConn.refreshTokenEnc)
  })
})

describe('POST /api/google/connection/start', () => {
  it('makes a connect session for the caller and returns the authorize URL', async () => {
    const a = await seedUser(db, 'A')
    const res = await handleStartConnect(req('/api/google/connection/start', 'POST', a.key, {}), deps)
    expect(res.status).toBe(200)
    const body = await res.json()
    expect(Object.keys(body).sort()).toEqual(['authorizeUrl', 'callbackScheme', 'sessionId'])
    expect(body.callbackScheme).toBe('murmur')
    expect(new URL(body.authorizeUrl).searchParams.get('scope')).toBe('https://www.googleapis.com/auth/drive.file')
    const [row] = await db.select().from(oauthSessions).where(eq(oauthSessions.id, body.sessionId))
    expect(row).toMatchObject({ userId: a.userId, deviceId: a.deviceId, purpose: 'connect' })
  })

  it('accepts an empty body', async () => {
    const a = await seedUser(db, 'A')
    expect((await handleStartConnect(req('/api/google/connection/start', 'POST', a.key), deps)).status).toBe(200)
  })
})

describe('PUT /api/google/connection/default-folder', () => {
  it('sets the default to one of the caller\'s folders', async () => {
    const a = await seedUser(db, 'A')
    const conn = await seedConnection(db, a.userId)
    const df = await seedDriveFolder(db, conn, 'drv-notes', 'Notes')
    const res = await handleSetDefaultFolder(req('/api/google/connection/default-folder', 'PUT', a.key, { driveFolderRef: df.id }), deps)
    expect(res.status).toBe(200)
    expect((await res.json()).connection.defaultFolder.id).toBe(df.id)
    const [after] = await db.select().from(googleConnections).where(eq(googleConnections.id, conn.id))
    expect(after.defaultDriveFolderId).toBe('drv-notes')
  })

  it('is 404 for another user\'s folder, an unknown id, or a malformed one (spec test 3)', async () => {
    const a = await seedUser(db, 'A')
    const b = await seedUser(db, 'B')
    await seedConnection(db, a.userId)
    const bConn = await seedConnection(db, b.userId)
    const bFolder = await seedDriveFolder(db, bConn, 'drv-b', 'B')
    for (const ref of [bFolder.id, '99999999-9999-4999-8999-999999999999', 'banana']) {
      const res = await handleSetDefaultFolder(req('/api/google/connection/default-folder', 'PUT', a.key, { driveFolderRef: ref }), deps)
      expect(res.status).toBe(404)
      expect(await res.json()).toEqual({ error: 'not_found' })
    }
  })

  it('is 400 without a driveFolderRef, and 409 with no connection', async () => {
    const a = await seedUser(db, 'A')
    expect((await handleSetDefaultFolder(req('/api/google/connection/default-folder', 'PUT', a.key, {}), deps)).status).toBe(400)
    const res = await handleSetDefaultFolder(req('/api/google/connection/default-folder', 'PUT', a.key, { driveFolderRef: '99999999-9999-4999-8999-999999999999' }), deps)
    expect(res.status).toBe(409)
    expect(await res.json()).toEqual({ error: 'not_connected' })
  })
})

describe('GET /api/google/oauth/callback (spec test 26)', () => {
  async function connectSession(key: string) {
    const body = await (await handleStartConnect(req('/api/google/connection/start', 'POST', key, {}), deps)).json()
    return { sessionId: body.sessionId as string, state: new URL(body.authorizeUrl).searchParams.get('state')! }
  }

  it('redirects to murmur://google/done with the result, and creates the connection', async () => {
    const a = await seedUser(db, 'A')
    oauth.issueCode('code-1', { refreshToken: '1//a', accessToken: 'ya29.a' })
    drive.accounts.set('ya29.a', { email: 'a@example.com', permissionId: 'perm-a' })
    const { sessionId, state } = await connectSession(a.key)
    const res = await handleOAuthCallback(req(`/api/google/oauth/callback?state=${state}&code=code-1`), deps)
    expect(res.status).toBe(302)
    expect(res.headers.get('location')).toBe(`murmur://google/done?session=${sessionId}&result=ok`)
    expect((await db.select().from(googleConnections))).toHaveLength(1)
  })

  it('needs no bearer key, and never reflects Google\'s query values', async () => {
    const a = await seedUser(db, 'A')
    const { sessionId, state } = await connectSession(a.key)
    const evil = encodeURIComponent('access_denied&injected=<script>')
    const res = await handleOAuthCallback(req(`/api/google/oauth/callback?state=${state}&error=${evil}&error_description=ya29.leak`), deps)
    expect(res.status).toBe(302)
    const location = res.headers.get('location')!
    expect(location).toBe(`murmur://google/done?session=${sessionId}&result=cancelled`)
    expect(location).not.toContain('injected')
    expect(location).not.toContain('ya29')
  })

  it('answers an unknown state with session_expired and no session id', async () => {
    const res = await handleOAuthCallback(req('/api/google/oauth/callback?state=nope&code=x'), deps)
    expect(res.status).toBe(302)
    expect(res.headers.get('location')).toBe('murmur://google/done?result=error&code=session_expired')
  })

  it('answers a replay with session_expired', async () => {
    const a = await seedUser(db, 'A')
    oauth.issueCode('code-1', { refreshToken: '1//a', accessToken: 'ya29.a' })
    drive.accounts.set('ya29.a', { email: 'a@example.com', permissionId: 'perm-a' })
    const { sessionId, state } = await connectSession(a.key)
    await handleOAuthCallback(req(`/api/google/oauth/callback?state=${state}&code=code-1`), deps)
    const replay = await handleOAuthCallback(req(`/api/google/oauth/callback?state=${state}&code=code-1`), deps)
    expect(replay.headers.get('location')).toBe(`murmur://google/done?session=${sessionId}&result=error&code=session_expired`)
  })

  it('redirects with code=unknown, not a 500, when something unexpected throws', async () => {
    const a = await seedUser(db, 'A')
    const { sessionId, state } = await connectSession(a.key)
    oauth.failNext('exchangeCode', new Error('boom ya29.secret'))
    const res = await handleOAuthCallback(req(`/api/google/oauth/callback?state=${state}&code=x`), deps)
    expect(res.status).toBe(302)
    expect(res.headers.get('location')).toBe(`murmur://google/done?session=${sessionId}&result=error&code=unknown`)
  })
})

describe('GET /api/google/sessions/:id', () => {
  it('is pending until the callback, then reports the outcome and the picked folders', async () => {
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId, { googleAccountId: 'perm-a', email: 'a@example.com' })
    oauth.issueCode('c', { refreshToken: '1//a2', accessToken: 'ya29.a2' })
    drive.accounts.set('ya29.a2', { email: 'a@example.com', permissionId: 'perm-a' })
    drive.seedFolder('drv-notes', 'Murmur Notes')
    const start = await (await handleStartPicker(req('/api/google/picker/start', 'POST', a.key, { target: { kind: 'default' } }), deps)).json()

    const pending = await (await handleGetSession(req(`/api/google/sessions/${start.sessionId}`, 'GET', a.key), deps, params(start.sessionId))).json()
    expect(pending).toEqual({ status: 'pending', error: null, folders: [] })

    const state = new URL(start.authorizeUrl).searchParams.get('state')!
    await handleOAuthCallback(req(`/api/google/oauth/callback?state=${state}&code=c&picked_file_ids=drv-notes`), deps)
    const done = await (await handleGetSession(req(`/api/google/sessions/${start.sessionId}`, 'GET', a.key), deps, params(start.sessionId))).json()
    expect(done.status).toBe('ok')
    expect(done.error).toBeNull()
    expect(done.folders).toEqual([expect.objectContaining({ driveFolderId: 'drv-notes', name: 'Murmur Notes', origin: 'picked' })])
  })

  it('reports an error with its sentence from the closed table, filled from our database', async () => {
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId, { googleAccountId: 'perm-a', email: 'a@example.com' })
    oauth.issueCode('c', { refreshToken: '1//x', accessToken: 'ya29.x' })
    drive.accounts.set('ya29.x', { email: 'other@example.com', permissionId: 'perm-other' })
    const start = await (await handleStartPicker(req('/api/google/picker/start', 'POST', a.key, { target: { kind: 'default' } }), deps)).json()
    const state = new URL(start.authorizeUrl).searchParams.get('state')!
    await handleOAuthCallback(req(`/api/google/oauth/callback?state=${state}&code=c&picked_file_ids=drv`), deps)
    const body = await (await handleGetSession(req(`/api/google/sessions/${start.sessionId}`, 'GET', a.key), deps, params(start.sessionId))).json()
    expect(body.status).toBe('error')
    expect(body.error.code).toBe('account_mismatch')
    expect(body.error.message).toContain('a@example.com')
    expect(isExportErrorMessage(body.error.message)).toBe(true)
  })

  it('reports an expired session nobody came back to as session_expired', async () => {
    const a = await seedUser(db, 'A')
    const start = await (await handleStartConnect(req('/api/google/connection/start', 'POST', a.key, {}), deps)).json()
    await db.update(oauthSessions).set({ expiresAt: new Date(Date.now() - 1000) })
    const body = await (await handleGetSession(req(`/api/google/sessions/${start.sessionId}`, 'GET', a.key), deps, params(start.sessionId))).json()
    expect(body).toEqual({ status: 'error', error: { code: 'session_expired', message: EXPORT_ERROR_MESSAGES.session_expired }, folders: [] })
  })

  it('is 404 for another user\'s session, and for a malformed id (spec test 3)', async () => {
    const a = await seedUser(db, 'A')
    const b = await seedUser(db, 'B')
    const bStart = await (await handleStartConnect(req('/api/google/connection/start', 'POST', b.key, {}), deps)).json()
    const res = await handleGetSession(req(`/api/google/sessions/${bStart.sessionId}`, 'GET', a.key), deps, params(bStart.sessionId))
    expect(res.status).toBe(404)
    expect(await res.json()).toEqual({ error: 'not_found' })
    expect((await handleGetSession(req('/api/google/sessions/banana', 'GET', a.key), deps, params('banana'))).status).toBe(404)
  })
})

describe('POST /api/google/picker/start', () => {
  it('is 409 not_connected with no connection, or a paused one', async () => {
    const a = await seedUser(db, 'A')
    const res = await handleStartPicker(req('/api/google/picker/start', 'POST', a.key, { target: { kind: 'default' } }), deps)
    expect(res.status).toBe(409)
    expect(await res.json()).toEqual({ error: 'not_connected' })
    await seedConnection(db, a.userId, { status: 'needs_reconnect' })
    expect((await handleStartPicker(req('/api/google/picker/start', 'POST', a.key, { target: { kind: 'default' } }), deps)).status).toBe(409)
  })

  it('makes a pick session with the target and the one-pick URL', async () => {
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId, { email: 'a@example.com' })
    const [folder] = await db.insert(folders).values({ name: 'Math' }).returning()
    const res = await handleStartPicker(req('/api/google/picker/start', 'POST', a.key, { target: { kind: 'mapping', folderId: folder.id }, multiple: false }), deps)
    expect(res.status).toBe(200)
    const body = await res.json()
    expect(body.callbackScheme).toBe('murmur')
    const p = new URL(body.authorizeUrl).searchParams
    expect(p.get('trigger_onepick')).toBe('true')
    expect(p.get('allow_multiple')).toBe('false')
    expect(p.get('login_hint')).toBe('a@example.com')
    const [row] = await db.select().from(oauthSessions).where(eq(oauthSessions.id, body.sessionId))
    expect(row).toMatchObject({ purpose: 'pick', target: { kind: 'mapping', folderId: folder.id } })
  })

  it.each([
    [{}, 400],
    [{ target: { kind: 'everything' } }, 400],
    [{ target: { kind: 'mapping' } }, 400],
    [{ target: { kind: 'default' }, multiple: 'yes' }, 400],
    [{ target: { kind: 'mapping', folderId: '99999999-9999-4999-8999-999999999999' } }, 404],
  ])('validates the body: %j → %i', async (body, status) => {
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId)
    expect((await handleStartPicker(req('/api/google/picker/start', 'POST', a.key, body), deps)).status).toBe(status)
  })

  it('is 400 invalid_json for a body that is not JSON', async () => {
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId)
    const res = await handleStartPicker(req('/api/google/picker/start', 'POST', a.key, '{not json'), deps)
    expect(res.status).toBe(400)
    expect(await res.json()).toEqual({ error: 'invalid_json' })
  })
})

describe('an unconfigured deployment (spec test 23)', () => {
  // Through the real `route.ts` files, so the production deps factory is what is refused.
  const routes = async () => ({
    connection: await import('@/app/api/google/connection/route'),
    start: await import('@/app/api/google/connection/start/route'),
    defaultFolder: await import('@/app/api/google/connection/default-folder/route'),
    callback: await import('@/app/api/google/oauth/callback/route'),
    session: await import('@/app/api/google/sessions/[id]/route'),
    picker: await import('@/app/api/google/picker/start/route'),
  })

  it('answers 503 not_configured naming the variable on every Google route, and writes nothing', async () => {
    const restore = setTestGoogleEnv()
    delete process.env.GOOGLE_TOKEN_KEY
    try {
      const a = await seedUser(db, 'A')
      await seedConnection(db, a.userId)
      const r = await routes()
      const responses = [
        await r.connection.GET(req('/api/google/connection', 'GET', a.key)),
        await r.connection.DELETE(req('/api/google/connection', 'DELETE', a.key)),
        await r.start.POST(req('/api/google/connection/start', 'POST', a.key, {})),
        await r.defaultFolder.PUT(req('/api/google/connection/default-folder', 'PUT', a.key, { driveFolderRef: 'x' })),
        await r.callback.GET(req('/api/google/oauth/callback?state=x&code=y')),
        await r.session.GET(req('/api/google/sessions/x', 'GET', a.key), params('x')),
        await r.picker.POST(req('/api/google/picker/start', 'POST', a.key, { target: { kind: 'default' } })),
      ]
      for (const res of responses) {
        expect(res.status).toBe(503)
        expect(await res.json()).toEqual({ error: 'not_configured', detail: 'GOOGLE_TOKEN_KEY' })
      }
      expect(await db.select().from(oauthSessions)).toHaveLength(0)
      expect(await db.select().from(googleConnections)).toHaveLength(1)
      expect(await db.select().from(exportRuns)).toHaveLength(0)
    } finally {
      restore()
    }
  })

  it('a configured deployment gets past the check through the same route files', async () => {
    const restore = setTestGoogleEnv()
    try {
      const a = await seedUser(db, 'A')
      const r = await routes()
      const res = await r.connection.GET(req('/api/google/connection', 'GET', a.key))
      expect(res.status).toBe(200)
      expect(await res.json()).toEqual({ connection: null })
    } finally {
      restore()
    }
  })
})
