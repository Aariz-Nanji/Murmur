import { drizzle } from 'drizzle-orm/node-postgres'
import { migrate } from 'drizzle-orm/node-postgres/migrator'
import { Pool } from 'pg'

const connectionString = process.env.DATABASE_URL
if (!connectionString) {
  console.error('DATABASE_URL is not set. Run `vercel env pull` first.')
  process.exit(1)
}

const pool = new Pool({ connectionString })
await migrate(drizzle(pool), { migrationsFolder: './drizzle' })
await pool.end()
console.log('Migrations applied.')
