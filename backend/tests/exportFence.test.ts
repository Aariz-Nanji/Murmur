import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { captureExports, driveFolders, exportItems, folderMappings } from '@/db/schema'
import type { Database } from '@/db/client'
import { DEADLOCK_RETRIES, withUserFence, withUsersFence } from '@/google/fence'
import { deleteFolder } from '@/api/folders'
import { deleteCapture } from '@/api/captures'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { ExportDeps } from '@/export/deps'
import { createRun } from '@/export/runs'
import { drainExports } from '@/export/run'
import {
  setupExport, seedDefaultUser, seedUser, seedConnection, seedFolder, seedLecture, seedMapping, type SeededUser,
} from './helpers/export'

/**
 * The fence helpers themselves (`google/fence.ts`): the deadlock backstop, and the multi-user
 * fence the folder and capture deletes take because their cascades reach the export's tables.
 */

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let deps: ExportDeps
let user: SeededUser

/** `db`, whose first `failures` transactions are aborted as Postgres aborts a deadlock victim. */
function deadlocking(failures: number, shape: 'code' | 'cause' = 'code'): { db: Database; attempts: () => number } {
  let attempts = 0
  const proxied = new Proxy(db, {
    get(target, key) {
      if (key === 'transaction') {
        return async (...args: Parameters<Database['transaction']>) => {
          attempts += 1
          if (attempts <= failures) {
            const pg = Object.assign(new Error('deadlock detected'), { code: '40P01' })
            throw shape === 'code' ? pg : Object.assign(new Error('Failed query'), { cause: pg })
          }
          return target.transaction(...args)
        }
      }
      const value = Reflect.get(target, key)
      return typeof value === 'function' ? value.bind(target) : value
    },
  })
  return { db: proxied, attempts: () => attempts }
}

describe('the fence helpers', () => {
  beforeEach(async () => {
    ;({ db, close, drive, deps } = await setupExport())
    user = await seedDefaultUser(db)
  })
  afterEach(async () => { await close() })

  describe('the deadlock backstop', () => {
    it('runs a transaction again when Postgres aborts it as a deadlock victim', async () => {
      for (const shape of ['code', 'cause'] as const) {
        const d = deadlocking(DEADLOCK_RETRIES, shape)
        let ran = 0
        expect(await withUserFence(d.db, user.userId, async () => { ran += 1; return 'done' })).toBe('done')
        expect(d.attempts()).toBe(DEADLOCK_RETRIES + 1)
        expect(ran).toBe(1)
      }
    })

    it('is bounded: it gives up after DEADLOCK_RETRIES and throws the deadlock', async () => {
      const d = deadlocking(DEADLOCK_RETRIES + 1)
      await expect(withUserFence(d.db, user.userId, async () => 'done')).rejects.toMatchObject({ code: '40P01' })
      expect(d.attempts()).toBe(DEADLOCK_RETRIES + 1)
    })

    it('does not retry anything else', async () => {
      let ran = 0
      await expect(withUserFence(db, user.userId, async () => { ran += 1; throw new Error('a bug') })).rejects.toThrow('a bug')
      expect(ran).toBe(1)
    })

    it('covers the multi-user fence too', async () => {
      const d = deadlocking(1)
      expect(await withUsersFence(d.db, async () => ({ userIds: [user.userId] }), async () => {}, async () => 'done')).toBe('done')
      expect(d.attempts()).toBe(2)
    })
  })

  describe('a delete whose reach changes under it', () => {
    it('starts again with the larger set instead of going on without that user\'s fence', async () => {
      const other = await seedUser(db, 'Other')
      // The first look sees one user; by the time the parent is locked there is a second.
      const looks: string[][] = [[user.userId], [user.userId, other.userId]]
      let ran = 0
      const result = await withUsersFence(db,
        async () => ({ userIds: looks.shift() ?? [user.userId, other.userId] }),
        async () => {},
        async () => { ran += 1; return 'deleted' })
      expect(result).toBe('deleted')
      expect(ran).toBe(1)
      expect(looks).toEqual([])
    })

    it('gives up, rather than run unfenced, if the reach never settles', async () => {
      let n = 0
      let ran = 0
      await expect(withUsersFence(db,
        async () => ({ userIds: [], rows: [`row-${n += 1}`] }),
        async () => {},
        async () => { ran += 1 })).rejects.toThrow('kept changing')
      expect(ran).toBe(0)
    })
  })

  describe('the deletes that cascade into the export tables', () => {
    it('deleting a Murmur folder removes its pairing and unlinks its mirrored Drive folder', async () => {
      const { connection, defaultRow } = await seedConnection(db, user.userId, {
        defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive,
      })
      const physics = await seedFolder(db, 'Physics')
      await seedLecture(db, { deviceId: user.deviceId, folderId: physics.id })
      await seedMapping(db, user.userId, connection.id, physics.id, defaultRow!.id)
      const [mirrored] = await db.insert(driveFolders).values({
        userId: user.userId, connectionId: connection.id, driveFolderId: 'drv-physics', name: 'Physics',
        origin: 'created', murmurFolderId: physics.id, parentDriveFolderId: 'drv-default',
      }).returning()

      expect(await deleteFolder(db, physics.id)).toEqual({ unfiled: 1 })
      expect(await db.select().from(folderMappings)).toHaveLength(0)
      const [after] = await db.select().from(driveFolders).where(eq(driveFolders.id, mirrored.id))
      expect(after.murmurFolderId).toBeNull()
      expect(await deleteFolder(db, physics.id)).toBeNull()
    })

    it('deleting a lecture removes its export items and Doc records', async () => {
      await seedConnection(db, user.userId, { defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive })
      const lecture = await seedLecture(db, { deviceId: user.deviceId })
      const r = await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror' })
      expect(r.ok).toBe(true)
      await drainExports(deps, user.userId, { budgetMs: 60_000, itemReserveMs: 0 })
      expect(await db.select().from(captureExports)).toHaveLength(1)

      expect(await deleteCapture(db, lecture.id)).toBe(true)
      expect(await db.select().from(exportItems)).toHaveLength(0)
      expect(await db.select().from(captureExports)).toHaveLength(0)
      expect(await deleteCapture(db, lecture.id)).toBe(false)
    })
  })
})
