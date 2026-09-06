import { drizzle, type NodePgDatabase } from 'drizzle-orm/node-postgres'
import { Pool } from 'pg'
import * as schema from './schema'

/**
 * The query interface used everywhere. Typed against the schema so tests can substitute a
 * PGlite-backed instance without any code under test knowing the difference.
 */
export type Database = NodePgDatabase<typeof schema>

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
