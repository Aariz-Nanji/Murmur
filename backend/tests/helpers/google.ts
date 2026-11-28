import { PGlite } from '@electric-sql/pglite'
import { drizzle } from 'drizzle-orm/pglite'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import * as schema from '@/db/schema'
import type { Database } from '@/db/client'
import type { GoogleConfig } from '@/google/config'
import type { GoogleDeps } from '@/google/connection'
import { encryptRefreshToken } from '@/google/crypto'
import { DRIVE_FILE_SCOPE } from '@/google/oauth'
import { FakeGoogleOAuth } from '@/google/fakeOAuth'
import { FakeDriveClient } from '@/google/fakeDrive'
import { generateDeviceKey, hashDeviceKey } from '@/auth/deviceKey'

/**
 * Shared fixtures for the Drive export tests (W1 owns this file; W2's tests import it).
 *
 * Kept apart from `helpers/db.ts` on purpose: that file is what every test in the suite boots
 * through, and a change to it is a change to all of them.
 */

function migrationFiles(): string[] {
  return readdirSync(join(process.cwd(), 'drizzle')).filter((f) => f.endsWith('.sql')).sort()
}

async function replay(client: PGlite, files: string[]): Promise<void> {
  for (const file of files) {
    const sql = readFileSync(join(process.cwd(), 'drizzle', file), 'utf8')
    for (const statement of sql.split('--> statement-breakpoint')) {
      const trimmed = statement.trim()
      if (trimmed) await client.exec(trimmed)
    }
  }
}

/**
 * A database with every migration whose file name sorts **before** `migrationPrefix` applied,
 * and none from it onwards. `createTestDbUpTo('0007')` is the schema as production had it before
 * the Drive export migration, which is what a backfill test needs: rows inserted here are the
 * "existing data" the next migration must carry across.
 *
 * Use the raw `client` to insert rows, because the Drizzle schema describes the *final* tables
 * and would name columns that do not exist yet.
 */
export async function createTestDbUpTo(migrationPrefix: string): Promise<{
  client: PGlite
  db: Database
  close: () => Promise<void>
}> {
  const client = new PGlite()
  await replay(client, migrationFiles().filter((f) => f < migrationPrefix))
  const db = drizzle(client, { schema }) as unknown as Database
  return { client, db, close: () => client.close() }
}

/** Apply every migration from `fromPrefix` onwards (inclusive), in order. */
export async function applyRemainingMigrations(client: PGlite, fromPrefix: string): Promise<void> {
  await replay(client, migrationFiles().filter((f) => f >= fromPrefix))
}

/**
 * A fixed 32-byte key for token-encryption tests. Obviously fake and never a real deployment's
 * key: it is the bytes 0..31.
 */
export const TEST_TOKEN_KEY = Buffer.from(Array.from({ length: 32 }, (_, i) => i))
/** A second fake key, for rotation tests (bytes 32..63). */
export const TEST_PREVIOUS_TOKEN_KEY = Buffer.from(Array.from({ length: 32 }, (_, i) => i + 32))

export const TEST_REDIRECT_URI = 'https://example.test/api/google/oauth/callback'

/** A complete `GoogleConfig` of obvious fakes. */
export function testGoogleConfig(over: Partial<GoogleConfig> = {}): GoogleConfig {
  return {
    clientId: 'test-client-id.apps.googleusercontent.com',
    clientSecret: 'test-client-secret',
    redirectUri: TEST_REDIRECT_URI,
    tokenKey: TEST_TOKEN_KEY,
    previousTokenKey: null,
    picker: null,
    ...over,
  }
}

/**
 * Sets the Google environment variables to the same fakes, for route tests that go through
 * `missingGoogleConfig()`. Returns a function that puts the environment back.
 */
export function setTestGoogleEnv(): () => void {
  const values: Record<string, string> = {
    GOOGLE_CLIENT_ID: 'test-client-id.apps.googleusercontent.com',
    GOOGLE_CLIENT_SECRET: 'test-client-secret',
    GOOGLE_OAUTH_REDIRECT_URI: TEST_REDIRECT_URI,
    GOOGLE_TOKEN_KEY: TEST_TOKEN_KEY.toString('base64'),
  }
  const saved: Record<string, string | undefined> = {}
  for (const [k, v] of Object.entries(values)) {
    saved[k] = process.env[k]
    process.env[k] = v
  }
  return () => {
    for (const [k, v] of Object.entries(saved)) {
      if (v === undefined) delete process.env[k]
      else process.env[k] = v
    }
  }
}

/** Fakes for every Google dependency, around a test database. */
export function fakeGoogleDeps(db: Database, over: Partial<GoogleConfig> = {}): {
  deps: GoogleDeps; oauth: FakeGoogleOAuth; drive: FakeDriveClient
} {
  const oauth = new FakeGoogleOAuth()
  const drive = new FakeDriveClient()
  return { deps: { db, oauth, drive, config: testGoogleConfig(over) }, oauth, drive }
}

/** A user with one device, and that device's bearer key. */
export async function seedUser(db: Database, name = 'User'): Promise<{
  userId: string; deviceId: string; key: string
}> {
  const [user] = await db.insert(schema.users).values({ name }).returning()
  const key = generateDeviceKey()
  const [device] = await db.insert(schema.devices)
    .values({ name: `${name}'s phone`, keyHash: hashDeviceKey(key), userId: user.id })
    .returning()
  return { userId: user.id, deviceId: device.id, key }
}

/**
 * An active connection for `userId`, with its refresh token encrypted the way production does it.
 * The fake OAuth will refresh `refreshToken` into `ya29.fake-for-<refreshToken>-<n>`.
 */
export async function seedConnection(db: Database, userId: string, opts: {
  googleAccountId?: string; email?: string; refreshToken?: string
  status?: 'active' | 'needs_reconnect'; defaultDriveFolderId?: string | null
} = {}): Promise<schema.GoogleConnectionRow> {
  const refreshToken = opts.refreshToken ?? `1//fake-refresh-${userId.slice(0, 8)}`
  const [row] = await db.insert(schema.googleConnections).values({
    userId,
    googleAccountId: opts.googleAccountId ?? `perm-${userId.slice(0, 8)}`,
    googleEmail: opts.email ?? `${userId.slice(0, 8)}@example.com`,
    refreshTokenEnc: encryptRefreshToken(refreshToken, userId, TEST_TOKEN_KEY),
    scopes: DRIVE_FILE_SCOPE,
    status: opts.status ?? 'active',
    defaultDriveFolderId: opts.defaultDriveFolderId ?? null,
  }).returning()
  return row
}

/** A `drive_folders` row (and, unless told otherwise, the matching folder in the fake Drive). */
export async function seedDriveFolder(
  db: Database,
  connection: schema.GoogleConnectionRow,
  driveFolderId: string,
  name: string,
  opts: { drive?: FakeDriveClient; origin?: 'picked' | 'created' } = {},
): Promise<schema.DriveFolderRow> {
  opts.drive?.seedFolder(driveFolderId, name)
  const [row] = await db.insert(schema.driveFolders).values({
    userId: connection.userId, connectionId: connection.id, driveFolderId, name,
    origin: opts.origin ?? 'picked',
  }).returning()
  return row
}
