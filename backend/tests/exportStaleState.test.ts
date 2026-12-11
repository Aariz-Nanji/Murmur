import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { exportItems, exportRuns, googleConnections } from '@/db/schema'
import type { Database } from '@/db/client'
import { DriveError } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { FakeGoogleOAuth } from '@/google/fakeOAuth'
import { accessTokenFor, disconnect, resumePausedRuns } from '@/google/connection'
import type { ExportDeps } from '@/export/deps'
import { createRun } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import { advanceItem, claimNextItem, drainExports, retryRun } from '@/export/run'
import {
  setupExport, seedDefaultUser, seedConnection, seedLecture, interceptCall, refreshTokenOf, revokeGrant,
  type SeededUser,
} from './helpers/export'

/**
 * Decisions made from a connection or a run as it was read earlier, outside the transaction that
 * acts on them (review round 3, findings 1 and 2, and the same fault in prepare and the Picker).
 */

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let oauth: FakeGoogleOAuth
let deps: ExportDeps
let user: SeededUser
let connectionId: string

const DRAIN = { budgetMs: 60_000, itemReserveMs: 0 }
const runRow = async (runId: string) => (await db.select().from(exportRuns).where(eq(exportRuns.id, runId)))[0]
const itemsOf = (runId: string) => db.select().from(exportItems).where(eq(exportItems.runId, runId))
const connectionRow = async () => (await db.select().from(googleConnections).where(eq(googleConnections.userId, user.userId)))[0]

async function startPrepared() {
  const r = await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror' })
  if (!r.ok) throw new Error(`createRun: ${r.error}`)
  await prepareRun(deps, r.run)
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

/** As the person connecting the same account again: the connection is active, paused runs resume. */
async function reconnectSameAccount() {
  oauth.invalidRefreshTokens.delete(refreshTokenOf(user.userId))
  await db.update(googleConnections).set({ status: 'active', lastError: null }).where(eq(googleConnections.id, connectionId))
  await resumePausedRuns(db, user.userId)
}

/** A run that failed as a whole (a full Drive), with its one item failed. */
async function failedRun() {
  const run = await startPrepared()
  drive.failNext('createDoc', new DriveError('storage_full', 403, 'full'))
  await drainExports(deps, user.userId, DRAIN)
  expect((await runRow(run.id)).status).toBe('failed')
  return run
}

describe('decisions from stale connection or run state', () => {
  beforeEach(async () => {
    ;({ db, close, drive, oauth, deps } = await setupExport())
    user = await seedDefaultUser(db)
    const { connection } = await seedConnection(db, user.userId, {
      defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive,
    })
    connectionId = connection.id
    await seedLecture(db, { deviceId: user.deviceId })
  })
  afterEach(async () => { await close() })

  describe('finding 1: a worker that saw the connection lost, acting after a reconnect', () => {
    it('does not pause the runs of an account that has been reconnected since', async () => {
      const run = await startPrepared()
      const item = (await claimNextItem(db, user.userId))!

      // This worker is past its run check and between two Drive calls when another worker's
      // refresh is refused: the connection is marked and the run paused.
      interceptCall(drive, 'findByAppProperties', 1, async () => {
        revokeGrant(oauth, user.userId, connectionId)
        expect(await accessTokenFor(deps, user.userId)).toEqual({ ok: false, code: 'needs_reconnect' })
        expect((await runRow(run.id)).status).toBe('paused_reconnect')
      })
      // It then finds the connection unusable. Before it acts on that, the person reconnects.
      const racing = withBeforeFirstTransaction(reconnectSameAccount)
      await advanceItem({ ...deps, db: racing }, item)

      expect((await connectionRow()).status).toBe('active')
      // The run the reconnect resumed is still running, and the item is handed back, uncounted.
      expect((await runRow(run.id)).status).toBe('running')
      expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'pending', attempts: 0 })

      await drainExports(deps, user.userId, DRAIN)
      expect((await runRow(run.id)).status).toBe('finished')
    })

    it('still pauses them while the connection does need reconnecting', async () => {
      const run = await startPrepared()
      revokeGrant(oauth, user.userId, connectionId)
      await drainExports(deps, user.userId, DRAIN)
      expect((await runRow(run.id)).status).toBe('paused_reconnect')
      expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'pending', attempts: 0 })
    })

    it('prepare does not pause its run on an account that has been reconnected since', async () => {
      const r = await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror' })
      if (!r.ok) throw new Error(r.error)
      // The connection was marked before this drain started, so prepare's token read just says so.
      await db.update(googleConnections).set({ status: 'needs_reconnect' }).where(eq(googleConnections.id, connectionId))
      const racing = withBeforeFirstTransaction(reconnectSameAccount)
      const outcome = await prepareRun({ ...deps, db: racing }, r.run)

      expect(outcome).toBe('pending')
      expect((await runRow(r.run.id)).status).toBe('pending')
      await drainExports(deps, user.userId, DRAIN)
      expect((await runRow(r.run.id)).status).toBe('finished')
    })

    it('a resume does nothing while the connection still needs reconnecting', async () => {
      const run = await startPrepared()
      revokeGrant(oauth, user.userId, connectionId)
      await drainExports(deps, user.userId, DRAIN)
      expect(await resumePausedRuns(db, user.userId)).toBe(0)
      expect((await runRow(run.id)).status).toBe('paused_reconnect')
    })
  })

  describe('finding 2: "Try again" after the connection changed', () => {
    it('does not reopen a run after a disconnect', async () => {
      const run = await failedRun()
      await disconnect(deps, user.userId)

      expect(await retryRun(db, user.userId, run.id)).toEqual({ ok: false, status: 409, error: 'not_connected' })
      expect((await runRow(run.id)).status).toBe('failed')
      expect((await itemsOf(run.id)).map((i) => i.status)).toEqual(['failed'])
    })

    it('does not reopen a run started against another Google account', async () => {
      const run = await failedRun()
      await disconnect(deps, user.userId)
      await seedConnection(db, user.userId, { accountId: 'acct-someone-else' })

      expect(await retryRun(db, user.userId, run.id)).toEqual({ ok: false, status: 409, error: 'account_mismatch' })
      expect((await runRow(run.id)).status).toBe('failed')
      expect((await itemsOf(run.id)).map((i) => i.status)).toEqual(['failed'])
    })

    it('does not reopen a run while the connection needs reconnecting', async () => {
      const run = await failedRun()
      await db.update(googleConnections).set({ status: 'needs_reconnect' }).where(eq(googleConnections.id, connectionId))

      expect(await retryRun(db, user.userId, run.id)).toEqual({ ok: false, status: 409, error: 'needs_reconnect' })
      expect((await runRow(run.id)).status).toBe('failed')
    })

    it('reopens it once the same account is connected again, bound to the new connection', async () => {
      const run = await failedRun()
      await disconnect(deps, user.userId)
      const { connection } = await seedConnection(db, user.userId)

      expect(await retryRun(db, user.userId, run.id)).toMatchObject({ ok: true, run: { status: 'running', counts: { pending: 1 } } })
      expect(await runRow(run.id)).toMatchObject({ status: 'running', connectionId: connection.id })
    })
  })
})
