import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { exportItems, exportRuns } from '@/db/schema'
import type { Database } from '@/db/client'
import { DriveError } from '@/google/drive'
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
    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 1, steps: 1, active: 0, errors: 0, unreached: 0 })
    expect((await runRow(run.id)).status).toBe('finished')
    expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'done', outcome: 'created' })
    expect(docs()).toHaveLength(1)
  })

  it('leaves an item alone while its lease is current: its worker may still be writing', async () => {
    const run = await runWithDeadWorker(user, new Date())
    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 1, steps: 0, active: 1, errors: 0, unreached: 0 })
    expect((await runRow(run.id)).status).toBe('running')
    expect((await itemsOf(run.id))[0].status).toBe('running')
    expect(docs()).toHaveLength(0)
  })

  it('works every user who has a run, each with their own token', async () => {
    const other = await seedUser(db, 'Other')
    await seedConnection(db, other.userId, { defaultFolder: { driveFolderId: 'drv-other', name: 'Other Notes' }, drive })
    const mine = await runWithDeadWorker(user, longAgo())
    const theirs = await runWithDeadWorker(other, longAgo())

    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 2, steps: 2, active: 0, errors: 0, unreached: 0 })
    expect((await runRow(mine.id)).status).toBe('finished')
    expect((await runRow(theirs.id)).status).toBe('finished')
    const creates = drive.calls.filter((c) => c.method === 'createDoc')
    expect(creates.map((c) => c.accessToken.includes(user.userId)).sort()).toEqual([false, true])
    expect(creates.some((c) => c.accessToken.includes(other.userId))).toBe(true)
  })

  describe('fairness and budget', () => {
    const tokenUser = (token: string) => (token.includes(user.userId) ? 'mine' : 'theirs')
    const createdFor = () => drive.calls.filter((c) => c.method === 'createDoc').map((c) => tokenUser(c.accessToken))

    /** Two users, each with a prepared bulk run of `n` lectures; mine was created first. */
    async function twoUsers(n: number) {
      const other = await seedUser(db, 'Other')
      await seedConnection(db, other.userId, { defaultFolder: { driveFolderId: 'drv-other', name: 'Other Notes' }, drive })
      const runs: string[] = []
      for (const who of [user, other]) {
        for (let i = 0; i < n; i++) await seedLecture(db, { deviceId: who.deviceId })
        const r = await createRun(deps, who.userId, who.deviceId, { kind: 'bulk', mode: 'mirror' })
        if (!r.ok) throw new Error(r.error)
        await prepareRun(deps, r.run)
        runs.push(r.run.id)
      }
      return { other, mine: runs[0], theirs: runs[1] }
    }

    /** Every Doc upload takes `ms`, so a small budget fits exactly one step. */
    function slowUploads(ms: number) {
      const real = drive.createDoc.bind(drive)
      drive.createDoc = async (...args) => {
        await new Promise((resolve) => setTimeout(resolve, ms))
        return real(...args)
      }
    }

    it('a pass takes the users in turn, one step each, rather than one user to the end', async () => {
      const { mine, theirs } = await twoUsers(3)
      expect(await sweepExports(deps, SWEEP)).toEqual({ users: 2, steps: 6, active: 0, errors: 0, unreached: 0 })
      const order = createdFor()
      expect(order).toHaveLength(6)
      for (let i = 0; i < 6; i += 2) expect([order[i], order[i + 1]].sort()).toEqual(['mine', 'theirs'])
      expect((await runRow(mine)).status).toBe('finished')
      expect((await runRow(theirs)).status).toBe('finished')
    })

    it('when a pass only has time for one user, the next pass starts with the other', async () => {
      await twoUsers(3)
      slowUploads(80)
      const tight = { budgetMs: 40, itemReserveMs: 0 }
      expect(await sweepExports(deps, tight)).toMatchObject({ users: 1, steps: 1, unreached: 1 })
      expect(await sweepExports(deps, tight)).toMatchObject({ users: 1, steps: 1, unreached: 1 })
      expect(createdFor().sort()).toEqual(['mine', 'theirs'])
      // And so on: four more single-step passes finish both, three each.
      for (let i = 0; i < 4; i++) await sweepExports(deps, tight)
      expect(createdFor().filter((u) => u === 'mine')).toHaveLength(3)
      expect(createdFor().filter((u) => u === 'theirs')).toHaveLength(3)
    })

    it('a user with nothing due does not hold the front of the queue against the others', async () => {
      const { mine, theirs } = await twoUsers(1)
      // My one item is held by a worker whose lease is current: nothing of mine is due.
      await db.update(exportItems).set({ status: 'running', version: 1, updatedAt: new Date() }).where(eq(exportItems.runId, mine))
      expect(await sweepExports(deps, SWEEP)).toEqual({ users: 2, steps: 1, active: 1, errors: 0, unreached: 0 })
      expect((await runRow(theirs)).status).toBe('finished')
      expect((await runRow(mine)).status).toBe('running')
    })

    it('starts no step with less than the reserve left, and overruns the budget by at most one step', async () => {
      await twoUsers(3)
      slowUploads(80)
      // Nothing fits: the reserve is the whole budget and some of it is already gone.
      expect(await sweepExports(deps, { budgetMs: 0, itemReserveMs: 1 })).toMatchObject({ users: 0, steps: 0, unreached: 2, active: 2 })
      expect(createdFor()).toHaveLength(0)
      const startedAt = Date.now()
      expect(await sweepExports(deps, { budgetMs: 200, itemReserveMs: 0 })).toMatchObject({ errors: 0 })
      const took = Date.now() - startedAt
      const made = createdFor().length
      expect(made).toBeGreaterThanOrEqual(2)
      expect(made).toBeLessThanOrEqual(4)
      expect(took).toBeLessThan(200 + 80 + 400)
    })

    it('a run whose prepare keeps failing is tried once per pass and does not block the user\'s items', async () => {
      const { mine } = await twoUsers(1)
      const lecture = await seedLecture(db, { deviceId: user.deviceId })
      const single = await createRun(deps, user.userId, user.deviceId, { kind: 'single', captureId: lecture.id, destination: 'root' })
      if (!single.ok) throw new Error(single.error)
      const realGet = drive.getFile.bind(drive)
      let rootLooks = 0
      drive.getFile = async (token, id) => {
        if (id === 'root') { rootLooks += 1; throw new DriveError('unavailable', 503, 'x') }
        return realGet(token, id)
      }
      const result = await sweepExports(deps, SWEEP)
      expect(result.errors).toBe(0)
      expect(rootLooks).toBe(1)
      expect((await runRow(single.run.id)).status).toBe('pending')
      expect((await runRow(mine)).status).toBe('finished')
    })
  })

  it('settles what a dead worker left under a cancelled run nobody reads', async () => {
    const run = await runWithDeadWorker(user, longAgo())
    await db.update(exportRuns).set({ status: 'cancelled', finishedAt: new Date() }).where(eq(exportRuns.id, run.id))
    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 0, steps: 0, active: 0, errors: 0, unreached: 0 })
    expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'skipped', errorCode: 'cancelled' })
    expect(docs()).toHaveLength(0)
  })

  it('does nothing to a cancelled run, and nothing when there is no work', async () => {
    await seedLecture(db, { deviceId: user.deviceId })
    const r = await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror' })
    if (!r.ok) throw new Error(r.error)
    await prepareRun(deps, r.run)
    await cancelRun(db, user.userId, r.run.id)
    expect(await sweepExports(deps, SWEEP)).toEqual({ users: 0, steps: 0, active: 0, errors: 0, unreached: 0 })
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
      expect(await res.json()).toMatchObject({ users: 1, active: 0, errors: 0, unreached: 0 })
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
