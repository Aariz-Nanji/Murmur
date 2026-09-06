import { PGlite } from '@electric-sql/pglite'
import { drizzle } from 'drizzle-orm/pglite'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import * as schema from '@/db/schema'
import type { Database } from '@/db/client'

/**
 * A real Postgres, compiled to WASM, running in this process.
 *
 * Using PGlite rather than mocks means tests exercise actual SQL — enum constraints, foreign
 * keys, unique indexes and cascading deletes all behave as they will in production. Using it
 * rather than a Docker container means the suite needs no daemon, no ports and no network.
 */
export async function createTestDb(): Promise<{
  db: Database
  close: () => Promise<void>
}> {
  const client = new PGlite()
  const db = drizzle(client, { schema }) as unknown as Database

  // Apply the same generated migrations production uses, so a schema change that breaks
  // migration is caught here rather than on deploy.
  const migrationsDir = join(process.cwd(), 'drizzle')
  const files = readdirSync(migrationsDir)
    .filter((f) => f.endsWith('.sql'))
    .sort()

  for (const file of files) {
    const sql = readFileSync(join(migrationsDir, file), 'utf8')
    // Drizzle separates statements with this sentinel.
    for (const statement of sql.split('--> statement-breakpoint')) {
      const trimmed = statement.trim()
      if (trimmed) await client.exec(trimmed)
    }
  }

  return { db, close: () => client.close() }
}
