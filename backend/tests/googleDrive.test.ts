import { describe, it, expect } from 'vitest'
import {
  GoogleDriveClient, DriveError, docUrl, folderUrl, type DriveClient,
} from '@/google/drive'
import { FakeDriveClient } from '@/google/fakeDrive'

/**
 * The Drive REST client, against an **injected stub `fetch`**: no request here leaves the
 * process. Constructing `GoogleDriveClient` with the real `fetch` in a test is a defect even if it
 * passes (plan, Global Constraints).
 */

const TOKEN = 'ya29.test-access-token-not-real'

type Recorded = { method: string; url: URL; headers: Headers; body: string }

function stubFetch(responses: Array<Response | Error | (() => Response)>) {
  const requests: Recorded[] = []
  const impl = (async (input: RequestInfo | URL, init?: RequestInit) => {
    requests.push({
      method: init?.method ?? 'GET',
      url: new URL(String(input)),
      headers: new Headers(init?.headers),
      body: typeof init?.body === 'string' ? init.body : '',
    })
    const next = responses.shift()
    if (!next) throw new Error('stub fetch: no response queued')
    if (next instanceof Error) throw next
    return typeof next === 'function' ? next() : next
  }) as typeof fetch
  return { impl, requests }
}

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { 'content-type': 'application/json' },
})

const driveError = (status: number, reason: string, message = 'something') => json({
  error: { code: status, message, errors: [{ domain: 'global', reason, message }] },
}, status)

const apiFile = (over: Record<string, unknown> = {}) => ({
  id: 'file-1', name: 'Doc', mimeType: 'application/vnd.google-apps.document', parents: ['drv-math'],
  trashed: false, appProperties: { murmurCaptureId: 'c1' }, createdTime: '2026-11-20T10:00:00.000Z',
  capabilities: { canAddChildren: false }, ...over,
})

/** Splits a `multipart/related` body into its parts' headers and bodies. */
function parts(contentType: string, body: string) {
  const boundary = /boundary=([^;]+)/.exec(contentType)![1]
  return body.split(`--${boundary}`).slice(1, -1).map((chunk) => {
    const [head, ...rest] = chunk.replace(/^\r\n/, '').split('\r\n\r\n')
    return { headers: head, body: rest.join('\r\n\r\n').replace(/\r\n$/, '') }
  })
}

describe('GoogleDriveClient requests', () => {
  it('about() reads the account id and email', async () => {
    const { impl, requests } = stubFetch([json({ user: { emailAddress: 'a@example.com', permissionId: 'perm-1' } })])
    const result = await new GoogleDriveClient(impl).about(TOKEN)
    expect(result).toEqual({ email: 'a@example.com', permissionId: 'perm-1' })
    expect(requests[0].method).toBe('GET')
    expect(requests[0].url.origin + requests[0].url.pathname).toBe('https://www.googleapis.com/drive/v3/about')
    expect(requests[0].url.searchParams.get('fields')).toBe('user(emailAddress,permissionId)')
    expect(requests[0].headers.get('authorization')).toBe(`Bearer ${TOKEN}`)
  })

  it('getFile() asks for every field DriveFile needs, across shared drives', async () => {
    const { impl, requests } = stubFetch([json(apiFile({ mimeType: 'application/vnd.google-apps.folder', capabilities: { canAddChildren: true } }))])
    const file = await new GoogleDriveClient(impl).getFile(TOKEN, 'drv-math')
    expect(file).toEqual({
      id: 'file-1', name: 'Doc', mimeType: 'application/vnd.google-apps.folder', parents: ['drv-math'],
      trashed: false, canAddChildren: true, appProperties: { murmurCaptureId: 'c1' },
      createdTime: '2026-11-20T10:00:00.000Z',
    })
    const r = requests[0]
    expect(r.url.pathname).toBe('/drive/v3/files/drv-math')
    expect(r.url.searchParams.get('supportsAllDrives')).toBe('true')
    const fields = r.url.searchParams.get('fields')!
    for (const f of ['id', 'name', 'mimeType', 'parents', 'trashed', 'appProperties', 'createdTime', 'capabilities(canAddChildren)']) {
      expect(fields).toContain(f)
    }
  })

  it('getFile() fills absent optional fields with safe defaults', async () => {
    const { impl } = stubFetch([json({ id: 'x', name: 'n', mimeType: 'm' })])
    expect(await new GoogleDriveClient(impl).getFile(TOKEN, 'x')).toEqual({
      id: 'x', name: 'n', mimeType: 'm', parents: [], trashed: false, canAddChildren: false,
      appProperties: {}, createdTime: '',
    })
  })

  it('getFile() path-encodes the id', async () => {
    const { impl, requests } = stubFetch([json(apiFile())])
    await new GoogleDriveClient(impl).getFile(TOKEN, 'a/b?c')
    expect(requests[0].url.pathname).toBe('/drive/v3/files/a%2Fb%3Fc')
  })

  it('findByAppProperties() builds an escaped appProperties query, excludes trash, and sorts oldest first', async () => {
    const { impl, requests } = stubFetch([json({
      files: [
        apiFile({ id: 'newer', createdTime: '2026-11-20T10:00:05.000Z' }),
        apiFile({ id: 'older', createdTime: '2026-11-20T10:00:01.000Z' }),
      ],
    })])
    const found = await new GoogleDriveClient(impl).findByAppProperties(
      TOKEN, { murmurUserId: 'u1', murmurParentId: "it's" }, { mimeType: 'application/vnd.google-apps.folder' },
    )
    expect(found.map((f) => f.id)).toEqual(['older', 'newer'])
    const r = requests[0]
    expect(r.method).toBe('GET')
    expect(r.url.pathname).toBe('/drive/v3/files')
    expect(r.url.searchParams.get('supportsAllDrives')).toBe('true')
    expect(r.url.searchParams.get('includeItemsFromAllDrives')).toBe('true')
    expect(r.url.searchParams.get('q')).toBe(
      "appProperties has { key='murmurUserId' and value='u1' } and "
      + "appProperties has { key='murmurParentId' and value='it\\'s' } and "
      + "mimeType = 'application/vnd.google-apps.folder' and trashed = false",
    )
    expect(r.url.searchParams.get('fields')).toMatch(/^nextPageToken,files\(.*capabilities\(canAddChildren\).*\)$/)
  })

  it('findByAppProperties() escapes backslashes before quotes', async () => {
    const { impl, requests } = stubFetch([json({ files: [] })])
    await new GoogleDriveClient(impl).findByAppProperties(TOKEN, { k: "a\\'b" })
    expect(requests[0].url.searchParams.get('q')).toBe("appProperties has { key='k' and value='a\\\\\\'b' } and trashed = false")
  })

  it('findByAppProperties() follows nextPageToken', async () => {
    const { impl, requests } = stubFetch([
      json({ files: [apiFile({ id: 'p1' })], nextPageToken: 'page-2' }),
      json({ files: [apiFile({ id: 'p2', createdTime: '2026-11-20T09:00:00.000Z' })] }),
    ])
    const found = await new GoogleDriveClient(impl).findByAppProperties(TOKEN, { k: 'v' })
    expect(found.map((f) => f.id)).toEqual(['p2', 'p1'])
    expect(requests[1].url.searchParams.get('pageToken')).toBe('page-2')
  })

  it('createFolder() posts JSON metadata with the folder mimetype, parent and appProperties', async () => {
    const { impl, requests } = stubFetch([json(apiFile({ id: 'new-folder', mimeType: 'application/vnd.google-apps.folder' }))])
    const folder = await new GoogleDriveClient(impl).createFolder(TOKEN, {
      name: 'Math', parentId: 'drv-root', appProperties: { murmurUserId: 'u1', murmurFolderId: 'f1', murmurParentId: 'drv-root' },
    })
    expect(folder.id).toBe('new-folder')
    const r = requests[0]
    expect(r.method).toBe('POST')
    expect(r.url.pathname).toBe('/drive/v3/files')
    expect(r.url.searchParams.get('supportsAllDrives')).toBe('true')
    expect(r.headers.get('content-type')).toMatch(/^application\/json/)
    expect(JSON.parse(r.body)).toEqual({
      name: 'Math', mimeType: 'application/vnd.google-apps.folder', parents: ['drv-root'],
      appProperties: { murmurUserId: 'u1', murmurFolderId: 'f1', murmurParentId: 'drv-root' },
    })
  })

  it('renameFile() patches only the name', async () => {
    const { impl, requests } = stubFetch([json(apiFile({ name: 'History' }))])
    await new GoogleDriveClient(impl).renameFile(TOKEN, 'f1', 'History')
    expect(requests[0].method).toBe('PATCH')
    expect(requests[0].url.pathname).toBe('/drive/v3/files/f1')
    expect(requests[0].url.searchParams.get('supportsAllDrives')).toBe('true')
    expect(JSON.parse(requests[0].body)).toEqual({ name: 'History' })
  })

  it('createDoc() uploads multipart: Doc metadata, then text/html media', async () => {
    const { impl, requests } = stubFetch([json(apiFile({ id: 'doc-1' }))])
    const doc = await new GoogleDriveClient(impl).createDoc(TOKEN, {
      name: '2026-09-18 — Rates of reaction', parentId: 'drv-math', html: '<h1>Rates</h1>',
      appProperties: { murmurUserId: 'u1', murmurCaptureId: 'c1', murmurParentId: 'drv-math' },
    })
    expect(doc.id).toBe('doc-1')
    const r = requests[0]
    expect(r.method).toBe('POST')
    expect(r.url.origin + r.url.pathname).toBe('https://www.googleapis.com/upload/drive/v3/files')
    expect(r.url.searchParams.get('uploadType')).toBe('multipart')
    expect(r.url.searchParams.get('supportsAllDrives')).toBe('true')
    const contentType = r.headers.get('content-type')!
    expect(contentType).toMatch(/^multipart\/related; boundary=/)
    const [meta, media] = parts(contentType, r.body)
    expect(meta.headers).toMatch(/application\/json/)
    expect(JSON.parse(meta.body)).toEqual({
      name: '2026-09-18 — Rates of reaction', mimeType: 'application/vnd.google-apps.document',
      parents: ['drv-math'], appProperties: { murmurUserId: 'u1', murmurCaptureId: 'c1', murmurParentId: 'drv-math' },
    })
    expect(media.headers).toMatch(/text\/html/)
    expect(media.body).toBe('<h1>Rates</h1>')
  })

  it('createDoc() picks a boundary that does not occur in the HTML', async () => {
    const { impl, requests } = stubFetch([json(apiFile())])
    const html = '<p>--murmur-boundary looks like a boundary</p>'
    await new GoogleDriveClient(impl).createDoc(TOKEN, { name: 'n', parentId: 'p', html, appProperties: {} })
    const contentType = requests[0].headers.get('content-type')!
    const boundary = /boundary=([^;]+)/.exec(contentType)![1]
    expect(html).not.toContain(boundary)
    expect(parts(contentType, requests[0].body)[1].body).toBe(html)
  })

  it('updateDoc() patches the same file id with a name and new media', async () => {
    const { impl, requests } = stubFetch([json(apiFile({ id: 'doc-1', name: 'renamed' }))])
    const doc = await new GoogleDriveClient(impl).updateDoc(TOKEN, 'doc-1', { name: 'renamed', html: '<p>v2</p>' })
    expect(doc.id).toBe('doc-1')
    const r = requests[0]
    expect(r.method).toBe('PATCH')
    expect(r.url.origin + r.url.pathname).toBe('https://www.googleapis.com/upload/drive/v3/files/doc-1')
    expect(r.url.searchParams.get('uploadType')).toBe('multipart')
    const [meta, media] = parts(r.headers.get('content-type')!, r.body)
    // No parents and no mimeType: an update must not move the Doc or change its type.
    expect(JSON.parse(meta.body)).toEqual({ name: 'renamed' })
    expect(media.headers).toMatch(/text\/html/)
    expect(media.body).toBe('<p>v2</p>')
  })
})

describe('GoogleDriveClient errors', () => {
  const cases: Array<[string, () => Response, string]> = [
    ['404', () => driveError(404, 'notFound'), 'not_found'],
    ['401', () => driveError(401, 'authError'), 'unauthorized'],
    ['429', () => driveError(429, 'rateLimitExceeded'), 'rate_limited'],
    ['403 userRateLimitExceeded', () => driveError(403, 'userRateLimitExceeded'), 'rate_limited'],
    ['403 rateLimitExceeded', () => driveError(403, 'rateLimitExceeded'), 'rate_limited'],
    ['403 storageQuotaExceeded', () => driveError(403, 'storageQuotaExceeded'), 'storage_full'],
    ['403 insufficientFilePermissions', () => driveError(403, 'insufficientFilePermissions'), 'no_access'],
    ['403 forbidden', () => driveError(403, 'forbidden'), 'no_access'],
    ['500', () => driveError(500, 'backendError'), 'unavailable'],
    ['503 with a non-JSON body', () => new Response('<html>oops</html>', { status: 503 }), 'unavailable'],
    ['400', () => driveError(400, 'invalid'), 'bad_request'],
  ]

  it.each(cases)('maps %s', async (_label, response, kind) => {
    const { impl } = stubFetch([response])
    const error = await new GoogleDriveClient(impl).getFile(TOKEN, 'x').catch((e) => e)
    expect(error).toBeInstanceOf(DriveError)
    expect(error.kind).toBe(kind)
  })

  it('maps a network throw to unavailable with status 0', async () => {
    const { impl } = stubFetch([new TypeError('fetch failed')])
    const error = await new GoogleDriveClient(impl).about(TOKEN).catch((e) => e)
    expect(error).toBeInstanceOf(DriveError)
    expect(error.kind).toBe('unavailable')
    expect(error.status).toBe(0)
  })

  it('keeps the status and the reason', async () => {
    const { impl } = stubFetch([driveError(403, 'storageQuotaExceeded')])
    const error = await new GoogleDriveClient(impl).createDoc(TOKEN, { name: 'n', parentId: 'p', html: '', appProperties: {} }).catch((e) => e)
    expect(error.status).toBe(403)
    expect(error.reason).toBe('storageQuotaExceeded')
  })

  it('never puts the access token in the message, even when Google echoes it', async () => {
    const { impl } = stubFetch([driveError(400, 'invalid', `bad header Bearer ${TOKEN} and ${TOKEN}`)])
    const error = await new GoogleDriveClient(impl).getFile(TOKEN, 'x').catch((e) => e)
    expect(error.message).not.toContain(TOKEN)
    expect(error.message).not.toContain('test-access-token')
  })
})

describe('docUrl and folderUrl', () => {
  it('build the spec\'s URLs', () => {
    expect(docUrl('doc-1')).toBe('https://docs.google.com/document/d/doc-1/edit')
    expect(folderUrl('drv-1')).toBe('https://drive.google.com/drive/folders/drv-1')
  })
})

describe('FakeDriveClient (the behaviour W2 relies on)', () => {
  const A = 'ya29.fake-token-a'
  const B = 'ya29.fake-token-b'

  it('is a DriveClient', () => {
    const client: DriveClient = new FakeDriveClient()
    expect(client).toBeDefined()
  })

  it('creates Docs in a seeded folder and records every call with its token', async () => {
    const drive = new FakeDriveClient()
    drive.seedFolder('drv-math', 'Math')
    const doc = await drive.createDoc(A, { name: 'n', parentId: 'drv-math', html: '<p>x</p>', appProperties: { murmurCaptureId: 'c1' } })
    expect(doc.parents).toEqual(['drv-math'])
    expect(doc.mimeType).toBe('application/vnd.google-apps.document')
    expect(drive.files.get(doc.id)?.html).toBe('<p>x</p>')
    expect(drive.calls).toEqual([{ method: 'createDoc', accessToken: A, args: expect.objectContaining({ parentId: 'drv-math' }) }])
  })

  it('getFile answers not_found for an unknown id, and returns trashed files as trashed', async () => {
    const drive = new FakeDriveClient()
    drive.seedFolder('gone', 'Gone', { trashed: true })
    await expect(drive.getFile(A, 'nope')).rejects.toMatchObject({ kind: 'not_found', status: 404 })
    expect((await drive.getFile(A, 'gone')).trashed).toBe(true)
  })

  it('treats root as My Drive, which always exists', async () => {
    const drive = new FakeDriveClient()
    const folder = await drive.createFolder(A, { name: 'Murmur', parentId: 'root', appProperties: {} })
    expect(folder.parents).toEqual(['root'])
    expect((await drive.getFile(A, 'root')).canAddChildren).toBe(true)
  })

  it('refuses to create under a folder that is missing or not writable', async () => {
    const drive = new FakeDriveClient()
    drive.seedFolder('ro', 'Read only', { canAddChildren: false })
    await expect(drive.createDoc(A, { name: 'n', parentId: 'missing', html: '', appProperties: {} }))
      .rejects.toMatchObject({ kind: 'not_found' })
    await expect(drive.createDoc(A, { name: 'n', parentId: 'ro', html: '', appProperties: {} }))
      .rejects.toMatchObject({ kind: 'no_access' })
  })

  it('hides a folder seeded for another token', async () => {
    const drive = new FakeDriveClient()
    drive.seedFolder('drv-b', 'B only', { ownerToken: B })
    await expect(drive.getFile(A, 'drv-b')).rejects.toMatchObject({ kind: 'not_found' })
    expect((await drive.getFile(B, 'drv-b')).name).toBe('B only')
  })

  it('updateDoc keeps the id and replaces the content and name', async () => {
    const drive = new FakeDriveClient()
    drive.seedFolder('p', 'P')
    const doc = await drive.createDoc(A, { name: 'v1', parentId: 'p', html: 'one', appProperties: {} })
    const updated = await drive.updateDoc(A, doc.id, { name: 'v2', html: 'two' })
    expect(updated.id).toBe(doc.id)
    expect(drive.files.get(doc.id)).toMatchObject({ name: 'v2', html: 'two', parents: ['p'] })
    await expect(drive.updateDoc(A, 'nope', { name: 'x', html: 'y' })).rejects.toMatchObject({ kind: 'not_found' })
  })

  it('findByAppProperties matches every property, skips trash, filters by mimetype, oldest first', async () => {
    const drive = new FakeDriveClient()
    drive.seedFolder('p', 'P')
    const first = await drive.createDoc(A, { name: 'a', parentId: 'p', html: '', appProperties: { u: '1', c: 'x' } })
    const second = await drive.createDoc(A, { name: 'b', parentId: 'p', html: '', appProperties: { u: '1', c: 'x' } })
    await drive.createDoc(A, { name: 'c', parentId: 'p', html: '', appProperties: { u: '1', c: 'y' } })
    const folder = await drive.createFolder(A, { name: 'f', parentId: 'p', appProperties: { u: '1', c: 'x' } })
    expect((await drive.findByAppProperties(A, { u: '1', c: 'x' })).map((f) => f.id))
      .toEqual([first.id, second.id, folder.id])
    expect((await drive.findByAppProperties(A, { u: '1', c: 'x' }, { mimeType: 'application/vnd.google-apps.folder' })).map((f) => f.id))
      .toEqual([folder.id])
    drive.trash(first.id)
    expect((await drive.findByAppProperties(A, { u: '1', c: 'x' })).map((f) => f.id)).toEqual([second.id, folder.id])
  })

  it('searchLag hides the file the last create made (the Q6 window)', async () => {
    const drive = new FakeDriveClient()
    drive.seedFolder('p', 'P')
    drive.searchLag = true
    const doc = await drive.createDoc(A, { name: 'a', parentId: 'p', html: '', appProperties: { c: 'x' } })
    expect(await drive.findByAppProperties(A, { c: 'x' })).toEqual([])
    drive.searchLag = false
    expect((await drive.findByAppProperties(A, { c: 'x' })).map((f) => f.id)).toEqual([doc.id])
  })

  it('failNext fails the next N calls of one method, then recovers, and still records them', async () => {
    const drive = new FakeDriveClient()
    drive.seedFolder('p', 'P')
    drive.failNext('createDoc', new DriveError('rate_limited', 429, 'slow down'), 2)
    const a = { name: 'n', parentId: 'p', html: '', appProperties: {} }
    await expect(drive.createDoc(A, a)).rejects.toMatchObject({ kind: 'rate_limited' })
    await expect(drive.createDoc(A, a)).rejects.toMatchObject({ kind: 'rate_limited' })
    expect((await drive.createDoc(A, a)).id).toBeTruthy()
    // Other methods are unaffected.
    expect((await drive.getFile(A, 'p')).id).toBe('p')
    expect(drive.calls.filter((c) => c.method === 'createDoc')).toHaveLength(3)
    expect(drive.count('createDoc')).toBe(3)
  })

  it('about answers the configured account per token', async () => {
    const drive = new FakeDriveClient()
    drive.accounts.set(A, { email: 'a@example.com', permissionId: 'perm-a' })
    expect(await drive.about(A)).toEqual({ email: 'a@example.com', permissionId: 'perm-a' })
    await expect(drive.about('ya29.unknown')).rejects.toMatchObject({ kind: 'unauthorized' })
  })

  it('renameFile renames in place', async () => {
    const drive = new FakeDriveClient()
    drive.seedFolder('f', 'History')
    expect((await drive.renameFile(A, 'f', 'Modern History')).name).toBe('Modern History')
    expect(drive.files.get('f')?.name).toBe('Modern History')
  })
})
