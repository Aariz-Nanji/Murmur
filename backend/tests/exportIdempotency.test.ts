import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { and, eq } from 'drizzle-orm'
import { captureExports, exportItems, exportRuns } from '@/db/schema'
import type { Database } from '@/db/client'
import { DriveError, DOC_MIME } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { ExportDeps } from '@/export/deps'
import { exportOne, exportsForCapture } from '@/export/records'
import { createRun } from '@/export/runs'
import { drainExports } from '@/export/run'
import {
  setupExport, seedDefaultUser, seedConnection, seedLecture, addNote, type SeededUser,
} from './helpers/export'

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let deps: ExportDeps
let user: SeededUser
let accountId: string

beforeEach(async () => {
  ;({ db, close, drive, deps } = await setupExport())
  user = await seedDefaultUser(db)
  const { connection } = await seedConnection(db, user.userId, {
    defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive,
  })
  accountId = connection.googleAccountId
})
afterEach(async () => { await close() })

const docsFor = (captureId: string) =>
  [...drive.files.values()].filter((f) => f.mimeType === DOC_MIME && f.appProperties.murmurCaptureId === captureId)

async function one(captureId: string, over: Partial<Parameters<typeof exportOne>[1]> = {}) {
  return exportOne(deps, {
    userId: user.userId, googleAccountId: accountId, captureId, parentDriveFolderId: 'drv-default',
    name: 'Doc', html: '<p>v1</p>', hash: 'h1', noteId: null, exportItemId: 'item', ...over,
  })
}

/**
 * Wraps the database so the next `insert` into `capture_exports` throws, as a crash between the
 * Drive create and the record write would look to the next attempt.
 */
function failNextRecordWrite(): void {
  let armed = true
  // The record is written inside a transaction, so the handle a transaction hands out is wrapped too.
  const wrap = <T extends object>(real: T): T => new Proxy(real, {
    get(target, prop, receiver) {
      if (prop === 'insert') {
        return (table: unknown) => {
          if (armed && table === captureExports) {
            armed = false
            throw new Error('simulated crash before the record write')
          }
          return (target as unknown as Database).insert(table as never)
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
  deps.db = wrap(db)
}

describe('exportOne', () => {
  it('creates once, with appProperties, then reports unchanged with no Drive write', async () => {
    const c = await seedLecture(db, { deviceId: user.deviceId })
    const first = await one(c.id)
    expect(first.outcome).toBe('created')
    const [doc] = docsFor(c.id)
    expect(doc.parents).toEqual(['drv-default'])
    expect(doc.appProperties).toEqual({
      murmurUserId: user.userId, murmurCaptureId: c.id, murmurParentId: 'drv-default',
    })

    const writesBefore = drive.count('createDoc') + drive.count('updateDoc')
    const second = await one(c.id)
    expect(second).toMatchObject({ fileId: first.fileId, outcome: 'unchanged' })
    expect(drive.count('createDoc') + drive.count('updateDoc')).toBe(writesBefore)
  })

  it('updates in place, keeping the id, when the content changes', async () => {
    const c = await seedLecture(db, { deviceId: user.deviceId })
    const first = await one(c.id)
    const second = await one(c.id, { html: '<p>v2</p>', hash: 'h2' })
    expect(second).toMatchObject({ fileId: first.fileId, outcome: 'updated' })
    expect(drive.files.get(first.fileId)?.html).toBe('<p>v2</p>')
    expect(docsFor(c.id)).toHaveLength(1)
    const [record] = await exportsForCapture(db, user.userId, c.id)
    expect(record.contentHash).toBe('h2')
  })

  it('updates a Doc the person moved where it now is, without moving it back', async () => {
    const c = await seedLecture(db, { deviceId: user.deviceId })
    const first = await one(c.id)
    drive.files.get(first.fileId)!.parents = ['somewhere-else']
    const second = await one(c.id, { html: '<p>v2</p>', hash: 'h2' })
    expect(second).toMatchObject({ fileId: first.fileId, outcome: 'updated' })
    expect(drive.files.get(first.fileId)?.parents).toEqual(['somewhere-else'])
  })

  it('upload then crash: the retry adopts the file through appProperties and makes no second Doc', async () => {
    const c = await seedLecture(db, { deviceId: user.deviceId })
    failNextRecordWrite()
    await expect(one(c.id)).rejects.toThrow('simulated crash')
    expect(docsFor(c.id)).toHaveLength(1)

    const retry = await one(c.id)
    expect(retry.outcome).toBe('adopted')
    expect(docsFor(c.id)).toHaveLength(1)
    expect(drive.count('createDoc')).toBe(1)
    const records = await exportsForCapture(db, user.userId, c.id)
    expect(records).toHaveLength(1)
    expect(records[0].driveFileId).toBe(retry.fileId)
  })

  it('recreates a Doc that was trashed or deleted, and says so', async () => {
    const c = await seedLecture(db, { deviceId: user.deviceId })
    const first = await one(c.id)
    drive.trash(first.fileId)
    const second = await one(c.id)
    expect(second.outcome).toBe('recreated')
    expect(second.fileId).not.toBe(first.fileId)

    drive.remove(second.fileId)
    const third = await one(c.id)
    expect(third.outcome).toBe('recreated')
    const [record] = await exportsForCapture(db, user.userId, c.id)
    expect(record.driveFileId).toBe(third.fileId)
  })

  it('never recreates on a 403 or a 5xx', async () => {
    const c = await seedLecture(db, { deviceId: user.deviceId })
    await one(c.id)
    drive.failNext('getFile', new DriveError('no_access', 403, 'x', 'insufficientFilePermissions'))
    await expect(one(c.id, { hash: 'h2' })).rejects.toBeInstanceOf(DriveError)
    drive.failNext('getFile', new DriveError('unavailable', 503, 'x'))
    await expect(one(c.id, { hash: 'h2' })).rejects.toBeInstanceOf(DriveError)
    expect(drive.count('createDoc')).toBe(1)
  })

  it('a different destination is a separate Doc, and the first is left alone', async () => {
    drive.seedFolder('drv-revision', 'Revision')
    const c = await seedLecture(db, { deviceId: user.deviceId })
    const home = await one(c.id)
    const away = await one(c.id, { parentDriveFolderId: 'drv-revision' })
    expect(away.outcome).toBe('created')
    expect(away.fileId).not.toBe(home.fileId)
    expect(drive.files.get(home.fileId)?.html).toBe('<p>v1</p>')
    expect(await exportsForCapture(db, user.userId, c.id)).toHaveLength(2)
  })

  it('the documented residual window: a lagging search can let a duplicate through, and the next export keeps the oldest and logs the rest', async () => {
    const c = await seedLecture(db, { deviceId: user.deviceId })
    drive.searchLag = true
    failNextRecordWrite()
    await expect(one(c.id)).rejects.toThrow()
    // Search cannot see the just-created file, so the retry creates a second one.
    const retry = await one(c.id)
    expect(retry.outcome).toBe('created')
    expect(docsFor(c.id)).toHaveLength(2)

    // Once search catches up, an export with no record adopts the oldest and reports the other.
    drive.searchLag = false
    await db.delete(captureExports).where(eq(captureExports.captureId, c.id))
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const third = await one(c.id)
    const oldest = docsFor(c.id).sort((a, b) => a.createdTime.localeCompare(b.createdTime))[0]
    expect(third).toMatchObject({ outcome: 'adopted', fileId: oldest.id })
    expect(third.duplicates).toEqual([retry.fileId])
    expect(warn).toHaveBeenCalled()
    expect(docsFor(c.id)).toHaveLength(2)   // nothing deleted
    warn.mockRestore()
  })

  it('exportsForCapture is scoped to the user', async () => {
    const c = await seedLecture(db, { deviceId: user.deviceId })
    await one(c.id)
    expect(await exportsForCapture(db, '00000000-0000-4000-8000-000000000000', c.id)).toEqual([])
  })
})

describe('retry safety through the runner', () => {
  it('a crash after upload, then a timeout, then a retry: one Doc per lecture, the right outcomes', async () => {
    const a = await seedLecture(db, { deviceId: user.deviceId, title: 'A' })
    const b = await seedLecture(db, { deviceId: user.deviceId, title: 'B' })
    const created = await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror' })
    if (!created.ok) throw new Error(created.error)

    // First drain: A's record write crashes after its upload; B's create times out.
    failNextRecordWrite()
    const realCreate = drive.createDoc.bind(drive)
    let bTimedOut = false
    drive.createDoc = async (token, args) => {
      if (args.appProperties.murmurCaptureId === b.id && !bTimedOut) {
        bTimedOut = true
        throw new DriveError('unavailable', 0, 'timeout')
      }
      return realCreate(token, args)
    }
    await drainExports(deps, user.userId, { budgetMs: 60_000, itemReserveMs: 0 })
    deps.db = db
    // Make anything pending due now and run again until finished.
    for (let i = 0; i < 5; i++) {
      await db.update(exportItems).set({ nextAttemptAt: new Date(0) }).where(eq(exportItems.status, 'pending'))
      const r = await drainExports(deps, user.userId, { budgetMs: 60_000, itemReserveMs: 0 })
      if (r.active === 0) break
    }
    expect(docsFor(a.id)).toHaveLength(1)
    expect(docsFor(b.id)).toHaveLength(1)
    const items = await db.select().from(exportItems).where(eq(exportItems.runId, created.run.id))
    expect(items.every((i) => i.status === 'done')).toBe(true)
    const byCapture = Object.fromEntries(items.map((i) => [i.captureId, i.outcome]))
    expect(byCapture[a.id]).toBe('adopted')
    expect(byCapture[b.id]).toBe('created')
    const [run] = await db.select().from(exportRuns).where(eq(exportRuns.id, created.run.id))
    expect(run.status).toBe('finished')
  })

  it('a partial upload that timed out but did land is adopted, not duplicated', async () => {
    const a = await seedLecture(db, { deviceId: user.deviceId })
    const created = await createRun(deps, user.userId, user.deviceId, { kind: 'single', captureId: a.id })
    if (!created.ok) throw new Error(created.error)
    // The create lands in Drive but the response is lost: simulate by creating the file the way
    // Murmur would, then failing the create call itself.
    await drive.createDoc('t', {
      name: 'x', parentId: 'drv-default', html: '<p>partial</p>',
      appProperties: { murmurUserId: user.userId, murmurCaptureId: a.id, murmurParentId: 'drv-default' },
    })
    drive.calls.length = 0
    await drainExports(deps, user.userId, { budgetMs: 60_000, itemReserveMs: 0 })
    expect(drive.count('createDoc')).toBe(0)
    expect(docsFor(a.id)).toHaveLength(1)
    const [item] = await db.select().from(exportItems)
      .where(and(eq(exportItems.runId, created.run.id), eq(exportItems.captureId, a.id)))
    expect(item.outcome).toBe('adopted')
  })

  it('a new note version updates the same Doc on the next export', async () => {
    const a = await seedLecture(db, { deviceId: user.deviceId })
    const r1 = await createRun(deps, user.userId, user.deviceId, { kind: 'single', captureId: a.id })
    if (!r1.ok) throw new Error(r1.error)
    await drainExports(deps, user.userId, { budgetMs: 60_000, itemReserveMs: 0 })
    const [doc] = docsFor(a.id)
    await addNote(db, a.id, { summary: 'A newer, better summary.' }, new Date('2026-09-03T10:00:00Z'))
    const r2 = await createRun(deps, user.userId, user.deviceId, { kind: 'single', captureId: a.id })
    if (!r2.ok) throw new Error(r2.error)
    await drainExports(deps, user.userId, { budgetMs: 60_000, itemReserveMs: 0 })
    expect(docsFor(a.id)).toHaveLength(1)
    expect(drive.files.get(doc.id)?.html).toContain('A newer, better summary.')
    const [item] = await db.select().from(exportItems).where(eq(exportItems.runId, r2.run.id))
    expect(item.outcome).toBe('updated')
  })
})
