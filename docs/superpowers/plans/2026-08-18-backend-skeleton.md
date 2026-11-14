# Backend Skeleton, Data Model & Device-Key Auth — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stand up the Next.js backend with a Postgres data model and per-device key authentication, so the iPhone app (sub-project 3) has a real API to sync transcripts into.

**Architecture:** A single Next.js App Router project holds both the API and (later) the web front end. Drizzle ORM talks to Postgres through the standard `pg` driver, so no provider SDK is hardcoded and any provisioned Postgres works. Tests run against PGlite — a real Postgres compiled to WASM that runs in-process — so the whole suite executes with no database server, no Docker, and no network.

**Tech Stack:** Next.js (App Router) · TypeScript · Drizzle ORM · Postgres (`pg`) · PGlite (tests) · Vitest · pnpm · Vercel

## Global Constraints

- Sub-project 1 of the design at `docs/superpowers/specs/2026-08-17-ai-notes-platform-design.md`. Read §3 (Architecture, Data model, Auth) before starting.
- All backend code lives under `backend/`. **Never modify `Sources/`, `Tests/`, `Package.swift`, or `Scripts/`** — a parallel workstream owns the Swift side.
- Node 26, pnpm 10.34+. Both are already installed.
- **v1 is single-user.** No signup, no sessions, no password reset. Auth is a per-device bearer key.
- **Never store a device key in plaintext.** Store a SHA-256 hash; the key is shown exactly once at creation.
- **The transcript is sacred.** Any endpoint accepting a transcript must be idempotent so the client's retry queue can safely resend.
- Every table name is `snake_case`; every TypeScript identifier is `camelCase`. Drizzle maps between them explicitly.
- No secret values in logs, test output, or error messages.

---

### Task 1: Project scaffold with a health endpoint

Proves the whole toolchain works — TypeScript, Next.js routing, and Vitest — before any real logic exists.

**Files:**
- Create: `backend/package.json`
- Create: `backend/tsconfig.json`
- Create: `backend/next.config.ts`
- Create: `backend/vitest.config.ts`
- Create: `backend/.gitignore`
- Create: `backend/src/app/api/health/route.ts`
- Test: `backend/tests/health.test.ts`

**Interfaces:**
- Consumes: nothing.
- Produces: `GET /api/health` returning `{ ok: true, service: "murmur-api" }` with status 200. Vitest configured so `pnpm test` runs everything under `backend/tests/`.

- [ ] **Step 1: Create the project directory and package.json**

```bash
mkdir -p backend/src/app/api/health backend/tests
cd backend
```

`backend/package.json`:

```json
{
  "name": "murmur-api",
  "version": "0.1.0",
  "private": true,
  "type": "module",
  "scripts": {
    "dev": "next dev",
    "build": "next build",
    "start": "next start",
    "test": "vitest run",
    "test:watch": "vitest",
    "db:generate": "drizzle-kit generate",
    "db:migrate": "tsx src/db/migrate.ts"
  }
}
```

- [ ] **Step 2: Install dependencies**

Run from `backend/`:

```bash
pnpm add next react react-dom drizzle-orm pg
pnpm add -D typescript @types/node @types/react @types/pg vitest drizzle-kit @electric-sql/pglite tsx
```

Expected: installs without peer-dependency errors. Record the resolved Next.js major version — later steps assume App Router with async `params`, which is Next 15+.

- [ ] **Step 3: Add TypeScript and Next config**

`backend/tsconfig.json`:

```json
{
  "compilerOptions": {
    "target": "ES2022",
    "lib": ["ES2022", "DOM"],
    "module": "ESNext",
    "moduleResolution": "bundler",
    "strict": true,
    "noEmit": true,
    "esModuleInterop": true,
    "skipLibCheck": true,
    "resolveJsonModule": true,
    "isolatedModules": true,
    "jsx": "preserve",
    "incremental": true,
    "plugins": [{ "name": "next" }],
    "paths": { "@/*": ["./src/*"] }
  },
  "include": ["next-env.d.ts", "**/*.ts", "**/*.tsx", ".next/types/**/*.ts"],
  "exclude": ["node_modules"]
}
```

`backend/next.config.ts`:

```ts
import type { NextConfig } from 'next'

const config: NextConfig = {
  // `pg` is a native Node driver and must not be bundled into the server build.
  serverExternalPackages: ['pg'],
}

export default config
```

`backend/.gitignore`:

```
node_modules/
.next/
.env
.env.local
.vercel
*.tsbuildinfo
next-env.d.ts
```

- [ ] **Step 4: Configure Vitest**

`backend/vitest.config.ts`:

```ts
import { defineConfig } from 'vitest/config'
import { fileURLToPath } from 'node:url'

export default defineConfig({
  test: {
    // Each file gets its own PGlite instance; forks keep them isolated.
    pool: 'forks',
    include: ['tests/**/*.test.ts'],
    testTimeout: 20_000,
  },
  resolve: {
    alias: { '@': fileURLToPath(new URL('./src', import.meta.url)) },
  },
})
```

- [ ] **Step 5: Write the failing test**

`backend/tests/health.test.ts`:

```ts
import { describe, it, expect } from 'vitest'
import { GET } from '@/app/api/health/route'

describe('GET /api/health', () => {
  it('reports the service as healthy', async () => {
    const response = await GET()
    expect(response.status).toBe(200)
    await expect(response.json()).resolves.toEqual({
      ok: true,
      service: 'murmur-api',
    })
  })
})
```

- [ ] **Step 6: Run the test to verify it fails**

Run: `pnpm test`
Expected: FAIL — cannot resolve `@/app/api/health/route`.

- [ ] **Step 7: Write the health route**

`backend/src/app/api/health/route.ts`:

```ts
/**
 * Liveness check. Deliberately touches nothing — not the database, not auth — so it stays
 * meaningful as a "is the deployment up" signal even when a dependency is broken.
 */
export async function GET(): Promise<Response> {
  return Response.json({ ok: true, service: 'murmur-api' })
}
```

- [ ] **Step 8: Run the test to verify it passes**

Run: `pnpm test`
Expected: PASS — 1 test.

- [ ] **Step 9: Commit**

```bash
cd /Users/AarizWork/AarizProjects/Murmur-App
git add backend/
git commit -m "feat(api): scaffold Next.js backend with health endpoint and Vitest"
```

---

### Task 2: Data model and test database

The schema from spec §3, plus a PGlite helper that gives every test a clean database in-process.

**Files:**
- Create: `backend/src/db/schema.ts`
- Create: `backend/src/db/types.ts`
- Create: `backend/src/db/client.ts`
- Create: `backend/drizzle.config.ts`
- Create: `backend/tests/helpers/db.ts`
- Test: `backend/tests/schema.test.ts`

**Interfaces:**
- Consumes: Task 1's project setup.
- Produces:
  - `src/db/schema.ts` exporting `devices`, `captures`, `transcripts`, `bookmarks`, `notes`, `vocabularyTerms`.
  - `src/db/types.ts` exporting `TranscriptSegment` and `NoteSections`.
  - `src/db/client.ts` exporting `type Database` and `getDb(): Database`.
  - `tests/helpers/db.ts` exporting `createTestDb(): Promise<{ db: Database; close: () => Promise<void> }>`.

- [ ] **Step 1: Define the shared JSON types**

`backend/src/db/types.ts`:

```ts
/** One timed chunk of transcript, as produced by the on-device recogniser. */
export interface TranscriptSegment {
  text: string
  startMs: number
  endMs: number
}

/**
 * Generated note sections. Every field is optional because which sections exist depends on
 * the capture type — lectures get study aids, meetings do not (spec §5).
 */
export interface NoteSections {
  summary?: string
  keyPoints?: string[]
  outline?: OutlineItem[]
  actionItems?: ActionItem[]
  definitions?: Definition[]
  examQuestions?: ExamQuestion[]
}

export interface OutlineItem {
  heading: string
  points: string[]
  startMs?: number
}

export interface ActionItem {
  text: string
  owner?: string
  dueDate?: string
}

export interface Definition {
  term: string
  definition: string
}

export interface ExamQuestion {
  question: string
  answer: string
}
```

- [ ] **Step 2: Write the schema**

`backend/src/db/schema.ts`:

```ts
import {
  pgTable, pgEnum, uuid, text, integer, timestamp, jsonb, boolean, index, uniqueIndex,
} from 'drizzle-orm/pg-core'
import type { TranscriptSegment, NoteSections } from './types'

export const captureTypeEnum = pgEnum('capture_type', ['lecture', 'meeting', 'dictation'])
export const captureSourceEnum = pgEnum('capture_source', ['ios', 'macos', 'web'])

/**
 * Lifecycle from spec §3, minus `recording`: that state only ever exists on the device, since
 * a capture reaches the server no earlier than its first sync. `transcript_only` is the
 * terminal state when note generation has exhausted its retries — the capture is still
 * valuable, so this is deliberately not `failed`.
 */
export const captureStatusEnum = pgEnum('capture_status', [
  'transcribing', 'syncing', 'generating', 'ready', 'transcript_only', 'failed',
])

/**
 * A registered device. v1 is single-user, so a device row IS the identity; there is no
 * separate users table yet. Adding one later means a nullable `user_id` column, not a rewrite.
 */
export const devices = pgTable('devices', {
  id: uuid('id').primaryKey().defaultRandom(),
  name: text('name').notNull(),
  // SHA-256 of the key. The key itself is shown once at creation and never stored.
  keyHash: text('key_hash').notNull(),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  lastSeenAt: timestamp('last_seen_at', { withTimezone: true }),
  revokedAt: timestamp('revoked_at', { withTimezone: true }),
}, (t) => [uniqueIndex('devices_key_hash_idx').on(t.keyHash)])

export const captures = pgTable('captures', {
  id: uuid('id').primaryKey().defaultRandom(),
  /**
   * The id the recording device generated. Sync retries resend the same clientId, and the
   * unique index turns a duplicate delivery into an update instead of a second capture.
   */
  clientId: uuid('client_id').notNull(),
  type: captureTypeEnum('type').notNull(),
  title: text('title').notNull(),
  startedAt: timestamp('started_at', { withTimezone: true }).notNull(),
  durationSeconds: integer('duration_seconds').notNull(),
  source: captureSourceEnum('source').notNull(),
  status: captureStatusEnum('status').notNull().default('syncing'),
  // Set only when the user opts into backing up audio (spec §2). Null is the default path.
  audioBlobUrl: text('audio_blob_url'),
  deviceId: uuid('device_id').references(() => devices.id),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  uniqueIndex('captures_client_id_idx').on(t.clientId),
  index('captures_started_at_idx').on(t.startedAt),
])

export const transcripts = pgTable('transcripts', {
  id: uuid('id').primaryKey().defaultRandom(),
  captureId: uuid('capture_id').notNull()
    .references(() => captures.id, { onDelete: 'cascade' }),
  fullText: text('full_text').notNull(),
  segments: jsonb('segments').$type<TranscriptSegment[]>().notNull().default([]),
  engine: text('engine').notNull(),
  language: text('language').notNull().default('en'),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [uniqueIndex('transcripts_capture_id_idx').on(t.captureId)])

export const bookmarks = pgTable('bookmarks', {
  id: uuid('id').primaryKey().defaultRandom(),
  captureId: uuid('capture_id').notNull()
    .references(() => captures.id, { onDelete: 'cascade' }),
  atMs: integer('at_ms').notNull(),
  label: text('label'),
}, (t) => [index('bookmarks_capture_id_idx').on(t.captureId)])

/**
 * Notes are versioned rather than overwritten: regeneration inserts a new row so output can be
 * compared across models and a user's edits are never silently destroyed (spec §5).
 */
export const notes = pgTable('notes', {
  id: uuid('id').primaryKey().defaultRandom(),
  captureId: uuid('capture_id').notNull()
    .references(() => captures.id, { onDelete: 'cascade' }),
  sections: jsonb('sections').$type<NoteSections>().notNull(),
  model: text('model').notNull(),
  promptVersion: text('prompt_version').notNull(),
  generatedAt: timestamp('generated_at', { withTimezone: true }).notNull().defaultNow(),
  editedAt: timestamp('edited_at', { withTimezone: true }),
}, (t) => [index('notes_capture_id_idx').on(t.captureId)])

export const vocabularyTerms = pgTable('vocabulary_terms', {
  id: uuid('id').primaryKey().defaultRandom(),
  term: text('term').notNull(),
  soundsLike: jsonb('sounds_like').$type<string[]>().notNull().default([]),
  enabled: boolean('enabled').notNull().default(true),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [uniqueIndex('vocabulary_terms_term_idx').on(t.term)])
```

- [ ] **Step 3: Add the database client and Drizzle config**

`backend/src/db/client.ts`:

```ts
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
```

`backend/drizzle.config.ts`:

```ts
import type { Config } from 'drizzle-kit'

export default {
  schema: './src/db/schema.ts',
  out: './drizzle',
  dialect: 'postgresql',
  dbCredentials: { url: process.env.DATABASE_URL ?? '' },
} satisfies Config
```

- [ ] **Step 4: Generate the migration**

Run from `backend/`: `pnpm db:generate`
Expected: writes SQL into `backend/drizzle/`. Open the generated file and confirm it creates all six tables and the three enums. If it produces nothing, the schema file is not being found — check the `schema` path in `drizzle.config.ts`.

- [ ] **Step 5: Write the test database helper**

`backend/tests/helpers/db.ts`:

```ts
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
```

- [ ] **Step 6: Write the failing schema test**

`backend/tests/schema.test.ts`:

```ts
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { captures, transcripts, bookmarks } from '@/db/schema'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

async function insertCapture(clientId: string) {
  const [row] = await db.insert(captures).values({
    clientId,
    type: 'lecture',
    title: 'Thermodynamics 101',
    startedAt: new Date('2026-08-18T09:00:00Z'),
    durationSeconds: 5400,
    source: 'ios',
  }).returning()
  return row
}

describe('schema', () => {
  it('stores and reads back a capture', async () => {
    const row = await insertCapture('11111111-1111-1111-1111-111111111111')
    expect(row.title).toBe('Thermodynamics 101')
    expect(row.status).toBe('syncing')
    expect(row.audioBlobUrl).toBeNull()
  })

  it('rejects a duplicate clientId so retried syncs cannot double-insert', async () => {
    const id = '22222222-2222-2222-2222-222222222222'
    await insertCapture(id)
    await expect(insertCapture(id)).rejects.toThrow()
  })

  it('round-trips transcript segments as structured JSON', async () => {
    const capture = await insertCapture('33333333-3333-3333-3333-333333333333')
    await db.insert(transcripts).values({
      captureId: capture.id,
      fullText: 'Entropy always increases.',
      segments: [{ text: 'Entropy always increases.', startMs: 0, endMs: 2400 }],
      engine: 'parakeet-tdt-v3',
    })
    const [found] = await db.select().from(transcripts)
      .where(eq(transcripts.captureId, capture.id))
    expect(found.segments[0].endMs).toBe(2400)
    expect(found.language).toBe('en')
  })

  it('deletes transcripts and bookmarks when their capture is deleted', async () => {
    const capture = await insertCapture('44444444-4444-4444-4444-444444444444')
    await db.insert(transcripts).values({
      captureId: capture.id, fullText: 'x', engine: 'parakeet-tdt-v3',
    })
    await db.insert(bookmarks).values({ captureId: capture.id, atMs: 1000 })

    await db.delete(captures).where(eq(captures.id, capture.id))

    expect(await db.select().from(transcripts)).toHaveLength(0)
    expect(await db.select().from(bookmarks)).toHaveLength(0)
  })

  it('rejects a capture type outside the enum', async () => {
    await expect(db.insert(captures).values({
      clientId: '55555555-5555-5555-5555-555555555555',
      // @ts-expect-error deliberately invalid to prove the DB constraint bites
      type: 'podcast',
      title: 'x', startedAt: new Date(), durationSeconds: 1, source: 'ios',
    })).rejects.toThrow()
  })
})
```

- [ ] **Step 7: Run the tests to verify they fail**

Run: `pnpm test`
Expected: FAIL — schema module or migrations missing.

- [ ] **Step 8: Fix until green**

Run: `pnpm test`
Expected: PASS — 5 schema tests plus the health test.

If `createTestDb` cannot find `drizzle/`, confirm Step 4 actually generated migrations and that Vitest's working directory is `backend/`.

- [ ] **Step 9: Commit**

```bash
cd /Users/AarizWork/AarizProjects/Murmur-App
git add backend/
git commit -m "feat(api): add data model with PGlite-backed schema tests"
```

---

### Task 3: Device-key authentication

**Files:**
- Create: `backend/src/auth/deviceKey.ts`
- Create: `backend/src/app/api/devices/route.ts`
- Test: `backend/tests/auth.test.ts`

**Interfaces:**
- Consumes: `devices` from Task 2; `createTestDb` from Task 2.
- Produces:
  - `generateDeviceKey(): string` — returns `mk_<43 base64url chars>`
  - `hashDeviceKey(key: string): string` — SHA-256 hex
  - `authenticateRequest(request: Request, db: Database): Promise<AuthResult>` where
    `type AuthResult = { ok: true; deviceId: string } | { ok: false; reason: 'missing' | 'malformed' | 'unknown' | 'revoked' }`
  - `unauthorized(reason: string): Response` — a 401 JSON response
  - `hasBootstrapSecret(request: Request): boolean` — gates device registration
  - `POST /api/devices` — registers a device, returns the key **once**, behind the bootstrap secret

- [ ] **Step 1: Write the failing auth tests**

`backend/tests/auth.test.ts`:

```ts
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices } from '@/db/schema'
import {
  generateDeviceKey, hashDeviceKey, authenticateRequest, hasBootstrapSecret,
} from '@/auth/deviceKey'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

function requestWith(header?: string): Request {
  return new Request('https://example.test/api/captures', {
    headers: header ? { authorization: header } : {},
  })
}

async function registerDevice(name = 'iPhone') {
  const key = generateDeviceKey()
  const [row] = await db.insert(devices)
    .values({ name, keyHash: hashDeviceKey(key) })
    .returning()
  return { key, row }
}

describe('generateDeviceKey', () => {
  it('produces a prefixed, high-entropy key', () => {
    const key = generateDeviceKey()
    expect(key.startsWith('mk_')).toBe(true)
    expect(key.length).toBeGreaterThanOrEqual(46)
  })

  it('never repeats', () => {
    const keys = new Set(Array.from({ length: 500 }, generateDeviceKey))
    expect(keys.size).toBe(500)
  })
})

describe('hashDeviceKey', () => {
  it('is deterministic', () => {
    const key = generateDeviceKey()
    expect(hashDeviceKey(key)).toBe(hashDeviceKey(key))
  })

  it('does not contain the key', () => {
    const key = generateDeviceKey()
    expect(hashDeviceKey(key)).not.toContain(key.slice(3))
  })
})

describe('authenticateRequest', () => {
  it('accepts a registered key', async () => {
    const { key, row } = await registerDevice()
    const result = await authenticateRequest(requestWith(`Bearer ${key}`), db)
    expect(result).toEqual({ ok: true, deviceId: row.id })
  })

  it('rejects a missing header', async () => {
    const result = await authenticateRequest(requestWith(), db)
    expect(result).toEqual({ ok: false, reason: 'missing' })
  })

  it('rejects a header that is not a bearer token', async () => {
    const result = await authenticateRequest(requestWith('Basic abc123'), db)
    expect(result).toEqual({ ok: false, reason: 'malformed' })
  })

  it('rejects an unregistered key', async () => {
    const result = await authenticateRequest(
      requestWith(`Bearer ${generateDeviceKey()}`), db,
    )
    expect(result).toEqual({ ok: false, reason: 'unknown' })
  })

  it('rejects a revoked device', async () => {
    const { key, row } = await registerDevice()
    await db.update(devices)
      .set({ revokedAt: new Date() })
      .where(eq(devices.id, row.id))
    const result = await authenticateRequest(requestWith(`Bearer ${key}`), db)
    expect(result).toEqual({ ok: false, reason: 'revoked' })
  })

  it('updates lastSeenAt on a successful call', async () => {
    const { key, row } = await registerDevice()
    await authenticateRequest(requestWith(`Bearer ${key}`), db)
    const [after] = await db.select().from(devices).where(eq(devices.id, row.id))
    expect(after.lastSeenAt).not.toBeNull()
  })
})

describe('hasBootstrapSecret', () => {
  const original = process.env.BOOTSTRAP_SECRET
  afterEach(() => {
    if (original === undefined) delete process.env.BOOTSTRAP_SECRET
    else process.env.BOOTSTRAP_SECRET = original
  })

  function requestWithSecret(secret?: string): Request {
    return new Request('https://example.test/api/devices', {
      method: 'POST',
      headers: secret ? { 'x-bootstrap-secret': secret } : {},
    })
  }

  it('fails closed when no secret is configured', () => {
    delete process.env.BOOTSTRAP_SECRET
    expect(hasBootstrapSecret(requestWithSecret('anything'))).toBe(false)
  })

  it('rejects a wrong secret', () => {
    process.env.BOOTSTRAP_SECRET = 'correct-horse'
    expect(hasBootstrapSecret(requestWithSecret('wrong-horse'))).toBe(false)
  })

  it('rejects a missing header', () => {
    process.env.BOOTSTRAP_SECRET = 'correct-horse'
    expect(hasBootstrapSecret(requestWithSecret())).toBe(false)
  })

  it('accepts the configured secret', () => {
    process.env.BOOTSTRAP_SECRET = 'correct-horse'
    expect(hasBootstrapSecret(requestWithSecret('correct-horse'))).toBe(true)
  })
})
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `pnpm test tests/auth.test.ts`
Expected: FAIL — cannot resolve `@/auth/deviceKey`.

- [ ] **Step 3: Implement device keys**

`backend/src/auth/deviceKey.ts`:

```ts
import { randomBytes, createHash, timingSafeEqual } from 'node:crypto'
import { eq } from 'drizzle-orm'
import { devices } from '@/db/schema'
import type { Database } from '@/db/client'

/** `mk_` makes a leaked key greppable and identifiable in a support conversation. */
const KEY_PREFIX = 'mk_'
const KEY_BYTES = 32

export type AuthResult =
  | { ok: true; deviceId: string }
  | { ok: false; reason: 'missing' | 'malformed' | 'unknown' | 'revoked' }

export function generateDeviceKey(): string {
  return KEY_PREFIX + randomBytes(KEY_BYTES).toString('base64url')
}

/**
 * Keys are stored hashed, never in plaintext, so a database dump does not hand over device
 * access. SHA-256 without a salt is correct here — unlike a password, the key is 256 bits of
 * randomness, so there is no dictionary to attack and per-row salting would only prevent the
 * single indexed lookup that makes verification fast.
 */
export function hashDeviceKey(key: string): string {
  return createHash('sha256').update(key).digest('hex')
}

export async function authenticateRequest(
  request: Request,
  db: Database,
): Promise<AuthResult> {
  const header = request.headers.get('authorization')
  if (!header) return { ok: false, reason: 'missing' }

  const [scheme, token] = header.split(' ')
  if (scheme !== 'Bearer' || !token?.startsWith(KEY_PREFIX)) {
    return { ok: false, reason: 'malformed' }
  }

  // Look the row up by hash. Equality on an indexed hash is both fast and free of the timing
  // leak a manual string comparison would introduce.
  const [device] = await db.select().from(devices)
    .where(eq(devices.keyHash, hashDeviceKey(token)))
    .limit(1)

  if (!device) return { ok: false, reason: 'unknown' }
  if (device.revokedAt) return { ok: false, reason: 'revoked' }

  await db.update(devices)
    .set({ lastSeenAt: new Date() })
    .where(eq(devices.id, device.id))

  return { ok: true, deviceId: device.id }
}

/** A 401 that names the reason without echoing any part of the supplied credential. */
export function unauthorized(reason: string): Response {
  return Response.json({ error: 'unauthorized', reason }, { status: 401 })
}

/**
 * Gate for device registration.
 *
 * `POST /api/devices` mints a credential, so on a public URL it cannot be open — anyone who
 * found it could enrol their own device and read every capture. v1 is single-user, so rather
 * than build a login system we require a shared secret set only in the deployment environment.
 *
 * Fails closed: if `BOOTSTRAP_SECRET` is unset or empty, registration is refused entirely
 * rather than silently allowed. A misconfigured deploy should be unusable, not unguarded.
 */
export function hasBootstrapSecret(request: Request): boolean {
  const expected = process.env.BOOTSTRAP_SECRET
  if (!expected) return false

  const supplied = request.headers.get('x-bootstrap-secret')
  if (!supplied) return false

  // Compare fixed-length digests so the comparison cannot leak the secret's length or a
  // matching prefix through timing. `timingSafeEqual` throws on unequal lengths, which is
  // exactly why we hash first instead of comparing the raw strings.
  const a = createHash('sha256').update(supplied).digest()
  const b = createHash('sha256').update(expected).digest()
  return timingSafeEqual(a, b)
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `pnpm test tests/auth.test.ts`
Expected: PASS — 14 tests.

- [ ] **Step 5: Add the device registration endpoint**

`backend/src/app/api/devices/route.ts`:

```ts
import { getDb } from '@/db/client'
import { devices } from '@/db/schema'
import { generateDeviceKey, hashDeviceKey, hasBootstrapSecret } from '@/auth/deviceKey'

/**
 * Register a device and return its key.
 *
 * The key is returned exactly once and never retrievable again — only its hash is stored.
 * Losing it means registering a new device, which is the correct trade for not keeping
 * credentials in the database.
 *
 * Gated on `BOOTSTRAP_SECRET`: this endpoint mints credentials, so leaving it open on a public
 * URL would let anyone enrol a device and read every capture. The 403 deliberately says nothing
 * about whether the secret is unset or merely wrong.
 */
export async function POST(request: Request): Promise<Response> {
  if (!hasBootstrapSecret(request)) {
    return Response.json({ error: 'forbidden' }, { status: 403 })
  }

  let name = 'Unnamed device'
  try {
    const body = await request.json()
    if (typeof body?.name === 'string' && body.name.trim()) name = body.name.trim()
  } catch {
    // No body is fine; the default name stands.
  }

  const key = generateDeviceKey()
  const [device] = await getDb().insert(devices)
    .values({ name, keyHash: hashDeviceKey(key) })
    .returning()

  return Response.json(
    { id: device.id, name: device.name, key },
    { status: 201 },
  )
}
```

- [ ] **Step 6: Commit**

```bash
cd /Users/AarizWork/AarizProjects/Murmur-App
git add backend/
git commit -m "feat(api): add device-key authentication"
```

---

### Task 4: Capture sync endpoint

The endpoint the iPhone calls. Must be idempotent: the client's retry queue will resend.

**Files:**
- Create: `backend/src/api/captures.ts`
- Create: `backend/src/app/api/captures/route.ts`
- Test: `backend/tests/captures.test.ts`

**Interfaces:**
- Consumes: `authenticateRequest`, `unauthorized` (Task 3); schema (Task 2).
- Produces:
  - `parseCapturePayload(input: unknown): ParseResult` where
    `type ParseResult = { ok: true; value: CapturePayload } | { ok: false; error: string }`
  - `CapturePayload = { clientId, type, title, startedAt, durationSeconds, source, transcript: { fullText, segments, engine, language? }, bookmarks?: { atMs, label? }[] }`
  - `syncCapture(db: Database, deviceId: string, payload: CapturePayload): Promise<{ id: string; created: boolean }>`
  - `POST /api/captures` → 201 on create, 200 on idempotent replay

- [ ] **Step 1: Write the failing tests**

`backend/tests/captures.test.ts`:

```ts
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices, captures, transcripts, bookmarks } from '@/db/schema'
import { generateDeviceKey, hashDeviceKey } from '@/auth/deviceKey'
import { parseCapturePayload, syncCapture } from '@/api/captures'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>
let deviceId: string

const validPayload = {
  clientId: '99999999-9999-9999-9999-999999999999',
  type: 'lecture',
  title: 'Organic Chemistry — Week 3',
  startedAt: '2026-08-18T09:00:00.000Z',
  durationSeconds: 5400,
  source: 'ios',
  transcript: {
    fullText: 'Today we cover stereochemistry.',
    segments: [{ text: 'Today we cover stereochemistry.', startMs: 0, endMs: 3100 }],
    engine: 'parakeet-tdt-v3',
  },
  bookmarks: [{ atMs: 120_000, label: 'exam hint' }],
}

beforeEach(async () => {
  ;({ db, close } = await createTestDb())
  const key = generateDeviceKey()
  const [device] = await db.insert(devices)
    .values({ name: 'iPhone', keyHash: hashDeviceKey(key) })
    .returning()
  deviceId = device.id
})
afterEach(async () => { await close() })

describe('parseCapturePayload', () => {
  it('accepts a well-formed payload', () => {
    const result = parseCapturePayload(validPayload)
    expect(result.ok).toBe(true)
  })

  it('rejects a missing transcript', () => {
    const { transcript, ...rest } = validPayload
    const result = parseCapturePayload(rest)
    expect(result).toEqual({ ok: false, error: 'transcript.fullText must be a string' })
  })

  it('rejects an unknown capture type', () => {
    const result = parseCapturePayload({ ...validPayload, type: 'podcast' })
    expect(result.ok).toBe(false)
  })

  it('rejects a negative duration', () => {
    const result = parseCapturePayload({ ...validPayload, durationSeconds: -1 })
    expect(result.ok).toBe(false)
  })

  it('rejects a non-object', () => {
    expect(parseCapturePayload(null).ok).toBe(false)
    expect(parseCapturePayload('nope').ok).toBe(false)
  })
})

describe('syncCapture', () => {
  it('stores the capture, transcript and bookmarks together', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)

    const { id, created } = await syncCapture(db, deviceId, parsed.value)
    expect(created).toBe(true)

    const [capture] = await db.select().from(captures).where(eq(captures.id, id))
    expect(capture.title).toBe('Organic Chemistry — Week 3')
    expect(capture.status).toBe('generating')
    expect(capture.deviceId).toBe(deviceId)

    const [transcript] = await db.select().from(transcripts)
      .where(eq(transcripts.captureId, id))
    expect(transcript.fullText).toBe('Today we cover stereochemistry.')

    const marks = await db.select().from(bookmarks).where(eq(bookmarks.captureId, id))
    expect(marks).toHaveLength(1)
    expect(marks[0].label).toBe('exam hint')
  })

  it('is idempotent — a resent payload updates rather than duplicating', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)

    const first = await syncCapture(db, deviceId, parsed.value)
    const second = await syncCapture(db, deviceId, parsed.value)

    expect(second.id).toBe(first.id)
    expect(second.created).toBe(false)
    expect(await db.select().from(captures)).toHaveLength(1)
    expect(await db.select().from(transcripts)).toHaveLength(1)
    expect(await db.select().from(bookmarks)).toHaveLength(1)
  })

  it('applies a corrected transcript on resend', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    await syncCapture(db, deviceId, parsed.value)

    const corrected = parseCapturePayload({
      ...validPayload,
      transcript: { ...validPayload.transcript, fullText: 'Corrected text.' },
    })
    if (!corrected.ok) throw new Error(corrected.error)
    const { id } = await syncCapture(db, deviceId, corrected.value)

    const [transcript] = await db.select().from(transcripts)
      .where(eq(transcripts.captureId, id))
    expect(transcript.fullText).toBe('Corrected text.')
  })
})
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `pnpm test tests/captures.test.ts`
Expected: FAIL — cannot resolve `@/api/captures`.

- [ ] **Step 3: Implement parsing and sync**

`backend/src/api/captures.ts`:

```ts
import { eq } from 'drizzle-orm'
import { captures, transcripts, bookmarks } from '@/db/schema'
import type { Database } from '@/db/client'
import type { TranscriptSegment } from '@/db/types'

const CAPTURE_TYPES = ['lecture', 'meeting', 'dictation'] as const
const CAPTURE_SOURCES = ['ios', 'macos', 'web'] as const

export interface CapturePayload {
  clientId: string
  type: (typeof CAPTURE_TYPES)[number]
  title: string
  startedAt: Date
  durationSeconds: number
  source: (typeof CAPTURE_SOURCES)[number]
  transcript: {
    fullText: string
    segments: TranscriptSegment[]
    engine: string
    language: string
  }
  bookmarks: { atMs: number; label?: string }[]
}

export type ParseResult =
  | { ok: true; value: CapturePayload }
  | { ok: false; error: string }

/**
 * Validates an untrusted request body by hand rather than pulling in a schema library — the
 * shape is small and fixed, and the error strings are more useful when written deliberately.
 * Every failure names the offending field so a device developer can fix it without guessing.
 */
export function parseCapturePayload(input: unknown): ParseResult {
  if (typeof input !== 'object' || input === null) {
    return { ok: false, error: 'body must be a JSON object' }
  }
  const body = input as Record<string, unknown>

  if (typeof body.clientId !== 'string' || body.clientId.length < 8) {
    return { ok: false, error: 'clientId must be a string' }
  }
  if (!CAPTURE_TYPES.includes(body.type as never)) {
    return { ok: false, error: `type must be one of ${CAPTURE_TYPES.join(', ')}` }
  }
  if (!CAPTURE_SOURCES.includes(body.source as never)) {
    return { ok: false, error: `source must be one of ${CAPTURE_SOURCES.join(', ')}` }
  }
  if (typeof body.title !== 'string' || !body.title.trim()) {
    return { ok: false, error: 'title must be a non-empty string' }
  }
  if (typeof body.durationSeconds !== 'number' || body.durationSeconds < 0) {
    return { ok: false, error: 'durationSeconds must be a non-negative number' }
  }

  const startedAt = new Date(String(body.startedAt))
  if (Number.isNaN(startedAt.getTime())) {
    return { ok: false, error: 'startedAt must be an ISO 8601 timestamp' }
  }

  const transcript = body.transcript as Record<string, unknown> | undefined
  if (!transcript || typeof transcript.fullText !== 'string') {
    return { ok: false, error: 'transcript.fullText must be a string' }
  }
  if (typeof transcript.engine !== 'string' || !transcript.engine) {
    return { ok: false, error: 'transcript.engine must be a string' }
  }

  const segments: TranscriptSegment[] = Array.isArray(transcript.segments)
    ? (transcript.segments as TranscriptSegment[]).filter(
        (s) => typeof s?.text === 'string'
          && typeof s?.startMs === 'number'
          && typeof s?.endMs === 'number',
      )
    : []

  const marks = Array.isArray(body.bookmarks)
    ? (body.bookmarks as { atMs: number; label?: string }[])
        .filter((b) => typeof b?.atMs === 'number')
        .map((b) => ({ atMs: b.atMs, label: typeof b.label === 'string' ? b.label : undefined }))
    : []

  return {
    ok: true,
    value: {
      clientId: body.clientId,
      type: body.type as CapturePayload['type'],
      title: body.title.trim(),
      startedAt,
      durationSeconds: body.durationSeconds,
      source: body.source as CapturePayload['source'],
      transcript: {
        fullText: transcript.fullText,
        segments,
        engine: transcript.engine,
        language: typeof transcript.language === 'string' ? transcript.language : 'en',
      },
      bookmarks: marks,
    },
  }
}

/**
 * Store a capture and everything that arrived with it.
 *
 * Idempotent on `clientId`, because the device's sync queue retries until it gets a response —
 * and a lost response is indistinguishable from a lost request. Resending must never create a
 * second copy of a lecture.
 *
 * Runs in a transaction so a capture can never exist without its transcript: a partial write
 * here would look like a successful sync while silently losing the recording's content.
 */
export async function syncCapture(
  db: Database,
  deviceId: string,
  payload: CapturePayload,
): Promise<{ id: string; created: boolean }> {
  return db.transaction(async (tx) => {
    const [existing] = await tx.select().from(captures)
      .where(eq(captures.clientId, payload.clientId))
      .limit(1)

    const values = {
      clientId: payload.clientId,
      type: payload.type,
      title: payload.title,
      startedAt: payload.startedAt,
      durationSeconds: payload.durationSeconds,
      source: payload.source,
      deviceId,
      // Transcript has landed, so the next stage is note generation (sub-project 4).
      status: 'generating' as const,
      updatedAt: new Date(),
    }

    const captureId = existing
      ? (await tx.update(captures).set(values)
          .where(eq(captures.id, existing.id)).returning())[0].id
      : (await tx.insert(captures).values(values).returning())[0].id

    // Replace rather than append: a resend carries the authoritative version of both.
    await tx.delete(transcripts).where(eq(transcripts.captureId, captureId))
    await tx.insert(transcripts).values({
      captureId,
      fullText: payload.transcript.fullText,
      segments: payload.transcript.segments,
      engine: payload.transcript.engine,
      language: payload.transcript.language,
    })

    await tx.delete(bookmarks).where(eq(bookmarks.captureId, captureId))
    if (payload.bookmarks.length > 0) {
      await tx.insert(bookmarks).values(
        payload.bookmarks.map((b) => ({ captureId, atMs: b.atMs, label: b.label })),
      )
    }

    return { id: captureId, created: !existing }
  })
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `pnpm test tests/captures.test.ts`
Expected: PASS — 8 tests.

- [ ] **Step 5: Add the route handler**

`backend/src/app/api/captures/route.ts`:

```ts
import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { parseCapturePayload, syncCapture } from '@/api/captures'

export async function POST(request: Request): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  let body: unknown
  try {
    body = await request.json()
  } catch {
    return Response.json({ error: 'invalid_json' }, { status: 400 })
  }

  const parsed = parseCapturePayload(body)
  if (!parsed.ok) {
    return Response.json({ error: 'invalid_payload', detail: parsed.error }, { status: 400 })
  }

  const { id, created } = await syncCapture(db, auth.deviceId, parsed.value)
  return Response.json({ id, created }, { status: created ? 201 : 200 })
}
```

- [ ] **Step 6: Commit**

```bash
cd /Users/AarizWork/AarizProjects/Murmur-App
git add backend/
git commit -m "feat(api): add idempotent capture sync endpoint"
```

---

### Task 5: Read endpoints

**Files:**
- Modify: `backend/src/api/captures.ts` (append)
- Modify: `backend/src/app/api/captures/route.ts` (add `GET`)
- Create: `backend/src/app/api/captures/[id]/route.ts`
- Modify: `backend/tests/captures.test.ts` (append)

**Interfaces:**
- Consumes: everything from Task 4.
- Produces:
  - `listCaptures(db, options?: { limit?: number; type?: CapturePayload['type'] }): Promise<CaptureSummary[]>`
    where `CaptureSummary = { id, type, title, startedAt, durationSeconds, status, hasNotes: boolean }`
  - `getCapture(db, id): Promise<CaptureDetail | null>`
    where `CaptureDetail = CaptureSummary & { transcript, bookmarks, notes }`
  - `GET /api/captures`, `GET /api/captures/:id`

- [ ] **Step 1: Write the failing tests**

Append to `backend/tests/captures.test.ts`:

```ts
import { listCaptures, getCapture, isCaptureType } from '@/api/captures'

describe('listCaptures', () => {
  it('returns newest first', async () => {
    const base = parseCapturePayload(validPayload)
    if (!base.ok) throw new Error(base.error)
    await syncCapture(db, deviceId, base.value)

    const older = parseCapturePayload({
      ...validPayload,
      clientId: '88888888-8888-8888-8888-888888888888',
      title: 'Earlier lecture',
      startedAt: '2026-08-11T09:00:00.000Z',
    })
    if (!older.ok) throw new Error(older.error)
    await syncCapture(db, deviceId, older.value)

    const list = await listCaptures(db)
    expect(list).toHaveLength(2)
    expect(list[0].title).toBe('Organic Chemistry — Week 3')
    expect(list[1].title).toBe('Earlier lecture')
    expect(list[0].hasNotes).toBe(false)
  })

  it('filters by type', async () => {
    const lecture = parseCapturePayload(validPayload)
    if (!lecture.ok) throw new Error(lecture.error)
    await syncCapture(db, deviceId, lecture.value)

    const meeting = parseCapturePayload({
      ...validPayload,
      clientId: '77777777-7777-7777-7777-777777777777',
      type: 'meeting',
      title: 'Standup',
    })
    if (!meeting.ok) throw new Error(meeting.error)
    await syncCapture(db, deviceId, meeting.value)

    expect(await listCaptures(db, { type: 'meeting' })).toHaveLength(1)
  })

  it('returns an empty list when there is nothing', async () => {
    expect(await listCaptures(db)).toEqual([])
  })
})

describe('isCaptureType', () => {
  it('accepts every valid capture type', () => {
    expect(isCaptureType('lecture')).toBe(true)
    expect(isCaptureType('meeting')).toBe(true)
    expect(isCaptureType('dictation')).toBe(true)
  })

  it('rejects anything else, so a bad query string never reaches the enum column', () => {
    expect(isCaptureType('podcast')).toBe(false)
    expect(isCaptureType('')).toBe(false)
    expect(isCaptureType(null)).toBe(false)
    expect(isCaptureType(3)).toBe(false)
  })
})

describe('getCapture', () => {
  it('returns the capture with its transcript and bookmarks', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)

    const detail = await getCapture(db, id)
    expect(detail?.transcript?.fullText).toBe('Today we cover stereochemistry.')
    expect(detail?.bookmarks).toHaveLength(1)
    expect(detail?.notes).toEqual([])
  })

  it('returns null for a malformed id rather than erroring', async () => {
    // Postgres rejects a non-uuid literal against a uuid column with an error, so without a
    // shape check this would be a 500 instead of a 404.
    expect(await getCapture(db, 'banana')).toBeNull()
    expect(await getCapture(db, '123')).toBeNull()
  })

  it('returns null for an unknown id', async () => {
    const missing = await getCapture(db, '00000000-0000-0000-0000-000000000000')
    expect(missing).toBeNull()
  })
})
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `pnpm test tests/captures.test.ts`
Expected: FAIL — `listCaptures` is not exported.

- [ ] **Step 3: Implement the read functions**

Append to `backend/src/api/captures.ts` (and extend the existing import to
`import { eq, desc, and } from 'drizzle-orm'` and
`import { captures, transcripts, bookmarks, notes } from '@/db/schema'`):

```ts
export interface CaptureSummary {
  id: string
  type: CapturePayload['type']
  title: string
  startedAt: Date
  durationSeconds: number
  status: string
  hasNotes: boolean
}

export interface CaptureDetail extends CaptureSummary {
  transcript: { fullText: string; segments: TranscriptSegment[]; engine: string } | null
  bookmarks: { atMs: number; label: string | null }[]
  notes: { id: string; sections: unknown; model: string; generatedAt: Date }[]
}

/**
 * Summaries only — the library view shows dozens of captures and must not drag their full
 * transcripts across the wire. The detail endpoint fetches the text.
 */
export async function listCaptures(
  db: Database,
  options: { limit?: number; type?: CapturePayload['type'] } = {},
): Promise<CaptureSummary[]> {
  const rows = await db.select({
    id: captures.id,
    type: captures.type,
    title: captures.title,
    startedAt: captures.startedAt,
    durationSeconds: captures.durationSeconds,
    status: captures.status,
    noteId: notes.id,
  })
    .from(captures)
    .leftJoin(notes, eq(notes.captureId, captures.id))
    .where(options.type ? eq(captures.type, options.type) : undefined)
    .orderBy(desc(captures.startedAt))
    .limit(options.limit ?? 100)

  // The left join yields one row per note, so collapse back to one entry per capture.
  const byId = new Map<string, CaptureSummary>()
  for (const row of rows) {
    const existing = byId.get(row.id)
    if (existing) {
      existing.hasNotes = existing.hasNotes || row.noteId !== null
      continue
    }
    byId.set(row.id, {
      id: row.id,
      type: row.type,
      title: row.title,
      startedAt: row.startedAt,
      durationSeconds: row.durationSeconds,
      status: row.status,
      hasNotes: row.noteId !== null,
    })
  }
  return [...byId.values()]
}

// Reuses the `CAPTURE_TYPES` already declared at the top of this file alongside
// `CapturePayload` — do NOT redeclare it here, that is a TS2451 duplicate declaration.
export function isCaptureType(value: unknown): value is CapturePayload['type'] {
  return typeof value === 'string' && (CAPTURE_TYPES as readonly string[]).includes(value)
}

/**
 * Postgres `uuid` columns reject a malformed literal with an error rather than simply not
 * matching, so an id from a URL path has to be shape-checked before it reaches a query —
 * otherwise `/api/captures/banana` is a 500 instead of a 404.
 */
const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

export async function getCapture(
  db: Database,
  id: string,
): Promise<CaptureDetail | null> {
  // A malformed id cannot name a capture, so this is "not found" rather than an error.
  if (!UUID_PATTERN.test(id)) return null

  const [capture] = await db.select().from(captures).where(eq(captures.id, id)).limit(1)
  if (!capture) return null

  const [transcript] = await db.select().from(transcripts)
    .where(eq(transcripts.captureId, id)).limit(1)
  const marks = await db.select().from(bookmarks).where(eq(bookmarks.captureId, id))
  const noteRows = await db.select().from(notes)
    .where(eq(notes.captureId, id)).orderBy(desc(notes.generatedAt))

  return {
    id: capture.id,
    type: capture.type,
    title: capture.title,
    startedAt: capture.startedAt,
    durationSeconds: capture.durationSeconds,
    status: capture.status,
    hasNotes: noteRows.length > 0,
    transcript: transcript
      ? { fullText: transcript.fullText, segments: transcript.segments, engine: transcript.engine }
      : null,
    bookmarks: marks.map((m) => ({ atMs: m.atMs, label: m.label })),
    notes: noteRows.map((n) => ({
      id: n.id, sections: n.sections, model: n.model, generatedAt: n.generatedAt,
    })),
  }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `pnpm test`
Expected: PASS — all tests across all files.

- [ ] **Step 5: Add the route handlers**

Append to `backend/src/app/api/captures/route.ts`:

```ts
import { listCaptures, isCaptureType } from '@/api/captures'

export async function GET(request: Request): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  const url = new URL(request.url)

  // `type` reaches an enum column, and Postgres errors on a value outside the enum rather than
  // returning nothing. Validating here turns `?type=garbage` into a 400 the client can read
  // instead of a 500 it cannot.
  const rawType = url.searchParams.get('type')
  if (rawType !== null && !isCaptureType(rawType)) {
    return Response.json(
      { error: 'invalid_type', detail: 'type must be lecture, meeting or dictation' },
      { status: 400 },
    )
  }

  const limitParam = Number(url.searchParams.get('limit'))
  const limit = Number.isFinite(limitParam) && limitParam > 0
    ? Math.min(limitParam, 200)
    : undefined

  const items = await listCaptures(db, { type: rawType ?? undefined, limit })
  return Response.json({ items })
}
```

`backend/src/app/api/captures/[id]/route.ts`:

```ts
import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { getCapture } from '@/api/captures'

export async function GET(
  request: Request,
  { params }: { params: Promise<{ id: string }> },
): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  const { id } = await params
  const capture = await getCapture(db, id)
  if (!capture) return Response.json({ error: 'not_found' }, { status: 404 })

  return Response.json(capture)
}
```

- [ ] **Step 6: Commit**

```bash
cd /Users/AarizWork/AarizProjects/Murmur-App
git add backend/
git commit -m "feat(api): add capture list and detail endpoints"
```

---

### Task 6: Provision Postgres and deploy

**Files:**
- Create: `backend/src/db/migrate.ts`
- Create: `backend/.env.example`
- Create: `backend/README.md`

**Interfaces:**
- Consumes: everything above.
- Produces: a deployed API with a real database, and a documented smoke test.

- [ ] **Step 1: Write the migration runner**

`backend/src/db/migrate.ts`:

```ts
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
```

`backend/.env.example`:

```
# Provisioned Postgres. Never commit the real value — use `vercel env pull`.
DATABASE_URL=postgresql://user:password@host/database

# Shared secret required by POST /api/devices. Registration mints a credential, so this gate
# is what stops a stranger who finds the URL from enrolling their own device. Generate with
# `openssl rand -base64 32` and set it in the Vercel dashboard. If unset, registration is
# refused entirely — the endpoint fails closed.
BOOTSTRAP_SECRET=
```

- [ ] **Step 2: Provision Postgres**

**Load the `vercel-storage` skill and follow it** — databases are provisioned through that path, not by hand and not by picking a provider from memory. Then:

```bash
cd backend
vercel link
# follow the vercel-storage skill to provision Postgres, then:
vercel env pull --yes
```

Expected: `.env.local` now contains a real `DATABASE_URL`. Confirm with `vercel integration env ls` (names only — never echo values).

If provisioning needs a browser step, stop and ask the user to complete it rather than substituting a mock.

- [ ] **Step 3: Apply migrations to the real database**

```bash
cd backend
pnpm db:migrate
```

Expected: `Migrations applied.` Verify the tables exist before continuing.

- [ ] **Step 4: Set the bootstrap secret, then deploy**

Generate the secret and set it on Vercel *before* the first deploy, so the device endpoint is
never live without its gate. Do not paste the value into a chat message or a log.

```bash
cd backend
openssl rand -base64 32           # copy the output
vercel env add BOOTSTRAP_SECRET   # paste when prompted; scope it to all environments
printf 'BOOTSTRAP_SECRET=<paste>\n' >> .env.local   # for local dev; .env.local is gitignored
vercel deploy
```

Expected: a preview URL. Record it. Confirm the variable landed with `vercel env ls` — that
prints names only, which is the only form safe to show.

- [ ] **Step 5: Smoke-test the deployment**

```bash
BASE=<the preview URL from step 4>

# 1. Health — no auth required
curl -s "$BASE/api/health"
# Expect: {"ok":true,"service":"murmur-api"}

# 2. Registration without the bootstrap secret must be refused
curl -s -o /dev/null -w '%{http_code}\n' -X POST "$BASE/api/devices" \
  -H 'content-type: application/json' -d '{"name":"should-fail"}'
# Expect: 403

# 3. Register a device; save the key (shown only once).
# Read the secret from the environment — never paste it into the command line, where it
# would land in shell history.
KEY=$(curl -s -X POST "$BASE/api/devices" \
  -H 'content-type: application/json' \
  -H "x-bootstrap-secret: $BOOTSTRAP_SECRET" \
  -d '{"name":"smoke-test"}' | python3 -c 'import sys,json; print(json.load(sys.stdin)["key"])')

# 4. Unauthenticated read must be refused
curl -s -o /dev/null -w '%{http_code}\n' "$BASE/api/captures"
# Expect: 401

# 5. Authenticated read succeeds
curl -s "$BASE/api/captures" -H "authorization: Bearer $KEY"
# Expect: {"items":[]}

# 6. Sync a capture
curl -s -X POST "$BASE/api/captures" \
  -H "authorization: Bearer $KEY" -H 'content-type: application/json' \
  -d '{"clientId":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","type":"lecture",
       "title":"Smoke test","startedAt":"2026-08-18T09:00:00.000Z",
       "durationSeconds":60,"source":"ios",
       "transcript":{"fullText":"Hello.","segments":[],"engine":"parakeet-tdt-v3"}}'
# Expect: {"id":"...","created":true}

# 7. Resend the identical payload — idempotency
#    (repeat command 6 exactly)
# Expect: {"id":"<same id>","created":false}

# 8. Confirm exactly one capture exists
curl -s "$BASE/api/captures" -H "authorization: Bearer $KEY"
# Expect: one item titled "Smoke test"
```

All eight must behave as stated. Command 7 returning `created:true` twice means idempotency is broken — do not proceed to sub-project 3, because the iPhone's retry queue will duplicate every lecture.

- [ ] **Step 6: Write the README**

`backend/README.md` must document: local setup (`pnpm install`, `vercel env pull`, `pnpm db:migrate`, `pnpm dev`), how to run tests (`pnpm test` — no database needed, PGlite runs in-process), every endpoint with an example request and response, how to register and revoke a device key (including passing the `x-bootstrap-secret` header), how to generate and set `BOOTSTRAP_SECRET`, and the note that registration fails closed with a 403 when that variable is unset.

- [ ] **Step 7: Commit**

```bash
cd /Users/AarizWork/AarizProjects/Murmur-App
git add backend/
git commit -m "feat(api): add migrations, deployment and smoke test"
```

---

## Done when

- `pnpm test` passes with no database server running.
- The deployed API passes all seven smoke-test steps, including idempotency.
- A device key can be issued, used, and revoked.
- `backend/README.md` documents every endpoint the iPhone app will call.

## Deliberately not in this sub-project

- **Note generation** — sub-project 4. The `notes` table exists and `status` can reach
  `generating`, but nothing writes notes yet.
- **Audio upload to blob storage** — the `audioBlobUrl` column exists and stays null.
- **Vocabulary endpoints** — sub-project 7. The `vocabulary_terms` table is created here so
  the schema is complete, but nothing reads or writes it yet.
- **Search** — sub-project 6.
- **Real accounts** — v1 is single-user by decision. The schema carries `deviceId` so a
  `userId` can be added later without restructuring.
