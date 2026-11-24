import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { eq } from 'drizzle-orm'
import { captureExports, exportItems, exportRuns, googleConnections, driveFolders, folderMappings } from '@/db/schema'
import type { Database } from '@/db/client'
import { DOC_MIME } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { ExportDeps } from '@/export/deps'
import { createRun } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import {
  setupExport, seedDefaultUser, seedUser, seedConnection, seedDriveFolder, seedFolder, seedLecture,
  seedMapping, request, accessTokenPrefix, type SeededUser,
} from './helpers/export'

vi.mock('next/server', async (importOriginal) => ({
  ...(await importOriginal<typeof import('next/server')>()),
  after: () => {},
}))

const http = await import('@/export/http')

/**
 * Spec test 3, export half: user A cannot see, run or read user B's connection, pairings, runs or
 * items, and every attempt answers `404 not_found`. Two users, two devices, two fake tokens;
 * asserted on rows as well as on responses.
 *
 * The connection, folder and mapping routes are W1's (`google/routes.ts`); one test here calls
 * them too, so this file states the whole acceptance criterion in one place. The rest assert that
 * nothing in the export path can reach B's connection, folders or pairings through A's key.
 */

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let deps: ExportDeps
let a: SeededUser
let b: SeededUser
let bRunId: string
let bItemId: string
let bCaptureId: string
let bDriveRef: string

const NOT_FOUND = { error: 'not_found' }

beforeEach(async () => {
  ;({ db, close, drive, deps } = await setupExport())
  a = await seedDefaultUser(db, 'A phone')
  b = await seedUser(db, 'B')

  // Each has a connection, a default folder only their token can see, and a pairing for the same
  // (unscoped) Murmur folder "Math" to a different Drive folder.
  const { connection: ca } = await seedConnection(db, a.userId, {
    email: 'a@example.test', defaultFolder: { driveFolderId: 'drv-a-default', name: 'A Notes' }, drive,
  })
  const { connection: cb } = await seedConnection(db, b.userId, {
    email: 'b@example.test', defaultFolder: { driveFolderId: 'drv-b-default', name: 'B Notes' }, drive,
  })
  const math = await seedFolder(db, 'Math')
  drive.seedFolder('drv-b-math', 'B Math')
  const bMath = await seedDriveFolder(db, b.userId, cb.id, 'drv-b-math', 'B Math')
  bDriveRef = bMath.id
  await seedMapping(db, b.userId, cb.id, math.id, bMath.id)
  void ca

  await seedLecture(db, { deviceId: a.deviceId, folderId: math.id, title: 'A math' })
  await seedLecture(db, { deviceId: a.deviceId, title: 'A unfiled' })
  const bCapture = await seedLecture(db, { deviceId: b.deviceId, folderId: math.id, title: 'B math' })
  bCaptureId = bCapture.id

  // B has a prepared run with a pending item.
  const created = await createRun(deps, b.userId, b.deviceId, { kind: 'bulk', mode: 'map' })
  if (!created.ok) throw new Error(created.error)
  bRunId = created.run.id
  expect(await prepareRun(deps, created.run)).toBe('running')
  const [item] = await db.select().from(exportItems).where(eq(exportItems.runId, bRunId))
  bItemId = item.id
  drive.calls.length = 0
})
afterEach(async () => { await close() })

const asA = (path: string, method: string, body?: unknown) => request(path, method, a.key, body)

describe("acceptance 3: user A cannot see, run or read user B's exports", () => {
  it("B's run, its items, retry and cancel all answer 404 not_found to A, and change nothing", async () => {
    const before = await db.select().from(exportRuns).where(eq(exportRuns.id, bRunId))
    for (const filter of ['failed', 'skipped', 'all']) {
      const res = await http.handleGetExport(asA(`/api/exports/${bRunId}?items=${filter}`, 'GET'), deps, bRunId)
      expect(res.status).toBe(404)
      expect(await res.json()).toEqual(NOT_FOUND)
    }
    const retry = await http.handleRetryExport(asA(`/api/exports/${bRunId}/retry`, 'POST', { itemIds: [bItemId] }), deps, bRunId)
    expect(retry.status).toBe(404)
    expect(await retry.json()).toEqual(NOT_FOUND)
    const cancel = await http.handleCancelExport(asA(`/api/exports/${bRunId}/cancel`, 'POST'), deps, bRunId)
    expect(cancel.status).toBe(404)
    expect(await cancel.json()).toEqual(NOT_FOUND)
    expect(await db.select().from(exportRuns).where(eq(exportRuns.id, bRunId))).toEqual(before)
  })

  it("A's run list shows none of B's runs", async () => {
    const all = await (await http.handleListExports(asA('/api/exports', 'GET'), deps)).json()
    const active = await (await http.handleListExports(asA('/api/exports?active=true', 'GET'), deps)).json()
    expect(all.items).toEqual([])
    expect(active.items).toEqual([])
  })

  it("A cannot export B's lecture, or into B's Drive folder, or read where B's lecture is", async () => {
    const single = await http.handleCreateExport(asA('/api/exports', 'POST', { kind: 'single', captureId: bCaptureId }), deps)
    expect(single.status).toBe(404)
    expect(await single.json()).toEqual(NOT_FOUND)
    const intoB = await http.handleCreateExport(asA('/api/exports', 'POST', { kind: 'bulk', mode: 'mirror', destination: bDriveRef }), deps)
    expect(intoB.status).toBe(404)
    expect(await intoB.json()).toEqual(NOT_FOUND)
    const where = await http.handleCaptureExports(asA(`/api/captures/${bCaptureId}/exports`, 'GET'), deps, bCaptureId)
    expect(where.status).toBe(404)
    expect(await where.json()).toEqual(NOT_FOUND)
    expect(await db.select().from(exportRuns).where(eq(exportRuns.userId, a.userId))).toEqual([])
  })

  it("A's drain never claims B's items, never uses B's pairing or connection, and carries only A's token", async () => {
    const [bConnBefore] = await db.select().from(googleConnections).where(eq(googleConnections.userId, b.userId))
    const created = await http.handleCreateExport(asA('/api/exports', 'POST', { kind: 'bulk', mode: 'map' }), deps)
    expect(created.status).toBe(202)
    const aRunId = (await created.json()).run.id
    for (let i = 0; i < 5; i++) {
      const body = await (await http.handleRunExports(asA('/api/exports/run', 'POST', {}), deps)).json()
      expect(body.runs.every((r: { id: string }) => r.id !== bRunId)).toBe(true)
      if (body.active === 0) break
    }

    // B's item is still pending and B's run untouched.
    const [bItem] = await db.select().from(exportItems).where(eq(exportItems.id, bItemId))
    expect(bItem).toMatchObject({ status: 'pending', attempts: 0, driveFileId: null })
    const [bRun] = await db.select().from(exportRuns).where(eq(exportRuns.id, bRunId))
    expect(bRun.status).toBe('running')

    // A's Math lecture went to A's default (A has no pairing), never to B's paired "B Math".
    const aDocs = [...drive.files.values()].filter((f) => f.mimeType === DOC_MIME)
    expect(aDocs).toHaveLength(2)
    expect(aDocs.every((d) => d.parents[0] === 'drv-a-default')).toBe(true)
    expect(aDocs.every((d) => d.appProperties.murmurUserId === a.userId)).toBe(true)
    expect(drive.childrenOf('drv-b-math')).toEqual([])

    // Every Drive call carried A's token, and nothing was written under B's name.
    expect(drive.calls.length).toBeGreaterThan(0)
    expect(drive.calls.every((c) => c.accessToken.startsWith(accessTokenPrefix(a.userId)))).toBe(true)
    const records = await db.select().from(captureExports)
    expect(records.every((r) => r.userId === a.userId)).toBe(true)
    const aItems = await db.select().from(exportItems).where(eq(exportItems.runId, aRunId))
    expect(aItems.every((i) => i.userId === a.userId)).toBe(true)

    // B's connection, folders and pairing rows are as they were.
    const [bConn] = await db.select().from(googleConnections).where(eq(googleConnections.userId, b.userId))
    expect(bConn).toEqual(bConnBefore)
    expect(await db.select().from(driveFolders).where(eq(driveFolders.userId, b.userId))).toHaveLength(2)
    expect(await db.select().from(folderMappings).where(eq(folderMappings.userId, b.userId))).toHaveLength(1)
  })

  it("A cannot see or use B's connection or pairings through W1's routes either (spec test 3, connection half)", async () => {
    const google = await import('@/google/routes')
    const conn = await (await google.handleGetConnection(asA('/api/google/connection', 'GET'), deps)).json()
    expect(conn.connection.email).toBe('a@example.test')
    const folders = await (await google.handleListDriveFolders(asA('/api/drive/folders', 'GET'), deps)).json()
    expect(folders.items.map((f: { driveFolderId: string }) => f.driveFolderId)).toEqual(['drv-a-default'])
    const mappings = await (await google.handleListMappings(asA('/api/drive/mappings', 'GET'), deps)).json()
    expect(mappings.items).toEqual([])

    const [mapping] = await db.select().from(folderMappings).where(eq(folderMappings.userId, b.userId))
    const params = { params: Promise.resolve({ folderId: mapping.folderId }) }
    const put = await google.handleSetMapping(
      asA(`/api/drive/mappings/${mapping.folderId}`, 'PUT', { driveFolderRef: bDriveRef }), deps, params)
    expect(put.status).toBe(404)
    expect(await put.json()).toEqual(NOT_FOUND)
    const setDefault = await google.handleSetDefaultFolder(
      asA('/api/google/connection/default-folder', 'PUT', { driveFolderRef: bDriveRef }), deps)
    expect(setDefault.status).toBe(404)
    expect(await setDefault.json()).toEqual(NOT_FOUND)

    // A disconnecting leaves B's connection, folders, pairing and run exactly as they were.
    const bBefore = {
      conn: await db.select().from(googleConnections).where(eq(googleConnections.userId, b.userId)),
      folders: await db.select().from(driveFolders).where(eq(driveFolders.userId, b.userId)),
      mappings: await db.select().from(folderMappings).where(eq(folderMappings.userId, b.userId)),
      runs: await db.select().from(exportRuns).where(eq(exportRuns.userId, b.userId)),
    }
    expect((await google.handleDeleteConnection(asA('/api/google/connection', 'DELETE'), deps)).status).toBe(200)
    expect(await db.select().from(googleConnections).where(eq(googleConnections.userId, b.userId))).toEqual(bBefore.conn)
    expect(await db.select().from(driveFolders).where(eq(driveFolders.userId, b.userId))).toEqual(bBefore.folders)
    expect(await db.select().from(folderMappings).where(eq(folderMappings.userId, b.userId))).toEqual(bBefore.mappings)
    expect(await db.select().from(exportRuns).where(eq(exportRuns.userId, b.userId))).toEqual(bBefore.runs)
  })

  it("A cannot read B's items through A's own run either", async () => {
    const created = await http.handleCreateExport(asA('/api/exports', 'POST', { kind: 'bulk', mode: 'map' }), deps)
    const aRunId = (await created.json()).run.id
    await http.handleRunExports(asA('/api/exports/run', 'POST', {}), deps)
    const all = await (await http.handleGetExport(asA(`/api/exports/${aRunId}?items=all`, 'GET'), deps, aRunId)).json()
    expect(all.items.map((i: { captureId: string }) => i.captureId)).not.toContain(bCaptureId)
    expect(all.items.map((i: { id: string }) => i.id)).not.toContain(bItemId)
    // B retrying A's run is equally refused.
    const res = await http.handleRetryExport(request(`/api/exports/${aRunId}/retry`, 'POST', b.key, {}), deps, aRunId)
    expect(res.status).toBe(404)
  })
})
