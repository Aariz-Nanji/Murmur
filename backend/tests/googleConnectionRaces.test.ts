import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq, getTableName, isTable } from 'drizzle-orm'
import { exportItems, exportRuns, googleConnections } from '@/db/schema'
import type { Database } from '@/db/client'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { FakeGoogleOAuth } from '@/google/fakeOAuth'
import {
  accessTokenFor, cancelActiveRuns, disconnect, invalidateAccessToken, resumePausedRuns,
} from '@/google/connection'
import { decryptRefreshToken, encryptRefreshToken } from '@/google/crypto'
import type { ExportDeps } from '@/export/deps'
import { createRun, type ExportRequest } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import { drainExports } from '@/export/run'
import { TEST_TOKEN_KEY } from './helpers/google'
import {
  setupExport, seedDefaultUser, seedConnection, seedLecture, interceptCall, refreshTokenOf, revokeGrant,
  type SeededUser,
} from './helpers/export'

/**
 * Reviewer item 5: the connection's own transitions. Disconnect must fence export admission
 * before it revokes; cancel's two statements must commit together; pause, resume and cancel bump
 * the run's version; and a token write or an `invalid_grant` from a token that has since been
 * replaced (a reconnect) must not clobber the newer one.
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
const connectionRow = async () => (await db.select().from(googleConnections).where(eq(googleConnections.id, connectionId)))[0]
const storedToken = async () => decryptRefreshToken((await connectionRow()).refreshTokenEnc, user.userId, { current: TEST_TOKEN_KEY, previous: null })

async function start(req: ExportRequest = { kind: 'bulk', mode: 'mirror' }) {
  const r = await createRun(deps, user.userId, user.deviceId, req)
  if (!r.ok) throw new Error(`createRun: ${r.error}`)
  return r.run
}

/** As a reconnect landing on another instance: the stored refresh token is now `token`. */
async function reconnectWith(token: string) {
  await db.update(googleConnections)
    .set({ refreshTokenEnc: encryptRefreshToken(token, user.userId, TEST_TOKEN_KEY) })
    .where(eq(googleConnections.id, connectionId))
}

/** `db` (and every transaction it opens) with `update(<table named>)` throwing. */
function failingUpdatesOf(target: object, table: string): Database {
  return new Proxy(target, {
    get(t, key) {
      const value = Reflect.get(t, key) as unknown
      if (key === 'update') {
        return (tbl: unknown) => {
          if (isTable(tbl) && getTableName(tbl) === table) throw new Error(`simulated crash updating ${table}`)
          return (value as (x: unknown) => unknown).call(t, tbl)
        }
      }
      if (key === 'transaction') {
        return (fn: (tx: unknown) => Promise<unknown>, ...rest: unknown[]) =>
          (value as (...a: unknown[]) => Promise<unknown>).call(t, (tx: object) => fn(failingUpdatesOf(tx, table)), ...rest)
      }
      return typeof value === 'function' ? (value as (...a: unknown[]) => unknown).bind(t) : value
    },
  }) as Database
}

describe('connection transitions racing exports', () => {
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

  it('disconnect fences export admission before it revokes: no run starts against the old account', async () => {
    let during: Awaited<ReturnType<typeof createRun>> | null = null
    interceptCall(oauth, 'revoke', 1, async () => {
      during = await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror' })
    })
    const result = await disconnect(deps, user.userId)
    expect(result).toMatchObject({ disconnected: true, revoked: true })
    expect(during).toMatchObject({ ok: false, error: 'not_connected' })
    expect(await db.select().from(exportRuns)).toHaveLength(0)
  })

  it("disconnect's cancel commits the run and its items together, or neither", async () => {
    const run = await start()
    await prepareRun(deps, run)
    await expect(cancelActiveRuns(failingUpdatesOf(db, 'export_items'), user.userId)).rejects.toThrow('simulated crash')
    // The run is not left cancelled over items still pending.
    expect((await runRow(run.id)).status).toBe('running')
  })

  it('pause, resume and cancel each bump the run version', async () => {
    const run = await start()
    await prepareRun(deps, run)
    const v0 = (await runRow(run.id)).version

    revokeGrant(oauth, user.userId, connectionId)
    await drainExports(deps, user.userId, DRAIN)
    const paused = await runRow(run.id)
    expect(paused.status).toBe('paused_reconnect')
    expect(paused.version).toBeGreaterThan(v0)

    oauth.invalidRefreshTokens.delete(refreshTokenOf(user.userId))
    await db.update(googleConnections).set({ status: 'active' }).where(eq(googleConnections.id, connectionId))
    await resumePausedRuns(db, user.userId)
    const resumed = await runRow(run.id)
    expect(resumed.status).toBe('running')
    expect(resumed.version).toBeGreaterThan(paused.version)

    await cancelActiveRuns(db, user.userId)
    const cancelled = await runRow(run.id)
    expect(cancelled.status).toBe('cancelled')
    expect(cancelled.version).toBeGreaterThan(resumed.version)
  })

  it('an invalid_grant for a token a reconnect has replaced does not mark the connection or pause runs', async () => {
    const run = await start()
    await prepareRun(deps, run)
    invalidateAccessToken(connectionId)
    // The refresh with the old token is in flight when the reconnect stores a new one; Google
    // then refuses the old token.
    interceptCall(oauth, 'refresh', 1, async () => {
      await reconnectWith('rt-after-reconnect')
      oauth.invalidRefreshTokens.add(refreshTokenOf(user.userId))
    })
    const token = await accessTokenFor(deps, user.userId)

    expect(token).toMatchObject({ ok: true, token: expect.stringContaining('rt-after-reconnect') })
    expect((await connectionRow()).status).toBe('active')
    expect((await runRow(run.id)).status).toBe('running')
  })

  it('a rotated refresh token does not overwrite one a reconnect stored meanwhile', async () => {
    oauth.rotateRefreshTokens = true
    invalidateAccessToken(connectionId)
    interceptCall(oauth, 'refresh', 1, () => reconnectWith('rt-after-reconnect'))
    await accessTokenFor(deps, user.userId)
    // The reconnect's token, or that token rotated by the refresh that read it; never the old one.
    expect(await storedToken()).toMatch(/^rt-after-reconnect/)
  })
})
