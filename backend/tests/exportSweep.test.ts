import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { exportItems, exportRuns } from '@/db/schema'
import type { Database } from '@/db/client'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { ExportDeps } from '@/export/deps'
import { createRun } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import { cancelRun, drainExports, sweepExports } from '@/export/run'
import { handleSweepExports } from '@/export/http'
import { STRANDED_AFTER_MS } from '@/notes/job'
import {
  setupExport, seedDefaultUser, seedUser, seedConnection, seedLecture, request, type SeededUser,
} from './helpers/export'

/**
 * Review round 3, item 5: an active run whose worker dies, with no app open to call the drain,
 * stays `running` until an app next opens. The sweep is the scheduled drain that closes that gap.
 * It is written and tested here and deliberately not scheduled (see `handleSweepExports`).
 */

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let deps: ExportDeps
let user: SeededUser

const SWEEP = { budgetMs: 60_000, itemReserveMs: 0 }
const SECRET = 'test-cron-secret'
const runRow = async (runId: string) => (await db.select().from(exportRuns).where(eq(exportRuns.id, runId)))[0]
const itemsOf = (runId: string) => db.select().from(exportItems).where(eq(exportItems.runId, runId))
const longAgo = () => new Date(Date.now() - STRANDED_AFTER_MS - 1000)
const docs = () => [...drive.files.values()].filter((f) => f.mimeType === 'application/vnd.google-apps.document')

/** A prepared bulk run of `who`'s whose one item a worker claimed and then died on. */
async function runWithDeadWorker(who: SeededUser, claimedAt: Date) {
  await seedLecture(db, { deviceId: who.deviceId })
  const r = await createRun(deps, who.userId, who.deviceId, { kind: 'bulk', mode: 'mirror' })
  if (!r.ok) throw new Error(r.error)
  await prepareRun(deps, r.run)
  await db.update(exportItems).set({ status: 'running', version: 1, updatedAt: claimedAt }).where(eq(exportItems.runId, r.run.id))
  return r.run
}

const sweepRequest = (authorization?: string) => new Request('https://example.test/api/exports/sweep', {
  method: 'GET', headers: authorization ? { authorization } : {},
})

describe('the scheduled export sweep', () => {
  let savedSecret: string | undefined
  beforeEach(async () => {
    ;({ db, close, drive, deps } = await setupExport())
    user = await seedDefaultUser(db)
    await seedConnection(db, user.userId, { defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive })
    savedSecret = process.env.CRON_SECRET
    delete process.env.CRON_SECRET
  })
  afterEach(async () => {
    if (savedSecret === undefined) delete process.env.CRON_SECRET
    else process.env.CRON_SECRET = savedSecret
    await close()
  })

  it('today, without it: a run whose worker died stays running, with its item, until someone drains', async () => {
    const run = await runWithDeadWorker(user, longAgo())
    // No app is open, so nothing calls the drain. Nothing else moves the run.
    expect((await runRow(run.id)).status).toBe('running')
    expect((await itemsOf(run.id))[0].status).toBe('running')
    // The next drain, whenever an app opens, reclaims the item and finishes. Nothing was lost.
    await drainExports(deps, user.userId, SWEEP)
    expect((await runRow(run.id)).status).toBe('finished')
    expect(docs()).toHaveLength(1)
  })

  it('reclaims an item whose lease has expired and finishes the run, with no app asking', async () => {
    const run = await runWithDeadWorker(user, longAgo())
    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 1, steps: 1, active: 0, errors: 0 })
    expect((await runRow(run.id)).status).toBe('finished')
    expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'done', outcome: 'created' })
    expect(docs()).toHaveLength(1)
  })

  it('leaves an item alone while its lease is current: its worker may still be writing', async () => {
    const run = await runWithDeadWorker(user, new Date())
    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 1, steps: 0, active: 1, errors: 0 })
    expect((await runRow(run.id)).status).toBe('running')
    expect((await itemsOf(run.id))[0].status).toBe('running')
    expect(docs()).toHaveLength(0)
  })

  it('works every user who has a run, each with their own token', async () => {
    const other = await seedUser(db, 'Other')
    await seedConnection(db, other.userId, { defaultFolder: { driveFolderId: 'drv-other', name: 'Other Notes' }, drive })
    const mine = await runWithDeadWorker(user, longAgo())
    const theirs = await runWithDeadWorker(other, longAgo())

    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 2, steps: 2, active: 0, errors: 0 })
    expect((await runRow(mine.id)).status).toBe('finished')
    expect((await runRow(theirs.id)).status).toBe('finished')
    const creates = drive.calls.filter((c) => c.method === 'createDoc')
    expect(creates.map((c) => c.accessToken.includes(user.userId)).sort()).toEqual([false, true])
    expect(creates.some((c) => c.accessToken.includes(other.userId))).toBe(true)
  })

  it('settles what a dead worker left under a cancelled run nobody reads', async () => {
    const run = await runWithDeadWorker(user, longAgo())
    await db.update(exportRuns).set({ status: 'cancelled', finishedAt: new Date() }).where(eq(exportRuns.id, run.id))
    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 0, steps: 0, active: 0, errors: 0 })
    expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'skipped', errorCode: 'cancelled' })
    expect(docs()).toHaveLength(0)
  })

  it('does nothing to a cancelled run, and nothing when there is no work', async () => {
    await seedLecture(db, { deviceId: user.deviceId })
    const r = await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror' })
    if (!r.ok) throw new Error(r.error)
    await prepareRun(deps, r.run)
    await cancelRun(db, user.userId, r.run.id)
    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 0, steps: 0, active: 0, errors: 0 })
    expect(docs()).toHaveLength(0)
  })

  it('one user\'s failure is counted and does not stop the others', async () => {
    const other = await seedUser(db, 'Other')
    await seedConnection(db, other.userId, { defaultFolder: { driveFolderId: 'drv-other', name: 'Other Notes' }, drive })
    await runWithDeadWorker(user, longAgo())
    const theirs = await runWithDeadWorker(other, longAgo())
    const failing: ExportDeps = {
      ...deps,
      drive: new Proxy(drive, {
        get(target, key) {
          if (key === 'findByAppProperties') {
            return async (token: string, ...rest: unknown[]) => {
              if (token.includes(user.userId)) throw new TypeError('simulated crash')
              return (target.findByAppProperties as (...a: unknown[]) => unknown).call(target, token, ...rest)
            }
          }
          const value = Reflect.get(target, key)
          return typeof value === 'function' ? value.bind(target) : value
        },
      }),
    }
    const result = await sweepExports(failing, SWEEP)
    expect(result.users).toBe(2)
    expect((await runRow(theirs.id)).status).toBe('finished')
  })

  describe('GET /api/exports/sweep', () => {
    it('refuses everyone while CRON_SECRET is unset, and never builds the deps', async () => {
      let built = 0
      const res = await handleSweepExports(sweepRequest('Bearer anything'), () => { built += 1; return deps })
      expect(res.status).toBe(503)
      expect(await res.json()).toEqual({ error: 'not_configured', detail: 'CRON_SECRET' })
      expect(built).toBe(0)
    })

    it('refuses a missing or wrong secret, and a device key, before anything is read or claimed', async () => {
      process.env.CRON_SECRET = SECRET
      const run = await runWithDeadWorker(user, longAgo())
      let built = 0
      const factory = () => { built += 1; return deps }
      for (const authorization of [undefined, 'Bearer wrong', SECRET, `Bearer ${SECRET}x`, `bearer ${SECRET}`, `Bearer ${user.key}`]) {
        const res = await handleSweepExports(sweepRequest(authorization), factory)
        expect(res.status).toBe(401)
        expect(await res.json()).toEqual({ error: 'unauthorized', reason: 'invalid_cron_secret' })
      }
      expect(built).toBe(0)
      expect((await runRow(run.id)).status).toBe('running')
    })

    it('sweeps with the secret, and reports counts and nothing else', async () => {
      process.env.CRON_SECRET = SECRET
      const run = await runWithDeadWorker(user, longAgo())
      const res = await handleSweepExports(sweepRequest(`Bearer ${SECRET}`), deps)
      expect(res.status).toBe(200)
      expect(await res.json()).toMatchObject({ users: 1, active: 0, errors: 0 })
      expect((await runRow(run.id)).status).toBe('finished')
    })

    it('passes on a configuration refusal from the deps factory', async () => {
      process.env.CRON_SECRET = SECRET
      const refusal = Response.json({ error: 'not_configured', detail: 'GOOGLE_CLIENT_ID' }, { status: 503 })
      expect(await handleSweepExports(sweepRequest(`Bearer ${SECRET}`), () => refusal)).toBe(refusal)
    })

    it('the route answers GET only, and is not open on a deployment without the secret', async () => {
      const route = await import('@/app/api/exports/sweep/route')
      expect(Object.keys(route).sort()).toEqual(['GET', 'maxDuration'])
      const res = await route.GET(request('/api/exports/sweep', 'GET', user.key))
      expect(res.status).toBe(503)
    })
  })
})
