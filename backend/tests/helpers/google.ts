import { PGlite } from '@electric-sql/pglite'
import { drizzle } from 'drizzle-orm/pglite'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import * as schema from '@/db/schema'
import type { Database } from '@/db/client'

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
