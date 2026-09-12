import { drizzle, type NodePgDatabase, type NodePgQueryResultHKT } from 'drizzle-orm/node-postgres'
import { PgDatabase } from 'drizzle-orm/pg-core'
import type { ExtractTablesWithRelations } from 'drizzle-orm'
import { Pool } from 'pg'
import * as schema from './schema'

/**
 * The query interface used everywhere. Typed against the schema so tests can substitute a
 * PGlite-backed instance without any code under test knowing the difference.
 */
export type Database = NodePgDatabase<typeof schema>

/**
 * Accepts either a top-level `Database` or a handle Drizzle hands into a `db.transaction(...)`
 * callback.
 *
 * The two are different classes — `NodePgDatabase` and `NodePgTransaction` — but both extend
 * the same `PgDatabase<NodePgQueryResultHKT, typeof schema, ...>` base, which is what this
 * alias names. A function typed against it (rather than against `Database`) can be called with
 * either without a cast: `enqueueNoteJob` is called both directly (tests) and from inside
 * `syncCapture`'s transaction (production), and only one of those call sites has a `Database`.
 */
export type DbClient = PgDatabase<
  NodePgQueryResultHKT,
  typeof schema,
  ExtractTablesWithRelations<typeof schema>
>

let pool: Pool | undefined
let database: Database | undefined

export function getDb(): Database {
  if (database) return database

  const connectionString = process.env.DATABASE_URL
  if (!connectionString) {
    throw new Error('DATABASE_URL is not set. Run `vercel env pull` first.')
  }

  pool = new Pool({ connectionString })
  database = drizzle(pool, { schema })
  return database
}
