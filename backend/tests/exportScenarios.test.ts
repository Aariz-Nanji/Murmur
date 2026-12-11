import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { and, eq } from 'drizzle-orm'
import { captureExports, exportItems } from '@/db/schema'
import type { Database } from '@/db/client'
import { DOC_MIME, DriveError } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { ExportDeps } from '@/export/deps'
import {
  setupExport, seedDefaultUser, seedConnection, seedDriveFolder, seedFolder, seedLecture, seedMapping,
  addNote, request, type SeededUser,
} from './helpers/export'

vi.mock('next/server', async (importOriginal) => ({
  ...(await importOriginal<typeof import('next/server')>()),
  // The eager drain is exercised in exportRoutes.test.ts; here the client's run loop does the work.
  after: () => {},
}))

const http = await import('@/export/http')

/**
 * The brief's scenarios, end to end through the route handlers with `FakeDriveClient`: what a
 * person does in the app, and what lands in Drive.
 */

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let deps: ExportDeps
let user: SeededUser
let connectionId: string

beforeEach(async () => {
  ;({ db, close, drive, deps } = await setupExport())
  user = await seedDefaultUser(db)
  const { connection } = await seedConnection(db, user.userId, {
    defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive,
  })
  connectionId = connection.id
})
afterEach(async () => { await close() })

const docs = () => [...drive.files.values()].filter((f) => f.mimeType === DOC_MIME && !f.trashed)
const docOf = (captureId: string) => docs().filter((d) => d.appProperties.murmurCaptureId === captureId)

/** What the app does: start a run, then call `POST /api/exports/run` until `active` is 0. */
async function exportViaApp(body: unknown): Promise<{ runId: string; run: Record<string, unknown>; items: Record<string, unknown>[] }> {
  const created = await http.handleCreateExport(request('/api/exports', 'POST', user.key, body), deps)
  expect(created.status).toBe(202)
  const runId = (await created.json()).run.id as string
  for (let i = 0; i < 20; i++) {
    // Backed-off items are made due at once, standing in for the app's polling interval.
    await db.update(exportItems).set({ nextAttemptAt: new Date(0) })
      .where(and(eq(exportItems.runId, runId), eq(exportItems.status, 'pending')))
    const body = await (await http.handleRunExports(request('/api/exports/run', 'POST', user.key, {}), deps)).json()
    if (body.active === 0) break
  }
  const res = await http.handleGetExport(request(`/api/exports/${runId}?items=all`, 'GET', user.key), deps, runId)
  const json = await res.json()
  return { runId, run: json.run, items: json.items }
}

/** The Math folder paired with an existing Drive folder "Math", two Math lectures and one unfiled. */
async function mathFixture() {
  drive.seedFolder('drv-math', 'Math')
  const mathRef = await seedDriveFolder(db, user.userId, connectionId, 'drv-math', 'Math')
  const math = await seedFolder(db, 'Math', 'maths')
  await seedMapping(db, user.userId, connectionId, math.id, mathRef.id)
  const m1 = await seedLecture(db, { deviceId: user.deviceId, folderId: math.id, title: 'Limits' })
  const m2 = await seedLecture(db, { deviceId: user.deviceId, folderId: math.id, title: 'Derivatives' })
  const unfiled = await seedLecture(db, { deviceId: user.deviceId, title: 'Study skills' })
  return { math, mathRef, m1, m2, unfiled }
}

describe('acceptance 1: the Math example (spec test 7)', () => {
  it('in map mode, Math lectures land directly in the existing Drive folder "Math", unfiled ones in the default, and no folder is created', async () => {
    const { m1, m2, unfiled } = await mathFixture()
    const first = await exportViaApp({ kind: 'bulk', mode: 'map' })

    expect(first.run).toMatchObject({ status: 'finished', counts: { total: 3, done: 3, failed: 0 } })
    expect(docOf(m1.id).map((d) => d.parents)).toEqual([['drv-math']])
    expect(docOf(m2.id).map((d) => d.parents)).toEqual([['drv-math']])
    expect(docOf(unfiled.id).map((d) => d.parents)).toEqual([['drv-default']])
    // Directly in "Math": no "Math" subfolder, and no folder of any kind.
    expect(drive.count('createFolder')).toBe(0)
    expect(drive.childrenOf('drv-math').map((f) => f.mimeType)).toEqual([DOC_MIME, DOC_MIME])

    // Running the same export again makes zero creates and zero updates: everything is unchanged.
    const idsBefore = docs().map((d) => d.id).sort()
    const createsBefore = drive.count('createDoc')
    const second = await exportViaApp({ kind: 'bulk', mode: 'map' })
    expect(drive.count('createDoc')).toBe(createsBefore)
    expect(drive.count('updateDoc')).toBe(0)
    expect(drive.count('createFolder')).toBe(0)
    expect(second.run).toMatchObject({ status: 'finished', counts: { done: 3, unchanged: 3 } })
    expect(docs().map((d) => d.id).sort()).toEqual(idsBefore)
  })
})

describe('acceptance 2: a single lecture with a destination override (spec test 8)', () => {
  it('lands in the override folder, not the default or the pairing, and leaves the Math copy alone', async () => {
    const { m1 } = await mathFixture()
    await exportViaApp({ kind: 'bulk', mode: 'map' })
    const [mathDoc] = docOf(m1.id)
    const mathHtml = mathDoc.html

    drive.seedFolder('drv-revision', 'Revision')
    const revision = await seedDriveFolder(db, user.userId, connectionId, 'drv-revision', 'Revision')
    const single = await exportViaApp({ kind: 'single', captureId: m1.id, destination: revision.id })
    expect(single.run).toMatchObject({
      kind: 'single', mode: 'single', status: 'finished', destination: { id: revision.id, name: 'Revision' },
    })
    const inRevision = docOf(m1.id).filter((d) => d.parents[0] === 'drv-revision')
    expect(inRevision).toHaveLength(1)
    expect(drive.childrenOf('drv-default').filter((d) => d.appProperties.murmurCaptureId === m1.id)).toEqual([])
    // A new capture_exports row; the Math record and Doc are untouched.
    const records = await db.select().from(captureExports).where(eq(captureExports.captureId, m1.id))
    expect(records.map((r) => r.parentDriveFolderId).sort()).toEqual(['drv-math', 'drv-revision'])
    expect(drive.files.get(mathDoc.id)?.html).toBe(mathHtml)

    // Again to drv-revision, after the notes change: the same file id is updated.
    await addNote(db, m1.id, { summary: 'Limits, revised.' }, new Date('2026-09-05T10:00:00Z'))
    const again = await exportViaApp({ kind: 'single', captureId: m1.id, destination: revision.id })
    expect(again.items[0]).toMatchObject({ outcome: 'updated', docUrl: `https://docs.google.com/document/d/${inRevision[0].id}/edit` })
    expect(docOf(m1.id).filter((d) => d.parents[0] === 'drv-revision')).toHaveLength(1)

    // Without a destination it goes to its folder's pairing, Math.
    const home = await exportViaApp({ kind: 'single', captureId: m1.id })
    expect(home.run).toMatchObject({ destination: { driveFolderId: 'drv-math' } })
    expect(home.items[0]).toMatchObject({ outcome: 'updated', docUrl: `https://docs.google.com/document/d/${mathDoc.id}/edit` })
    expect(docOf(m1.id)).toHaveLength(2)

    // The lecture screen's "In Drive" line lists both destinations.
    const where = await (await http.handleCaptureExports(request(`/api/captures/${m1.id}/exports`, 'GET', user.key), deps, m1.id)).json()
    expect(where.items.map((i: { destination: { name: string } }) => i.destination.name).sort()).toEqual(['Math', 'Revision'])
  })
})

describe('acceptance 4: retry safety', () => {
  it('a crash after upload, a timeout and a partial upload never make a duplicate Doc', async () => {
    const crashed = await seedLecture(db, { deviceId: user.deviceId, title: 'Crashed' })
    const timedOut = await seedLecture(db, { deviceId: user.deviceId, title: 'Timed out' })
    const partial = await seedLecture(db, { deviceId: user.deviceId, title: 'Partial' })

    // Crash: the Doc is created, then the process dies before the record write.
    let crashArmed = true
    const realDb = deps.db
    // The record is written inside a transaction, so the handle a transaction hands out is wrapped too.
    const wrap = <T extends object>(real: T): T => new Proxy(real, {
      get(target, prop, receiver) {
        if (prop === 'insert') {
          return (table: unknown) => {
            if (crashArmed && table === captureExports) { crashArmed = false; throw new Error('process killed') }
            return (target as unknown as typeof realDb).insert(table as never)
          }
        }
        if (prop === 'transaction') {
          return (fn: (tx: object) => Promise<unknown>, ...rest: unknown[]) =>
            (target as unknown as { transaction: (...a: unknown[]) => Promise<unknown> })
              .transaction((tx: object) => fn(wrap(tx)), ...rest)
        }
        return Reflect.get(target, prop, receiver)
      },
    })
    deps.db = wrap(realDb)
    // Timeout: the request never reached Drive. Partial: it reached Drive and the reply was lost.
    const realCreate = drive.createDoc.bind(drive)
    const once = new Set<string>()
    drive.createDoc = async (t, a) => {
      const id = a.appProperties.murmurCaptureId
      if (id === timedOut.id && !once.has(id)) { once.add(id); throw new DriveError('unavailable', 0, 'timeout') }
      if (id === partial.id && !once.has(id)) {
        once.add(id)
        await realCreate(t, a)
        throw new DriveError('unavailable', 504, 'gateway timeout')
      }
      return realCreate(t, a)
    }

    const result = await exportViaApp({ kind: 'bulk', mode: 'mirror' })
    deps.db = realDb
    expect(result.run).toMatchObject({ status: 'finished', counts: { done: 3, failed: 0 } })
    for (const c of [crashed, timedOut, partial]) expect(docOf(c.id)).toHaveLength(1)
    const outcome = Object.fromEntries(result.items.map((i) => [i.captureId, i.outcome]))
    expect(outcome).toEqual({ [crashed.id]: 'adopted', [timedOut.id]: 'created', [partial.id]: 'adopted' })

    // "Export again" and "Try again" are no-ops for Drive.
    const creates = drive.count('createDoc')
    await exportViaApp({ kind: 'bulk', mode: 'mirror' })
    expect(drive.count('createDoc')).toBe(creates)
    expect(docs()).toHaveLength(3)
  })
})

describe('acceptance 5: a failing item is reported per item and does not stop the others', () => {
  it('reports the failed lecture with its code and sentence, finishes the rest, and retry finishes it', async () => {
    const a = await seedLecture(db, { deviceId: user.deviceId, title: 'Alpha' })
    const b = await seedLecture(db, { deviceId: user.deviceId, title: 'Bravo' })
    const c = await seedLecture(db, { deviceId: user.deviceId, title: 'Charlie' })
    const realCreate = drive.createDoc.bind(drive)
    let broken = true
    drive.createDoc = async (t, args) => {
      if (broken && args.appProperties.murmurCaptureId === b.id) throw new DriveError('unavailable', 503, 'down')
      return realCreate(t, args)
    }

    const result = await exportViaApp({ kind: 'bulk', mode: 'mirror' })
    expect(result.run).toMatchObject({ status: 'finished', counts: { total: 3, done: 2, failed: 1 }, error: null })
    const failed = await (await http.handleGetExport(request(`/api/exports/${result.runId}`, 'GET', user.key), deps, result.runId)).json()
    expect(failed.items).toEqual([expect.objectContaining({
      captureId: b.id, title: 'Bravo', status: 'failed',
      error: { code: 'drive_unavailable', message: 'Google Drive didn\'t respond. Try again.' },
    })])
    expect(docOf(a.id)).toHaveLength(1)
    expect(docOf(c.id)).toHaveLength(1)
    expect(docOf(b.id)).toHaveLength(0)

    broken = false
    const retry = await http.handleRetryExport(
      request(`/api/exports/${result.runId}/retry`, 'POST', user.key, { itemIds: [failed.items[0].id] }), deps, result.runId)
    expect(retry.status).toBe(202)
    await http.handleRunExports(request('/api/exports/run', 'POST', user.key, {}), deps)
    const after = await (await http.handleGetExport(request(`/api/exports/${result.runId}?items=all`, 'GET', user.key), deps, result.runId)).json()
    expect(after.run).toMatchObject({ status: 'finished', counts: { done: 3, failed: 0 } })
    expect(docs()).toHaveLength(3)
  })
})
