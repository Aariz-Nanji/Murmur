import { eq } from 'drizzle-orm'
import { createTestDb } from './db'
import {
  users, devices, folders, captures, notes, transcripts, googleConnections, driveFolders,
  folderMappings, type FOLDER_SUBJECTS,
} from '@/db/schema'
import type { Database } from '@/db/client'
import type { NoteSections } from '@/db/types'
import { generateDeviceKey, hashDeviceKey } from '@/auth/deviceKey'
import { encryptRefreshToken } from '@/google/crypto'
import { invalidateAccessToken } from '@/google/connection'
import type { FakeDriveClient } from '@/google/fakeDrive'
import type { FakeGoogleOAuth } from '@/google/fakeOAuth'
import type { ExportDeps } from '@/export/deps'
import { fakeGoogleDeps, TEST_TOKEN_KEY } from './google'

/**
 * Shared fixtures for W2's export tests: a database, W1's fakes (`fakeGoogleDeps`), and seeders
 * for users, connections, folders and lectures. W2 owns this file (it serves only
 * `tests/export*.test.ts`).
 *
 * Tokens are production's: `accessTokenFor` decrypts the seeded refresh token `rt-<userId>`
 * and `FakeGoogleOAuth` refreshes it into `ya29.fake-for-rt-<userId>-<n>`, so a test can tell
 * from any Drive call's token which user it was made for.
 */
export async function setupExport(): Promise<{
  db: Database; close: () => Promise<void>; drive: FakeDriveClient; oauth: FakeGoogleOAuth; deps: ExportDeps
}> {
  const { db, close } = await createTestDb()
  const { deps, drive, oauth } = fakeGoogleDeps(db)
  return { db, close, drive, oauth, deps }
}

export const refreshTokenOf = (userId: string) => `rt-${userId}`
/** The prefix of every access token the fake OAuth issues for this user. */
export const accessTokenPrefix = (userId: string) => `ya29.fake-for-${refreshTokenOf(userId)}-`

/** As Google revoking the grant: the next refresh answers `invalid_grant`. Drops the cached token. */
export function revokeGrant(oauth: FakeGoogleOAuth, userId: string, connectionId: string): void {
  oauth.invalidRefreshTokens.add(refreshTokenOf(userId))
  invalidateAccessToken(connectionId)
}

export type SeededUser = { userId: string; deviceId: string; key: string }

/** The migration's default user, with a device. */
export async function seedDefaultUser(db: Database, deviceName = 'phone'): Promise<SeededUser> {
  const [u] = await db.select().from(users).where(eq(users.isDefault, true)).limit(1)
  return seedDevice(db, u.id, deviceName)
}

export async function seedUser(db: Database, name: string): Promise<SeededUser> {
  const [u] = await db.insert(users).values({ name }).returning()
  return seedDevice(db, u.id, `${name}'s phone`)
}

export async function seedDevice(db: Database, userId: string, name: string): Promise<SeededUser> {
  const key = generateDeviceKey()
  const [d] = await db.insert(devices).values({ name, keyHash: hashDeviceKey(key), userId }).returning()
  return { userId, deviceId: d.id, key }
}

/**
 * A connection, and (when `defaultFolder` is given) a picked `drive_folders` row set as its
 * default. The fake Drive must already hold the folder, or be told to with `drive`.
 */
export async function seedConnection(db: Database, userId: string, opts: {
  accountId?: string; email?: string; defaultFolder?: { driveFolderId: string; name: string }
  drive?: FakeDriveClient
} = {}) {
  const [connection] = await db.insert(googleConnections).values({
    userId,
    googleAccountId: opts.accountId ?? `acct-${userId}`,
    googleEmail: opts.email ?? `${userId.slice(0, 6)}@example.test`,
    refreshTokenEnc: encryptRefreshToken(refreshTokenOf(userId), userId, TEST_TOKEN_KEY),
    scopes: 'https://www.googleapis.com/auth/drive.file',
  }).returning()
  let defaultRow = null
  if (opts.defaultFolder) {
    opts.drive?.seedFolder(opts.defaultFolder.driveFolderId, opts.defaultFolder.name)
    defaultRow = await seedDriveFolder(db, userId, connection.id, opts.defaultFolder.driveFolderId, opts.defaultFolder.name)
    await db.update(googleConnections).set({ defaultDriveFolderId: opts.defaultFolder.driveFolderId })
      .where(eq(googleConnections.id, connection.id))
  }
  const [fresh] = await db.select().from(googleConnections).where(eq(googleConnections.id, connection.id))
  return { connection: fresh, defaultRow }
}

export async function seedDriveFolder(
  db: Database, userId: string, connectionId: string, driveFolderId: string, name: string,
) {
  const [row] = await db.insert(driveFolders).values({
    userId, connectionId, driveFolderId, name, origin: 'picked',
  }).returning()
  return row
}

export async function seedMapping(
  db: Database, userId: string, connectionId: string, folderId: string, driveFolderRef: string,
) {
  await db.insert(folderMappings).values({ userId, connectionId, folderId, driveFolderRef })
}

export async function seedFolder(
  db: Database, name: string, subject: (typeof FOLDER_SUBJECTS)[number] | null = null,
) {
  const [f] = await db.insert(folders).values({ name, subject }).returning()
  return f
}

let nextClientId = 0
export async function seedLecture(db: Database, a: {
  deviceId: string | null; title?: string; folderId?: string | null; startedAt?: Date
  type?: 'lecture' | 'meeting' | 'dictation'
  status?: 'transcribing' | 'syncing' | 'generating' | 'ready' | 'transcript_only' | 'failed'
  sections?: NoteSections | null; transcript?: string | null
}) {
  nextClientId += 1
  const [capture] = await db.insert(captures).values({
    clientId: `eeeeeeee-0000-4000-8000-${String(nextClientId).padStart(12, '0')}`,
    type: a.type ?? 'lecture',
    title: a.title ?? `Lecture ${nextClientId}`,
    startedAt: a.startedAt ?? new Date(Date.UTC(2026, 8, 1, 9, 0, nextClientId)),
    durationSeconds: 3000,
    source: 'ios',
    status: a.status ?? 'ready',
    folderId: a.folderId ?? null,
    deviceId: a.deviceId,
  }).returning()
  const transcript = a.transcript === undefined ? 'Spoken words.' : a.transcript
  if (transcript !== null) {
    await db.insert(transcripts).values({ captureId: capture.id, fullText: transcript, engine: 'test' })
  }
  const sections = a.sections === undefined ? { summary: `About ${capture.title}.` } : a.sections
  if (sections !== null) {
    await db.insert(notes).values({
      captureId: capture.id, sections, model: 'test-model', promptVersion: 'notes-v4',
      generatedAt: new Date('2026-09-02T10:00:00Z'),
    })
  }
  return capture
}

/** A fresh note version, as a regeneration would add. */
export async function addNote(db: Database, captureId: string, sections: NoteSections, at: Date) {
  await db.insert(notes).values({ captureId, sections, model: 'test-model', promptVersion: 'notes-v4', generatedAt: at })
}

export function request(path: string, method: string, key: string | false, body?: unknown): Request {
  return new Request(`https://example.test${path}`, {
    method,
    headers: {
      ...(key ? { authorization: `Bearer ${key}` } : {}),
      ...(body === undefined ? {} : { 'content-type': 'application/json' }),
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  })
}

/**
 * The `nth` call (1-based) of `obj[method]` first awaits `before`, then does what it would have
 * done (or throws, if `before` does). The interleaving of another request landing while a drain
 * is awaiting Google.
 */
export function interceptCall<T extends object>(obj: T, method: keyof T & string, nth: number, before: () => Promise<unknown>): void {
  const original = (obj[method] as (...a: unknown[]) => Promise<unknown>).bind(obj)
  let n = 0
  ;(obj as Record<string, unknown>)[method] = async (...args: unknown[]) => {
    n += 1
    if (n === nth) await before()
    return original(...args)
  }
}
