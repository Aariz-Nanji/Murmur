import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { and, eq } from 'drizzle-orm'
import { exportItems, exportRuns, folderMappings, captureExports } from '@/db/schema'
import type { Database } from '@/db/client'
import { DriveError, DOC_MIME, FOLDER_MIME } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import { cancelActiveRuns } from '@/google/connection'
import type { ExportDeps } from '@/export/deps'
import { createRun, type ExportRequest } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import { cancelRun, drainExports, retryRun, runSummary } from '@/export/run'
import { STRANDED_AFTER_MS } from '@/notes/job'
import { setupExport, seedDefaultUser, seedConnection, seedFolder, seedLecture, type SeededUser } from './helpers/export'

/**
 * Cancelling while the server is mid-way through a run: the cancel lands while a Drive call of
 * the run's is in flight. The fake Drive is wrapped so that one call of one method first runs the
 * cancel and then carries on, which is the interleaving of a cancel request arriving while a drain
 * is awaiting Google.
 */

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let deps: ExportDeps
let user: SeededUser

const DRAIN = { budgetMs: 60_000, itemReserveMs: 0 }

type Method = 'getFile' | 'findByAppProperties' | 'createFolder' | 'createDoc' | 'updateDoc'

/** The `nth` call (1-based) of `method` first runs `during`, then does what it would have done. */
function during(method: Method, nth: number, fn: () => Promise<unknown>, after?: () => void): void {
  const original = (drive[method] as (...a: unknown[]) => Promise<unknown>).bind(drive)
  let n = 0
  ;(drive as unknown as Record<string, unknown>)[method] = async (...args: unknown[]) => {
    n += 1
    if (n === nth) {
      await fn()
      after?.()
    }
    return original(...args)
  }
}

async function start(req: ExportRequest) {
  const r = await createRun(deps, user.userId, user.deviceId, req)
  if (!r.ok) throw new Error(`createRun: ${r.error}`)
  return r.run
}

const itemsOf = (runId: string) => db.select().from(exportItems).where(eq(exportItems.runId, runId))
const runRow = async (runId: string) => (await db.select().from(exportRuns).where(eq(exportRuns.id, runId)))[0]
const docs = () => [...drive.files.values()].filter((f) => f.mimeType === DOC_MIME && !f.trashed)
const createdFolders = () => [...drive.files.values()].filter((f) => f.mimeType === FOLDER_MIME && f.id.startsWith('fake-file-'))
const cancel = (runId: string) => () => cancelRun(db, user.userId, runId)

describe('cancelling a run that is mid-flight', () => {
  beforeEach(async () => {
    ;({ db, close, drive, deps } = await setupExport())
    user = await seedDefaultUser(db)
    await seedConnection(db, user.userId, { defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive })
  })
  afterEach(async () => { await close() })

  describe('an item', () => {
    it('starts no Drive write once the run is cancelled, even after its own status check', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      // The cancel lands while the item searches Drive, after advanceItem read the run as running.
      during('findByAppProperties', 1, cancel(run.id))
      await drainExports(deps, user.userId, DRAIN)

      expect(drive.count('createDoc')).toBe(0)
      expect(docs()).toHaveLength(0)
      const [item] = await itemsOf(run.id)
      expect(item).toMatchObject({ status: 'skipped', errorCode: 'cancelled' })
      expect(await runSummary(db, user.userId, run.id))
        .toMatchObject({ status: 'cancelled', nextPollMs: null, counts: { total: 1, skipped: 1, pending: 0, running: 0 } })
    })

    it('does not update an existing Doc once the run is cancelled', async () => {
      const c = await seedLecture(db, { deviceId: user.deviceId })
      const first = await start({ kind: 'single', captureId: c.id })
      await drainExports(deps, user.userId, DRAIN)
      expect((await runRow(first.id)).status).toBe('finished')
      // A new note version, so the second export has something to write.
      const { addNote } = await import('./helpers/export')
      await addNote(db, c.id, { summary: 'Changed.' }, new Date('2026-10-01T00:00:00Z'))

      const run = await start({ kind: 'single', captureId: c.id })
      await prepareRun(deps, run)
      expect((await runRow(run.id)).status).toBe('running')
      during('getFile', 1, cancel(run.id))
      await drainExports(deps, user.userId, DRAIN)
      expect(drive.count('updateDoc')).toBe(0)
      expect((await runRow(run.id)).status).toBe('cancelled')
    })

    it('a write already in flight finishes and is recorded as done; the run stays cancelled', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      during('createDoc', 1, cancel(run.id))
      await drainExports(deps, user.userId, DRAIN)

      expect(docs()).toHaveLength(1)
      const items = await itemsOf(run.id)
      const done = items.find((i) => i.status === 'done')!
      expect(done.driveFileId).toBe(docs()[0].id)
      expect(items.filter((i) => i.status === 'skipped' && i.errorCode === 'cancelled')).toHaveLength(1)
      expect(await db.select().from(captureExports)).toHaveLength(1)
      expect(await runSummary(db, user.userId, run.id))
        .toMatchObject({ status: 'cancelled', nextPollMs: null, counts: { total: 2, done: 1, skipped: 1, pending: 0, running: 0 } })
      // Another drain does nothing more.
      expect(await drainExports(deps, user.userId, DRAIN)).toEqual({ steps: 0, active: 0 })
      expect((await runRow(run.id)).status).toBe('cancelled')
    })

    it('a transient failure of the in-flight write does not leave the item pending under the cancelled run', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      during('createDoc', 1, cancel(run.id), () => drive.failNext('createDoc', new DriveError('rate_limited', 429, 'x', 'rateLimitExceeded')))
      await drainExports(deps, user.userId, DRAIN)

      const [item] = await itemsOf(run.id)
      expect(item).toMatchObject({ status: 'skipped', errorCode: 'cancelled' })
      expect((await runRow(run.id)).status).toBe('cancelled')
    })

    it('a lost connection on the in-flight write does not leave the item pending under the cancelled run', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      const { ConnectionLostError } = await import('@/export/deps')
      drive.createDoc = async () => {
        await cancelRun(db, user.userId, run.id)
        throw new ConnectionLostError('needs_reconnect')
      }
      await drainExports(deps, user.userId, DRAIN)

      const [item] = await itemsOf(run.id)
      expect(item).toMatchObject({ status: 'skipped', errorCode: 'cancelled' })
      expect((await runRow(run.id)).status).toBe('cancelled')
    })

    it('a run-stopping failure of the in-flight write does not turn the cancelled run into failed', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      during('createDoc', 1, cancel(run.id), () => drive.failNext('createDoc', new DriveError('storage_full', 403, 'x', 'storageQuotaExceeded')))
      await drainExports(deps, user.userId, DRAIN)

      expect(await runSummary(db, user.userId, run.id)).toMatchObject({ status: 'cancelled', error: null, nextPollMs: null })
    })
  })

  describe('prepare', () => {
    it('stops creating folders and inserts no items once it sees the cancel', async () => {
      const f1 = await seedFolder(db, 'Algebra')
      const f2 = await seedFolder(db, 'Biology')
      const f3 = await seedFolder(db, 'Chemistry')
      for (const f of [f1, f2, f3]) await seedLecture(db, { deviceId: user.deviceId, folderId: f.id })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      during('createFolder', 1, cancel(run.id))
      await drainExports(deps, user.userId, DRAIN)

      // The folder in flight when the cancel landed may exist; no other folder is made.
      expect(drive.count('createFolder')).toBe(1)
      expect(createdFolders()).toHaveLength(1)
      expect(await itemsOf(run.id)).toHaveLength(0)
      expect(await runSummary(db, user.userId, run.id))
        .toMatchObject({ status: 'cancelled', nextPollMs: null, counts: { total: 0 } })
    })

    it('in create mode, saves no pairing and makes no further folder once it sees the cancel', async () => {
      const f1 = await seedFolder(db, 'Algebra')
      const f2 = await seedFolder(db, 'Biology')
      for (const f of [f1, f2]) await seedLecture(db, { deviceId: user.deviceId, folderId: f.id })
      const run = await start({ kind: 'bulk', mode: 'map', unmapped: 'create' })
      during('createFolder', 1, cancel(run.id))
      await drainExports(deps, user.userId, DRAIN)

      expect(drive.count('createFolder')).toBe(1)
      expect(await db.select().from(folderMappings)).toHaveLength(0)
      expect(await itemsOf(run.id)).toHaveLength(0)
      expect((await runRow(run.id)).status).toBe('cancelled')
    })

    it('a cancel that lands after the last folder still leaves no item pending', async () => {
      const f1 = await seedFolder(db, 'Algebra')
      await seedLecture(db, { deviceId: user.deviceId, folderId: f1.id })
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      during('createFolder', 1, cancel(run.id))
      await prepareRun(deps, run)

      const items = await itemsOf(run.id)
      expect(items.filter((i) => i.status === 'pending' || i.status === 'running')).toHaveLength(0)
      expect((await runRow(run.id)).status).toBe('cancelled')
    })

    it('a disconnect during prepare (which cancels without a version bump) does not set the run running', async () => {
      const f1 = await seedFolder(db, 'Algebra')
      await seedLecture(db, { deviceId: user.deviceId, folderId: f1.id })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      during('createFolder', 1, () => cancelActiveRuns(db, user.userId))
      await drainExports(deps, user.userId, DRAIN)

      expect((await runRow(run.id)).status).toBe('cancelled')
      expect((await itemsOf(run.id)).filter((i) => i.status === 'pending')).toHaveLength(0)
      expect(drive.count('createDoc')).toBe(0)
    })
  })

  describe('other transitions', () => {
    it('cancel does not overwrite a run that finished after it was read', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await drainExports(deps, user.userId, DRAIN)
      expect((await runRow(run.id)).status).toBe('finished')
      expect(await cancelRun(db, user.userId, run.id)).toMatchObject({ status: 'finished' })
    })

    it('retry on a cancelled run puts no item back to pending', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      drive.failNext('createDoc', new DriveError('bad_request', 400, 'x'))
      await drainExports(deps, user.userId, DRAIN)
      expect((await itemsOf(run.id))[0].status).toBe('failed')
      // A run cancelled with a failed item in it (as a cancel landing after the failure leaves it).
      await db.update(exportRuns).set({ status: 'cancelled' }).where(eq(exportRuns.id, run.id))
      const r = await retryRun(db, user.userId, run.id)
      expect(r).toMatchObject({ ok: true, run: { status: 'cancelled' } })
      expect(await db.select().from(exportItems)
        .where(and(eq(exportItems.runId, run.id), eq(exportItems.status, 'pending')))).toHaveLength(0)
    })
  })
})

describe('items left open under a cancelled run', () => {
  beforeEach(async () => {
    ;({ db, close, drive, deps } = await setupExport())
    user = await seedDefaultUser(db)
    await seedConnection(db, user.userId, { defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive })
  })
  afterEach(async () => { await close() })

  it('the next drain closes pending and stranded running items of a cancelled run', async () => {
    await seedLecture(db, { deviceId: user.deviceId })
    await seedLecture(db, { deviceId: user.deviceId })
    const run = await start({ kind: 'bulk', mode: 'mirror' })
    await prepareRun(deps, run)
    const [a, b] = await itemsOf(run.id)
    // As a disconnect that cancelled the run between its own two statements, with b's worker gone.
    await db.update(exportRuns).set({ status: 'cancelled' }).where(eq(exportRuns.id, run.id))
    await db.update(exportItems).set({ status: 'running', updatedAt: new Date(Date.now() - STRANDED_AFTER_MS - 1000) })
      .where(eq(exportItems.id, b.id))
    await drainExports(deps, user.userId, DRAIN)

    const items = await itemsOf(run.id)
    expect(items.map((i) => [i.id === a.id ? 'a' : 'b', i.status, i.errorCode]).sort())
      .toEqual([['a', 'skipped', 'cancelled'], ['b', 'skipped', 'cancelled']])
    expect(drive.count('createDoc')).toBe(0)
  })
})
