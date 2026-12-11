import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { and, eq, inArray } from 'drizzle-orm'
import { exportItems, exportRuns } from '@/db/schema'
import type { Database } from '@/db/client'
import { DriveError } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { ExportDeps } from '@/export/deps'
import { createRun, type ExportRequest } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import { drainExports, retryRun } from '@/export/run'
import { setupExport, seedDefaultUser, seedConnection, seedLecture, type SeededUser } from './helpers/export'

/**
 * Reviewer item 4: "Try again" decided the run's next status from the run as it read it at the
 * start, after resetting items in a separate step. A drain finishing the run in between, or the
 * one-active-bulk index refusing the reopen (409), left the reset items pending under a run
 * nothing would ever work again.
 */

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let deps: ExportDeps
let user: SeededUser

const DRAIN = { budgetMs: 60_000, itemReserveMs: 0 }
const runRow = async (runId: string) => (await db.select().from(exportRuns).where(eq(exportRuns.id, runId)))[0]
const openItems = (runId: string) => db.select().from(exportItems)
  .where(and(eq(exportItems.runId, runId), inArray(exportItems.status, ['pending', 'running'])))

async function start(req: ExportRequest) {
  const r = await createRun(deps, user.userId, user.deviceId, req)
  if (!r.ok) throw new Error(`createRun: ${r.error}`)
  return r.run
}

/** `db`, except that its first `transaction` first awaits `before`. */
function withBeforeFirstTransaction(before: () => Promise<unknown>): Database {
  let fired = false
  return new Proxy(db, {
    get(target, key) {
      if (key === 'transaction' && !fired) {
        return async (...args: Parameters<Database['transaction']>) => {
          fired = true
          await before()
          return target.transaction(...args)
        }
      }
      const value = Reflect.get(target, key)
      return typeof value === 'function' ? value.bind(target) : value
    },
  })
}

describe('"Try again" racing a finish or the bulk index', () => {
  beforeEach(async () => {
    ;({ db, close, drive, deps } = await setupExport())
    user = await seedDefaultUser(db)
    await seedConnection(db, user.userId, { defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive })
  })
  afterEach(async () => { await close() })

  it('a drain that finishes the run during the retry does not strand the reset items', async () => {
    await seedLecture(db, { deviceId: user.deviceId })
    await seedLecture(db, { deviceId: user.deviceId })
    const run = await start({ kind: 'bulk', mode: 'mirror' })
    await prepareRun(deps, run)
    drive.failNext('createDoc', new DriveError('bad_request', 400, 'x'))
    // One item fails, the other is done; the run is left `running` (no finish yet).
    const { claimNextItem, advanceItem } = await import('@/export/run')
    for (let i = 0; i < 2; i++) await advanceItem(deps, (await claimNextItem(db, user.userId))!)
    expect((await runRow(run.id)).status).toBe('running')

    // The retry reads the run as running; a drain then finishes it before the retry writes.
    const racing = withBeforeFirstTransaction(() => drainExports(deps, user.userId, DRAIN))
    const r = await retryRun(racing, user.userId, run.id)
    expect(r.ok).toBe(true)

    const fresh = await runRow(run.id)
    const open = await openItems(run.id)
    // The reset item is open, and the run reopened so that a drain works it.
    expect(open).toHaveLength(1)
    expect(fresh.status).toBe('running')
    await drainExports(deps, user.userId, DRAIN)
    expect((await runRow(run.id)).status).toBe('finished')
  })

  it('a 409 because another bulk export is active leaves the failed items failed', async () => {
    await seedLecture(db, { deviceId: user.deviceId })
    const first = await start({ kind: 'bulk', mode: 'mirror' })
    drive.failNext('createDoc', new DriveError('bad_request', 400, 'x'))
    await drainExports(deps, user.userId, DRAIN)
    expect((await runRow(first.id)).status).toBe('finished')
    const second = await start({ kind: 'bulk', mode: 'mirror' })

    expect(await retryRun(db, user.userId, first.id))
      .toMatchObject({ ok: false, status: 409, error: 'export_in_progress', runId: second.id })
    expect(await openItems(first.id)).toHaveLength(0)
    expect((await runRow(first.id)).status).toBe('finished')
  })
})
