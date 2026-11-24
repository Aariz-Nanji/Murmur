import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { createHash } from 'node:crypto'
import { readFileSync, readdirSync, statSync } from 'node:fs'
import { join } from 'node:path'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import {
  fakeGoogleDeps, seedUser, seedConnection, seedDriveFolder, TEST_TOKEN_KEY, TEST_REDIRECT_URI,
  testGoogleConfig,
} from './helpers/google'
import {
  googleConnections, oauthSessions, exportRuns, exportItems, captureExports, driveFolders,
  folderMappings, folders, captures,
} from '@/db/schema'
import type { Database } from '@/db/client'
import { GoogleOAuthClient, GoogleOAuthError, DRIVE_FILE_SCOPE } from '@/google/oauth'
import {
  getConnection, accessTokenFor, invalidateAccessToken, withDriveRetryOn401, disconnect,
  connectionJson, ConnectionUnavailableError,
} from '@/google/connection'
import { startSession, completeCallback, OAUTH_SESSION_TTL_MS } from '@/google/sessions'
import { decryptRefreshToken, encryptRefreshToken } from '@/google/crypto'
import { DriveError } from '@/google/drive'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

const sha256 = (s: string) => createHash('sha256').update(s).digest('hex')

function stubFetch(responses: Array<Response | Error>) {
  const requests: { url: string; method: string; headers: Headers; body: string }[] = []
  const impl = (async (input: RequestInfo | URL, init?: RequestInit) => {
    requests.push({
      url: String(input), method: init?.method ?? 'GET', headers: new Headers(init?.headers),
      body: init?.body instanceof URLSearchParams ? init.body.toString() : String(init?.body ?? ''),
    })
    const next = responses.shift()
    if (!next) throw new Error('stub fetch: nothing queued')
    if (next instanceof Error) throw next
    return next
  }) as typeof fetch
  return { impl, requests }
}
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status })

async function insertRun(userId: string, connectionId: string | null, status: 'pending' | 'running' | 'paused_reconnect' | 'finished', plan = true) {
  const [run] = await db.insert(exportRuns).values({
    userId, connectionId, googleAccountId: 'perm-a', kind: 'bulk', mode: 'mirror', status, request: {},
    plan: plan ? { rootDriveFolderId: 'drv-root', folders: {}, unfiled: 'drv-root' } : null,
  }).returning()
  return run
}

// ---------------------------------------------------------------------------------------------

describe('GoogleOAuthClient (stub fetch only; spec test 25)', () => {
  const config = testGoogleConfig()

  it('builds a connect URL with only drive.file, PKCE S256, offline and consent, and no picker parameters', () => {
    const url = new URL(new GoogleOAuthClient(config).authorizeUrl({ state: 'st', codeChallenge: 'ch' }))
    expect(url.origin + url.pathname).toBe('https://accounts.google.com/o/oauth2/v2/auth')
    const p = url.searchParams
    expect(p.get('client_id')).toBe(config.clientId)
    expect(p.get('redirect_uri')).toBe(TEST_REDIRECT_URI)
    expect(p.get('response_type')).toBe('code')
    expect(p.get('scope')).toBe('https://www.googleapis.com/auth/drive.file')
    expect(p.get('access_type')).toBe('offline')
    expect(p.get('prompt')).toBe('consent')
    expect(p.get('state')).toBe('st')
    expect(p.get('code_challenge')).toBe('ch')
    expect(p.get('code_challenge_method')).toBe('S256')
    for (const k of ['trigger_onepick', 'allow_folder_selection', 'mimetypes', 'allow_multiple', 'login_hint']) {
      expect(p.has(k)).toBe(false)
    }
  })

  it('adds the one-pick parameters and the login hint when picking', () => {
    const url = new URL(new GoogleOAuthClient(config).authorizeUrl({
      state: 'st', codeChallenge: 'ch', pick: { multiple: true }, loginHint: 'a@example.com',
    }))
    const p = url.searchParams
    expect(p.get('scope')).toBe(DRIVE_FILE_SCOPE)
    expect(p.get('trigger_onepick')).toBe('true')
    expect(p.get('allow_folder_selection')).toBe('true')
    expect(p.get('mimetypes')).toBe('application/vnd.google-apps.folder')
    expect(p.get('allow_multiple')).toBe('true')
    expect(p.get('login_hint')).toBe('a@example.com')
  })

  it('exchanges a code with the verifier, form-encoded', async () => {
    const { impl, requests } = stubFetch([json({ access_token: 'ya29.x', refresh_token: '1//r', expires_in: 3599, scope: DRIVE_FILE_SCOPE })])
    const result = await new GoogleOAuthClient(config, impl).exchangeCode('4/code', 'verifier')
    expect(result).toEqual({ accessToken: 'ya29.x', refreshToken: '1//r', expiresInS: 3599, scope: DRIVE_FILE_SCOPE })
    expect(requests[0].url).toBe('https://oauth2.googleapis.com/token')
    expect(requests[0].method).toBe('POST')
    expect(requests[0].headers.get('content-type')).toBe('application/x-www-form-urlencoded')
    const body = new URLSearchParams(requests[0].body)
    expect(Object.fromEntries(body)).toEqual({
      grant_type: 'authorization_code', code: '4/code', code_verifier: 'verifier',
      client_id: config.clientId, client_secret: config.clientSecret, redirect_uri: TEST_REDIRECT_URI,
    })
  })

  it('refuses an exchange that returned no refresh token', async () => {
    const { impl } = stubFetch([json({ access_token: 'ya29.x', expires_in: 3599, scope: DRIVE_FILE_SCOPE })])
    await expect(new GoogleOAuthClient(config, impl).exchangeCode('c', 'v')).rejects.toBeInstanceOf(GoogleOAuthError)
  })

  it('refreshes, and passes on a rotated refresh token', async () => {
    const { impl, requests } = stubFetch([json({ access_token: 'ya29.y', expires_in: 3599, refresh_token: '1//new' })])
    expect(await new GoogleOAuthClient(config, impl).refresh('1//old'))
      .toEqual({ accessToken: 'ya29.y', expiresInS: 3599, refreshToken: '1//new' })
    expect(Object.fromEntries(new URLSearchParams(requests[0].body))).toEqual({
      grant_type: 'refresh_token', refresh_token: '1//old', client_id: config.clientId, client_secret: config.clientSecret,
    })
  })

  it.each([
    [json({ error: 'invalid_grant', error_description: 'Token has been expired or revoked.' }, 400), 'invalid_grant'],
    [json({ error: 'invalid_client' }, 401), 'bad_request'],
    [new Response('busy', { status: 503 }), 'unavailable'],
    [new TypeError('fetch failed'), 'unavailable'],
  ] as const)('maps a refresh failure to a kind (%#)', async (response, kind) => {
    const { impl } = stubFetch([response])
    const error = await new GoogleOAuthClient(config, impl).refresh('1//old').catch((e) => e)
    expect(error).toBeInstanceOf(GoogleOAuthError)
    expect(error.kind).toBe(kind)
  })

  it('never puts the client secret or a token in an error message', async () => {
    const { impl } = stubFetch([json({ error: 'invalid_grant', error_description: 'bad 1//old test-client-secret' }, 400)])
    const error = await new GoogleOAuthClient(config, impl).refresh('1//old').catch((e) => e)
    expect(error.message).not.toContain('test-client-secret')
    expect(error.message).not.toContain('1//old')
  })

  it('revokes, form-encoded', async () => {
    const { impl, requests } = stubFetch([new Response('', { status: 200 }), new Response('{}', { status: 400 })])
    const client = new GoogleOAuthClient(config, impl)
    expect(await client.revoke('1//r')).toBe(true)
    expect(await client.revoke('1//r')).toBe(false)
    expect(requests[0].url).toBe('https://oauth2.googleapis.com/revoke')
    expect(new URLSearchParams(requests[0].body).get('token')).toBe('1//r')
  })
})

describe('no scope but drive.file anywhere in src/google (spec test 25)', () => {
  it('names no other googleapis.com/auth scope', () => {
    const dir = join(process.cwd(), 'src', 'google')
    const scopes = new Set<string>()
    for (const f of readdirSync(dir)) {
      if (!statSync(join(dir, f)).isFile()) continue
      for (const m of readFileSync(join(dir, f), 'utf8').matchAll(/googleapis\.com\/auth\/[\w.]+/g)) scopes.add(m[0])
    }
    expect([...scopes]).toEqual(['googleapis.com/auth/drive.file'])
  })
})

// ---------------------------------------------------------------------------------------------

describe('startSession', () => {
  it('stores sha256(state), never the state, and a verifier whose challenge is in the URL', async () => {
    const { deps } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const { sessionId, authorizeUrl } = await startSession(deps, {
      userId: a.userId, deviceId: a.deviceId, purpose: 'connect', target: { kind: 'default' },
    })
    const url = new URL(authorizeUrl)
    const state = url.searchParams.get('state')!
    expect(state.length).toBeGreaterThanOrEqual(43)
    const [row] = await db.select().from(oauthSessions).where(eq(oauthSessions.id, sessionId))
    expect(row.stateHash).toBe(sha256(state))
    expect(JSON.stringify(row)).not.toContain(state)
    const challenge = createHash('sha256').update(row.codeVerifier).digest('base64url')
    expect(url.searchParams.get('code_challenge')).toBe(challenge)
    expect(url.searchParams.has('trigger_onepick')).toBe(false)
    expect(row.purpose).toBe('connect')
    expect(row.target).toEqual({})
    expect(row.expiresAt.getTime() - row.createdAt.getTime()).toBeGreaterThan(OAUTH_SESSION_TTL_MS - 5_000)
    expect(OAUTH_SESSION_TTL_MS).toBe(600_000)
  })

  it('for a pick, asks for the Picker and hints the connected account', async () => {
    const { deps } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId, { email: 'a@example.com' })
    const { authorizeUrl } = await startSession(deps, {
      userId: a.userId, deviceId: a.deviceId, purpose: 'pick', target: { kind: 'destination' }, multiple: true,
    })
    const p = new URL(authorizeUrl).searchParams
    expect(p.get('trigger_onepick')).toBe('true')
    expect(p.get('allow_multiple')).toBe('true')
    expect(p.get('login_hint')).toBe('a@example.com')
  })
})

// ---------------------------------------------------------------------------------------------

/** Starts a session and returns the callback query Google would send back for it. */
async function begin(deps: Parameters<typeof startSession>[0], who: { userId: string; deviceId: string },
  purpose: 'connect' | 'pick' = 'connect', target: Parameters<typeof startSession>[1]['target'] = { kind: 'default' }) {
  const { sessionId, authorizeUrl } = await startSession(deps, { ...who, purpose, target })
  return { sessionId, state: new URL(authorizeUrl).searchParams.get('state')! }
}

describe('completeCallback: the state (spec test 26)', () => {
  it('rejects an unknown state, and a missing one', async () => {
    const { deps } = fakeGoogleDeps(db)
    expect(await completeCallback(deps, new URLSearchParams({ state: 'nope', code: 'c' })))
      .toEqual({ sessionId: null, result: 'error', code: 'session_expired' })
    expect(await completeCallback(deps, new URLSearchParams({ code: 'c' })))
      .toEqual({ sessionId: null, result: 'error', code: 'session_expired' })
  })

  it('claims a session once: a replay is session_expired and changes nothing', async () => {
    const { deps, oauth, drive } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    oauth.issueCode('code-1', { refreshToken: '1//a', accessToken: 'ya29.a' })
    drive.accounts.set('ya29.a', { email: 'a@example.com', permissionId: 'perm-a' })
    const { sessionId, state } = await begin(deps, a)

    expect(await completeCallback(deps, new URLSearchParams({ state, code: 'code-1' })))
      .toEqual({ sessionId, result: 'ok' })
    const replay = await completeCallback(deps, new URLSearchParams({ state, code: 'code-1' }))
    expect(replay).toEqual({ sessionId, result: 'error', code: 'session_expired' })
    expect(oauth.count('exchangeCode')).toBe(1)
    const [row] = await db.select().from(oauthSessions).where(eq(oauthSessions.id, sessionId))
    expect(row.result).toEqual({ status: 'ok', folders: [] })
  })

  it('rejects an expired session', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const { sessionId, state } = await begin(deps, a)
    await db.update(oauthSessions).set({ expiresAt: new Date(Date.now() - 1000) }).where(eq(oauthSessions.id, sessionId))
    expect(await completeCallback(deps, new URLSearchParams({ state, code: 'c' })))
      .toEqual({ sessionId, result: 'error', code: 'session_expired' })
    expect(oauth.count('exchangeCode')).toBe(0)
    const [row] = await db.select().from(oauthSessions).where(eq(oauthSessions.id, sessionId))
    expect(row.result).toEqual({ status: 'error', errorCode: 'session_expired' })
  })

  it('turns error=access_denied into cancelled, without exchanging anything', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const { sessionId, state } = await begin(deps, a)
    expect(await completeCallback(deps, new URLSearchParams({ state, error: 'access_denied' })))
      .toEqual({ sessionId, result: 'cancelled' })
    expect(oauth.count('exchangeCode')).toBe(0)
    expect(await db.select().from(googleConnections)).toHaveLength(0)
  })

  it('a session created for B writes only B\'s rows, whoever completes it (spec test 4)', async () => {
    const { deps, oauth, drive } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const b = await seedUser(db, 'B')
    await seedConnection(db, a.userId, { googleAccountId: 'perm-a', refreshToken: '1//a-original' })
    oauth.issueCode('code-b', { refreshToken: '1//b', accessToken: 'ya29.b' })
    drive.accounts.set('ya29.b', { email: 'b@example.com', permissionId: 'perm-b' })
    const { state } = await begin(deps, b)
    await completeCallback(deps, new URLSearchParams({ state, code: 'code-b' }))

    const rows = await db.select().from(googleConnections)
    expect(rows).toHaveLength(2)
    const bRow = rows.find((r) => r.userId === b.userId)!
    const aRow = rows.find((r) => r.userId === a.userId)!
    expect(bRow.googleAccountId).toBe('perm-b')
    expect(decryptRefreshToken(bRow.refreshTokenEnc, b.userId, { current: TEST_TOKEN_KEY, previous: null })).toBe('1//b')
    expect(decryptRefreshToken(aRow.refreshTokenEnc, a.userId, { current: TEST_TOKEN_KEY, previous: null })).toBe('1//a-original')
  })
})

describe('completeCallback: connect', () => {
  it('creates the connection with the encrypted refresh token, the account id and email', async () => {
    const { deps, oauth, drive } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    oauth.issueCode('c', { refreshToken: '1//a', accessToken: 'ya29.a' })
    drive.accounts.set('ya29.a', { email: 'a@example.com', permissionId: 'perm-a' })
    const { state } = await begin(deps, a)
    await completeCallback(deps, new URLSearchParams({ state, code: 'c' }))
    const conn = (await getConnection(db, a.userId))!
    expect(conn).toMatchObject({ googleAccountId: 'perm-a', googleEmail: 'a@example.com', status: 'active', scopes: DRIVE_FILE_SCOPE })
    expect(conn.refreshTokenEnc).not.toContain('1//a')
    expect(decryptRefreshToken(conn.refreshTokenEnc, a.userId, { current: TEST_TOKEN_KEY, previous: null })).toBe('1//a')
    // The exchange's access token is cached, so the next Drive call needs no refresh.
    const token = await accessTokenFor(deps, a.userId)
    expect(token).toMatchObject({ ok: true, token: 'ya29.a' })
    expect(oauth.count('refresh')).toBe(0)
  })

  it('reconnecting the same account updates the row and resumes paused runs', async () => {
    const { deps, oauth, drive } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const conn = await seedConnection(db, a.userId, { googleAccountId: 'perm-a', status: 'needs_reconnect' })
    const planned = await insertRun(a.userId, conn.id, 'paused_reconnect', true)
    const single = (await db.insert(exportRuns).values({
      userId: a.userId, connectionId: conn.id, googleAccountId: 'perm-a', kind: 'single', mode: 'single',
      status: 'paused_reconnect', request: {},
    }).returning())[0]
    oauth.issueCode('c', { refreshToken: '1//a-new', accessToken: 'ya29.a2' })
    drive.accounts.set('ya29.a2', { email: 'a@example.com', permissionId: 'perm-a' })
    const { state } = await begin(deps, a)
    expect((await completeCallback(deps, new URLSearchParams({ state, code: 'c' }))).result).toBe('ok')

    const after = (await getConnection(db, a.userId))!
    expect(after.id).toBe(conn.id)
    expect(after.status).toBe('active')
    expect(decryptRefreshToken(after.refreshTokenEnc, a.userId, { current: TEST_TOKEN_KEY, previous: null })).toBe('1//a-new')
    const runs = await db.select().from(exportRuns)
    // A run with a plan goes back to running; one that never prepared goes back to pending.
    expect(runs.find((r) => r.id === planned.id)!.status).toBe('running')
    expect(runs.find((r) => r.id === single.id)!.status).toBe('pending')
  })

  it('a different account replaces an active connection; its folders and pairings go, its export records stay', async () => {
    const { deps, oauth, drive } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const old = await seedConnection(db, a.userId, { googleAccountId: 'perm-old', refreshToken: '1//old' })
    const df = await seedDriveFolder(db, old, 'drv-old', 'Old')
    const [folder] = await db.insert(folders).values({ name: 'Math' }).returning()
    await db.insert(folderMappings).values({ userId: a.userId, connectionId: old.id, folderId: folder.id, driveFolderRef: df.id })
    const [capture] = await db.insert(captures).values({
      clientId: '11111111-1111-4111-8111-111111111111', type: 'lecture', title: 'T', startedAt: new Date(),
      durationSeconds: 1, source: 'ios', deviceId: a.deviceId,
    }).returning()
    await db.insert(captureExports).values({
      userId: a.userId, googleAccountId: 'perm-old', captureId: capture.id, parentDriveFolderId: 'drv-old', driveFileId: 'doc', contentHash: 'h',
    })
    const run = await insertRun(a.userId, old.id, 'running')

    oauth.issueCode('c', { refreshToken: '1//new', accessToken: 'ya29.new' })
    drive.accounts.set('ya29.new', { email: 'new@example.com', permissionId: 'perm-new' })
    const { state } = await begin(deps, a)
    expect((await completeCallback(deps, new URLSearchParams({ state, code: 'c' }))).result).toBe('ok')

    const conn = (await getConnection(db, a.userId))!
    expect(conn.googleAccountId).toBe('perm-new')
    expect(conn.id).not.toBe(old.id)
    expect(await db.select().from(driveFolders)).toHaveLength(0)
    expect(await db.select().from(folderMappings)).toHaveLength(0)
    expect(await db.select().from(captureExports)).toHaveLength(1)
    // A run that was writing into the old account cannot carry on in the new one.
    expect((await db.select().from(exportRuns).where(eq(exportRuns.id, run.id)))[0].status).toBe('cancelled')
    // Not revoked: revoking would end the old account's whole grant to Murmur, which another
    // user of this deployment might be relying on.
    expect(oauth.revoked).toEqual([])
  })

  it('reconnecting a paused connection with a different account is account_mismatch and leaves it paused (spec test 17)', async () => {
    const { deps, oauth, drive } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const conn = await seedConnection(db, a.userId, { googleAccountId: 'perm-a', email: 'a@example.com', status: 'needs_reconnect' })
    const run = await insertRun(a.userId, conn.id, 'paused_reconnect')
    oauth.issueCode('c', { refreshToken: '1//other', accessToken: 'ya29.other' })
    drive.accounts.set('ya29.other', { email: 'other@example.com', permissionId: 'perm-other' })
    const { sessionId, state } = await begin(deps, a)
    expect(await completeCallback(deps, new URLSearchParams({ state, code: 'c' })))
      .toEqual({ sessionId, result: 'error', code: 'account_mismatch' })
    const after = (await getConnection(db, a.userId))!
    expect(after).toMatchObject({ id: conn.id, googleAccountId: 'perm-a', status: 'needs_reconnect', refreshTokenEnc: conn.refreshTokenEnc })
    expect((await db.select().from(exportRuns).where(eq(exportRuns.id, run.id)))[0].status).toBe('paused_reconnect')
    // Not stored, and not revoked either (see completeConnect).
    expect(oauth.revoked).toEqual([])
  })

  it('reports a failed exchange as an error without storing anything', async () => {
    const { deps } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const { sessionId, state } = await begin(deps, a)
    expect(await completeCallback(deps, new URLSearchParams({ state, code: 'never-issued' })))
      .toEqual({ sessionId, result: 'error', code: 'session_expired' })
    expect(await db.select().from(googleConnections)).toHaveLength(0)
  })
})

describe('completeCallback: pick', () => {
  async function connected() {
    const ctx = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const conn = await seedConnection(db, a.userId, { googleAccountId: 'perm-a', email: 'a@example.com', refreshToken: '1//a-old' })
    ctx.oauth.issueCode('c', { refreshToken: '1//a-pick', accessToken: 'ya29.pick' })
    ctx.drive.accounts.set('ya29.pick', { email: 'a@example.com', permissionId: 'perm-a' })
    return { ...ctx, a, conn }
  }

  it('records a picked folder and, for the default target, makes it the default', async () => {
    const { deps, drive, a, conn } = await connected()
    drive.seedFolder('drv-notes', 'Murmur Notes')
    const { sessionId, state } = await begin(deps, a, 'pick', { kind: 'default' })
    expect(await completeCallback(deps, new URLSearchParams({ state, code: 'c', picked_file_ids: 'drv-notes' })))
      .toEqual({ sessionId, result: 'ok' })
    const rows = await db.select().from(driveFolders)
    expect(rows).toHaveLength(1)
    expect(rows[0]).toMatchObject({ userId: a.userId, connectionId: conn.id, driveFolderId: 'drv-notes', name: 'Murmur Notes', origin: 'picked' })
    const after = (await getConnection(db, a.userId))!
    expect(after.defaultDriveFolderId).toBe('drv-notes')
    // Google issues a refresh token per consent; the newest one is kept.
    expect(decryptRefreshToken(after.refreshTokenEnc, a.userId, { current: TEST_TOKEN_KEY, previous: null })).toBe('1//a-pick')
    const [session] = await db.select().from(oauthSessions).where(eq(oauthSessions.id, sessionId))
    expect(session.result).toEqual({ status: 'ok', folders: [rows[0].id] })
  })

  it('for a mapping target, saves the pairing', async () => {
    const { deps, drive, a } = await connected()
    drive.seedFolder('drv-math', 'Maths (Drive)')
    const [folder] = await db.insert(folders).values({ name: 'Math' }).returning()
    const { state } = await begin(deps, a, 'pick', { kind: 'mapping', folderId: folder.id })
    expect((await completeCallback(deps, new URLSearchParams({ state, code: 'c', picked_file_ids: 'drv-math' }))).result).toBe('ok')
    const [mapping] = await db.select().from(folderMappings)
    const [df] = await db.select().from(driveFolders)
    expect(mapping).toMatchObject({ userId: a.userId, folderId: folder.id, driveFolderRef: df.id })
  })

  it('for a destination target, only records the folders', async () => {
    const { deps, drive, a } = await connected()
    drive.seedFolder('drv-1', 'One')
    drive.seedFolder('drv-2', 'Two')
    const { state } = await begin(deps, a, 'pick', { kind: 'destination' })
    await completeCallback(deps, new URLSearchParams({ state, code: 'c', picked_file_ids: 'drv-1,drv-2' }))
    expect((await db.select().from(driveFolders)).map((r) => r.driveFolderId).sort()).toEqual(['drv-1', 'drv-2'])
    expect((await getConnection(db, a.userId))!.defaultDriveFolderId).toBeNull()
    expect(await db.select().from(folderMappings)).toHaveLength(0)
  })

  it('picking the same folder again refreshes its name instead of adding a row', async () => {
    const { deps, drive, a, conn } = await connected()
    await seedDriveFolder(db, conn, 'drv-notes', 'Old name')
    drive.seedFolder('drv-notes', 'New name')
    const { state } = await begin(deps, a, 'pick', { kind: 'destination' })
    await completeCallback(deps, new URLSearchParams({ state, code: 'c', picked_file_ids: 'drv-notes' }))
    const rows = await db.select().from(driveFolders)
    expect(rows).toHaveLength(1)
    expect(rows[0].name).toBe('New name')
  })

  it.each([
    ['a non-folder', (d: ReturnType<typeof fakeGoogleDeps>['drive']) => { d.seedFolder('x', 'x'); d.files.get('x')!.mimeType = 'application/pdf' }],
    ['a trashed folder', (d: ReturnType<typeof fakeGoogleDeps>['drive']) => d.seedFolder('x', 'x', { trashed: true })],
    ['a folder without canAddChildren', (d: ReturnType<typeof fakeGoogleDeps>['drive']) => d.seedFolder('x', 'x', { canAddChildren: false })],
    ['an id Drive does not know', () => {}],
  ])('refuses %s with destination_no_access (spec test 27)', async (_label, seed) => {
    const { deps, drive, a } = await connected()
    seed(drive)
    const { sessionId, state } = await begin(deps, a, 'pick', { kind: 'default' })
    expect(await completeCallback(deps, new URLSearchParams({ state, code: 'c', picked_file_ids: 'x' })))
      .toEqual({ sessionId, result: 'error', code: 'destination_no_access' })
    expect(await db.select().from(driveFolders)).toHaveLength(0)
    expect((await getConnection(db, a.userId))!.defaultDriveFolderId).toBeNull()
  })

  it('picking from a different account is account_mismatch, and nothing is stored', async () => {
    const { deps, oauth, drive, a, conn } = await connected()
    oauth.issueCode('c2', { refreshToken: '1//other', accessToken: 'ya29.other' })
    drive.accounts.set('ya29.other', { email: 'other@example.com', permissionId: 'perm-other' })
    drive.seedFolder('drv-x', 'X')
    const { sessionId, state } = await begin(deps, a, 'pick', { kind: 'default' })
    expect(await completeCallback(deps, new URLSearchParams({ state, code: 'c2', picked_file_ids: 'drv-x' })))
      .toEqual({ sessionId, result: 'error', code: 'account_mismatch' })
    expect(await db.select().from(driveFolders)).toHaveLength(0)
    expect((await getConnection(db, a.userId))!.refreshTokenEnc).toBe(conn.refreshTokenEnc)
  })

  it('picking with no connection is not_connected', async () => {
    const { deps, oauth, drive } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    oauth.issueCode('c', { refreshToken: '1//x', accessToken: 'ya29.x' })
    drive.accounts.set('ya29.x', { email: 'x@example.com', permissionId: 'perm-x' })
    const { sessionId, state } = await begin(deps, a, 'pick', { kind: 'default' })
    expect(await completeCallback(deps, new URLSearchParams({ state, code: 'c', picked_file_ids: 'drv' })))
      .toEqual({ sessionId, result: 'error', code: 'not_connected' })
  })
})

// ---------------------------------------------------------------------------------------------

describe('accessTokenFor (spec test 17, the token part)', () => {
  it('is not_connected with no connection', async () => {
    const { deps } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    expect(await accessTokenFor(deps, a.userId)).toEqual({ ok: false, code: 'not_connected' })
  })

  it('is needs_reconnect for a paused connection, without calling Google', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId, { status: 'needs_reconnect' })
    expect(await accessTokenFor(deps, a.userId)).toEqual({ ok: false, code: 'needs_reconnect' })
    expect(oauth.count('refresh')).toBe(0)
  })

  it('refreshes once and caches until shortly before expiry', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId, { refreshToken: '1//a' })
    const first = await accessTokenFor(deps, a.userId)
    const second = await accessTokenFor(deps, a.userId)
    expect(first).toMatchObject({ ok: true, token: 'ya29.fake-for-1//a-1' })
    expect(second).toMatchObject({ ok: true, token: 'ya29.fake-for-1//a-1' })
    expect(oauth.count('refresh')).toBe(1)
  })

  it('does not cache a token inside the early-expiry window', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    oauth.expiresInS = 30   // less than ACCESS_TOKEN_EARLY_EXPIRY_MS
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId)
    await accessTokenFor(deps, a.userId)
    await accessTokenFor(deps, a.userId)
    expect(oauth.count('refresh')).toBe(2)
  })

  it('refreshes again after invalidateAccessToken', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const conn = await seedConnection(db, a.userId)
    await accessTokenFor(deps, a.userId)
    invalidateAccessToken(conn.id)
    await accessTokenFor(deps, a.userId)
    expect(oauth.count('refresh')).toBe(2)
  })

  it('stores a rotated refresh token', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    oauth.rotateRefreshTokens = true
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId, { refreshToken: '1//a' })
    await accessTokenFor(deps, a.userId)
    const conn = (await getConnection(db, a.userId))!
    expect(decryptRefreshToken(conn.refreshTokenEnc, a.userId, { current: TEST_TOKEN_KEY, previous: null })).toBe('1//a-rotated-1')
  })

  it('on invalid_grant marks needs_reconnect and pauses active runs, leaving items alone', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const conn = await seedConnection(db, a.userId, { refreshToken: '1//dead' })
    oauth.invalidRefreshTokens.add('1//dead')
    const running = await insertRun(a.userId, conn.id, 'running')
    const finished = await insertRun(a.userId, conn.id, 'finished')
    const [capture] = await db.insert(captures).values({
      clientId: '11111111-1111-4111-8111-111111111111', type: 'lecture', title: 'T', startedAt: new Date(),
      durationSeconds: 1, source: 'ios', deviceId: a.deviceId,
    }).returning()
    await db.insert(exportItems).values({ runId: running.id, userId: a.userId, captureId: capture.id, attempts: 2 })

    expect(await accessTokenFor(deps, a.userId)).toEqual({ ok: false, code: 'needs_reconnect' })
    const after = (await getConnection(db, a.userId))!
    expect(after.status).toBe('needs_reconnect')
    expect(after.lastError).toBeTruthy()
    expect(after.lastError).not.toContain('1//dead')
    const runs = await db.select().from(exportRuns)
    expect(runs.find((r) => r.id === running.id)!.status).toBe('paused_reconnect')
    expect(runs.find((r) => r.id === finished.id)!.status).toBe('finished')
    const [item] = await db.select().from(exportItems)
    expect(item).toMatchObject({ status: 'pending', attempts: 2 })
  })

  it('a ciphertext copied from another user fails as needs_reconnect, not a crash (spec test 5)', async () => {
    const { deps } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const b = await seedUser(db, 'B')
    await seedConnection(db, a.userId)
    const bConn = await seedConnection(db, b.userId)
    await db.update(googleConnections).set({ refreshTokenEnc: bConn.refreshTokenEnc }).where(eq(googleConnections.userId, a.userId))
    expect(await accessTokenFor(deps, a.userId)).toEqual({ ok: false, code: 'needs_reconnect' })
    expect((await getConnection(db, a.userId))!.status).toBe('needs_reconnect')
    // B is untouched.
    expect((await getConnection(db, b.userId))!.status).toBe('active')
  })

  it('decrypts a token under the previous key and re-encrypts it under the current one', async () => {
    const previous = Buffer.alloc(32, 9)
    const { deps } = fakeGoogleDeps(db, { previousTokenKey: previous })
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId)
    await db.update(googleConnections).set({ refreshTokenEnc: encryptRefreshToken('1//old-key', a.userId, previous) })
      .where(eq(googleConnections.userId, a.userId))
    expect(await accessTokenFor(deps, a.userId)).toMatchObject({ ok: true, token: 'ya29.fake-for-1//old-key-1' })
    const conn = (await getConnection(db, a.userId))!
    expect(decryptRefreshToken(conn.refreshTokenEnc, a.userId, { current: TEST_TOKEN_KEY, previous: null })).toBe('1//old-key')
  })

  it('throws, without pausing anything, when Google is unavailable', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId)
    oauth.failNext('refresh', new GoogleOAuthError('unavailable', 'down'))
    await expect(accessTokenFor(deps, a.userId)).rejects.toMatchObject({ kind: 'unavailable' })
    expect((await getConnection(db, a.userId))!.status).toBe('active')
  })
})

describe('withDriveRetryOn401', () => {
  it('refreshes once on a Drive 401 and retries once', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId, { refreshToken: '1//a' })
    const seen: string[] = []
    const result = await withDriveRetryOn401(deps, a.userId, async (token) => {
      seen.push(token)
      if (seen.length === 1) throw new DriveError('unauthorized', 401, 'expired')
      return 'done'
    })
    expect(result).toBe('done')
    expect(seen).toEqual(['ya29.fake-for-1//a-1', 'ya29.fake-for-1//a-2'])
    expect(oauth.count('refresh')).toBe(2)
  })

  it('gives up after the second 401', async () => {
    const { deps } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId)
    let calls = 0
    await expect(withDriveRetryOn401(deps, a.userId, async () => {
      calls += 1
      throw new DriveError('unauthorized', 401, 'expired')
    })).rejects.toMatchObject({ kind: 'unauthorized' })
    expect(calls).toBe(2)
  })

  it('passes other Drive errors straight through', async () => {
    const { deps } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId)
    let calls = 0
    await expect(withDriveRetryOn401(deps, a.userId, async () => {
      calls += 1
      throw new DriveError('rate_limited', 429, 'slow')
    })).rejects.toMatchObject({ kind: 'rate_limited' })
    expect(calls).toBe(1)
  })

  it('throws ConnectionUnavailableError when there is no usable connection', async () => {
    const { deps } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const error = await withDriveRetryOn401(deps, a.userId, async () => 'x').catch((e) => e)
    expect(error).toBeInstanceOf(ConnectionUnavailableError)
    expect(error.code).toBe('not_connected')
  })
})

describe('disconnect (spec test 21, the connection part)', () => {
  it('cancels active runs, revokes, deletes the connection with its folders, keeps export records', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    const b = await seedUser(db, 'B')
    const conn = await seedConnection(db, a.userId, { refreshToken: '1//a' })
    const bConn = await seedConnection(db, b.userId, { refreshToken: '1//b' })
    await seedDriveFolder(db, conn, 'drv-a', 'A folder')
    const running = await insertRun(a.userId, conn.id, 'running')
    const paused = (await db.insert(exportRuns).values({
      userId: a.userId, connectionId: conn.id, googleAccountId: 'perm-a', kind: 'single', mode: 'single', status: 'paused_reconnect', request: {},
    }).returning())[0]
    const done = await insertRun(a.userId, conn.id, 'finished')
    const bRun = await insertRun(b.userId, bConn.id, 'running')
    const [capture] = await db.insert(captures).values({
      clientId: '11111111-1111-4111-8111-111111111111', type: 'lecture', title: 'T', startedAt: new Date(),
      durationSeconds: 1, source: 'ios', deviceId: a.deviceId,
    }).returning()
    await db.insert(exportItems).values({ runId: running.id, userId: a.userId, captureId: capture.id })
    await db.insert(captureExports).values({
      userId: a.userId, googleAccountId: 'perm-a', captureId: capture.id, parentDriveFolderId: 'drv-a', driveFileId: 'doc', contentHash: 'h',
    })

    expect(await disconnect(deps, a.userId)).toEqual({ disconnected: true, revoked: true, cancelledRuns: 2 })
    expect(oauth.revoked).toEqual(['1//a'])
    expect(await getConnection(db, a.userId)).toBeNull()
    expect(await db.select().from(driveFolders)).toHaveLength(0)
    expect(await db.select().from(captureExports)).toHaveLength(1)
    const runs = await db.select().from(exportRuns)
    expect(runs.find((r) => r.id === running.id)!.status).toBe('cancelled')
    expect(runs.find((r) => r.id === paused.id)!.status).toBe('cancelled')
    expect(runs.find((r) => r.id === done.id)!.status).toBe('finished')
    expect(runs.find((r) => r.id === bRun.id)!.status).toBe('running')
    const [item] = await db.select().from(exportItems)
    expect(item).toMatchObject({ status: 'skipped', errorCode: 'cancelled' })
    // B's connection and token are untouched.
    expect((await getConnection(db, b.userId))!.refreshTokenEnc).toBe(bConn.refreshTokenEnc)
  })

  it('still disconnects when revoke throws, and says so', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    oauth.revokeThrows = true
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId)
    expect(await disconnect(deps, a.userId)).toEqual({ disconnected: true, revoked: false, cancelledRuns: 0 })
    expect(await getConnection(db, a.userId)).toBeNull()
  })

  it('still disconnects when the stored token will not decrypt', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId)
    await db.update(googleConnections).set({ refreshTokenEnc: 'v1.broken.broken.broken' })
    expect(await disconnect(deps, a.userId)).toEqual({ disconnected: true, revoked: false, cancelledRuns: 0 })
    expect(oauth.count('revoke')).toBe(0)
  })

  it('reports disconnected: false with no connection', async () => {
    const { deps } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    expect(await disconnect(deps, a.userId)).toEqual({ disconnected: false, revoked: false, cancelledRuns: 0 })
  })

  it('drops the cached access token', async () => {
    const { deps, oauth } = fakeGoogleDeps(db)
    const a = await seedUser(db, 'A')
    await seedConnection(db, a.userId, { refreshToken: '1//a' })
    await accessTokenFor(deps, a.userId)
    await disconnect(deps, a.userId)
    await seedConnection(db, a.userId, { refreshToken: '1//a' })
    await accessTokenFor(deps, a.userId)
    expect(oauth.count('refresh')).toBe(2)
  })
})

describe('connectionJson', () => {
  it('has the spec\'s Connection shape', async () => {
    const a = await seedUser(db, 'A')
    const conn = await seedConnection(db, a.userId, { email: 'a@example.com' })
    const df = await seedDriveFolder(db, conn, 'drv-notes', 'Murmur Notes')
    expect(connectionJson(conn, df)).toEqual({
      status: 'active', email: 'a@example.com', connectedAt: conn.connectedAt.toISOString(),
      defaultFolder: {
        id: df.id, driveFolderId: 'drv-notes', name: 'Murmur Notes',
        url: 'https://drive.google.com/drive/folders/drv-notes', origin: 'picked',
      },
    })
    expect(connectionJson(conn, null).defaultFolder).toBeNull()
    // Nothing secret in it.
    expect(JSON.stringify(connectionJson(conn, df))).not.toContain(conn.refreshTokenEnc)
  })
})
