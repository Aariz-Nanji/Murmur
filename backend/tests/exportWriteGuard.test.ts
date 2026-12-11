import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { exportItems, exportRuns, googleConnections } from '@/db/schema'
import type { Database } from '@/db/client'
import { DriveError, DOC_MIME } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { FakeGoogleOAuth } from '@/google/fakeOAuth'
import { invalidateAccessToken } from '@/google/connection'
import type { ExportDeps } from '@/export/deps'
import { createRun, type ExportRequest } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import { cancelRun, drainExports, runSummary } from '@/export/run'
import {
  setupExport, seedDefaultUser, seedConnection, seedLecture, interceptCall, type SeededUser,
} from './helpers/export'

/**
 * Reviewer item 1: the check before a Drive write must run inside the token callback, after any
 * token refresh and before a 401 retry, and must check the account and that this worker still
 * owns the item.
 */

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let oauth: FakeGoogleOAuth
let deps: ExportDeps
let user: SeededUser
let connectionId: string

const DRAIN = { budgetMs: 60_000, itemReserveMs: 0 }
const docs = () => [...drive.files.values()].filter((f) => f.mimeType === DOC_MIME && !f.trashed)
const itemsOf = (runId: string) => db.select().from(exportItems).where(eq(exportItems.runId, runId))
const runRow = async (runId: string) => (await db.select().from(exportRuns).where(eq(exportRuns.id, runId)))[0]

async function start(req: ExportRequest) {
  const r = await createRun(deps, user.userId, user.deviceId, req)
  if (!r.ok) throw new Error(`createRun: ${r.error}`)
  return r.run
}

async function preparedRun() {
  await seedLecture(db, { deviceId: user.deviceId })
  const run = await start({ kind: 'bulk', mode: 'mirror' })
  await prepareRun(deps, run)
  expect((await runRow(run.id)).status).toBe('running')
  return run
}

describe('the check before a Drive write', () => {
  beforeEach(async () => {
    ;({ db, close, drive, oauth, deps } = await setupExport())
    user = await seedDefaultUser(db)
    const { connection } = await seedConnection(db, user.userId, {
      defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive,
    })
    connectionId = connection.id
  })
  afterEach(async () => { await close() })

  it('runs again before the retry after a 401: a cancel during the refresh stops the retry', async () => {
    const run = await preparedRun()
    drive.failNext('createDoc', new DriveError('unauthorized', 401, 'x'))
    // The 401 drops the cached token; the refresh that follows is where the cancel lands.
    const before = oauth.count('refresh')
    interceptCall(drive, 'createDoc', 1, async () => {
      interceptCall(oauth, 'refresh', 1, () => cancelRun(db, user.userId, run.id))
    })
    await drainExports(deps, user.userId, DRAIN)

    expect(oauth.count('refresh')).toBeGreaterThan(before)
    expect(drive.count('createDoc')).toBe(1)
    expect(docs()).toHaveLength(0)
    expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'skipped', errorCode: 'cancelled' })
  })

  it('runs after the token refresh, not before it: a cancel during the refresh stops the write', async () => {
    const run = await preparedRun()
    // The search before the write uses the cached token; the write's own token is refreshed.
    interceptCall(drive, 'findByAppProperties', 1, async () => {
      invalidateAccessToken(connectionId)
      interceptCall(oauth, 'refresh', 1, () => cancelRun(db, user.userId, run.id))
    })
    await drainExports(deps, user.userId, DRAIN)

    expect(drive.count('createDoc')).toBe(0)
    expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'skipped', errorCode: 'cancelled' })
  })

  it('starts no write once another worker has reclaimed the item', async () => {
    const run = await preparedRun()
    interceptCall(drive, 'findByAppProperties', 1, async () => {
      // As a second drain reclaiming the item after its lease: a newer claim, a newer version.
      await db.update(exportItems).set({ version: 99 }).where(eq(exportItems.runId, run.id))
    })
    await drainExports(deps, user.userId, { ...DRAIN, budgetMs: 2_000 })
    expect(drive.count('createDoc')).toBe(0)
  })

  it('refuses a token for a different Google account than the run was started with', async () => {
    const run = await preparedRun()
    // The stored connection now names another account (a replace whose cancel this run missed).
    interceptCall(drive, 'findByAppProperties', 1, async () => {
      await db.update(googleConnections).set({ googleAccountId: 'acct-someone-else' })
        .where(eq(googleConnections.id, connectionId))
    })
    await drainExports(deps, user.userId, DRAIN)

    expect(drive.count('createDoc')).toBe(0)
    expect(docs()).toHaveLength(0)
    const summary = await runSummary(db, user.userId, run.id)
    expect(summary).toMatchObject({ status: 'failed', error: { code: 'account_mismatch' }, counts: { pending: 0, running: 0 } })
  })

  it('refuses the other account on reads too, so nothing is looked up in the wrong Drive', async () => {
    const run = await preparedRun()
    await db.update(googleConnections).set({ googleAccountId: 'acct-someone-else' })
      .where(eq(googleConnections.id, connectionId))
    const calls = drive.calls.length
    await drainExports(deps, user.userId, DRAIN)
    expect(drive.calls.length).toBe(calls)
    expect((await runRow(run.id)).status).toBe('failed')
  })
})
