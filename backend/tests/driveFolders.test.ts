import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { fakeGoogleDeps, seedUser, seedConnection, seedDriveFolder, setTestGoogleEnv } from './helpers/google'
import { driveFolders, folderMappings, folders } from '@/db/schema'
import type { Database } from '@/db/client'
import type { GoogleDeps } from '@/google/connection'
import type { FakeDriveClient } from '@/google/fakeDrive'
import {
  listDriveFolders, resolveFolder, ensureChildFolder, setMapping, removeMapping, listMappings,
  driveFolderJson,
} from '@/google/folders'
import {
  handleListDriveFolders, handleCreateDriveFolder, handleListMappings, handleSetMapping, handleRemoveMapping,
} from '@/google/routes'
import { DriveError, FOLDER_MIME } from '@/google/drive'

let db: Database
let close: () => Promise<void>
let deps: GoogleDeps
let drive: FakeDriveClient

vi.mock('@/db/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/db/client')>()),
  getDb: () => db,
}))

beforeEach(async () => {
  ;({ db, close } = await createTestDb())
  ;({ deps, drive } = fakeGoogleDeps(db))
})
afterEach(async () => { await close() })

function req(path: string, method = 'GET', key?: string, body?: unknown): Request {
  return new Request(`https://example.test${path}`, {
    method,
    headers: { ...(key ? { authorization: `Bearer ${key}` } : {}), ...(body === undefined ? {} : { 'content-type': 'application/json' }) },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  })
}
const params = (folderId: string) => ({ params: Promise.resolve({ folderId }) })
const uuid = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`

async function twoUsers() {
  const a = await seedUser(db, 'A')
  const b = await seedUser(db, 'B')
  const aConn = await seedConnection(db, a.userId, { refreshToken: '1//a' })
  const bConn = await seedConnection(db, b.userId, { refreshToken: '1//b' })
  return { a, b, aConn, bConn }
}

describe('resolveFolder (spec tests 19 and 27, the folder part)', () => {
  it('resolves one of the user\'s folders and refreshes its stored name', async () => {
    const { a, aConn } = await twoUsers()
    const row = await seedDriveFolder(db, aConn, 'drv-math', 'Math (old)')
    drive.seedFolder('drv-math', 'Math')
    const result = await resolveFolder(deps, a.userId, row.id)
    expect(result).toMatchObject({ ok: true, driveFolderId: 'drv-math', name: 'Math' })
    const [after] = await db.select().from(driveFolders).where(eq(driveFolders.id, row.id))
    expect(after.name).toBe('Math')
  })

  it('resolves root to My Drive', async () => {
    const { a } = await twoUsers()
    expect(await resolveFolder(deps, a.userId, 'root')).toEqual({ ok: true, row: null, driveFolderId: 'root', name: 'My Drive' })
  })

  it('is not_found for another user\'s ref, an unknown one, or a malformed one', async () => {
    const { a, bConn } = await twoUsers()
    const bRow = await seedDriveFolder(db, bConn, 'drv-b', 'B', { drive })
    for (const ref of [bRow.id, uuid(9), 'banana']) {
      expect(await resolveFolder(deps, a.userId, ref)).toEqual({ ok: false, code: 'not_found' })
    }
    expect(drive.count('getFile')).toBe(0)
  })

  it('is destination_missing for a folder deleted or trashed in Drive', async () => {
    const { a, aConn } = await twoUsers()
    const gone = await seedDriveFolder(db, aConn, 'drv-gone', 'Gone')
    const binned = await seedDriveFolder(db, aConn, 'drv-bin', 'Binned')
    drive.seedFolder('drv-bin', 'Binned', { trashed: true })
    expect(await resolveFolder(deps, a.userId, gone.id)).toEqual({ ok: false, code: 'destination_missing' })
    expect(await resolveFolder(deps, a.userId, binned.id)).toEqual({ ok: false, code: 'destination_missing' })
  })

  it('is destination_no_access for a folder without canAddChildren, or a 403', async () => {
    const { a, aConn } = await twoUsers()
    const ro = await seedDriveFolder(db, aConn, 'drv-ro', 'Read only')
    drive.seedFolder('drv-ro', 'Read only', { canAddChildren: false })
    expect(await resolveFolder(deps, a.userId, ro.id)).toEqual({ ok: false, code: 'destination_no_access' })
    const forbidden = await seedDriveFolder(db, aConn, 'drv-403', 'Forbidden', { drive })
    drive.failNext('getFile', new DriveError('no_access', 403, 'nope', 'insufficientFilePermissions'))
    expect(await resolveFolder(deps, a.userId, forbidden.id)).toEqual({ ok: false, code: 'destination_no_access' })
  })

  it('throws a transient Drive error rather than calling the folder missing', async () => {
    const { a, aConn } = await twoUsers()
    const row = await seedDriveFolder(db, aConn, 'drv-x', 'X', { drive })
    drive.failNext('getFile', new DriveError('unavailable', 503, 'down'))
    await expect(resolveFolder(deps, a.userId, row.id)).rejects.toMatchObject({ kind: 'unavailable' })
  })

  it('makes every Drive call with the user\'s own token', async () => {
    const { a, b, aConn, bConn } = await twoUsers()
    const aRow = await seedDriveFolder(db, aConn, 'drv-a', 'A', { drive })
    const bRow = await seedDriveFolder(db, bConn, 'drv-b2', 'B', { drive })
    await resolveFolder(deps, a.userId, aRow.id)
    await resolveFolder(deps, b.userId, bRow.id)
    expect(drive.calls.map((c) => c.accessToken)).toEqual(['ya29.fake-for-1//a-1', 'ya29.fake-for-1//b-2'])
  })
})

describe('ensureChildFolder', () => {
  it('mirror: creates once with appProperties, then finds it in drive_folders (spec test 9)', async () => {
    const { a, aConn } = await twoUsers()
    drive.seedFolder('drv-root', 'Root')
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    const first = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-root', name: 'Math', murmurFolderId: math.id })
    expect(first).toMatchObject({ userId: a.userId, connectionId: aConn.id, origin: 'created', murmurFolderId: math.id, parentDriveFolderId: 'drv-root', name: 'Math' })
    const created = drive.files.get(first.driveFolderId)!
    expect(created).toMatchObject({ mimeType: FOLDER_MIME, parents: ['drv-root'], appProperties: { murmurUserId: a.userId, murmurFolderId: math.id, murmurParentId: 'drv-root' } })

    const again = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-root', name: 'Math', murmurFolderId: math.id })
    expect(again.id).toBe(first.id)
    expect(drive.count('createFolder')).toBe(1)
  })

  it('mirror: a renamed Murmur folder renames the Drive folder, keeping its id (spec test 9)', async () => {
    const { a } = await twoUsers()
    drive.seedFolder('drv-root', 'Root')
    const [history] = await db.insert(folders).values({ name: 'History' }).returning()
    const first = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-root', name: 'History', murmurFolderId: history.id })
    const renamed = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-root', name: 'Modern History', murmurFolderId: history.id })
    expect(renamed.driveFolderId).toBe(first.driveFolderId)
    expect(renamed.name).toBe('Modern History')
    expect(drive.files.get(first.driveFolderId)!.name).toBe('Modern History')
    expect(drive.count('createFolder')).toBe(1)
  })

  it('a different parent is a different folder', async () => {
    const { a } = await twoUsers()
    drive.seedFolder('drv-root', 'Root')
    drive.seedFolder('drv-other', 'Other')
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    const one = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-root', name: 'Math', murmurFolderId: math.id })
    const two = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-other', name: 'Math', murmurFolderId: math.id })
    expect(one.id).not.toBe(two.id)
  })

  it('a lost database write after the create is recovered through appProperties (spec test 11)', async () => {
    const { a } = await twoUsers()
    drive.seedFolder('drv-root', 'Root')
    const requestId = uuid(1)
    // An earlier attempt created the folder in Drive, then died before writing drive_folders.
    const orphan = await drive.createFolder('ya29.earlier', {
      name: 'Revision', parentId: 'drv-root',
      appProperties: { murmurUserId: a.userId, murmurRequestId: requestId, murmurParentId: 'drv-root' },
    })
    const row = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-root', name: 'Revision', requestId })
    expect(row.driveFolderId).toBe(orphan.id)
    expect(row.requestId).toBe(requestId)
    expect(drive.count('createFolder')).toBe(1)   // the earlier one only
  })

  it('mirror: a folder deleted in Drive is made again', async () => {
    const { a } = await twoUsers()
    drive.seedFolder('drv-root', 'Root')
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    const first = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-root', name: 'Math', murmurFolderId: math.id })
    drive.trash(first.driveFolderId)
    const second = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-root', name: 'Math', murmurFolderId: math.id })
    expect(second.driveFolderId).not.toBe(first.driveFolderId)
    expect(await db.select().from(driveFolders)).toHaveLength(1)
  })

  it('never adopts another user\'s folder', async () => {
    const { a, b } = await twoUsers()
    drive.seedFolder('drv-root', 'Root')
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    const bRow = await ensureChildFolder(deps, b.userId, { parentDriveFolderId: 'drv-root', name: 'Math', murmurFolderId: math.id })
    const aRow = await ensureChildFolder(deps, a.userId, { parentDriveFolderId: 'drv-root', name: 'Math', murmurFolderId: math.id })
    expect(aRow.driveFolderId).not.toBe(bRow.driveFolderId)
    expect(aRow.userId).toBe(a.userId)
  })
})

describe('mappings', () => {
  it('set, list, replace and remove, scoped to the user (spec test 3)', async () => {
    const { a, b, aConn, bConn } = await twoUsers()
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    const aMath = await seedDriveFolder(db, aConn, 'drv-math', 'Maths (Drive)')
    const aOther = await seedDriveFolder(db, aConn, 'drv-other', 'Other')
    const bFolder = await seedDriveFolder(db, bConn, 'drv-b', 'B')

    expect(await setMapping(db, a.userId, math.id, aMath.id)).toMatchObject({ ok: true, folderId: math.id, driveFolder: { id: aMath.id } })
    expect(await setMapping(db, b.userId, math.id, bFolder.id)).toMatchObject({ ok: true })
    expect(await setMapping(db, a.userId, math.id, bFolder.id)).toEqual({ ok: false, code: 'not_found' })
    expect(await setMapping(db, a.userId, uuid(5), aMath.id)).toEqual({ ok: false, code: 'not_found' })

    let list = await listMappings(db, a.userId)
    expect(list).toEqual([{ folderId: math.id, folderName: 'Math', driveFolder: expect.objectContaining({ id: aMath.id }) }])
    await setMapping(db, a.userId, math.id, aOther.id)
    list = await listMappings(db, a.userId)
    expect(list).toHaveLength(1)
    expect(list[0].driveFolder.id).toBe(aOther.id)

    expect(await removeMapping(db, a.userId, math.id)).toBe(true)
    expect(await removeMapping(db, a.userId, math.id)).toBe(false)
    // B's pairing of the same Murmur folder is untouched.
    expect(await listMappings(db, b.userId)).toHaveLength(1)
  })

  it('is not_connected with no connection', async () => {
    const a = await seedUser(db, 'A')
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    expect(await setMapping(db, a.userId, math.id, uuid(1))).toEqual({ ok: false, code: 'not_connected' })
  })
})

describe('GET /api/drive/folders and /api/drive/mappings (spec test 3)', () => {
  it('show none of another user\'s rows', async () => {
    const { a, aConn, bConn, b } = await twoUsers()
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    const aRow = await seedDriveFolder(db, aConn, 'drv-a', 'A folder')
    const bRow = await seedDriveFolder(db, bConn, 'drv-b', 'B folder')
    await setMapping(db, a.userId, math.id, aRow.id)
    await setMapping(db, b.userId, math.id, bRow.id)

    const folderBody = await (await handleListDriveFolders(req('/api/drive/folders', 'GET', a.key), deps)).json()
    expect(folderBody).toEqual({ items: [driveFolderJson(aRow)] })
    const mappingBody = await (await handleListMappings(req('/api/drive/mappings', 'GET', a.key), deps)).json()
    expect(mappingBody).toEqual({ items: [{ folderId: math.id, folderName: 'Math', driveFolder: driveFolderJson(aRow) }] })
    expect(JSON.stringify([folderBody, mappingBody])).not.toContain('drv-b')
    expect((await listDriveFolders(db, b.userId)).map((r) => r.id)).toEqual([bRow.id])
  })
})

describe('PUT and DELETE /api/drive/mappings/:folderId', () => {
  it('pairs, then unpairs', async () => {
    const { a, aConn } = await twoUsers()
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    const aRow = await seedDriveFolder(db, aConn, 'drv-a', 'A folder')
    const put = await handleSetMapping(req(`/api/drive/mappings/${math.id}`, 'PUT', a.key, { driveFolderRef: aRow.id }), deps, params(math.id))
    expect(put.status).toBe(200)
    expect(await put.json()).toEqual({ folderId: math.id, driveFolder: driveFolderJson(aRow) })
    const del = await handleRemoveMapping(req(`/api/drive/mappings/${math.id}`, 'DELETE', a.key), deps, params(math.id))
    expect(await del.json()).toEqual({ folderId: math.id, removed: true })
    const again = await handleRemoveMapping(req(`/api/drive/mappings/${math.id}`, 'DELETE', a.key), deps, params(math.id))
    expect(await again.json()).toEqual({ folderId: math.id, removed: false })
  })

  it('PUT with B\'s drive_folders.id answers 404 for A (spec test 3)', async () => {
    const { a, bConn } = await twoUsers()
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    const bRow = await seedDriveFolder(db, bConn, 'drv-b', 'B folder')
    const res = await handleSetMapping(req(`/api/drive/mappings/${math.id}`, 'PUT', a.key, { driveFolderRef: bRow.id }), deps, params(math.id))
    expect(res.status).toBe(404)
    expect(await res.json()).toEqual({ error: 'not_found' })
    expect(await db.select().from(folderMappings)).toHaveLength(0)
  })

  it('validates', async () => {
    const { a } = await twoUsers()
    expect((await handleSetMapping(req('/api/drive/mappings/banana', 'PUT', a.key, { driveFolderRef: uuid(1) }), deps, params('banana'))).status).toBe(404)
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    expect((await handleSetMapping(req(`/api/drive/mappings/${math.id}`, 'PUT', a.key, {}), deps, params(math.id))).status).toBe(400)
    expect((await handleRemoveMapping(req('/api/drive/mappings/banana', 'DELETE', a.key), deps, params('banana'))).status).toBe(404)
  })
})

describe('POST /api/drive/folders', () => {
  it('creates in My Drive with parent "root", and a repeated requestId returns the same folder (spec test 11)', async () => {
    const { a } = await twoUsers()
    const body = { name: 'Murmur', parent: 'root', requestId: uuid(7) }
    const first = await handleCreateDriveFolder(req('/api/drive/folders', 'POST', a.key, body), deps)
    expect(first.status).toBe(201)
    const { folder } = await first.json()
    expect(folder).toMatchObject({ name: 'Murmur', origin: 'created' })
    expect(drive.files.get(folder.driveFolderId)!.parents).toEqual(['root'])

    const second = await handleCreateDriveFolder(req('/api/drive/folders', 'POST', a.key, body), deps)
    expect(second.status).toBe(200)
    expect((await second.json()).folder).toEqual(folder)
    expect(drive.count('createFolder')).toBe(1)
  })

  it('creates under one of the user\'s folders and, with mapFolderId, saves the pairing', async () => {
    const { a, aConn } = await twoUsers()
    const parent = await seedDriveFolder(db, aConn, 'drv-notes', 'Murmur Notes', { drive })
    const [math] = await db.insert(folders).values({ name: 'Math' }).returning()
    const res = await handleCreateDriveFolder(req('/api/drive/folders', 'POST', a.key, {
      name: 'Math', parent: parent.id, requestId: uuid(8), mapFolderId: math.id,
    }), deps)
    expect(res.status).toBe(201)
    const { folder } = await res.json()
    expect(drive.files.get(folder.driveFolderId)!.parents).toEqual(['drv-notes'])
    const [mapping] = await db.select().from(folderMappings)
    expect(mapping).toMatchObject({ userId: a.userId, folderId: math.id, driveFolderRef: folder.id })
  })

  it('is 404 for B\'s parent, and creates nothing', async () => {
    const { a, bConn } = await twoUsers()
    const bRow = await seedDriveFolder(db, bConn, 'drv-b', 'B', { drive })
    const res = await handleCreateDriveFolder(req('/api/drive/folders', 'POST', a.key, { name: 'X', parent: bRow.id, requestId: uuid(9) }), deps)
    expect(res.status).toBe(404)
    expect(drive.count('createFolder')).toBe(0)
  })

  it('is 409 with the code when the parent is gone', async () => {
    const { a, aConn } = await twoUsers()
    const gone = await seedDriveFolder(db, aConn, 'drv-gone', 'Gone')
    const res = await handleCreateDriveFolder(req('/api/drive/folders', 'POST', a.key, { name: 'X', parent: gone.id, requestId: uuid(9) }), deps)
    expect(res.status).toBe(409)
    expect((await res.json()).error).toBe('destination_missing')
  })

  it('is 409 not_connected with no connection', async () => {
    const a = await seedUser(db, 'A')
    const res = await handleCreateDriveFolder(req('/api/drive/folders', 'POST', a.key, { name: 'X', parent: 'root', requestId: uuid(9) }), deps)
    expect(res.status).toBe(409)
    expect(await res.json()).toEqual({ error: 'not_connected' })
  })

  it.each([
    [{ parent: 'root', requestId: uuid(1) }],
    [{ name: '', parent: 'root', requestId: uuid(1) }],
    [{ name: 'x'.repeat(201), parent: 'root', requestId: uuid(1) }],
    [{ name: 'X', requestId: uuid(1) }],
    [{ name: 'X', parent: 'root' }],
    [{ name: 'X', parent: 'root', requestId: 'not-a-uuid' }],
    [{ name: 'X', parent: 'root', requestId: uuid(1), mapFolderId: 'nope' }],
  ])('is 400 for %j', async (body) => {
    const { a } = await twoUsers()
    expect((await handleCreateDriveFolder(req('/api/drive/folders', 'POST', a.key, body), deps)).status).toBe(400)
    expect(drive.count('createFolder')).toBe(0)
  })

  it('is 404 for a mapFolderId that names no folder', async () => {
    const { a } = await twoUsers()
    const res = await handleCreateDriveFolder(req('/api/drive/folders', 'POST', a.key, { name: 'X', parent: 'root', requestId: uuid(1), mapFolderId: uuid(2) }), deps)
    expect(res.status).toBe(404)
    expect(drive.count('createFolder')).toBe(0)
  })
})

describe('the drive routes on an unconfigured deployment (spec test 23)', () => {
  it('answer 503 naming the variable', async () => {
    const restore = setTestGoogleEnv()
    delete process.env.GOOGLE_CLIENT_ID
    try {
      const a = await seedUser(db, 'A')
      const foldersRoute = await import('@/app/api/drive/folders/route')
      const mappingsRoute = await import('@/app/api/drive/mappings/route')
      const mappingRoute = await import('@/app/api/drive/mappings/[folderId]/route')
      const responses = [
        await foldersRoute.GET(req('/api/drive/folders', 'GET', a.key)),
        await foldersRoute.POST(req('/api/drive/folders', 'POST', a.key, { name: 'X', parent: 'root', requestId: uuid(1) })),
        await mappingsRoute.GET(req('/api/drive/mappings', 'GET', a.key)),
        await mappingRoute.PUT(req(`/api/drive/mappings/${uuid(1)}`, 'PUT', a.key, { driveFolderRef: uuid(2) }), params(uuid(1))),
        await mappingRoute.DELETE(req(`/api/drive/mappings/${uuid(1)}`, 'DELETE', a.key), params(uuid(1))),
      ]
      for (const res of responses) {
        expect(res.status).toBe(503)
        expect(await res.json()).toEqual({ error: 'not_configured', detail: 'GOOGLE_CLIENT_ID' })
      }
    } finally {
      restore()
    }
  })
})
