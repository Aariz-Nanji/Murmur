import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { eq } from 'drizzle-orm'
import { exportItems, exportRuns } from '@/db/schema'
import type { Database } from '@/db/client'
import { DriveError } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import { isExportErrorMessage } from '@/google/errors'
import type { ExportDeps } from '@/export/deps'
import {
  setupExport, seedDefaultUser, seedConnection, seedLecture, seedFolder, request, type SeededUser,
} from './helpers/export'

const stub = vi.hoisted(() => ({ callbacks: [] as (() => Promise<void>)[] }))
vi.mock('next/server', async (importOriginal) => ({
  ...(await importOriginal<typeof import('next/server')>()),
  after: (cb: () => Promise<void>) => { stub.callbacks.push(cb) },
}))

const http = await import('@/export/http')
const routes = {
  exports: await import('@/app/api/exports/route'),
  one: await import('@/app/api/exports/[id]/route'),
  retry: await import('@/app/api/exports/[id]/retry/route'),
  cancel: await import('@/app/api/exports/[id]/cancel/route'),
  run: await import('@/app/api/exports/run/route'),
  capture: await import('@/app/api/captures/[id]/exports/route'),
}

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let deps: ExportDeps
let user: SeededUser

beforeEach(async () => {
  ;({ db, close, drive, deps } = await setupExport())
  user = await seedDefaultUser(db)
  await seedConnection(db, user.userId, { defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive })
  stub.callbacks.length = 0
})
afterEach(async () => { await close() })

const post = (path: string, body?: unknown, key: string | false = user.key) => request(path, 'POST', key, body)
const get = (path: string, key: string | false = user.key) => request(path, 'GET', key)

/** Every `ExportError.message` anywhere in a JSON body is from the closed table (spec test 22). */
function assertClosedMessages(value: unknown): void {
  if (Array.isArray(value)) return value.forEach(assertClosedMessages)
  if (value && typeof value === 'object') {
    const o = value as Record<string, unknown>
    if (typeof o.code === 'string' && typeof o.message === 'string') expect(isExportErrorMessage(o.message)).toBe(true)
    Object.values(o).forEach(assertClosedMessages)
  }
}

async function startBulk(): Promise<string> {
  const res = await http.handleCreateExport(post('/api/exports', { kind: 'bulk', mode: 'mirror' }), deps)
  expect(res.status).toBe(202)
  return (await res.json()).run.id
}

describe('POST /api/exports', () => {
  it('answers 202 with the run summary and schedules a drain with after()', async () => {
    await seedLecture(db, { deviceId: user.deviceId })
    const res = await http.handleCreateExport(post('/api/exports', { kind: 'bulk', mode: 'mirror', timeZone: 'Europe/London' }), deps)
    expect(res.status).toBe(202)
    const { run } = await res.json()
    expect(run).toMatchObject({
      kind: 'bulk', mode: 'mirror', status: 'pending', finishedAt: null, nextPollMs: 2000, error: null,
      destination: { name: 'Murmur Notes', driveFolderId: 'drv-default', url: 'https://drive.google.com/drive/folders/drv-default' },
      counts: { total: 0, pending: 0, running: 0, done: 0, unchanged: 0, skipped: 0, failed: 0 },
    })
    expect(stub.callbacks).toHaveLength(1)
    await stub.callbacks[0]()
    const [row] = await db.select().from(exportRuns).where(eq(exportRuns.id, run.id))
    expect(row.status).toBe('finished')
  })

  it('validates the body', async () => {
    const res = await http.handleCreateExport(post('/api/exports', { kind: 'bulk', mode: 'nope' }), deps)
    expect(res.status).toBe(400)
    expect(await res.json()).toMatchObject({ error: 'invalid_payload' })
    const bad = await http.handleCreateExport(new Request('https://x.test/api/exports', {
      method: 'POST', headers: { authorization: `Bearer ${user.key}` }, body: '{',
    }), deps)
    expect(bad.status).toBe(400)
  })

  it('answers 409 export_in_progress with the run id for a second bulk run', async () => {
    const first = await startBulk()
    const res = await http.handleCreateExport(post('/api/exports', { kind: 'bulk', mode: 'map' }), deps)
    expect(res.status).toBe(409)
    expect(await res.json()).toEqual({ error: 'export_in_progress', runId: first })
  })

  it('answers 404 for an unknown capture', async () => {
    const res = await http.handleCreateExport(post('/api/exports', {
      kind: 'single', captureId: '00000000-0000-4000-8000-000000000000',
    }), deps)
    expect(res.status).toBe(404)
    expect(await res.json()).toEqual({ error: 'not_found' })
  })

  it('needs a device key', async () => {
    expect((await http.handleCreateExport(post('/api/exports', {}, false), deps)).status).toBe(401)
  })
})

describe('GET /api/exports and GET /api/exports/:id', () => {
  it('lists runs newest first, filters active, and shows items by ?items=', async () => {
    const math = await seedFolder(db, 'Math')
    await seedLecture(db, { deviceId: user.deviceId, folderId: math.id, title: 'Good' })
    await seedLecture(db, { deviceId: user.deviceId, status: 'generating', sections: null, title: 'Not yet' })
    await seedLecture(db, { deviceId: user.deviceId, title: 'Broken' })
    const runId = await startBulk()
    // Fail the third lecture's create permanently.
    const realCreate = drive.createDoc.bind(drive)
    drive.createDoc = async (t, a) => {
      if (a.name.endsWith('Broken')) throw new DriveError('bad_request', 400, 'x')
      return realCreate(t, a)
    }
    await http.handleRunExports(post('/api/exports/run', {}), deps)

    const active = await (await http.handleListExports(get('/api/exports?active=true'), deps)).json()
    expect(active.items).toEqual([])
    const all = await (await http.handleListExports(get('/api/exports?limit=20'), deps)).json()
    expect(all.items.map((r: { id: string }) => r.id)).toEqual([runId])

    const failedOnly = await (await http.handleGetExport(get(`/api/exports/${runId}`), deps, runId)).json()
    expect(failedOnly.run).toMatchObject({
      status: 'finished', nextPollMs: null, counts: { total: 3, done: 1, skipped: 1, failed: 1 },
    })
    expect(failedOnly.items).toHaveLength(1)
    expect(failedOnly.items[0]).toMatchObject({
      title: 'Broken', status: 'failed', folderName: null, outcome: null, docUrl: null,
      error: { code: 'unknown', message: 'This lecture couldn\'t be exported. Try again.' },
    })
    const skipped = await (await http.handleGetExport(get(`/api/exports/${runId}?items=skipped`), deps, runId)).json()
    expect(skipped.items.map((i: { error: { code: string } }) => i.error.code)).toEqual(['notes_not_ready'])
    const every = await (await http.handleGetExport(get(`/api/exports/${runId}?items=all`), deps, runId)).json()
    expect(every.items).toHaveLength(3)
    const done = every.items.find((i: { status: string }) => i.status === 'done')
    expect(done).toMatchObject({ outcome: 'created', folderName: 'Math', error: null })
    expect(done.docUrl).toMatch(/^https:\/\/docs\.google\.com\/document\/d\/.+\/edit$/)
    assertClosedMessages([failedOnly, skipped, every])

    expect((await http.handleGetExport(get(`/api/exports/${runId}?items=bogus`), deps, runId)).status).toBe(400)
    expect((await http.handleGetExport(get('/api/exports/not-a-uuid'), deps, 'not-a-uuid')).status).toBe(404)
  })
})

describe('POST /api/exports/run', () => {
  it('reports steps, active and the active runs, and active is 0 when done', async () => {
    await seedLecture(db, { deviceId: user.deviceId })
    await startBulk()
    const body = await (await http.handleRunExports(post('/api/exports/run', {}), deps)).json()
    expect(body).toMatchObject({ active: 0, runs: [] })
    expect(body.steps).toBeGreaterThanOrEqual(2)
  })
})

describe('retry and cancel', () => {
  it('retry answers 202 with the run and resets failed items; cancel answers 200 and skips pending items', async () => {
    await seedLecture(db, { deviceId: user.deviceId })
    const runId = await startBulk()
    drive.failNext('createDoc', new DriveError('bad_request', 400, 'x'))
    await http.handleRunExports(post('/api/exports/run', {}), deps)

    const retried = await http.handleRetryExport(post(`/api/exports/${runId}/retry`, {}), deps, runId)
    expect(retried.status).toBe(202)
    expect((await retried.json()).run).toMatchObject({ status: 'running', counts: { pending: 1, failed: 0 }, nextPollMs: 2000 })
    expect(stub.callbacks.length).toBeGreaterThan(0)

    const cancelled = await http.handleCancelExport(post(`/api/exports/${runId}/cancel`), deps, runId)
    expect(cancelled.status).toBe(200)
    expect((await cancelled.json()).run).toMatchObject({ status: 'cancelled', counts: { skipped: 1 }, nextPollMs: null })
    const [item] = await db.select().from(exportItems).where(eq(exportItems.runId, runId))
    expect(item.errorCode).toBe('cancelled')

    expect((await http.handleRetryExport(post(`/api/exports/${runId}/retry`, { itemIds: 'x' }), deps, runId)).status).toBe(400)
  })
})

describe('GET /api/captures/:id/exports', () => {
  it('lists each destination with its Doc link', async () => {
    const c = await seedLecture(db, { deviceId: user.deviceId })
    await http.handleCreateExport(post('/api/exports', { kind: 'single', captureId: c.id }), deps)
    await http.handleRunExports(post('/api/exports/run', {}), deps)
    const body = await (await http.handleCaptureExports(get(`/api/captures/${c.id}/exports`), deps, c.id)).json()
    expect(body.items).toHaveLength(1)
    expect(body.items[0]).toMatchObject({
      destination: { driveFolderId: 'drv-default', name: 'Murmur Notes', origin: 'picked' },
    })
    expect(body.items[0].docUrl).toMatch(/docs\.google\.com\/document\/d\//)
    expect(typeof body.items[0].exportedAt).toBe('string')
    expect((await http.handleCaptureExports(get('/api/captures/x/exports'), deps, 'x')).status).toBe(404)
  })
})

describe('an unconfigured deployment (spec test 23)', () => {
  it('answers 503 not_configured naming the variable on every export route, and claims nothing', async () => {
    for (const name of ['GOOGLE_CLIENT_ID', 'GOOGLE_CLIENT_SECRET', 'GOOGLE_OAUTH_REDIRECT_URI', 'GOOGLE_TOKEN_KEY']) {
      vi.stubEnv(name, '')
    }
    await seedLecture(db, { deviceId: user.deviceId })
    const id = '00000000-0000-4000-8000-000000000000'
    const params = { params: Promise.resolve({ id }) }
    const responses = [
      await routes.exports.POST(post('/api/exports', { kind: 'bulk', mode: 'mirror' })),
      await routes.exports.GET(get('/api/exports')),
      await routes.one.GET(get(`/api/exports/${id}`), params),
      await routes.retry.POST(post(`/api/exports/${id}/retry`), params),
      await routes.cancel.POST(post(`/api/exports/${id}/cancel`), params),
      await routes.run.POST(post('/api/exports/run')),
      await routes.capture.GET(get(`/api/captures/${id}/exports`), params),
    ]
    for (const res of responses) {
      expect(res.status).toBe(503)
      expect(await res.json()).toEqual({ error: 'not_configured', detail: 'GOOGLE_CLIENT_ID' })
    }
    expect(await db.select().from(exportRuns)).toEqual([])
    expect(drive.calls).toEqual([])
    vi.unstubAllEnvs()
  })

  it('declares maxDuration = 60 on the run route', () => {
    expect(routes.run.maxDuration).toBe(60)
  })
})
