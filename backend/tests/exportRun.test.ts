import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { and, eq } from 'drizzle-orm'
import {
  captures, exportItems, exportRuns, driveFolders, folderMappings, folders, googleConnections,
  noteJobs, captureExports,
} from '@/db/schema'
import type { Database } from '@/db/client'
import { DriveError, DOC_MIME, FOLDER_MIME } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import { classifyDriveError, driveBackoffMs, EXPORT_ERROR_MESSAGES } from '@/export/failure'
import type { FakeGoogleOAuth } from '@/google/fakeOAuth'
import { resumePausedRuns } from '@/google/connection'
import type { ExportDeps } from '@/export/deps'
import { createRun, parseExportRequest, userCaptureIds, type ExportRequest } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import {
  advanceItem, cancelRun, claimNextItem, drainExports, retryRun, runItems, runSummary,
} from '@/export/run'
import { STRANDED_AFTER_MS } from '@/notes/job'
import {
  setupExport, seedDefaultUser, seedUser, seedConnection, seedDriveFolder, seedFolder, seedLecture,
  seedMapping, revokeGrant, refreshTokenOf, type SeededUser,
} from './helpers/export'

describe('classifyDriveError', () => {
  const cases: [string, DriveError, ReturnType<typeof classifyDriveError>][] = [
    ['429', new DriveError('rate_limited', 429, 'x', 'rateLimitExceeded'),
      { code: 'rate_limited', transient: true, stopRun: false }],
    ['403 userRateLimitExceeded', new DriveError('rate_limited', 403, 'x', 'userRateLimitExceeded'),
      { code: 'rate_limited', transient: true, stopRun: false }],
    ['5xx', new DriveError('unavailable', 503, 'x'),
      { code: 'drive_unavailable', transient: true, stopRun: false }],
    ['network', new DriveError('unavailable', 0, 'x'),
      { code: 'drive_unavailable', transient: true, stopRun: false }],
    ['storage full', new DriveError('storage_full', 403, 'x', 'storageQuotaExceeded'),
      { code: 'storage_full', transient: false, stopRun: true }],
    ['parent gone', new DriveError('not_found', 404, 'x', 'notFound'),
      { code: 'destination_missing', transient: false, stopRun: false }],
    ['no access', new DriveError('no_access', 403, 'x', 'insufficientFilePermissions'),
      { code: 'destination_no_access', transient: false, stopRun: false }],
    ['401 after the refresh retry', new DriveError('unauthorized', 401, 'x'),
      { code: 'unknown', transient: true, stopRun: false }],
    ['400', new DriveError('bad_request', 400, 'x'),
      { code: 'unknown', transient: false, stopRun: false }],
  ]
  for (const [name, error, expected] of cases) {
    it(`classifies ${name}`, () => expect(classifyDriveError(error)).toEqual(expected))
  }

  it('treats anything that is not a DriveError as unknown and retryable', () => {
    expect(classifyDriveError(new Error('boom'))).toEqual({ code: 'unknown', transient: true, stopRun: false })
    expect(classifyDriveError('string')).toEqual({ code: 'unknown', transient: true, stopRun: false })
  })

  it("treats Google's token endpoint being down as drive_unavailable", async () => {
    const { GoogleOAuthError } = await import('@/google/oauth')
    expect(classifyDriveError(new GoogleOAuthError('unavailable', 'x')))
      .toEqual({ code: 'drive_unavailable', transient: true, stopRun: false })
  })

  it('re-exports the closed message table', () => {
    expect(EXPORT_ERROR_MESSAGES.rate_limited).toContain('slow down')
  })
})

describe('driveBackoffMs', () => {
  it('doubles from one second, adds up to a second of jitter, and caps at 64s', () => {
    expect(driveBackoffMs(0, () => 0)).toBe(1000)
    expect(driveBackoffMs(1, () => 0)).toBe(2000)
    expect(driveBackoffMs(3, () => 0.5)).toBe(8500)
    expect(driveBackoffMs(5, () => 0.999)).toBe(32_999)
    expect(driveBackoffMs(6, () => 0.999)).toBe(64_000)
    expect(driveBackoffMs(20, () => 0)).toBe(64_000)
  })

  it('never goes negative or past the cap with real randomness', () => {
    for (let n = 0; n < 10; n++) {
      const ms = driveBackoffMs(n)
      expect(ms).toBeGreaterThanOrEqual(Math.min(1000 * 2 ** n, 64_000))
      expect(ms).toBeLessThanOrEqual(64_000)
    }
  })
})

// --- runs, prepare and the runner -------------------------------------------------------------

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let oauth: FakeGoogleOAuth
let deps: ExportDeps
let user: SeededUser
let connectionId: string

const DRAIN = { budgetMs: 60_000, itemReserveMs: 0 }

async function start(req: ExportRequest, u: SeededUser = user) {
  const r = await createRun(deps, u.userId, u.deviceId, req)
  if (!r.ok) throw new Error(`createRun: ${r.error}`)
  return r.run
}

/** Drain until the user has nothing active, making backed-off items due each pass. */
async function drainAll(u: SeededUser = user, passes = 10) {
  for (let i = 0; i < passes; i++) {
    await db.update(exportItems).set({ nextAttemptAt: new Date(0) })
      .where(and(eq(exportItems.userId, u.userId), eq(exportItems.status, 'pending')))
    const r = await drainExports(deps, u.userId, DRAIN)
    if (r.active === 0) return
  }
}

const docs = () => [...drive.files.values()].filter((f) => f.mimeType === DOC_MIME && !f.trashed)
const itemsOf = (runId: string) => db.select().from(exportItems).where(eq(exportItems.runId, runId))
const runRow = async (runId: string) => (await db.select().from(exportRuns).where(eq(exportRuns.id, runId)))[0]

describe('the export runner', () => {
  beforeEach(async () => {
    ;({ db, close, drive, oauth, deps } = await setupExport())
    user = await seedDefaultUser(db)
    const { connection } = await seedConnection(db, user.userId, {
      defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive,
    })
    connectionId = connection.id
  })
  afterEach(async () => { await close() })

  describe('parseExportRequest', () => {
    it('accepts the documented shapes and rejects the rest', () => {
      expect(parseExportRequest({ kind: 'bulk', mode: 'map', unmapped: 'skip', timeZone: 'Europe/London' }).ok).toBe(true)
      expect(parseExportRequest({ kind: 'single', captureId: '11111111-1111-4111-8111-111111111111' }).ok).toBe(true)
      expect(parseExportRequest({ kind: 'bulk', mode: 'sideways' }).ok).toBe(false)
      expect(parseExportRequest({ kind: 'bulk', mode: 'mirror', unmapped: 'skip' }).ok).toBe(false)
      expect(parseExportRequest({ kind: 'bulk', mode: 'map', timeZone: 'Mars/Olympus' }).ok).toBe(false)
      expect(parseExportRequest({ kind: 'single', captureId: 'nope' }).ok).toBe(false)
      expect(parseExportRequest({ kind: 'bulk', mode: 'map', destination: 'drv-x' }).ok).toBe(false)
      expect(parseExportRequest(null).ok).toBe(false)
    })
  })

  describe('createRun', () => {
    it('refuses with not_connected, needs_reconnect and no_default_folder', async () => {
      const other = await seedUser(db, 'Nobody')
      expect(await createRun(deps, other.userId, other.deviceId, { kind: 'bulk', mode: 'mirror' }))
        .toMatchObject({ ok: false, status: 409, error: 'not_connected' })
      await seedConnection(db, other.userId)
      expect(await createRun(deps, other.userId, other.deviceId, { kind: 'bulk', mode: 'mirror' }))
        .toMatchObject({ ok: false, status: 409, error: 'no_default_folder' })
      await db.update(googleConnections).set({ status: 'needs_reconnect' }).where(eq(googleConnections.userId, other.userId))
      expect(await createRun(deps, other.userId, other.deviceId, { kind: 'bulk', mode: 'mirror' }))
        .toMatchObject({ ok: false, status: 409, error: 'needs_reconnect' })
    })

    it('a second active bulk run is a 409 naming the first; a single run may run alongside', async () => {
      const first = await start({ kind: 'bulk', mode: 'mirror' })
      expect(await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'map' }))
        .toEqual({ ok: false, status: 409, error: 'export_in_progress', runId: first.id })
      const c = await seedLecture(db, { deviceId: user.deviceId })
      expect((await createRun(deps, user.userId, user.deviceId, { kind: 'single', captureId: c.id })).ok).toBe(true)
      await db.update(exportRuns).set({ status: 'finished' }).where(eq(exportRuns.id, first.id))
      expect((await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'map' })).ok).toBe(true)
    })

    it("another user's capture or destination is not_found", async () => {
      const b = await seedUser(db, 'B')
      const { connection: bc } = await seedConnection(db, b.userId)
      const bRef = await seedDriveFolder(db, b.userId, bc.id, 'drv-b', 'B stuff')
      const bCapture = await seedLecture(db, { deviceId: b.deviceId })
      expect(await createRun(deps, user.userId, user.deviceId, { kind: 'single', captureId: bCapture.id }))
        .toMatchObject({ ok: false, status: 404, error: 'not_found' })
      expect(await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror', destination: bRef.id }))
        .toMatchObject({ ok: false, status: 404, error: 'not_found' })
    })
  })

  describe('prepare', () => {
    it("includes only the user's lectures and meetings, oldest first (spec test 6)", async () => {
      const b = await seedUser(db, 'B')
      const late = await seedLecture(db, { deviceId: user.deviceId, startedAt: new Date('2026-09-03T00:00:00Z') })
      const early = await seedLecture(db, { deviceId: user.deviceId, startedAt: new Date('2026-09-01T00:00:00Z') })
      const meeting = await seedLecture(db, { deviceId: user.deviceId, type: 'meeting', startedAt: new Date('2026-09-02T00:00:00Z') })
      await seedLecture(db, { deviceId: user.deviceId, type: 'dictation' })
      await seedLecture(db, { deviceId: b.deviceId })
      // A null device_id belongs to the default user, which `user` is.
      const orphan = await seedLecture(db, { deviceId: null, startedAt: new Date('2026-09-04T00:00:00Z') })
      expect(await userCaptureIds(db, user.userId)).toEqual([early.id, meeting.id, late.id, orphan.id])
      expect(await userCaptureIds(db, b.userId)).toHaveLength(1)
    })

    it('mirror: one created folder per Murmur folder with appProperties, unfiled at the root; again creates none; a rename keeps the id (spec test 9)', async () => {
      drive.seedFolder('drv-root', 'Root')
      const rootRef = await seedDriveFolder(db, user.userId, connectionId, 'drv-root', 'Root')
      const math = await seedFolder(db, 'Math', 'maths')
      const history = await seedFolder(db, 'History')
      const m = await seedLecture(db, { deviceId: user.deviceId, folderId: math.id })
      const h = await seedLecture(db, { deviceId: user.deviceId, folderId: history.id })
      const u = await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror', destination: rootRef.id })
      await drainAll()

      const created = [...drive.files.values()].filter((f) => f.mimeType === FOLDER_MIME && f.parents[0] === 'drv-root')
      expect(created.map((f) => f.name).sort()).toEqual(['History', 'Math'])
      const mathDrive = created.find((f) => f.name === 'Math')!
      const historyDrive = created.find((f) => f.name === 'History')!
      expect(mathDrive.appProperties).toEqual({ murmurUserId: user.userId, murmurFolderId: math.id, murmurParentId: 'drv-root' })
      const parentOf = (captureId: string) => docs().find((d) => d.appProperties.murmurCaptureId === captureId)!.parents
      expect(parentOf(m.id)).toEqual([mathDrive.id])
      expect(parentOf(h.id)).toEqual([historyDrive.id])
      expect(parentOf(u.id)).toEqual(['drv-root'])
      expect((await runRow(run.id)).status).toBe('finished')

      await db.update(folders).set({ name: 'Modern History' }).where(eq(folders.id, history.id))
      await start({ kind: 'bulk', mode: 'mirror', destination: rootRef.id })
      await drainAll()
      expect(drive.count('createFolder')).toBe(2)
      expect(drive.files.get(historyDrive.id)?.name).toBe('Modern History')
    })

    it("map with unmapped 'create' makes and saves a pairing; 'skip' skips; 'default' uses the root (spec test 10)", async () => {
      const chem = await seedFolder(db, 'Chemistry')
      const c = await seedLecture(db, { deviceId: user.deviceId, folderId: chem.id })

      const skipRun = await start({ kind: 'bulk', mode: 'map', unmapped: 'skip' })
      await drainAll()
      const [skipped] = await itemsOf(skipRun.id)
      expect(skipped).toMatchObject({ status: 'skipped', errorCode: 'folder_not_exported' })

      const defRun = await start({ kind: 'bulk', mode: 'map', unmapped: 'default' })
      await drainAll()
      expect((await itemsOf(defRun.id))[0].parentDriveFolderId).toBe('drv-default')

      await start({ kind: 'bulk', mode: 'map', unmapped: 'create' })
      await drainAll()
      expect(drive.count('createFolder')).toBe(1)
      const [mapping] = await db.select().from(folderMappings).where(eq(folderMappings.folderId, chem.id))
      const [ref] = await db.select().from(driveFolders).where(eq(driveFolders.id, mapping.driveFolderRef))
      expect(ref.name).toBe('Chemistry')
      expect(docs().filter((d) => d.appProperties.murmurCaptureId === c.id).map((d) => d.parents[0]).sort())
        .toEqual(['drv-default', ref.driveFolderId].sort())
    })

    it('a pairing whose Drive folder is gone is treated as unmapped, with a warning, not a failure', async () => {
      const chem = await seedFolder(db, 'Chemistry')
      await seedLecture(db, { deviceId: user.deviceId, folderId: chem.id })
      drive.seedFolder('drv-gone', 'Gone', { trashed: true })
      const ref = await seedDriveFolder(db, user.userId, connectionId, 'drv-gone', 'Gone')
      await seedMapping(db, user.userId, connectionId, chem.id, ref.id)
      const run = await start({ kind: 'bulk', mode: 'map' })
      await drainAll()
      const row = await runRow(run.id)
      expect(row.status).toBe('finished')
      expect(row.plan?.warnings).toHaveLength(1)
      expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'done', parentDriveFolderId: 'drv-default' })
    })

    it('a missing root fails in prepare with no uploads (spec test 19)', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      drive.remove('drv-default')
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await drainAll()
      expect(await runRow(run.id)).toMatchObject({ status: 'failed', errorCode: 'destination_missing' })
      expect(drive.count('createDoc')).toBe(0)
      const summary = await runSummary(db, user.userId, run.id)
      expect(summary?.error?.message).toBe(
        'The Drive folder “Murmur Notes” can\'t be found. It may have been deleted or moved to the bin. Choose another folder.')
      expect(summary?.nextPollMs).toBeNull()
    })

    it('an unwritable root fails with destination_no_access', async () => {
      drive.seedFolder('drv-ro', 'Read only', { canAddChildren: false })
      const ro = await seedDriveFolder(db, user.userId, connectionId, 'drv-ro', 'Read only')
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror', destination: ro.id })
      await drainAll()
      expect(await runRow(run.id)).toMatchObject({ status: 'failed', errorCode: 'destination_no_access' })
    })

    it('a re-run prepare inserts nothing twice', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      expect(await prepareRun(deps, run)).toBe('running')
      await db.update(exportRuns).set({ status: 'pending' }).where(eq(exportRuns.id, run.id))
      expect(await prepareRun(deps, await runRow(run.id))).toBe('running')
      expect(await itemsOf(run.id)).toHaveLength(1)
    })
  })

  describe('items', () => {
    it('skips notes not ready and no notes, and the transcript-only fallback carries the transcript', async () => {
      const generating = await seedLecture(db, { deviceId: user.deviceId, status: 'generating', sections: null })
      const none = await seedLecture(db, { deviceId: user.deviceId, status: 'transcript_only', sections: null })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await drainAll()
      const byCapture = Object.fromEntries((await itemsOf(run.id)).map((i) => [i.captureId, i]))
      expect(byCapture[generating.id]).toMatchObject({ status: 'skipped', errorCode: 'notes_not_ready' })
      expect(byCapture[none.id]).toMatchObject({ status: 'skipped', errorCode: 'no_notes' })
      const skipped = await runItems(db, user.userId, run.id, 'skipped')
      expect(skipped?.map((i) => i.error?.message).sort()).toEqual([
        'Notes for this lecture aren\'t ready yet.', 'This lecture has no notes to export.',
      ].sort())

      const withT = await start({ kind: 'single', captureId: none.id, includeTranscript: true })
      await drainAll()
      expect((await itemsOf(withT.id))[0].status).toBe('done')
      expect(docs()[0].html).toContain('No notes yet.')
    })

    it('two concurrent drains claim each item once, and the create count equals the item count (spec test 15)', async () => {
      for (let i = 0; i < 6; i++) await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      await Promise.all([drainExports(deps, user.userId, DRAIN), drainExports(deps, user.userId, DRAIN)])
      expect(drive.count('createDoc')).toBe(6)
      expect(docs()).toHaveLength(6)
    })

    it("a lease older than STRANDED_AFTER_MS can be reclaimed, and the stale worker's write is fenced off", async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      const stale = await claimNextItem(db, user.userId)
      expect(stale).not.toBeNull()
      expect(await claimNextItem(db, user.userId)).toBeNull()
      await db.update(exportItems).set({ updatedAt: new Date(Date.now() - STRANDED_AFTER_MS - 1000) })
      const fresh = await claimNextItem(db, user.userId)
      expect(fresh?.id).toBe(stale!.id)
      expect(await advanceItem(deps, fresh!)).toBe('done')
      // The stalled worker wakes and finishes: the record exists, so no second Doc, and its
      // write to the item matches no row.
      expect(await advanceItem(deps, stale!)).toBe('retry')
      expect(docs()).toHaveLength(1)
    })

    it('429 and 403 rate limits back off by driveBackoffMs, then fail as rate_limited while others finish (spec test 16)', async () => {
      const a = await seedLecture(db, { deviceId: user.deviceId, startedAt: new Date('2026-09-01T00:00:00Z') })
      const b = await seedLecture(db, { deviceId: user.deviceId, startedAt: new Date('2026-09-02T00:00:00Z') })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      const realCreate = drive.createDoc.bind(drive)
      let aCalls = 0
      drive.createDoc = async (t, args) => {
        if (args.appProperties.murmurCaptureId === a.id) {
          aCalls += 1
          throw aCalls % 2
            ? new DriveError('rate_limited', 429, 'x', 'rateLimitExceeded')
            : new DriveError('rate_limited', 403, 'x', 'userRateLimitExceeded')
        }
        return realCreate(t, args)
      }
      const before = Date.now()
      await drainExports(deps, user.userId, DRAIN)
      const [first] = (await itemsOf(run.id)).filter((i) => i.captureId === a.id)
      expect(first).toMatchObject({ status: 'pending', attempts: 1, errorCode: 'rate_limited' })
      const wait = first.nextAttemptAt.getTime() - before
      // driveBackoffMs(0) is 1000ms plus up to a second of jitter.
      expect(wait).toBeGreaterThanOrEqual(1000)
      expect(wait).toBeLessThanOrEqual(2000 + 1000)

      await drainAll()
      const byCapture = Object.fromEntries((await itemsOf(run.id)).map((i) => [i.captureId, i]))
      expect(byCapture[a.id]).toMatchObject({ status: 'failed', errorCode: 'rate_limited', attempts: 5 })
      expect(byCapture[b.id].status).toBe('done')
      expect(aCalls).toBe(5)
      expect(await runSummary(db, user.userId, run.id))
        .toMatchObject({ status: 'finished', counts: { total: 2, done: 1, failed: 1 } })
    })

    it('a Drive 401 refreshes once and the call succeeds (spec test 17, token part)', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      await start({ kind: 'bulk', mode: 'mirror' })
      drive.failNext('createDoc', new DriveError('unauthorized', 401, 'x'))
      await drainAll()
      // One refresh for the first token, one more after the 401 dropped it.
      expect(oauth.calls.filter((c) => c.method === 'refresh')).toHaveLength(2)
      expect(docs()).toHaveLength(1)
    })

    it('invalid_grant pauses the run with attempts unchanged, and a resumed run finishes (spec test 17)', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      revokeGrant(oauth, user.userId, connectionId)
      const r = await drainExports(deps, user.userId, DRAIN)
      expect(r.active).toBe(0)
      expect((await runRow(run.id)).status).toBe('paused_reconnect')
      const [conn] = await db.select().from(googleConnections).where(eq(googleConnections.id, connectionId))
      expect(conn.status).toBe('needs_reconnect')
      expect((await itemsOf(run.id))[0]).toMatchObject({ status: 'pending', attempts: 0 })
      expect((await runSummary(db, user.userId, run.id))?.error?.code).toBe('needs_reconnect')
      // Still active (it holds the bulk slot and resumes on reconnect), so the app keeps polling
      // it and notices the resume; a drain cannot move it, so `active` above is 0.
      expect((await runSummary(db, user.userId, run.id))?.nextPollMs).toBe(2000)

      // Reconnecting the same account (W1-5's callback) reactivates the connection and resumes.
      oauth.invalidRefreshTokens.delete(refreshTokenOf(user.userId))
      await db.update(googleConnections).set({ status: 'active' }).where(eq(googleConnections.id, connectionId))
      expect(await resumePausedRuns(db, user.userId)).toBe(1)
      await drainAll()
      expect((await runRow(run.id)).status).toBe('finished')
      expect(docs()).toHaveLength(1)
    })

    it('storageQuotaExceeded fails the item and stops the run (spec test 18)', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      drive.failNext('createDoc', new DriveError('storage_full', 403, 'x', 'storageQuotaExceeded'))
      await drainAll()
      expect(await runRow(run.id)).toMatchObject({ status: 'failed', errorCode: 'storage_full' })
      const items = await itemsOf(run.id)
      expect(items.filter((i) => i.status === 'failed')).toHaveLength(1)
      expect(items.filter((i) => i.status === 'pending')).toHaveLength(1)
      expect(drive.count('createDoc')).toBe(1)
    })

    it('a destination deleted mid-run fails only its own items', async () => {
      drive.seedFolder('drv-math', 'Math')
      const mathRef = await seedDriveFolder(db, user.userId, connectionId, 'drv-math', 'Math')
      const math = await seedFolder(db, 'Math')
      await seedMapping(db, user.userId, connectionId, math.id, mathRef.id)
      const m = await seedLecture(db, { deviceId: user.deviceId, folderId: math.id })
      const u = await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'map' })
      await prepareRun(deps, run)
      drive.remove('drv-math')
      await drainAll()
      const byCapture = Object.fromEntries((await itemsOf(run.id)).map((i) => [i.captureId, i]))
      expect(byCapture[m.id]).toMatchObject({ status: 'failed', errorCode: 'destination_missing' })
      expect(byCapture[u.id].status).toBe('done')
      const [failed] = (await runItems(db, user.userId, run.id, 'failed'))!
      expect(failed.error?.message).toContain('“Math”')
    })

    it('retry resets only failed items, and the second pass creates no duplicates (spec test 20)', async () => {
      const a = await seedLecture(db, { deviceId: user.deviceId })
      const b = await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      drive.failNext('createDoc', new DriveError('bad_request', 400, 'x'))
      await drainAll()
      expect((await runSummary(db, user.userId, run.id))?.counts).toMatchObject({ done: 1, failed: 1 })
      const doneBefore = (await itemsOf(run.id)).find((i) => i.status === 'done')!

      expect(await retryRun(db, user.userId, run.id)).toMatchObject({ ok: true, run: { status: 'running' } })
      const afterReset = await itemsOf(run.id)
      expect(afterReset.find((i) => i.id === doneBefore.id)).toMatchObject({ status: 'done', version: doneBefore.version })
      await drainAll()
      expect(docs().filter((d) => [a.id, b.id].includes(d.appProperties.murmurCaptureId))).toHaveLength(2)
      expect((await runRow(run.id)).status).toBe('finished')
    })

    it('retry of a run that failed in prepare prepares again', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      drive.remove('drv-default')
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await drainAll()
      drive.seedFolder('drv-default', 'Murmur Notes')
      expect(await retryRun(db, user.userId, run.id)).toMatchObject({ ok: true, run: { status: 'pending' } })
      await drainAll()
      expect((await runRow(run.id)).status).toBe('finished')
    })

    it('cancel skips pending items as cancelled; capture_exports survive (spec test 21)', async () => {
      const a = await seedLecture(db, { deviceId: user.deviceId })
      await seedLecture(db, { deviceId: user.deviceId })
      const first = await start({ kind: 'single', captureId: a.id })
      await drainAll()
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      await prepareRun(deps, run)
      const summary = await cancelRun(db, user.userId, run.id)
      expect(summary).toMatchObject({ status: 'cancelled', nextPollMs: null, counts: { skipped: 2 } })
      expect((await itemsOf(run.id)).every((i) => i.errorCode === 'cancelled')).toBe(true)
      expect(await db.select().from(captureExports)).toHaveLength(1)
      expect((await runRow(first.id)).status).toBe('finished')
    })

    it('the note pipeline is untouched: an export failure leaves note_jobs and captures.status as they were (spec test 24)', async () => {
      const c = await seedLecture(db, { deviceId: user.deviceId })
      await db.insert(noteJobs).values({ captureId: c.id })
      const jobsBefore = await db.select().from(noteJobs)
      const capBefore = await db.select().from(captures)
      await start({ kind: 'bulk', mode: 'mirror' })
      drive.failNext('createDoc', new DriveError('bad_request', 400, 'x'))
      await drainAll()
      expect(await db.select().from(noteJobs)).toEqual(jobsBefore)
      expect(await db.select().from(captures)).toEqual(capBefore)
    })

    it('a Google error body with a token-shaped string never reaches last_error or a response (spec test 22)', async () => {
      await seedLecture(db, { deviceId: user.deviceId })
      const run = await start({ kind: 'bulk', mode: 'mirror' })
      drive.failNext('createDoc', new DriveError('bad_request', 400, 'leak ya29.a0SecretToken Bearer abc.def'))
      await drainAll()
      const [item] = await itemsOf(run.id)
      expect(item.lastError).not.toContain('ya29.a0SecretToken')
      const json = JSON.stringify(await runItems(db, user.userId, run.id, 'all'))
      expect(json).not.toContain('ya29')
      expect(json).toContain(EXPORT_ERROR_MESSAGES.unknown)
    })
  })
})
