import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices, captures, folders, notes, noteJobs, transcripts } from '@/db/schema'
import { generateDeviceKey, hashDeviceKey } from '@/auth/deviceKey'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>
let key: string

vi.mock('@/db/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/db/client')>()),
  getDb: () => db,
}))

const { GET: listCapturesRoute } = await import('@/app/api/captures/route')
const {
  GET: getCaptureRoute, PATCH: patchCaptureRoute, DELETE: deleteCaptureRoute,
} = await import('@/app/api/captures/[id]/route')
const {
  GET: listFoldersRoute, POST: createFolderRoute,
} = await import('@/app/api/folders/route')
const {
  PATCH: patchFolderRoute, DELETE: deleteFolderRoute,
} = await import('@/app/api/folders/[id]/route')

beforeEach(async () => {
  ;({ db, close } = await createTestDb())
  key = generateDeviceKey()
  await db.insert(devices).values({ name: 'phone', keyHash: hashDeviceKey(key) })
})
afterEach(async () => { await close() })

/**
 * `auth` is the `Authorization` header to send, or `false` for none. Spelled as the header rather
 * than as a boolean so a test can send a *wrong* key as easily as no key — the two are different
 * refusals (`unknown` against `missing`) and both have to hold.
 */
function request(path: string, method: string, auth: string | false = `Bearer ${key}`, body?: unknown): Request {
  return new Request(`https://example.test${path}`, {
    method,
    headers: {
      ...(auth ? { authorization: auth } : {}),
      ...(body === undefined ? {} : { 'content-type': 'application/json' }),
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  })
}

const params = (id: string) => ({ params: Promise.resolve({ id }) })

let nextClientId = 0
async function seedCapture(options: { title?: string; folderId?: string } = {}) {
  nextClientId += 1
  const [capture] = await db.insert(captures).values({
    clientId: `dddddddd-0000-4000-8000-${String(nextClientId).padStart(12, '0')}`,
    type: 'lecture',
    title: options.title ?? 'Organic Chemistry — Week 3',
    startedAt: new Date('2026-08-18T09:00:00Z'),
    durationSeconds: 5400,
    source: 'ios',
    folderId: options.folderId,
  }).returning()
  await db.insert(transcripts).values({
    captureId: capture.id, fullText: 'Stereochemistry.', engine: 'parakeet-tdt-v3',
  })
  await db.insert(noteJobs).values({ captureId: capture.id })
  return capture
}

describe('the routes see the test database', () => {
  it('resolves the mocked client the routes import', async () => {
    const { getDb } = await import('@/db/client')
    expect(getDb()).toBe(db)   // not a pg Pool, which would throw without DATABASE_URL
  })
})

describe('DELETE /api/captures/:id', () => {
  it('deletes the capture and everything under it', async () => {
    const capture = await seedCapture()

    const response = await deleteCaptureRoute(
      request(`/api/captures/${capture.id}`, 'DELETE'), params(capture.id),
    )

    expect(response.status).toBe(200)
    expect(await response.json()).toEqual({ deleted: true, id: capture.id })
    expect(await db.select().from(captures)).toHaveLength(0)
    expect(await db.select().from(noteJobs)).toHaveLength(0)
  })

  it('404s an id that names no capture, and one that could not', async () => {
    for (const id of ['00000000-0000-0000-0000-000000000000', 'banana']) {
      const response = await deleteCaptureRoute(
        request(`/api/captures/${id}`, 'DELETE'), params(id),
      )
      expect(response.status, id).toBe(404)
      expect(await response.json()).toEqual({ error: 'not_found' })
    }
  })

  it('deletes nothing without a device key', async () => {
    // The assertion that matters is not the 401 — it is the row still being there afterwards. An
    // endpoint that authenticated *after* doing the work would pass a status-code check and still
    // let a stranger empty somebody's library.
    const capture = await seedCapture()

    const response = await deleteCaptureRoute(
      request(`/api/captures/${capture.id}`, 'DELETE', false), params(capture.id),
    )

    expect(response.status).toBe(401)
    expect(await response.json()).toEqual({ error: 'unauthorized', reason: 'missing' })
    expect(await db.select().from(captures)).toHaveLength(1)
  })

  it('deletes nothing with a key that is wrong, malformed or revoked', async () => {
    const capture = await seedCapture()
    const stranger = generateDeviceKey()
    await db.insert(devices).values({
      name: 'lost phone', keyHash: hashDeviceKey('mk_revoked-key'), revokedAt: new Date(),
    })

    const refusals: [string, string][] = [
      [`Bearer ${stranger}`, 'unknown'],     // a well-formed key nobody registered
      ['Bearer not-a-murmur-key', 'malformed'],
      [key, 'malformed'],                    // the right key, without the scheme
      ['Bearer mk_revoked-key', 'revoked'],
    ]

    for (const [header, reason] of refusals) {
      const response = await deleteCaptureRoute(
        request(`/api/captures/${capture.id}`, 'DELETE', header), params(capture.id),
      )
      expect(response.status, reason).toBe(401)
      expect(await response.json()).toEqual({ error: 'unauthorized', reason })
    }

    expect(await db.select().from(captures)).toHaveLength(1)
  })
})

describe('PATCH /api/captures/:id', () => {
  it('renames a recording', async () => {
    const capture = await seedCapture()

    const response = await patchCaptureRoute(
      request(`/api/captures/${capture.id}`, 'PATCH', `Bearer ${key}`, { title: '  Week 4  ' }),
      params(capture.id),
    )

    expect(response.status).toBe(200)
    expect(await response.json())
      .toEqual({ id: capture.id, title: 'Week 4', folderId: null })
  })

  it('files, and unfiles on an explicit null', async () => {
    const [folder] = await db.insert(folders).values({ name: 'Chem' }).returning()
    const capture = await seedCapture()

    const filed = await patchCaptureRoute(
      request(`/api/captures/${capture.id}`, 'PATCH', `Bearer ${key}`, { folderId: folder.id }),
      params(capture.id),
    )
    expect(await filed.json()).toMatchObject({ folderId: folder.id })

    const unfiled = await patchCaptureRoute(
      request(`/api/captures/${capture.id}`, 'PATCH', `Bearer ${key}`, { folderId: null }),
      params(capture.id),
    )
    expect(await unfiled.json()).toMatchObject({ folderId: null })
  })

  it('leaves the folder alone when the body does not mention it', async () => {
    // Over the wire, where the trap is easiest to reintroduce: `body.folderId ?? existing` turns
    // a rename into an unfiling, and the response would report it as a success.
    const [folder] = await db.insert(folders).values({ name: 'Chem' }).returning()
    const capture = await seedCapture({ folderId: folder.id })

    const response = await patchCaptureRoute(
      request(`/api/captures/${capture.id}`, 'PATCH', `Bearer ${key}`, { title: 'Week 4' }),
      params(capture.id),
    )

    expect(await response.json()).toEqual({ id: capture.id, title: 'Week 4', folderId: folder.id })
    const [row] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(row.folderId).toBe(folder.id)
  })

  it('400s a blank title, a bad folderId, an empty body and unparseable JSON', async () => {
    const capture = await seedCapture({ title: 'Untouched' })

    const bodies: unknown[] = [{ title: '   ' }, { title: '' }, { folderId: 'banana' }, {}]
    for (const body of bodies) {
      const response = await patchCaptureRoute(
        request(`/api/captures/${capture.id}`, 'PATCH', `Bearer ${key}`, body), params(capture.id),
      )
      expect(response.status, JSON.stringify(body)).toBe(400)
      expect(await response.json()).toMatchObject({ error: 'invalid_payload' })
    }

    const broken = new Request(`https://example.test/api/captures/${capture.id}`, {
      method: 'PATCH', headers: { authorization: `Bearer ${key}` }, body: '{',
    })
    expect((await patchCaptureRoute(broken, params(capture.id))).status).toBe(400)

    const [row] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(row.title).toBe('Untouched')
  })

  it('400s a folder that does not exist, rather than storing a dangling reference', async () => {
    // Its own error rather than a 404, because "no such folder" and "no such capture" send a
    // client in completely different directions — the second is worth retrying, the first is not.
    const capture = await seedCapture()

    const response = await patchCaptureRoute(
      request(`/api/captures/${capture.id}`, 'PATCH', `Bearer ${key}`, {
        folderId: '00000000-0000-0000-0000-000000000000',
      }),
      params(capture.id),
    )

    expect(response.status).toBe(400)
    expect(await response.json()).toMatchObject({ error: 'unknown_folder' })
  })

  it('404s an unknown capture', async () => {
    const id = '00000000-0000-0000-0000-000000000000'
    const response = await patchCaptureRoute(
      request(`/api/captures/${id}`, 'PATCH', `Bearer ${key}`, { title: 'x' }), params(id),
    )
    expect(response.status).toBe(404)
  })

  it('changes nothing without a device key', async () => {
    const capture = await seedCapture({ title: 'Untouched' })

    const response = await patchCaptureRoute(
      request(`/api/captures/${capture.id}`, 'PATCH', false, { title: 'Renamed' }),
      params(capture.id),
    )

    expect(response.status).toBe(401)
    const [row] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(row.title).toBe('Untouched')
  })
})

describe('GET /api/captures?folderId=', () => {
  it('filters to one folder, to the unfiled ones, or to everything', async () => {
    const [folder] = await db.insert(folders).values({ name: 'Chem' }).returning()
    await seedCapture({ title: 'Filed', folderId: folder.id })
    await seedCapture({ title: 'Unfiled' })

    const titles = async (query: string) => {
      const response = await listCapturesRoute(request(`/api/captures${query}`, 'GET'))
      expect(response.status).toBe(200)
      const body = await response.json() as { items: { title: string }[] }
      return body.items.map((item) => item.title).sort()
    }

    expect(await titles('')).toEqual(['Filed', 'Unfiled'])
    expect(await titles(`?folderId=${folder.id}`)).toEqual(['Filed'])
    // `none` is the reserved word for "unfiled". A query string cannot carry the JSON `null` that
    // PATCH uses, and an absent parameter already means "everything".
    expect(await titles('?folderId=none')).toEqual(['Unfiled'])
  })

  it('400s a folderId that is neither a folder id nor `none`', async () => {
    // Including the empty string: a client that built its URL from a variable it had not filled
    // in is asking a question it does not have yet, and answering "everything" would quietly show
    // the wrong library.
    for (const query of ['?folderId=banana', '?folderId=']) {
      const response = await listCapturesRoute(request(`/api/captures${query}`, 'GET'))
      expect(response.status, query).toBe(400)
      expect(await response.json()).toMatchObject({ error: 'invalid_folder_id' })
    }
  })

  it('carries folderId on every item', async () => {
    const [folder] = await db.insert(folders).values({ name: 'Chem' }).returning()
    await seedCapture({ folderId: folder.id })

    const response = await listCapturesRoute(request('/api/captures', 'GET'))
    const body = await response.json() as { items: { folderId: string | null }[] }
    expect(body.items[0].folderId).toBe(folder.id)
  })

  it('carries the note summary on the list, and null for a capture with no note', async () => {
    // On the wire, because that is what the clients decode: a `CaptureSummary` is built from this
    // body, and the difference between `null` and a missing key is a difference its decoder has
    // to survive. Both captures are listed by one call, one with a note and one without.
    const withNote = await seedCapture({ title: 'Has a note' })
    await seedCapture({ title: 'Recorded four minutes ago' })
    await db.insert(notes).values({
      captureId: withNote.id, model: 'test', promptVersion: '1',
      sections: { summary: 'Chirality, and why a mirror image is a different molecule.' },
    })

    const response = await listCapturesRoute(request('/api/captures', 'GET'))
    const body = await response.json() as {
      items: { title: string; noteSummary: string | null }[]
    }
    const byTitle = new Map(body.items.map((item) => [item.title, item]))

    expect(byTitle.get('Has a note')!.noteSummary)
      .toBe('Chirality, and why a mirror image is a different molecule.')

    // `null` and present, not `''` — and asserted on the parsed body of the real response rather
    // than on a value handed back from `listCaptures`, so a serialiser that dropped the key or
    // coerced it could not pass this.
    const blank = byTitle.get('Recorded four minutes ago')!
    expect(blank.noteSummary).toBeNull()
    expect('noteSummary' in blank).toBe(true)
  })

  it('carries folderId on the detail too', async () => {
    const [folder] = await db.insert(folders).values({ name: 'Chem' }).returning()
    const capture = await seedCapture({ folderId: folder.id })

    const response = await getCaptureRoute(
      request(`/api/captures/${capture.id}`, 'GET'), params(capture.id),
    )
    expect(await response.json()).toMatchObject({ folderId: folder.id })
  })
})

describe('/api/folders', () => {
  it('creates, lists, renames and deletes', async () => {
    const created = await createFolderRoute(
      request('/api/folders', 'POST', `Bearer ${key}`, { name: '  Chem  ' }),
    )
    expect(created.status).toBe(201)
    const folder = await created.json() as { id: string; name: string; captureCount: number }
    expect(folder.name).toBe('Chem')
    expect(folder.captureCount).toBe(0)

    const listed = await listFoldersRoute(request('/api/folders', 'GET'))
    expect(listed.status).toBe(200)
    expect(await listed.json())
      .toMatchObject({ items: [{ id: folder.id, name: 'Chem', captureCount: 0 }] })

    const renamed = await patchFolderRoute(
      request(`/api/folders/${folder.id}`, 'PATCH', `Bearer ${key}`, { name: 'Organic Chemistry' }),
      params(folder.id),
    )
    expect(renamed.status).toBe(200)
    expect(await renamed.json()).toMatchObject({ id: folder.id, name: 'Organic Chemistry' })

    const deleted = await deleteFolderRoute(
      request(`/api/folders/${folder.id}`, 'DELETE'), params(folder.id),
    )
    expect(deleted.status).toBe(200)
    expect(await deleted.json()).toEqual({ deleted: true, id: folder.id, unfiled: 0 })
  })

  it('creates without a tint, and says so with an explicit null', async () => {
    // Null rather than a missing key, because the phone cannot tell "not chosen" from "not
    // returned" and one of those means "derive the colour" while the other means the response is
    // broken. Every folder that exists today is in this state.
    const created = await createFolderRoute(
      request('/api/folders', 'POST', `Bearer ${key}`, { name: 'Chem' }),
    )
    expect(created.status).toBe(201)
    const body = await created.json() as Record<string, unknown>
    expect('tint' in body).toBe(true)
    expect(body.tint).toBeNull()

    const listed = await listFoldersRoute(request('/api/folders', 'GET'))
    expect(await listed.json()).toMatchObject({ items: [{ name: 'Chem', tint: null }] })
  })

  it('creates with a chosen tint and returns it on the list', async () => {
    const created = await createFolderRoute(
      request('/api/folders', 'POST', `Bearer ${key}`, { name: 'Physics', tint: 'clay' }),
    )
    expect(created.status).toBe(201)
    expect(await created.json()).toMatchObject({ name: 'Physics', tint: 'clay' })

    const listed = await listFoldersRoute(request('/api/folders', 'GET'))
    expect(await listed.json()).toMatchObject({ items: [{ name: 'Physics', tint: 'clay' }] })
  })

  it('**a rename does not disturb the colour the user picked**', async () => {
    // The absent/null trap, end to end through the endpoint. The phone sends `{ name }` for a
    // rename; if the server read the missing `tint` as null, every typo fix would throw away a
    // colour and the library would quietly change under the user.
    const [folder] = await db.insert(folders).values({ name: 'Chem', tint: 'clay' }).returning()

    const renamed = await patchFolderRoute(
      request(`/api/folders/${folder.id}`, 'PATCH', `Bearer ${key}`, { name: 'Organic Chemistry' }),
      params(folder.id),
    )

    expect(renamed.status).toBe(200)
    expect(await renamed.json()).toMatchObject({ name: 'Organic Chemistry', tint: 'clay' })
    const [stored] = await db.select().from(folders).where(eq(folders.id, folder.id))
    expect(stored.tint).toBe('clay')
  })

  it('**`tint: null` returns the folder to the derived colour**', async () => {
    const [folder] = await db.insert(folders).values({ name: 'Chem', tint: 'clay' }).returning()

    const cleared = await patchFolderRoute(
      request(`/api/folders/${folder.id}`, 'PATCH', `Bearer ${key}`, { tint: null }),
      params(folder.id),
    )

    expect(cleared.status).toBe(200)
    expect(await cleared.json()).toMatchObject({ name: 'Chem', tint: null })
    const [stored] = await db.select().from(folders).where(eq(folders.id, folder.id))
    expect(stored.tint).toBeNull()
  })

  it('recolours, and renames and recolours together', async () => {
    const [folder] = await db.insert(folders).values({ name: 'Chem' }).returning()

    expect(await (await patchFolderRoute(
      request(`/api/folders/${folder.id}`, 'PATCH', `Bearer ${key}`, { tint: 'moss' }),
      params(folder.id),
    )).json()).toMatchObject({ name: 'Chem', tint: 'moss' })

    expect(await (await patchFolderRoute(
      request(`/api/folders/${folder.id}`, 'PATCH', `Bearer ${key}`, { name: 'Maths', tint: 'rose' }),
      params(folder.id),
    )).json()).toMatchObject({ name: 'Maths', tint: 'rose' })
  })

  it('400s an unknown tint and `none`, and stores neither', async () => {
    // `none` is the unfiled slice, not a colour a folder may wear, and a 400 naming the six that
    // would have worked is something the phone can show a person. A 500 out of the driver is not.
    const [folder] = await db.insert(folders).values({ name: 'Chem', tint: 'sage' }).returning()

    for (const tint of ['none', 'banana', 'Sage', 7]) {
      const created = await createFolderRoute(
        request('/api/folders', 'POST', `Bearer ${key}`, { name: 'Physics', tint }),
      )
      expect(created.status, JSON.stringify(tint)).toBe(400)
      expect(await created.json()).toMatchObject({ error: 'invalid_payload' })

      const patched = await patchFolderRoute(
        request(`/api/folders/${folder.id}`, 'PATCH', `Bearer ${key}`, { tint }), params(folder.id),
      )
      expect(patched.status, JSON.stringify(tint)).toBe(400)
      expect((await patched.json() as { detail: string }).detail).toContain('tint must be one of')
    }

    // Nothing was created, and the folder that was already there kept its colour.
    const rows = await db.select().from(folders)
    expect(rows).toHaveLength(1)
    expect(rows[0].tint).toBe('sage')
  })

  it('400s a patch that asks for nothing at all', async () => {
    const [folder] = await db.insert(folders).values({ name: 'Chem' }).returning()
    const response = await patchFolderRoute(
      request(`/api/folders/${folder.id}`, 'PATCH', `Bearer ${key}`, {}), params(folder.id),
    )
    expect(response.status).toBe(400)
  })

  it('400s a blank folder name on create and on rename', async () => {
    const created = await createFolderRoute(
      request('/api/folders', 'POST', `Bearer ${key}`, { name: '   ' }),
    )
    expect(created.status).toBe(400)
    expect(await created.json()).toMatchObject({ error: 'invalid_payload' })

    const [folder] = await db.insert(folders).values({ name: 'Chem' }).returning()
    const renamed = await patchFolderRoute(
      request(`/api/folders/${folder.id}`, 'PATCH', `Bearer ${key}`, { name: '' }),
      params(folder.id),
    )
    expect(renamed.status).toBe(400)

    const [unchanged] = await db.select().from(folders).where(eq(folders.id, folder.id))
    expect(unchanged.name).toBe('Chem')
  })

  it('404s a rename or a delete of a folder that is not there', async () => {
    for (const id of ['00000000-0000-0000-0000-000000000000', 'banana']) {
      expect((await patchFolderRoute(
        request(`/api/folders/${id}`, 'PATCH', `Bearer ${key}`, { name: 'x' }), params(id),
      )).status, id).toBe(404)
      expect((await deleteFolderRoute(
        request(`/api/folders/${id}`, 'DELETE'), params(id),
      )).status, id).toBe(404)
    }
  })

  it('reports the recordings a delete unfiled, and does not delete them', async () => {
    const [folder] = await db.insert(folders).values({ name: 'Michaelmas' }).returning()
    const capture = await seedCapture({ folderId: folder.id })
    await db.insert(notes).values({
      captureId: capture.id, sections: { summary: 'x' }, model: 'fake', promptVersion: '1',
    })

    const response = await deleteFolderRoute(
      request(`/api/folders/${folder.id}`, 'DELETE'), params(folder.id),
    )

    expect(await response.json()).toEqual({ deleted: true, id: folder.id, unfiled: 1 })
    const [survivor] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(survivor.folderId).toBeNull()
    expect(await db.select().from(notes)).toHaveLength(1)
  })

  it('refuses every folder route without a device key, and changes nothing', async () => {
    const [folder] = await db.insert(folders).values({ name: 'Chem' }).returning()

    expect((await listFoldersRoute(request('/api/folders', 'GET', false))).status).toBe(401)
    expect((await createFolderRoute(
      request('/api/folders', 'POST', false, { name: 'Intruder' }),
    )).status).toBe(401)
    expect((await patchFolderRoute(
      request(`/api/folders/${folder.id}`, 'PATCH', false, { name: 'Renamed' }), params(folder.id),
    )).status).toBe(401)
    expect((await deleteFolderRoute(
      request(`/api/folders/${folder.id}`, 'DELETE', false), params(folder.id),
    )).status).toBe(401)

    const rows = await db.select().from(folders)
    expect(rows).toHaveLength(1)
    expect(rows[0].name).toBe('Chem')
  })

  it('refuses to list captures without a device key', async () => {
    expect((await listCapturesRoute(request('/api/captures', 'GET', false))).status).toBe(401)
  })
})
