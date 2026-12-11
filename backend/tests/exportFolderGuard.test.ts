import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { exportItems, exportRuns, folderMappings, folders, googleConnections } from '@/db/schema'
import type { Database } from '@/db/client'
import { FOLDER_MIME } from '@/google/drive'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { ExportDeps } from '@/export/deps'
import { createRun, type ExportRequest } from '@/export/runs'
import { cancelRun, drainExports } from '@/export/run'
import {
  setupExport, seedDefaultUser, seedConnection, seedFolder, seedLecture, interceptCall, type SeededUser,
} from './helpers/export'

/**
 * Reviewer item 2: prepare's folder writes. `ensureChildFolder` reads (our record, then Drive)
 * before it renames or creates, and the check before it is not enough: each actual Drive write
 * is guarded, inside its token callback.
 */

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let deps: ExportDeps
let user: SeededUser
let connectionId: string

const DRAIN = { budgetMs: 60_000, itemReserveMs: 0 }
const itemsOf = (runId: string) => db.select().from(exportItems).where(eq(exportItems.runId, runId))
const runRow = async (runId: string) => (await db.select().from(exportRuns).where(eq(exportRuns.id, runId)))[0]
const cancel = (runId: string) => () => cancelRun(db, user.userId, runId)

async function start(req: ExportRequest) {
  const r = await createRun(deps, user.userId, user.deviceId, req)
  if (!r.ok) throw new Error(`createRun: ${r.error}`)
  return r.run
}

describe("prepare's folder writes", () => {
  beforeEach(async () => {
    ;({ db, close, drive, deps } = await setupExport())
    user = await seedDefaultUser(db)
    const { connection } = await seedConnection(db, user.userId, {
      defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive,
    })
    connectionId = connection.id
  })
  afterEach(async () => { await close() })

  it('does not create a folder when the cancel lands during the search before it', async () => {
    const f = await seedFolder(db, 'Algebra')
    await seedLecture(db, { deviceId: user.deviceId, folderId: f.id })
    const run = await start({ kind: 'bulk', mode: 'mirror' })
    interceptCall(drive, 'findByAppProperties', 1, cancel(run.id))
    await drainExports(deps, user.userId, DRAIN)

    expect(drive.count('createFolder')).toBe(0)
    expect(await itemsOf(run.id)).toHaveLength(0)
    expect((await runRow(run.id)).status).toBe('cancelled')
  })

  it('does not rename a recorded folder when the cancel lands during the check of it', async () => {
    const f = await seedFolder(db, 'Algebra')
    await seedLecture(db, { deviceId: user.deviceId, folderId: f.id })
    const first = await start({ kind: 'bulk', mode: 'mirror' })
    await drainExports(deps, user.userId, DRAIN)
    expect((await runRow(first.id)).status).toBe('finished')
    await db.update(folders).set({ name: 'Algebra II' }).where(eq(folders.id, f.id))

    const run = await start({ kind: 'bulk', mode: 'mirror' })
    // Prepare's first getFile is the root; the second is the recorded mirror folder.
    interceptCall(drive, 'getFile', 2, cancel(run.id))
    await drainExports(deps, user.userId, DRAIN)

    expect(drive.count('renameFile')).toBe(0)
    expect((await runRow(run.id)).status).toBe('cancelled')
  })

  it('does not rename an adopted folder when the cancel lands during the search that found it', async () => {
    const f = await seedFolder(db, 'Algebra')
    await seedLecture(db, { deviceId: user.deviceId, folderId: f.id })
    // A folder an earlier attempt made and never recorded, under an old name.
    drive.seedFolder('drv-orphan', 'Old name', { parents: ['drv-default'] })
    drive.files.get('drv-orphan')!.appProperties = {
      murmurUserId: user.userId, murmurParentId: 'drv-default', murmurFolderId: f.id,
    }
    const run = await start({ kind: 'bulk', mode: 'mirror' })
    interceptCall(drive, 'findByAppProperties', 1, cancel(run.id))
    await drainExports(deps, user.userId, DRAIN)

    expect(drive.count('renameFile')).toBe(0)
    expect(drive.files.get('drv-orphan')!.name).toBe('Old name')
  })

  it('in create mode, makes no folder and saves no pairing when the cancel lands during the search', async () => {
    const f = await seedFolder(db, 'Algebra')
    await seedLecture(db, { deviceId: user.deviceId, folderId: f.id })
    const run = await start({ kind: 'bulk', mode: 'map', unmapped: 'create' })
    interceptCall(drive, 'findByAppProperties', 1, cancel(run.id))
    await drainExports(deps, user.userId, DRAIN)

    expect(drive.count('createFolder')).toBe(0)
    expect(await db.select().from(folderMappings)).toHaveLength(0)
  })

  it('makes no folder in another account when the connection changes account during prepare', async () => {
    const f = await seedFolder(db, 'Algebra')
    await seedLecture(db, { deviceId: user.deviceId, folderId: f.id })
    const run = await start({ kind: 'bulk', mode: 'mirror' })
    // After the root is checked, the connection names another account.
    interceptCall(drive, 'getFile', 1, async () => {
      await db.update(googleConnections).set({ googleAccountId: 'acct-someone-else' })
        .where(eq(googleConnections.id, connectionId))
    })
    await drainExports(deps, user.userId, DRAIN)

    expect([...drive.files.values()].filter((x) => x.mimeType === FOLDER_MIME && x.id.startsWith('fake-file-'))).toHaveLength(0)
    expect(drive.count('findByAppProperties')).toBe(0)
    expect(await runRow(run.id)).toMatchObject({ status: 'failed', errorCode: 'account_mismatch' })
  })
})
