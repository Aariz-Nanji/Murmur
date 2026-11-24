import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq, sql } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { createTestDbUpTo, applyRemainingMigrations } from './helpers/google'
import {
  users, devices, folders, captures, googleConnections, driveFolders, folderMappings,
  oauthSessions, exportRuns, exportItems, captureExports,
} from '@/db/schema'
import type { Database } from '@/db/client'

/**
 * The Drive export migration (0007): a `users` table, `devices.user_id` backfilled onto the
 * default user, and the export tables, every one of them scoped by `user_id`.
 */

describe('the backfill, on a database that already has devices', () => {
  it('assigns every pre-existing device to the one default user', async () => {
    const { client, db, close } = await createTestDbUpTo('0007')
    try {
      // Raw SQL: at this point the table has no user_id column for Drizzle to name.
      await client.exec(`INSERT INTO devices (name, key_hash) VALUES ('old iPhone', 'hash-a'), ('old Mac', 'hash-b')`)
      await applyRemainingMigrations(client, '0007')

      const defaults = await db.select().from(users).where(eq(users.isDefault, true))
      expect(defaults).toHaveLength(1)
      const rows = await db.select().from(devices)
      expect(rows).toHaveLength(2)
      for (const row of rows) expect(row.userId).toBe(defaults[0].id)
    } finally {
      await close()
    }
  })
})

describe('users', () => {
  let db: Database
  let close: () => Promise<void>
  beforeEach(async () => { ({ db, close } = await createTestDb()) })
  afterEach(async () => { await close() })

  it('a fresh database has exactly one default user', async () => {
    const all = await db.select().from(users)
    expect(all).toHaveLength(1)
    expect(all[0].isDefault).toBe(true)
  })

  it('refuses a second default user', async () => {
    await expect(db.insert(users).values({ name: 'Imposter', isDefault: true })).rejects.toThrow()
    // Non-default users are fine, any number of them.
    await db.insert(users).values([{ name: 'A' }, { name: 'B' }])
    expect(await db.select().from(users)).toHaveLength(3)
  })

  it('a device inserted with no user joins the default user', async () => {
    const [def] = await db.select().from(users).where(eq(users.isDefault, true))
    const [device] = await db.insert(devices).values({ name: 'phone', keyHash: 'h' }).returning()
    expect(device.userId).toBe(def.id)
  })

  it('a device may name another user', async () => {
    const [other] = await db.insert(users).values({ name: 'Other' }).returning()
    const [device] = await db.insert(devices).values({ name: 'p', keyHash: 'h2', userId: other.id }).returning()
    expect(device.userId).toBe(other.id)
  })
})

describe('the export tables', () => {
  let db: Database
  let close: () => Promise<void>
  let userId: string
  let deviceId: string
  let captureId: string
  let folderId: string
  let connectionId: string
  let driveFolderRowId: string
  let runId: string

  beforeEach(async () => {
    ;({ db, close } = await createTestDb())
    const [u] = await db.insert(users).values({ name: 'U' }).returning()
    userId = u.id
    const [d] = await db.insert(devices).values({ name: 'd', keyHash: 'k', userId }).returning()
    deviceId = d.id
    const [f] = await db.insert(folders).values({ name: 'Math' }).returning()
    folderId = f.id
    const [c] = await db.insert(captures).values({
      clientId: '11111111-1111-4111-8111-111111111111', type: 'lecture', title: 'T',
      startedAt: new Date('2026-09-18T09:00:00Z'), durationSeconds: 60, source: 'ios',
      deviceId, folderId,
    }).returning()
    captureId = c.id
    const [g] = await db.insert(googleConnections).values({
      userId, googleAccountId: 'perm-1', googleEmail: 'u@example.com',
      refreshTokenEnc: 'v1.a.b.c', scopes: 'https://www.googleapis.com/auth/drive.file',
    }).returning()
    connectionId = g.id
    const [df] = await db.insert(driveFolders).values({
      userId, connectionId, driveFolderId: 'drv-math', name: 'Math', origin: 'picked',
    }).returning()
    driveFolderRowId = df.id
    const [r] = await db.insert(exportRuns).values({
      userId, connectionId, googleAccountId: 'perm-1', kind: 'single', mode: 'single', request: {},
    }).returning()
    runId = r.id
  })
  afterEach(async () => { await close() })

  /** Insert through raw SQL so a missing column is Postgres's complaint, not TypeScript's. */
  async function rawInsertRejects(statement: string) {
    // Drizzle wraps Postgres's error; the not-null complaint is on the cause.
    const error = await db.execute(sql.raw(statement)).then(() => null, (e: Error) => e)
    expect(String((error?.cause as Error | undefined)?.message ?? error))
      .toMatch(/null value in column "user_id"/)
  }

  it('every table rejects a row without user_id', async () => {
    await rawInsertRejects(`INSERT INTO google_connections (google_account_id, google_email, refresh_token_enc, scopes) VALUES ('p','e','t','s')`)
    await rawInsertRejects(`INSERT INTO drive_folders (connection_id, drive_folder_id, name, origin) VALUES ('${connectionId}','x','n','picked')`)
    await rawInsertRejects(`INSERT INTO folder_mappings (connection_id, folder_id, drive_folder_ref) VALUES ('${connectionId}','${folderId}','${driveFolderRowId}')`)
    await rawInsertRejects(`INSERT INTO oauth_sessions (device_id, state_hash, code_verifier, purpose, target, expires_at) VALUES ('${deviceId}','s','v','connect','{}', now())`)
    await rawInsertRejects(`INSERT INTO export_runs (google_account_id, kind, mode, request) VALUES ('p','single','single','{}')`)
    await rawInsertRejects(`INSERT INTO export_items (run_id, capture_id) VALUES ('${runId}','${captureId}')`)
    await rawInsertRejects(`INSERT INTO capture_exports (google_account_id, capture_id, parent_drive_folder_id, drive_file_id, content_hash) VALUES ('p','${captureId}','x','f','h')`)
  })

  it('the rows the fixtures inserted are all readable', async () => {
    await db.insert(folderMappings).values({ userId, connectionId, folderId, driveFolderRef: driveFolderRowId })
    await db.insert(oauthSessions).values({
      userId, deviceId, stateHash: 'sh', codeVerifier: 'cv', purpose: 'pick',
      target: { kind: 'mapping', folderId }, expiresAt: new Date(Date.now() + 600_000),
    })
    await db.insert(exportItems).values({ runId, userId, captureId, parentDriveFolderId: 'drv-math' })
    expect(await db.select().from(folderMappings)).toHaveLength(1)
    expect((await db.select().from(oauthSessions))[0].target).toEqual({ kind: 'mapping', folderId })
    expect((await db.select().from(exportItems))[0].status).toBe('pending')
  })

  it('capture_exports is unique on (user, account, capture, parent)', async () => {
    const row = {
      userId, googleAccountId: 'perm-1', captureId, parentDriveFolderId: 'drv-math',
      driveFileId: 'doc-1', contentHash: 'h',
    }
    await db.insert(captureExports).values(row)
    await expect(db.insert(captureExports).values({ ...row, driveFileId: 'doc-2' })).rejects.toThrow()
    // A different destination is a different Doc (the per-lecture override).
    await db.insert(captureExports).values({ ...row, parentDriveFolderId: 'drv-revision', driveFileId: 'doc-3' })
  })

  it('allows one active bulk run per user, and any number of finished ones', async () => {
    const bulk = { userId, connectionId, googleAccountId: 'perm-1', kind: 'bulk' as const, mode: 'mirror' as const, request: {} }
    await db.insert(exportRuns).values({ ...bulk, status: 'running' })
    await expect(db.insert(exportRuns).values({ ...bulk, status: 'pending' })).rejects.toThrow()
    await expect(db.insert(exportRuns).values({ ...bulk, status: 'paused_reconnect' })).rejects.toThrow()
    await db.insert(exportRuns).values({ ...bulk, status: 'finished' })
    await db.insert(exportRuns).values({ ...bulk, status: 'cancelled' })
    // Single runs may sit alongside the active bulk run.
    await db.insert(exportRuns).values({ ...bulk, kind: 'single', mode: 'single', status: 'running' })
  })

  it('a second user may have their own active bulk run', async () => {
    const [other] = await db.insert(users).values({ name: 'Other' }).returning()
    const bulk = { googleAccountId: 'perm-1', kind: 'bulk' as const, mode: 'map' as const, request: {}, status: 'running' as const }
    await db.insert(exportRuns).values({ ...bulk, userId })
    await db.insert(exportRuns).values({ ...bulk, userId: other.id })
  })

  it('deleting the connection cascades to folders and mappings, and keeps runs and records', async () => {
    await db.insert(folderMappings).values({ userId, connectionId, folderId, driveFolderRef: driveFolderRowId })
    await db.insert(captureExports).values({
      userId, googleAccountId: 'perm-1', captureId, parentDriveFolderId: 'drv-math', driveFileId: 'doc', contentHash: 'h',
    })
    await db.delete(googleConnections).where(eq(googleConnections.id, connectionId))
    expect(await db.select().from(driveFolders)).toHaveLength(0)
    expect(await db.select().from(folderMappings)).toHaveLength(0)
    expect(await db.select().from(captureExports)).toHaveLength(1)
    const [run] = await db.select().from(exportRuns)
    expect(run.connectionId).toBeNull()
  })

  it('drive_folders dedupes created folders by (connection, murmur folder, parent) and by requestId', async () => {
    const created = {
      userId, connectionId, name: 'Math', origin: 'created' as const, murmurFolderId: folderId,
      parentDriveFolderId: 'drv-root',
    }
    await db.insert(driveFolders).values({ ...created, driveFolderId: 'c1' })
    await expect(db.insert(driveFolders).values({ ...created, driveFolderId: 'c2' })).rejects.toThrow()
    const requestId = '22222222-2222-4222-8222-222222222222'
    await db.insert(driveFolders).values({ userId, connectionId, name: 'X', origin: 'created', driveFolderId: 'c3', requestId })
    await expect(db.insert(driveFolders).values({ userId, connectionId, name: 'Y', origin: 'created', driveFolderId: 'c4', requestId })).rejects.toThrow()
    // One Drive folder is one row per connection.
    await expect(db.insert(driveFolders).values({ userId, connectionId, name: 'dup', origin: 'picked', driveFolderId: 'drv-math' })).rejects.toThrow()
  })
})
