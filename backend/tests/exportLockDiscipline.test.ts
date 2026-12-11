import { describe, it, expect, beforeAll, afterAll } from 'vitest'
import { drizzle } from 'drizzle-orm/pglite'
import { eq } from 'drizzle-orm'
import * as schema from '@/db/schema'
import { exportItems, exportRuns, googleConnections } from '@/db/schema'
import type { Database } from '@/db/client'
import { DriveError } from '@/google/drive'
import { FakeDriveClient } from '@/google/fakeDrive'
import { FakeGoogleOAuth } from '@/google/fakeOAuth'
import { disconnect, invalidateAccessToken } from '@/google/connection'
import { ensureChildFolderDetailed, removeMapping, setMapping } from '@/google/folders'
import { completeCallback, startSession } from '@/google/sessions'
import type { ExportDeps } from '@/export/deps'
import { createRun } from '@/export/runs'
import { prepareRun } from '@/export/plan'
import { cancelRun, drainExports, listRuns, retryRun, runItems, runSummary } from '@/export/run'
import { STRANDED_AFTER_MS } from '@/notes/job'
import { createTestDbUpTo, testGoogleConfig } from './helpers/google'
import {
  seedDefaultUser, seedConnection, seedFolder, seedLecture, refreshTokenOf, revokeGrant, type SeededUser,
} from './helpers/export'

/**
 * The lock discipline of `google/fence.ts`, checked on the SQL the code actually sends.
 *
 * The test database is PGlite: one connection, so two transactions can never be open at once and
 * a deadlock cannot be provoked here. What can be checked without a second connection is the
 * rule the no-deadlock argument rests on. Every statement of a scenario that walks each
 * transaction in `export/*` and `google/*` is recorded (Drizzle's logger), with where each
 * transaction begins and ends, and the trace must show that:
 *
 *   1. every transaction starts by taking the user mutex, then the connection row;
 *   2. no statement anywhere asks for a shared row lock, so no lock is ever upgraded;
 *   3. within a transaction, runs are locked before any item, folder or pairing is written, and
 *      several runs are locked in id order;
 *   4. every write outside a transaction is one of the single-row compare-and-sets the argument
 *      allows, and none of them touches a table whose foreign keys could wait on a transaction;
 *   5. no Drive or OAuth call is made while a transaction is open.
 */

type Event =
  | { kind: 'begin' } | { kind: 'end' }
  | { kind: 'sql'; query: string; inTx: boolean }
  | { kind: 'network'; call: string; inTx: boolean }

const trace: Event[] = []
let depth = 0
let seedDb: Database
let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient
let oauth: FakeGoogleOAuth
let deps: ExportDeps
let user: SeededUser

const DRAIN = { budgetMs: 60_000, itemReserveMs: 0 }

/** Records each call of each method of a fake, and whether a transaction was open at the time. */
function traced<T extends object>(name: string, target: T): T {
  return new Proxy(target, {
    get(t, key) {
      const value = Reflect.get(t, key) as unknown
      if (typeof value !== 'function' || typeof key !== 'string') return value
      return (...args: unknown[]) => {
        const result = (value as (...a: unknown[]) => unknown).apply(t, args)
        if (result instanceof Promise) trace.push({ kind: 'network', call: `${name}.${key}`, inTx: depth > 0 })
        return result
      }
    },
  })
}

/** The callback query Google would send back for a new session. */
async function begin(purpose: 'connect' | 'pick', target: Parameters<typeof startSession>[1]['target'] = { kind: 'default' }) {
  const { authorizeUrl } = await startSession(deps, { userId: user.userId, deviceId: user.deviceId, purpose, target })
  return new URL(authorizeUrl).searchParams.get('state')!
}

async function grantFor(code: string, accountId: string, refreshToken: string) {
  oauth.issueCode(code, { refreshToken, accessToken: `ya29.${code}` })
  drive.accounts.set(`ya29.${code}`, { email: `${accountId}@example.test`, permissionId: accountId })
}

async function start(req: Parameters<typeof createRun>[3]) {
  const r = await createRun(deps, user.userId, user.deviceId, req)
  if (!r.ok) throw new Error(`createRun: ${r.error}`)
  return r.run
}

/** Walks every transaction in the two modules at least once. */
async function scenario() {
  const account = `acct-${user.userId}`
  const physics = await seedFolder(seedDb, 'Physics')
  const maths = await seedFolder(seedDb, 'Maths')
  await seedLecture(seedDb, { deviceId: user.deviceId, folderId: physics.id })
  await seedLecture(seedDb, { deviceId: user.deviceId, folderId: maths.id })
  const unfiled = await seedLecture(seedDb, { deviceId: user.deviceId })

  // Admission (and a refused second bulk run), prepare with a saved pairing, a full Drive.
  const first = await start({ kind: 'bulk', mode: 'map', unmapped: 'create' })
  expect(await createRun(deps, user.userId, user.deviceId, { kind: 'bulk', mode: 'mirror' }))
    .toMatchObject({ ok: false, error: 'export_in_progress' })
  drive.failNext('createDoc', new DriveError('unavailable', 503, 'x'))
  drive.failNext('createDoc', new DriveError('storage_full', 403, 'x'))
  await drainExports(deps, user.userId, DRAIN)
  expect((await runSummary(db, user.userId, first.id))?.status).toBe('failed')

  // Retry, a second run refused a reopen, finish.
  expect((await retryRun(db, user.userId, first.id)).ok).toBe(true)
  await seedDb.update(exportItems).set({ nextAttemptAt: new Date(0) }).where(eq(exportItems.runId, first.id))
  await drainExports(deps, user.userId, DRAIN)
  expect((await runSummary(db, user.userId, first.id))?.status).toBe('finished')

  // Cancel, and settling what a dead worker left under a cancelled run.
  const second = await start({ kind: 'bulk', mode: 'mirror' })
  expect(await prepareRun(deps, second)).toBe('running')
  const single = await start({ kind: 'single', captureId: unfiled.id })
  await cancelRun(db, user.userId, single.id)
  const [stranded] = await seedDb.select().from(exportItems).where(eq(exportItems.runId, second.id))
  await seedDb.update(exportItems).set({ status: 'running', updatedAt: new Date(Date.now() - STRANDED_AFTER_MS - 1000) })
    .where(eq(exportItems.id, stranded.id))
  await cancelRun(db, user.userId, second.id)
  await listRuns(db, user.userId)
  await runItems(db, user.userId, second.id, 'all')
  expect((await retryRun(db, user.userId, second.id)).ok).toBe(true)

  // A refused refresh pauses; reconnecting the same account resumes; a rotated token is stored.
  const third = await start({ kind: 'bulk', mode: 'mirror' })
  const [connection] = await seedDb.select().from(googleConnections).where(eq(googleConnections.userId, user.userId))
  revokeGrant(oauth, user.userId, connection.id)
  await drainExports(deps, user.userId, DRAIN)
  const fourth = await start({ kind: 'single', captureId: unfiled.id }).catch(() => null)
  expect(fourth).toBeNull()
  await drainExports(deps, user.userId, DRAIN)
  expect((await runSummary(db, user.userId, third.id))?.status).toBe('paused_reconnect')
  oauth.invalidRefreshTokens.delete(refreshTokenOf(user.userId))
  await grantFor('same', account, refreshTokenOf(user.userId))
  expect(await completeCallback(deps, new URLSearchParams({ state: await begin('connect'), code: 'same' })))
    .toMatchObject({ result: 'ok' })
  oauth.rotateRefreshTokens = true
  invalidateAccessToken(connection.id)
  await drainExports(deps, user.userId, DRAIN)
  oauth.rotateRefreshTokens = false
  expect((await runSummary(db, user.userId, third.id))?.status).toBe('finished')

  // The Picker, pairings and "Create folder".
  drive.seedFolder('drv-picked', 'Picked')
  await grantFor('pick', account, 'rt-after-pick')
  const picked = await completeCallback(deps, new URLSearchParams({
    state: await begin('pick', { kind: 'mapping', folderId: physics.id }), code: 'pick', picked_file_ids: 'drv-picked',
  }))
  expect(picked).toMatchObject({ result: 'ok' })
  const made = await ensureChildFolderDetailed(deps, user.userId, {
    parentDriveFolderId: 'drv-default', name: 'Made', requestId: '11111111-1111-4111-8111-111111111111',
  })
  expect((await setMapping(db, user.userId, maths.id, made.row.id)).ok).toBe(true)
  // A mirror folder the person renamed, then deleted, in Drive: renamed back, then forgotten and remade.
  const mirror = { parentDriveFolderId: 'drv-default', name: 'Maths', murmurFolderId: maths.id }
  const mirrored = await ensureChildFolderDetailed(deps, user.userId, mirror)
  await ensureChildFolderDetailed(deps, user.userId, { ...mirror, name: 'Mathematics' })
  drive.remove(mirrored.row.driveFolderId)
  expect((await ensureChildFolderDetailed(deps, user.userId, mirror)).created).toBe(true)
  expect(await removeMapping(db, user.userId, maths.id)).toBe(true)

  // Another account replaces the connection under an active run; then a disconnect.
  const fifth = await start({ kind: 'bulk', mode: 'mirror' })
  await grantFor('other', 'acct-other', 'rt-other')
  expect(await completeCallback(deps, new URLSearchParams({ state: await begin('connect'), code: 'other' })))
    .toMatchObject({ result: 'ok' })
  expect((await runSummary(db, user.userId, fifth.id))?.status).toBe('cancelled')
  expect(await retryRun(db, user.userId, first.id)).toEqual({ ok: false, status: 409, error: 'account_mismatch' })
  expect((await disconnect(deps, user.userId)).disconnected).toBe(true)
  expect(await seedDb.select().from(exportRuns).where(eq(exportRuns.status, 'running'))).toHaveLength(0)
}

const sqlOf = (events: Event[]) => events.filter((e): e is Extract<Event, { kind: 'sql' }> => e.kind === 'sql')

/** The statements of each transaction in the trace, in order. */
function transactions(): string[][] {
  const out: string[][] = []
  let current: string[] | null = null
  for (const e of trace) {
    if (e.kind === 'begin') current = []
    else if (e.kind === 'end') { if (current) out.push(current); current = null } else if (e.kind === 'sql' && current) current.push(e.query)
  }
  return out
}

const isWrite = (q: string) => /^(insert|update|delete) /.test(q)

describe('the lock discipline, on the SQL actually sent', () => {
  beforeAll(async () => {
    const made = await createTestDbUpTo('9999')
    close = made.close
    seedDb = made.db
    const logged = drizzle(made.client, {
      schema, logger: { logQuery: (query) => { trace.push({ kind: 'sql', query, inTx: depth > 0 }) } },
    }) as unknown as Database
    db = new Proxy(logged, {
      get(target, key) {
        if (key === 'transaction') {
          return async (...args: Parameters<Database['transaction']>) => {
            trace.push({ kind: 'begin' })
            depth += 1
            try {
              return await target.transaction(...args)
            } finally {
              depth -= 1
              trace.push({ kind: 'end' })
            }
          }
        }
        const value = Reflect.get(target, key)
        return typeof value === 'function' ? value.bind(target) : value
      },
    })
    drive = new FakeDriveClient()
    oauth = new FakeGoogleOAuth()
    deps = { db, drive: traced('drive', drive), oauth: traced('oauth', oauth), config: testGoogleConfig() }
    user = await seedDefaultUser(seedDb)
    await seedConnection(seedDb, user.userId, { defaultFolder: { driveFolderId: 'drv-default', name: 'Murmur Notes' }, drive })
    await scenario()
  }, 60_000)
  afterAll(async () => { await close() })

  it('the scenario opened transactions and made Drive and OAuth calls', () => {
    expect(transactions().length).toBeGreaterThan(30)
    expect(trace.filter((e) => e.kind === 'network').length).toBeGreaterThan(20)
  })

  it('every transaction first takes the user mutex, then the connection row', () => {
    for (const statements of transactions()) {
      expect(statements[0]).toMatch(/^select "id" from "users" where "users"\."id" = \$1 for no key update$/)
      expect(statements[1]).toMatch(/ from "google_connections" where "google_connections"\."user_id" = \$1 limit \$2 for update$/)
    }
  })

  it('no statement takes a shared row lock, so none is ever upgraded', () => {
    for (const { query } of sqlOf(trace)) expect(query).not.toMatch(/ for (key )?share/)
  })

  it('only the fence locks users and connections, and runs are locked in id order before lower rows are written', () => {
    for (const statements of transactions()) {
      const rest = statements.slice(2)
      let wroteBelowRuns = false
      for (const q of rest) {
        if (/ for (no key )?update$/.test(q)) {
          // The only explicit locks after the fence's two are on runs, taken before any lower write.
          expect(q).toMatch(/ from "export_runs" /)
          expect(wroteBelowRuns).toBe(false)
          if (!/"export_runs"\."id" = \$/.test(q)) expect(q).toMatch(/ order by "export_runs"\."id" asc for update$/)
        }
        if (/^(insert into|update|delete from) "(export_items|drive_folders|folder_mappings)"/.test(q)) wroteBelowRuns = true
      }
    }
  })

  it('a connection is deleted only with every run of the user already locked', () => {
    const deleting = transactions().filter((t) => t.some((q) => q.startsWith('delete from "google_connections"')))
    expect(deleting.length).toBeGreaterThanOrEqual(2)
    for (const statements of deleting) {
      const at = statements.findIndex((q) => q.startsWith('delete from "google_connections"'))
      expect(statements.slice(0, at).some((q) =>
        /from "export_runs" where "export_runs"\."user_id" = \$1 order by "export_runs"\."id" asc for update$/.test(q))).toBe(true)
    }
  })

  it('every write outside a transaction is a single-row compare-and-set the argument allows', () => {
    const allowed = [
      // An item, on its version: a claim, or a worker recording what it did.
      /^update "export_items" set .* where \("export_items"\."id" = \$\d+ and "export_items"\."user_id" = \$\d+ and "export_items"\."version" = \$\d+\) returning /,
      // A run, on its version: prepare's claim and its outcomes.
      /^update "export_runs" set .* where \("export_runs"\."id" = \$\d+ and "export_runs"\."user_id" = \$\d+ and "export_runs"\."version" = \$\d+ and "export_runs"\."status" in \([^)]*\)\) returning /,
      // The stored refresh token, on the token the refresh started from.
      /^update "google_connections" set "refresh_token_enc" = \$\d+, "updated_at" = \$\d+ where \("google_connections"\."id" = \$\d+ and "google_connections"\."user_id" = \$\d+ and "google_connections"\."refresh_token_enc" = \$\d+\) returning /,
      // A folder's name as last seen in Drive.
      /^update "drive_folders" set "name" = \$\d+, "updated_at" = \$\d+ where \("drive_folders"\."id" = \$\d+ and "drive_folders"\."user_id" = \$\d+\) returning /,
      // OAuth sessions and the Doc record: tables no fenced transaction locks.
      /^(insert into|update) "oauth_sessions" /,
      /^insert into "capture_exports" /,
      // Unpairing: one row, and a delete checks no foreign key.
      /^delete from "folder_mappings" where \("folder_mappings"\."user_id" = \$\d+ and "folder_mappings"\."folder_id" = \$\d+\) returning /,
    ]
    const outside = sqlOf(trace).filter((e) => !e.inTx && isWrite(e.query)).map((e) => e.query)
    expect(outside.length).toBeGreaterThan(20)
    const strays = [...new Set(outside.filter((q) => !allowed.some((re) => re.test(q))))]
    expect(strays).toEqual([])
  })

  it('no Drive or OAuth call is made while a transaction is open', () => {
    const inside = trace.filter((e) => e.kind === 'network' && e.inTx)
    expect(inside).toEqual([])
  })
})
