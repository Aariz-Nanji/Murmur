import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { exportItems, exportRuns } from '@/db/schema'
import type { Database } from '@/db/client'
import type { ExportDeps } from '@/export/deps'
import { createRun } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import { listRuns, retryRun, runItems, runSummary } from '@/export/run'
import { STRANDED_AFTER_MS } from '@/notes/job'
import { setupExport, seedDefaultUser, seedConnection, seedLecture, type SeededUser } from './helpers/export'

/**
 * Reviewer item 3: a worker killed mid-item leaves its item `running`. Only a drain reclaims it,
 * and only under a `running` run; once the run is terminal the apps stop polling and no drain
 * ever comes. Reading the run settles such items, so what the apps see is final and consistent.
 */

let db: Database
let close: () => Promise<void>
let deps: ExportDeps
let user: SeededUser

const itemsOf = (runId: string) => db.select().from(exportItems).where(eq(exportItems.runId, runId))
const longAgo = () => new Date(Date.now() - STRANDED_AFTER_MS - 1000)

async function runWithStrandedItem(status: 'cancelled' | 'failed', stranded = true) {
  await seedLecture(db, { deviceId: user.deviceId })
  await seedLecture(db, { deviceId: user.deviceId })
  const r = await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror' })
  if (!r.ok) throw new Error(r.error)
  await prepareRun(deps, r.run)
  const [a, b] = await itemsOf(r.run.id)
  await db.update(exportItems).set({ status: 'running', updatedAt: stranded ? longAgo() : new Date() }).where(eq(exportItems.id, a.id))
  await db.update(exportItems).set({ status: 'done', outcome: 'created' }).where(eq(exportItems.id, b.id))
  await db.update(exportRuns).set({ status, finishedAt: new Date() }).where(eq(exportRuns.id, r.run.id))
  return { run: r.run, a }
}

describe('items stranded by a dead worker under a terminal run', () => {
  beforeEach(async () => {
    ;({ db, close, deps } = await setupExport())
    user = await seedDefaultUser(db)
    await seedConnection(db, user.userId, { defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive: deps.drive as never })
  })
  afterEach(async () => { await close() })

  it('under a cancelled run, reading the run closes them as skipped/cancelled', async () => {
    const { run, a } = await runWithStrandedItem('cancelled')
    expect(await runSummary(db, user.userId, run.id))
      .toMatchObject({ status: 'cancelled', nextPollMs: null, counts: { total: 2, running: 0, done: 1, skipped: 1 } })
    expect((await itemsOf(run.id)).find((i) => i.id === a.id)).toMatchObject({ status: 'skipped', errorCode: 'cancelled' })
  })

  it('under a failed run, they become failed, so "Try again" picks them up', async () => {
    const { run, a } = await runWithStrandedItem('failed')
    const [summary] = await listRuns(db, user.userId)
    expect(summary).toMatchObject({ id: run.id, counts: { running: 0, failed: 1 } })
    expect((await itemsOf(run.id)).find((i) => i.id === a.id)).toMatchObject({ status: 'failed', errorCode: 'unknown' })
    expect(await retryRun(db, user.userId, run.id)).toMatchObject({ ok: true, run: { status: 'running', counts: { pending: 1 } } })
  })

  it('the items list settles them too', async () => {
    const { run } = await runWithStrandedItem('cancelled')
    const items = await runItems(db, user.userId, run.id, 'all')
    expect(items!.map((i) => i.status).sort()).toEqual(['done', 'skipped'])
  })

  it('leaves an item alone while its lease is still current: its worker may still be writing', async () => {
    const { run, a } = await runWithStrandedItem('cancelled', false)
    await runSummary(db, user.userId, run.id)
    expect((await itemsOf(run.id)).find((i) => i.id === a.id)).toMatchObject({ status: 'running' })
  })
})
