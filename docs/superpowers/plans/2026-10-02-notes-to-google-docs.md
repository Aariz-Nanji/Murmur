# Notes To Google Docs — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Put every folder's lectures into one Google Doc per folder, rewritten in full from Postgres on every push, so the four or five Docs added to NotebookLM once keep themselves current for the rest of the year.

**Architecture:** A new `folder_exports` row per folder holds the Doc id, an owed/pushed watermark, a lease and a backoff — the same machinery `note_jobs` holds for captures, and in its own table for the same reason. A pure renderer turns rows into a string; a `DriveClient` seam turns that string into one `files.update`. One function, `pushFolder()`, is called by both triggers: an automatic run attached *after* `drainNoteJobs` returns, and `POST /api/folders/:id/push`. Nothing Drive-shaped runs inside `advanceJob` except one local `UPDATE` of `owed_at`.

**Tech Stack:** TypeScript, Next.js App Router on Vercel, Drizzle ORM against Postgres, Vitest with PGlite. Google Drive is reached with `fetch` against the v3 REST API — no new dependency; see Global Constraints.

## Global Constraints

- **Agents must never run `pnpm db:migrate`.** It writes production. An agent runs `pnpm db:generate`, which only writes a SQL file into `backend/drizzle/`, and then **stops and hands over**. The repository owner applies it. `tests/helpers/db.ts` replays every file in `backend/drizzle/` into PGlite, so a *generated* migration is enough for the whole test suite to see the new table — tests do not need the migration to have been applied anywhere.
- **Agents must never run `pnpm smoke:notes`.** It makes real, paid API calls.
- **No secret value may ever appear in a commit, a log line, a test fixture, an error message or `folder_exports.last_error`.** `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` and `GOOGLE_REFRESH_TOKEN` live only in Vercel environment variables and in an uncommitted `.env.local`. Tests use obvious fakes (`"test-client-id"`). The pattern to copy is `missingGeneratorConfig` in `src/notes/factory.ts`: name the variable, never quote its value.
- `pnpm test` (Vitest, PGlite in-process, no network, no daemon) and `pnpm typecheck` must both pass. Record the baseline test count before starting and never finish below it.
- **No test may make a network call.** Drive sits behind the `DriveClient` interface and every test uses `FakeDriveClient`. A test that constructs `GoogleDriveClient` and calls it is a defect even if it passes.
- **A Drive failure may never reach the note pipeline.** It must not touch `note_jobs.attempts`, `note_jobs.last_error`, the version fence, `captures.status`, or `/api/jobs/run`'s `outstanding` / `retryInMs`. The structural guarantees are: one local `UPDATE` inside `advanceJob`'s transaction and nothing else; the push run attached *after* `drainNoteJobs` has returned, in its own try/catch that never rethrows.
- **No new npm dependency.** Google is reached with `fetch`. `googleapis` is not installed and is not being installed: it is large, it would be loaded on every cold start of a deployment that may never push, and the three calls this needs are three documented HTTP requests. This matches the reasoning `src/notes/validate.ts` gives for hand-validating model output — "keeps the dependency list short and the failure messages specific".
- **Every Google REST shape in this plan is unverified.** No step here was executed against Google. Each one is marked `UNVERIFIED` and the implementer must check it against the live API (through Task 1's script) or Google's current reference before relying on it. **If a shape in this plan disagrees with Google, Google is right and the plan is wrong** — fix the code and say so in the commit.
- Comments state *why*, not *what*, and must be accurate. A comment asserting a mechanism that does not hold is a defect.
- TDD: write the failing test, confirm it fails for the right reason, then implement. Report the actual failure message.
- Do not `git add -A`; stage exact paths.
- All commands run from `backend/`.
- Word thresholds, verbatim: warn at **400,000**, say "may be truncated or rejected" past **500,000**. The push succeeds either way.
- `MAX_PUSHES_PER_INVOCATION = 8`, `PUSH_BUDGET_MS = 15_000`, lease window `STRANDED_AFTER_MS` (5 min, already exported from `src/notes/job.ts` — import it, do not restate it), backoff `backoffMs(attempts)` (already exported from the same file). **There is no `MAX_ATTEMPTS` for a push**; it is never abandoned.

## Human prerequisites — not tasks, and not an agent's to do

These need a browser and the owner's Google account. **Tasks 2–10 can all be written and tested without them**, because every test uses `FakeDriveClient`; they are needed only to push for real.

### A. Obtain the refresh token — publish to Production *first*

The order matters more than anything else in this document. A refresh token issued while the consent screen is in **Testing** expires after seven days, and the symptom is pushes that work perfectly for a week and then stop with nothing in the app pointing at the cause.

1. Make a Google Cloud project and **enable the Google Drive API** on it. (Enable the Google Docs API too only if Task 1 forces the `batchUpdate` fallback.)
2. On the OAuth consent screen, fill in branding — app name, support email — and add **exactly one scope**: `https://www.googleapis.com/auth/drive.file`. Do not add `drive` (restricted) or `documents` (sensitive).
3. **Publish the consent screen to Production. Before step 4, not after.** The publish button may need the branding fields of step 2 filled in before it enables.
4. Create an OAuth client of type **Web application** with `https://developers.google.com/oauthplayground` as an authorised redirect URI. In the OAuth Playground, open the gear, tick "Use your own OAuth credentials", paste the client id and secret, set access type **offline** and tick **force prompt for consent**. Authorise `drive.file` **signed in as the same Google account used for NotebookLM** — the Docs are never shared, so the account that owns them must be the account that reads them. Exchange the code and copy the `refresh_token`.
5. Put the three values in Vercel environment variables, all environments: `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `GOOGLE_REFRESH_TOKEN`. Put them in `backend/.env.local` for local use. **Never in a commit.**
6. An unverified app requesting only non-sensitive scopes is *inferred* not to show the unverified-app warning screen (research could not find Google stating the combination in one sentence). If a warning screen appears, click through it. It happens once, to one user, and cannot affect the running app.

### B. Apply the migration

After Task 2 hands over, the **owner** runs `pnpm db:migrate` from `backend/`. No agent runs it.

### C. Add the Docs to NotebookLM, once

After Task 10, press **Push now** on each folder, open each Doc from the link it returns, and add those four or five Docs to NotebookLM as sources. That is the only manual step that ever has to happen, and it happens once.

## File Structure

| File | Responsibility |
|---|---|
| `backend/scripts/check-drive-write.ts` (new) | Task 1's one-off, owner-run check that `files.update` replaces a native Doc in place. |
| `backend/src/db/schema.ts` (modify) | The `folder_exports` table. |
| `backend/src/export/sections.ts` (new) | Section headings, field order and field labels. The server's half of the catalogue the phone already has. |
| `backend/src/export/render.ts` (new) | `renderFolderDoc`, `countWords`, the word thresholds and `wordWarning`. Pure. |
| `backend/src/export/snapshot.ts` (new) | `loadFolderSnapshot` — the one query: filed captures, one note each, in order, plus the read's `now()`. |
| `backend/src/export/drive.ts` (new) | `DriveClient` interface, `DriveError`, `GoogleDriveClient` over `fetch`, `missingDriveConfig`, `docUrl`, `redactSecrets`. |
| `backend/src/export/fake.ts` (new) | `FakeDriveClient`. Every test's Drive. |
| `backend/src/export/push.ts` (new) | `pushFolder`, `pushOwedFolders`, the lease, the backoff, the 404 recreate. |
| `backend/src/export/mark.ts` (new) | `markFolderOwed`, `markFolderOwedForCapture` — the upserts every mutation path calls. |
| `backend/src/notes/job.ts` (modify) | One `UPDATE` inside `advanceJob` step 3's existing transaction. |
| `backend/src/api/captures.ts` (modify) | Mark on refile (both folders), title change and delete. |
| `backend/src/api/folders.ts` (modify) | Mark on rename / subject change; `googleDoc` on `FolderSummary`. |
| `backend/src/app/api/folders/[id]/push/route.ts` (new) | `POST /api/folders/:id/push`. `maxDuration = 60`. |
| `backend/src/app/api/jobs/run/route.ts` (modify) | Push run after the drain; `pushes` block on the response. |
| `backend/src/app/api/captures/route.ts` (modify) | Push run after the drain inside the existing `after()` callback. |
| `backend/README.md`, `backend/.env.example` (modify) | The three variables, and the Production-before-token trap. |

---

### Task 1: Find out whether `files.update` really replaces a Doc in place

**Files:**
- Create: `backend/scripts/check-drive-write.ts`

**Interfaces:** none. Nothing imports this and nothing depends on it at build time.

This is the one fact the design rests on that research could not confirm: that `files.update` with a `text/markdown` media body rewrites a **native Google Doc** in place, keeping its id. The fallback if it does not is `documents.batchUpdate` with `deleteContentRange` + `insertText` in a *single* request — one function body in Task 5, no schema change, nothing else moves.

**This script is run by the owner, never by an agent** — it needs real credentials and it writes to real Drive. The agent writes it, commits it, and **stops**.

- [ ] **Step 1: Write the script**

```ts
/**
 * One-off: does `files.update` with a media body rewrite a native Google Doc in place?
 *
 * The whole design assumes yes, because the Doc's id is what a NotebookLM source points at and
 * must never change. Research could not confirm it against Google's reference, so it is checked
 * by hand once, on a throwaway Doc, before `src/export/drive.ts` leans on it.
 *
 * Run by the repository owner — it needs real credentials and writes real files:
 *   pnpm dlx dotenv-cli -e .env.local -- pnpm tsx scripts/check-drive-write.ts
 *
 * Prints ids, statuses and the Doc's text. It never prints a credential.
 */
const TOKEN_URL = 'https://oauth2.googleapis.com/token'
const DRIVE = 'https://www.googleapis.com/drive/v3/files'
const UPLOAD = 'https://www.googleapis.com/upload/drive/v3/files'

async function accessToken(): Promise<string> {
  const { GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET, GOOGLE_REFRESH_TOKEN } = process.env
  if (!GOOGLE_CLIENT_ID || !GOOGLE_CLIENT_SECRET || !GOOGLE_REFRESH_TOKEN) {
    throw new Error('set GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET and GOOGLE_REFRESH_TOKEN first')
  }
  const response = await fetch(TOKEN_URL, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      client_id: GOOGLE_CLIENT_ID,
      client_secret: GOOGLE_CLIENT_SECRET,
      refresh_token: GOOGLE_REFRESH_TOKEN,
      grant_type: 'refresh_token',
    }),
  })
  const body = await response.json() as { access_token?: string; error?: string }
  // The body is NOT printed on failure: a token response carries credential material. Only
  // Google's own short error code, which does not.
  if (!response.ok || !body.access_token) {
    throw new Error(`token exchange failed: ${response.status} ${body.error ?? 'no access_token'}`)
  }
  return body.access_token
}

/** A multipart/related body: one JSON metadata part, one media part. */
function multipart(metadata: unknown, content: string, contentType: string): {
  body: string; contentType: string
} {
  const boundary = `murmur-${Math.random().toString(36).slice(2)}`
  const body = [
    `--${boundary}`,
    'Content-Type: application/json; charset=UTF-8',
    '',
    JSON.stringify(metadata),
    `--${boundary}`,
    `Content-Type: ${contentType}`,
    '',
    content,
    `--${boundary}--`,
    '',
  ].join('\r\n')
  return { body, contentType: `multipart/related; boundary=${boundary}` }
}

async function main(): Promise<void> {
  const token = await accessToken()
  const auth = { authorization: `Bearer ${token}` }

  // Create a native Doc from Markdown. `mimeType` on the metadata is what asks Drive to convert.
  const created = multipart(
    { name: 'Murmur write-path check', mimeType: 'application/vnd.google-apps.document' },
    '# First\n\nversion one\n',
    'text/markdown',
  )
  const createResponse = await fetch(`${UPLOAD}?uploadType=multipart&fields=id,mimeType`, {
    method: 'POST',
    headers: { ...auth, 'content-type': created.contentType },
    body: created.body,
  })
  const doc = await createResponse.json() as { id?: string; mimeType?: string; error?: unknown }
  console.log('create:', createResponse.status, JSON.stringify(doc))
  if (!doc.id) throw new Error('create failed')

  // The question. Same id, new content, and a new name in the same call.
  const updated = multipart({ name: 'Murmur write-path check (renamed)' }, '# Second\n\nversion two\n', 'text/markdown')
  const updateResponse = await fetch(
    `${UPLOAD}/${doc.id}?uploadType=multipart&fields=id,name,mimeType`,
    { method: 'PATCH', headers: { ...auth, 'content-type': updated.contentType }, body: updated.body },
  )
  console.log('update:', updateResponse.status, await updateResponse.text())

  // Read it back as text. If this says "version two" and the id above is unchanged, the primary
  // write path holds.
  const exported = await fetch(`${DRIVE}/${doc.id}/export?mimeType=text/plain`, { headers: auth })
  console.log('export:', exported.status)
  console.log(await exported.text())
  console.log(`\nleft behind in Drive, delete by hand: https://docs.google.com/document/d/${doc.id}/edit`)
}

main().catch((error) => { console.error(error); process.exitCode = 1 })
```

Four shapes in there are `UNVERIFIED` and finding out is the point: the `uploadType=multipart` upload host (`www.googleapis.com/upload/drive/v3/files`), whether `mimeType` on the metadata part is what triggers Markdown→Doc conversion on create, whether a `PATCH` to the upload host accepts a media body against an existing native Doc, and whether `files.export` is spelled `GET /files/{id}/export?mimeType=`. Check each against Google's current Drive v3 reference as well as against the script's output.

- [ ] **Step 2: Typecheck**

Run: `pnpm typecheck`
Expected: clean. (There is no test here — a test would have to call Google.)

- [ ] **Step 3: Commit**

```bash
git add backend/scripts/check-drive-write.ts
git commit -m "chore(export): a one-off check of the Drive write path"
```

- [ ] **Step 4: STOP and hand over**

Report to Aariz: the script is ready, it needs the prerequisites in section A, and **Task 5 must not be written until he has run it and said what happened**. Record his answer in the header comment of `src/export/drive.ts` when Task 5 writes it — the primary path, or the `batchUpdate` fallback with the reason.

Tasks 2, 3 and 4 touch no Drive API and can proceed while that is outstanding.

---

### Task 2: `folder_exports`, and a migration the owner applies

**Files:**
- Modify: `backend/src/db/schema.ts`
- Generate: `backend/drizzle/00NN_*.sql` (by `pnpm db:generate`, never hand-written)
- Test: `backend/tests/folderExports.schema.test.ts`

**Interfaces:**
- Produces: `folderExports` table export; `FolderExportRow = typeof folderExports.$inferSelect`.

- [ ] **Step 1: Write the failing test**

Behavioural assertions against real SQL rather than `information_schema` reads: PGlite is a real Postgres, so the constraints can simply be exercised.

```ts
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { folders, folderExports } from '@/db/schema'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

async function aFolder(name = 'Science'): Promise<string> {
  const [row] = await db.insert(folders).values({ name }).returning({ id: folders.id })
  return row.id
}

describe('folder_exports', () => {
  it('starts a row with no Doc, no attempts and a due backoff gate', async () => {
    const folderId = await aFolder()
    const [row] = await db.insert(folderExports).values({ folderId }).returning()

    expect(row.docId).toBeNull()
    expect(row.owedAt).toBeNull()
    expect(row.pushedAt).toBeNull()
    expect(row.claimedAt).toBeNull()
    expect(row.attempts).toBe(0)
    expect(row.words).toBeNull()
    expect(row.lastError).toBeNull()
    // Defaulted to now() rather than null, so "due" is one comparison and a fresh row is due.
    expect(row.nextAttemptAt).toBeInstanceOf(Date)
  })

  it('holds exactly one row per folder', async () => {
    const folderId = await aFolder()
    await db.insert(folderExports).values({ folderId })
    await expect(db.insert(folderExports).values({ folderId })).rejects.toThrow()
  })

  /**
   * The only thing a cascade loses here is a Doc id, and that is deliberate: the Doc in Drive is
   * NOT deleted with its folder. Deleting it would remove one of his NotebookLM sources as a side
   * effect of tidying a library.
   */
  it('goes with its folder, and nothing else does', async () => {
    const folderId = await aFolder()
    await db.insert(folderExports).values({ folderId, docId: 'doc-1' })

    await db.delete(folders).where(eq(folders.id, folderId))

    expect(await db.select().from(folderExports)).toHaveLength(0)
  })

  it('refuses a row for a folder that does not exist', async () => {
    await expect(db.insert(folderExports).values({
      folderId: '00000000-0000-0000-0000-000000000000',
    })).rejects.toThrow()
  })

  it('upserts on the folder, which is how every marking path writes', async () => {
    const folderId = await aFolder()
    await db.insert(folderExports).values({ folderId, owedAt: new Date(1) })
      .onConflictDoUpdate({ target: folderExports.folderId, set: { owedAt: new Date(2) } })
    await db.insert(folderExports).values({ folderId, owedAt: new Date(1) })
      .onConflictDoUpdate({ target: folderExports.folderId, set: { owedAt: new Date(2) } })

    const rows = await db.select().from(folderExports)
    expect(rows).toHaveLength(1)
    expect(rows[0].owedAt?.getTime()).toBe(2)
  })
})
```

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm test folderExports.schema`
Expected: FAIL — `"folderExports" is not exported by "src/db/schema.ts"` (a Vitest/Rollup import error, not an assertion failure).

- [ ] **Step 3: Add the table**

Append to `src/db/schema.ts`, after `noteJobs`:

```ts
/**
 * What is known about one folder's Google Doc: where it is, whether it is behind, and how the
 * last push went.
 *
 * **A table rather than columns on `folders`, for the reason `note_jobs` is a table rather than
 * columns on `captures`.** `folders` holds what a person made and named — a name, a colour, a
 * subject. This is machinery: a lease, an attempt counter, a backoff gate. The row is also absent
 * until a folder has ever been touched, which says "this folder has no Doc" once instead of as
 * eight nulls strewn across the user's row.
 *
 * `on delete cascade`, and it is safe in a way cascading from `captures` would not be: the only
 * thing lost is a Doc id. **The Doc in Drive is deliberately not deleted** when its folder is —
 * that would remove one of his NotebookLM sources as a side effect of tidying his library, the
 * same argument `captures.folder_id` makes for `set null`. The Doc freezes at its last contents
 * and he removes it from NotebookLM himself.
 */
export const folderExports = pgTable('folder_exports', {
  /**
   * The primary key, because there is exactly one Doc per folder and that is the design rather
   * than a current coincidence — see the `(folder_id, part)` note in the spec's "Rate and size",
   * which is the migration a 500,000-word folder would need.
   */
  folderId: uuid('folder_id').primaryKey()
    .references(() => folders.id, { onDelete: 'cascade' }),
  /**
   * The Drive id of this folder's Doc, or null until the first push creates it.
   *
   * **The one durable Drive identifier this database holds**, because it is the only one whose
   * stability NotebookLM depends on: the id is what a source points at, so it must never change.
   * The parent folder's id is deliberately *not* stored — see `ensureParentFolder` in
   * `export/drive.ts`, which resolves it per invocation and is self-healing.
   *
   * Cleared only by a 404 from `files.update`, which is the one failure that means the Doc is
   * actually gone. A 403 or a 5xx never clears it, or a bad hour would litter Drive with Docs.
   */
  docId: text('doc_id'),
  /** When the folder's content last changed. Set by every marking path; never cleared. */
  owedAt: timestamp('owed_at', { withTimezone: true }),
  /**
   * When the last successfully-pushed content was **read from the database** — not when Drive
   * acknowledged it, and taken from Postgres rather than the Node process's clock.
   *
   * That is what makes the one real race harmless. A note landing while a push is in flight sets
   * `owed_at` to a later moment, so `owed_at > pushed_at` still holds when the push finishes and
   * the folder is correctly still behind. Clearing `owed_at` on success is the obvious version of
   * this and is wrong: it would acknowledge a lecture the push never read.
   */
  pushedAt: timestamp('pushed_at', { withTimezone: true }),
  /**
   * Held by a worker mid-push; cleared when the push finishes whether it succeeded or failed.
   * Only a worker that died mid-push leaves one behind, and `STRANDED_AFTER_MS` frees that — the
   * same stranded-worker window `claimNextJob` uses, imported rather than restated.
   */
  claimedAt: timestamp('claimed_at', { withTimezone: true }),
  /** Consecutive failures; 0 on success. **There is no maximum** — see `pushFolder`. */
  attempts: integer('attempts').notNull().default(0),
  /** Backoff gate, `backoffMs(attempts)` out. The manual push ignores it; the automatic one does not. */
  nextAttemptAt: timestamp('next_attempt_at', { withTimezone: true }).notNull().defaultNow(),
  /**
   * Words in the last successfully-pushed content.
   *
   * Stored because NotebookLM's 500,000-word per-source cap bites inside NotebookLM, not in
   * Drive: Drive accepts a Doc of any reasonable size and says nothing, so the only way this can
   * ever be warned about is for the push to count what it uploaded and say so itself.
   */
  words: integer('words'),
  /**
   * Why the last attempt failed, or null when it succeeded or none was made.
   *
   * Operator-facing, and **never credential material** — `redactSecrets` in `export/drive.ts` is
   * what guarantees that, and a test pins it.
   */
  lastError: text('last_error'),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  // What the automatic run selects on: behind, and due. Both predicates are on this table.
  index('folder_exports_next_attempt_at_idx').on(t.nextAttemptAt),
])

export type FolderExportRow = typeof folderExports.$inferSelect
```

`pgTable`, `uuid`, `text`, `integer`, `timestamp` and `index` are all already imported at the top of `schema.ts` — check before adding to that import list.

- [ ] **Step 4: Run to verify it passes**

Run: `pnpm test folderExports.schema`
Expected: still FAIL, and **this is the point of the step** — `relation "folder_exports" does not exist`. The table is declared in Drizzle but no migration file creates it, and `tests/helpers/db.ts` builds its database purely by replaying `backend/drizzle/*.sql`.

- [ ] **Step 5: Generate the migration**

```bash
pnpm db:generate
```
Expected: a new `backend/drizzle/00NN_<name>.sql` plus updated `backend/drizzle/meta/`. Read the generated SQL and confirm it contains `CREATE TABLE "folder_exports"`, the `ON DELETE cascade` on `folder_id`, and no `DROP` of anything.

**Do not run `pnpm db:migrate`.**

- [ ] **Step 6: Run the whole suite**

```bash
pnpm test && pnpm typecheck
```
Expected: `folderExports.schema` green (PGlite replays the new file), everything else unchanged and above baseline.

- [ ] **Step 7: Commit**

```bash
git add backend/src/db/schema.ts backend/drizzle backend/tests/folderExports.schema.test.ts
git commit -m "feat(export): where a folder's Doc lives, and how its last push went"
```

- [ ] **Step 8: STOP and hand over**

Tell Aariz the migration is generated and unapplied, name the file, and ask him to run `pnpm db:migrate` from `backend/`. Tasks 3 onwards need no applied migration to be written or tested.

---

### Task 3: The renderer

**Files:**
- Create: `backend/src/export/sections.ts`
- Create: `backend/src/export/render.ts`
- Test: `backend/tests/exportRender.test.ts`

**Interfaces:**
- Produces: `SECTION_CATALOGUE`, `headingFor(key)`, `fieldOrderFor(key)`, `labelFor(field)`, `derivedLabel(key)`; `renderFolderDoc(input: FolderDoc): string`, `countWords(text)`, `WORD_WARNING_AT`, `WORD_LIMIT`, `wordWarning(words)`; the `FolderDoc` / `DocLecture` input types.
- Consumes: `NoteSections` and its record types from `@/db/types`; `FolderSubject` from `@/api/folders`.

Pure functions over plain values. No database, no clock, no `Date.now()`.

- [ ] **Step 1: Write the catalogue**

`src/export/sections.ts`. **The headings and field orders are copied verbatim from `Sources/MurmurKit/Capture/SectionCatalogue.swift`**, which is the authority because it is what the phone draws. Open that file and copy from it; do not retype from memory.

```ts
import type { NoteSections } from '@/db/types'

/**
 * What to call each note section in the Doc, and in what order to read its fields.
 *
 * **Copied verbatim from `Sources/MurmurKit/Capture/SectionCatalogue.swift`**, which is the
 * authority: these are the words the phone draws, and the spec's rule is that what he reads in
 * NotebookLM matches what he reads in Murmur. Nothing can import across the language boundary, so
 * this is a second copy rather than a shared table — which is exactly why `exportRender.test.ts`
 * pins every heading as a literal. A rename on one side is caught by that test failing, not by
 * anybody noticing.
 *
 * The order of this array is the reading order of the Doc. The first four describe the recording
 * as a whole rather than its subject matter, which is why they lead whatever the lecture produced.
 */
export const SECTION_CATALOGUE: readonly { key: keyof NoteSections; heading: string; fields: readonly string[] }[] = [
  { key: 'summary',         heading: 'Summary',            fields: [] },
  { key: 'keyPoints',       heading: 'Key points',         fields: [] },
  { key: 'outline',         heading: 'Outline',            fields: ['heading', 'points'] },
  { key: 'actionItems',     heading: 'Action items',       fields: ['text', 'owner', 'dueDate'] },
  { key: 'results',         heading: 'Results',            fields: ['name', 'statement', 'conditions'] },
  { key: 'equations',       heading: 'Equations',          fields: ['name', 'equation', 'symbols', 'appliesWhen'] },
  { key: 'definitions',     heading: 'Definitions',        fields: ['term', 'definition'] },
  { key: 'workedExamples',  heading: 'Worked examples',    fields: ['problem', 'steps', 'answer'] },
  { key: 'algorithms',      heading: 'Algorithms',         fields: ['name', 'idea', 'steps'] },
  { key: 'codeSnippets',    heading: 'Code',               fields: ['language', 'code', 'purpose'] },
  { key: 'complexity',      heading: 'Complexity',         fields: ['of', 'time', 'space', 'why'] },
  { key: 'tradeOffs',       heading: 'Trade-offs',         fields: ['choice', 'useWhen', 'avoidWhen'] },
  { key: 'chronology',      heading: 'Chronology',         fields: ['date', 'event'] },
  { key: 'causeEffect',     heading: 'Cause and effect',   fields: ['cause', 'consequence', 'link'] },
  { key: 'interpretations', heading: 'Interpretations',    fields: ['question', 'positions'] },
  { key: 'figures',         heading: 'Figures',            fields: ['name', 'did'] },
  { key: 'quotations',      heading: 'Quotations',         fields: ['text', 'source', 'shows'] },
  { key: 'themes',          heading: 'Themes',             fields: [] },
  { key: 'techniques',      heading: 'Techniques',         fields: ['device', 'example', 'effect'] },
  { key: 'essayAngles',     heading: 'Essay angles',       fields: ['argument', 'evidence'] },
  { key: 'diagrams',        heading: 'Diagrams',           fields: ['title', 'axes', 'curves', 'shift'] },
  { key: 'reasoningChains', heading: 'Reasoning chains',   fields: ['premise', 'steps', 'conclusion'] },
  { key: 'realExamples',    heading: 'Real examples',      fields: ['example', 'relevance'] },
  { key: 'misconceptions',  heading: 'Misconceptions',     fields: ['claim', 'correction'] },
  { key: 'watchOut',        heading: 'Watch out for',      fields: [] },
  // Last, deliberately: questions are for after the material they test.
  { key: 'examQuestions',   heading: 'Practice questions', fields: ['question', 'answer'] },
]

const byKey = new Map(SECTION_CATALOGUE.map((entry) => [entry.key as string, entry]))

export function headingFor(key: string): string {
  return byKey.get(key)?.heading ?? derivedLabel(key)
}

export function fieldOrderFor(key: string): readonly string[] {
  return byKey.get(key)?.fields ?? []
}

/**
 * `appliesWhen` → `Applies when`. The same derivation `SectionCatalogue.derivedHeading` applies
 * in Swift, so a field the catalogue has no words for still reads as English on both sides. A
 * space goes only at a lower-to-upper boundary, so an acronym run stays together.
 */
export function derivedLabel(key: string): string {
  let words = ''
  let previous: string | undefined
  for (const character of key) {
    const isUpper = character !== character.toLowerCase()
    const previousIsLower = previous !== undefined && previous === previous.toLowerCase()
      && previous !== previous.toUpperCase()
    if (isUpper && previousIsLower) words += ' '
    words += character
    previous = character
  }
  return words.slice(0, 1).toUpperCase() + words.slice(1).toLowerCase()
}

/**
 * The label a record's field carries in the Doc.
 *
 * Every structured field keeps its label, because a `MathResult` without its `conditions` or an
 * `Equation` without its `appliesWhen` is content that has become wrong rather than merely
 * shorter — `db/types.ts` says so on each of those fields. Flattening to prose is exactly how
 * they get lost.
 */
export function labelFor(field: string): string {
  return FIELD_LABELS[field] ?? derivedLabel(field)
}

/** Only where the derivation reads badly. Everything else falls through to `derivedLabel`. */
const FIELD_LABELS: Record<string, string> = {
  of: 'Of',
  did: 'Did',
  shows: 'Shows',
  useWhen: 'Use when',
  avoidWhen: 'Avoid when',
  appliesWhen: 'Applies when',
  dueDate: 'Due',
}
```

- [ ] **Step 2: Write the failing test**

`tests/exportRender.test.ts`. Pin the content, because in this design the content *is* the product.

```ts
import { describe, it, expect, vi, afterEach } from 'vitest'
import {
  renderFolderDoc, countWords, wordWarning, WORD_WARNING_AT, WORD_LIMIT,
  type FolderDoc,
} from '@/export/render'
import { SECTION_CATALOGUE, headingFor, labelFor } from '@/export/sections'

afterEach(() => { vi.useRealTimers() })

const lecture = (over: Partial<FolderDoc['lectures'][number]> = {}): FolderDoc['lectures'][number] => ({
  id: 'c1',
  title: 'Rates of reaction',
  startedAt: new Date('2026-09-18T09:05:00Z'),
  durationSeconds: 52 * 60,
  status: 'ready',
  note: {
    sections: { summary: 'Collision theory explained.' },
    model: 'claude-opus-4-8',
    generatedAt: new Date('2026-09-18T10:00:00Z'),
  },
  ...over,
})

const doc = (over: Partial<FolderDoc> = {}): FolderDoc => ({
  folderName: 'Science',
  subject: 'science',
  lectures: [lecture()],
  ...over,
})

describe('the Doc', () => {
  it('opens by saying it will destroy anything typed into it', () => {
    const text = renderFolderDoc(doc())
    expect(text.startsWith('Science — Murmur lecture notes')).toBe(true)
    expect(text).toContain('rewritten in full')
    expect(text).toContain('overwritten and lost')
    // Content, not chrome: a person who annotates a revision document and loses it a week later
    // has been actively misled, so this is asserted rather than trusted.
  })

  it('counts the lectures and names the subject in the header', () => {
    expect(renderFolderDoc(doc())).toContain('Subject: science. 1 lecture.')
    expect(renderFolderDoc(doc({ lectures: [lecture(), lecture({ id: 'c2' })] })))
      .toContain('Subject: science. 2 lectures.')
  })

  it('says nothing about a subject a folder does not have', () => {
    const text = renderFolderDoc(doc({ subject: null }))
    expect(text).toContain('1 lecture.')
    expect(text).not.toContain('Subject:')
  })

  /**
   * The property the whole projection rests on. Two pushes of unchanged rows must produce
   * identical bytes, or NotebookLM is handed a reason to re-read a source that did not move —
   * which is why there is no "last pushed" timestamp in the Doc at all.
   */
  it('is byte-identical across pushes, with the clock moved between them', () => {
    const input = doc()
    vi.useFakeTimers()
    vi.setSystemTime(new Date('2026-09-18T11:00:00Z'))
    const first = renderFolderDoc(input)
    vi.setSystemTime(new Date('2027-03-02T04:30:00Z'))
    const second = renderFolderDoc(input)
    expect(second).toBe(first)
    expect(first).not.toMatch(/2027/)
  })

  it('identifies a lecture by date and title together, in the heading line', () => {
    // A NotebookLM citation is a quotation, so a heading of just the title could be any of three
    // lectures that covered it.
    expect(renderFolderDoc(doc())).toContain('Lecture 2026-09-18 — Rates of reaction')
  })

  it('carries no lecture number', () => {
    const text = renderFolderDoc(doc({ lectures: [lecture(), lecture({ id: 'c2' })] }))
    // An ordinal is positional: filing an older recording next month would renumber everything
    // after it and silently invalidate anything NotebookLM has already said.
    expect(text).not.toMatch(/Lecture 1\b/)
    expect(text).not.toMatch(/^\s*1\./m)
  })

  it('gives the recording its metadata line', () => {
    const text = renderFolderDoc(doc())
    expect(text).toContain('Folder: Science.')
    expect(text).toContain('52 minutes')
    expect(text).toContain('Notes generated 18 September 2026 by claude-opus-4-8.')
  })

  it('renders a filed lecture with no notes as a visible stub, not as an absence', () => {
    const text = renderFolderDoc(doc({
      lectures: [lecture({ title: 'Equilibria', status: 'transcript_only', note: null })],
    }))
    expect(text).toContain('Lecture 2026-09-18 — Equilibria')
    expect(text).toContain('No notes yet (transcript_only).')
  })

  it('keeps every label on a structured record', () => {
    const text = renderFolderDoc(doc({
      lectures: [lecture({
        note: {
          sections: {
            equations: [{
              equation: 'rate = k[A]^m[B]^n',
              name: 'Rate equation',
              symbols: 'k is the rate constant',
              appliesWhen: 'the mechanism has a single rate-determining step',
            }],
          },
          model: 'm', generatedAt: new Date('2026-09-18T10:00:00Z'),
        },
      })],
    }))
    expect(text).toContain('Equations')
    expect(text).toContain('rate = k[A]^m[B]^n')
    expect(text).toContain('Symbols: k is the rate constant')
    expect(text).toContain('Applies when: the mechanism has a single rate-determining step')
  })

  it('omits an absent optional field rather than drawing an empty label', () => {
    const text = renderFolderDoc(doc({
      lectures: [lecture({
        note: {
          sections: { equations: [{ equation: 'v = u + at' }] },
          model: 'm', generatedAt: new Date('2026-09-18T10:00:00Z'),
        },
      })],
    }))
    expect(text).toContain('v = u + at')
    expect(text).not.toContain('Symbols:')
    expect(text).not.toContain('Applies when:')
    expect(text).not.toMatch(/:\s*$/m)
  })

  it('draws sections in catalogue order whatever order the object has them in', () => {
    const text = renderFolderDoc(doc({
      lectures: [lecture({
        note: {
          sections: {
            examQuestions: [{ question: 'q', answer: 'a' }],
            summary: 'first',
            keyPoints: ['second'],
          },
          model: 'm', generatedAt: new Date('2026-09-18T10:00:00Z'),
        },
      })],
    }))
    expect(text.indexOf('Summary')).toBeLessThan(text.indexOf('Key points'))
    expect(text.indexOf('Key points')).toBeLessThan(text.indexOf('Practice questions'))
  })

  it('has written words for every section a note can carry', () => {
    // Guards the one failure shape this repository keeps refusing: a Doc that quietly omits
    // something. A new key on `NoteSections` with no catalogue entry fails here.
    for (const entry of SECTION_CATALOGUE) {
      expect(headingFor(entry.key)).toBe(entry.heading)
    }
    expect(SECTION_CATALOGUE.map((e) => e.heading)).toContain('Watch out for')
    expect(labelFor('appliesWhen')).toBe('Applies when')
    expect(labelFor('conditions')).toBe('Conditions')
  })
})

describe('words', () => {
  it('counts whitespace-separated runs', () => {
    expect(countWords('one two  three\nfour')).toBe(4)
    expect(countWords('   ')).toBe(0)
  })

  it('says nothing below the warning threshold', () => {
    expect(wordWarning(null)).toBeNull()
    expect(wordWarning(WORD_WARNING_AT - 1)).toBeNull()
  })

  it('warns at eighty per cent, and says truncation past the limit', () => {
    expect(wordWarning(WORD_WARNING_AT)).toContain('approaching')
    expect(wordWarning(WORD_LIMIT + 1)).toMatch(/truncate|reject/)
  })
})
```

- [ ] **Step 3: Run to verify it fails**

Run: `pnpm test exportRender`
Expected: FAIL — `Failed to resolve import "@/export/render"`.

- [ ] **Step 4: Write the renderer**

`src/export/render.ts`.

```ts
import type { NoteSections } from '@/db/types'
import type { FolderSubject } from '@/api/folders'
import { SECTION_CATALOGUE, fieldOrderFor, labelFor } from '@/export/sections'

/** One lecture as it goes into the Doc: exactly one note, or none. */
export interface DocLecture {
  id: string
  title: string
  startedAt: Date
  durationSeconds: number
  status: string
  note: { sections: NoteSections; model: string; generatedAt: Date } | null
}

export interface FolderDoc {
  folderName: string
  subject: FolderSubject | null
  /** Already ordered and already reduced to one note each — see `loadFolderSnapshot`. */
  lectures: DocLecture[]
}

/** NotebookLM's per-source cap. */
export const WORD_LIMIT = 500_000
/** Eighty per cent of it, which is the point at which the per-year split becomes worth building. */
export const WORD_WARNING_AT = 400_000

/**
 * Every date in the Doc is formatted **in UTC, explicitly**.
 *
 * Not a preference: `Intl` defaults to the host's zone, and a Vercel region change or a local run
 * would then produce different bytes from identical rows — which breaks the byte-identity the
 * whole projection rests on. The original local offset of a recording is not in the database
 * (`started_at` is a `timestamptz`), so there is no "right" local time to print here anyway.
 */
const DAY = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'UTC', weekday: 'long', day: 'numeric', month: 'long', year: 'numeric',
})
const CLOCK = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'UTC', hour: '2-digit', minute: '2-digit', hour12: false,
})
const DATE_ONLY = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'UTC', year: 'numeric', month: '2-digit', day: '2-digit',
})
const MONTH_DAY = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'UTC', day: 'numeric', month: 'long', year: 'numeric',
})

/**
 * The folder's Doc, in full, from its rows.
 *
 * **A projection, not a log.** It is a pure function of its input — no clock, no `Date.now()`, no
 * push timestamp — which is what makes two consecutive pushes produce identical bytes and what
 * makes it impossible for any code path to put two copies of one lecture in the Doc. Not because
 * something checks: because nothing accumulates.
 *
 * Uploaded as `text/markdown`, but every piece of structure is in the *text*: NotebookLM cites by
 * quoting, so a reader who sees only the characters must lose nothing. The `- ` bullets happen to
 * be Markdown and will render as Doc lists; nothing depends on that.
 */
export function renderFolderDoc(input: FolderDoc): string {
  const count = input.lectures.length
  const lectures = `${count} ${count === 1 ? 'lecture' : 'lectures'}.`
  const blocks: string[] = [[
    `${input.folderName} — Murmur lecture notes`,
    '',
    'Generated by Murmur from recorded lectures. This document is rewritten in full every time',
    'notes change; anything typed here by hand will be overwritten and lost.',
    input.subject ? `Subject: ${input.subject}. ${lectures}` : lectures,
  ].join('\n')]

  for (const item of input.lectures) blocks.push(renderLecture(input.folderName, item))
  return `${blocks.join('\n\n')}\n`
}

function renderLecture(folderName: string, item: DocLecture): string {
  const lines = [`Lecture ${DATE_ONLY.format(item.startedAt)} — ${item.title}`, '']

  if (!item.note) {
    // A visible gap rather than a silent absence: the Doc is then a complete inventory of the
    // folder, and a lecture whose generation failed is something he can see and act on.
    lines.push(`No notes yet (${item.status}).`)
    return lines.join('\n')
  }

  const minutes = Math.round(item.durationSeconds / 60)
  lines.push(
    `Folder: ${folderName}. Recorded ${DAY.format(item.startedAt)}, `
      + `${CLOCK.format(item.startedAt)}. ${minutes} minutes.`,
    `Notes generated ${MONTH_DAY.format(item.note.generatedAt)} by ${item.note.model}.`,
  )

  for (const entry of SECTION_CATALOGUE) {
    const body = renderSection(entry.key, item.note.sections[entry.key])
    if (body) lines.push('', entry.heading, body)
  }
  return lines.join('\n')
}

/** Null when the section is absent or empty — `validateNoteSections` already drops empties. */
function renderSection(key: string, value: unknown): string | null {
  if (value === undefined || value === null) return null
  if (typeof value === 'string') return value.trim() || null
  if (!Array.isArray(value) || value.length === 0) return null

  return value.map((item) => typeof item === 'string'
    ? `- ${item}`
    : renderRecord(key, item as Record<string, unknown>)).join('\n') || null
}

/**
 * One record as labelled segments, in catalogue field order.
 *
 * The first present field is the record's name — the equation, the quotation, the claim — and is
 * unlabelled; everything after it reads as detail under it. An **absent** optional field is
 * omitted entirely rather than rendered as an empty label, the same rule `validateNoteSections`
 * applies to empty sections.
 *
 * Fields the catalogue does not list are appended afterwards, in `Object.keys` order, so a field
 * added to a record type and forgotten here still reaches the reader. Dropping it would lose
 * content with nothing saying so.
 */
function renderRecord(key: string, item: Record<string, unknown>): string {
  const order = fieldOrderFor(key)
  const keys = [...order, ...Object.keys(item).filter((k) => !order.includes(k))]

  const segments: string[] = []
  for (const field of keys) {
    const raw = item[field]
    const value = Array.isArray(raw)
      ? raw.filter((entry) => typeof entry === 'string' && entry.trim()).join('; ')
      : typeof raw === 'string' ? raw.trim() : ''
    if (!value) continue
    segments.push(segments.length === 0 ? value : `${labelFor(field)}: ${value}`)
  }
  return segments.length ? `- ${segments.join('. ')}` : ''
}

/** Words as NotebookLM would count them: whitespace-separated runs of the rendered text. */
export function countWords(text: string): number {
  const trimmed = text.trim()
  return trimmed ? trimmed.split(/\s+/).length : 0
}

/**
 * What to tell him about the size, on the push's own authority.
 *
 * The cap bites inside NotebookLM, not in Drive, so nothing in the API will ever report it: Drive
 * accepts a Doc of any reasonable size and says nothing. A push over either threshold still
 * **succeeds** — refusing would be choosing a stale Doc over a complete one.
 */
export function wordWarning(words: number | null): string | null {
  if (words === null) return null
  if (words > WORD_LIMIT) {
    return `this folder is ${words.toLocaleString('en-GB')} words, over NotebookLM's `
      + `${WORD_LIMIT.toLocaleString('en-GB')}-word per-source limit — NotebookLM may truncate or `
      + 'reject this source. Splitting the folder by academic year is the fix.'
  }
  if (words >= WORD_WARNING_AT) {
    return `this folder is ${words.toLocaleString('en-GB')} words, approaching NotebookLM's `
      + `${WORD_LIMIT.toLocaleString('en-GB')}-word per-source limit.`
  }
  return null
}
```

Two things to check while writing this: that `renderRecord`'s joined segments read well on a real note (run the test output through `console.log` once and look at it), and that `derivedLabel`'s uppercase detection in `sections.ts` behaves on a single-word key — JavaScript has no `Character.isUppercase`, so the comparison-based version above needs to be read carefully rather than trusted.

- [ ] **Step 5: Run to verify it passes**

Run: `pnpm test exportRender && pnpm typecheck`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add backend/src/export/sections.ts backend/src/export/render.ts backend/tests/exportRender.test.ts
git commit -m "feat(export): a folder's lectures as text NotebookLM can cite"
```

---

### Task 4: The snapshot — one query, one note per lecture, in teaching order

**Files:**
- Create: `backend/src/export/snapshot.ts`
- Test: `backend/tests/exportSnapshot.test.ts`

**Interfaces:**
- Produces: `loadFolderSnapshot(db, folderId): Promise<{ doc: FolderDoc; readAt: Date } | null>`.
- Consumes: `FolderDoc`, `DocLecture` (Task 3); `folders`, `captures`, `notes` from `@/db/schema`.

- [ ] **Step 1: Write the failing test**

```ts
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { folders, captures, notes } from '@/db/schema'
import { loadFolderSnapshot } from '@/export/snapshot'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

async function aFolder(name = 'Science', subject: 'science' | null = 'science'): Promise<string> {
  const [row] = await db.insert(folders).values({ name, subject }).returning({ id: folders.id })
  return row.id
}

async function aCapture(over: {
  folderId: string | null; title: string; startedAt: Date; status?: 'ready' | 'transcript_only'
}): Promise<string> {
  const [row] = await db.insert(captures).values({
    clientId: crypto.randomUUID(),
    type: 'lecture',
    title: over.title,
    startedAt: over.startedAt,
    durationSeconds: 3120,
    source: 'ios',
    status: over.status ?? 'ready',
    folderId: over.folderId,
  }).returning({ id: captures.id })
  return row.id
}

describe('loadFolderSnapshot', () => {
  it('is null for a folder that does not exist, or a malformed id', async () => {
    expect(await loadFolderSnapshot(db, '00000000-0000-0000-0000-000000000000')).toBeNull()
    expect(await loadFolderSnapshot(db, 'not-a-uuid')).toBeNull()
  })

  it('never includes a capture with no folder', async () => {
    const folderId = await aFolder()
    await aCapture({ folderId, title: 'Filed', startedAt: new Date('2026-09-01T09:00:00Z') })
    await aCapture({ folderId: null, title: 'Unfiled', startedAt: new Date('2026-09-02T09:00:00Z') })

    const snapshot = await loadFolderSnapshot(db, folderId)
    expect(snapshot!.doc.lectures.map((l) => l.title)).toEqual(['Filed'])
  })

  it('orders by started_at ascending, so teaching order is reading order', async () => {
    const folderId = await aFolder()
    await aCapture({ folderId, title: 'Third', startedAt: new Date('2026-09-20T09:00:00Z') })
    await aCapture({ folderId, title: 'First', startedAt: new Date('2026-09-06T09:00:00Z') })
    await aCapture({ folderId, title: 'Second', startedAt: new Date('2026-09-13T09:00:00Z') })

    const snapshot = await loadFolderSnapshot(db, folderId)
    expect(snapshot!.doc.lectures.map((l) => l.title)).toEqual(['First', 'Second', 'Third'])
  })

  it('breaks a tie on id, and gives the same answer twice', async () => {
    const folderId = await aFolder()
    const at = new Date('2026-09-18T09:00:00Z')
    await aCapture({ folderId, title: 'A', startedAt: at })
    await aCapture({ folderId, title: 'B', startedAt: at })

    const first = await loadFolderSnapshot(db, folderId)
    const second = await loadFolderSnapshot(db, folderId)
    // Two lectures sharing a timestamp must not swap places between pushes: that would be churn
    // with no content change, and a reason for NotebookLM to re-read a source that did not move.
    expect(second!.doc.lectures.map((l) => l.id)).toEqual(first!.doc.lectures.map((l) => l.id))
  })

  it('takes exactly one note per lecture: the latest by generated_at', async () => {
    const folderId = await aFolder()
    const captureId = await aCapture({
      folderId, title: 'Rates', startedAt: new Date('2026-09-18T09:00:00Z'),
    })
    await db.insert(notes).values({
      captureId, sections: { summary: 'the first attempt' },
      model: 'old', promptVersion: 'notes-v4', generatedAt: new Date('2026-09-18T10:00:00Z'),
    })
    await db.insert(notes).values({
      captureId, sections: { summary: 'the regenerated one' },
      model: 'new', promptVersion: 'notes-v4', generatedAt: new Date('2026-09-19T10:00:00Z'),
    })

    const snapshot = await loadFolderSnapshot(db, folderId)
    // Versioning exists so a regenerate cannot destroy the previous attempt. A revision document
    // holding both would have NotebookLM citing contradictory text for one lecture — including
    // the version he regenerated *because* it was wrong.
    expect(snapshot!.doc.lectures).toHaveLength(1)
    expect(snapshot!.doc.lectures[0].note!.model).toBe('new')
  })

  it('carries a filed lecture with no notes, with its status', async () => {
    const folderId = await aFolder()
    await aCapture({
      folderId, title: 'Equilibria', startedAt: new Date('2026-09-25T09:00:00Z'),
      status: 'transcript_only',
    })
    const snapshot = await loadFolderSnapshot(db, folderId)
    expect(snapshot!.doc.lectures[0].note).toBeNull()
    expect(snapshot!.doc.lectures[0].status).toBe('transcript_only')
  })

  it('drops a deleted capture on the next read', async () => {
    const folderId = await aFolder()
    const captureId = await aCapture({
      folderId, title: 'Gone', startedAt: new Date('2026-09-18T09:00:00Z'),
    })
    await db.delete(captures).where(eq(captures.id, captureId))
    expect((await loadFolderSnapshot(db, folderId))!.doc.lectures).toHaveLength(0)
  })

  it('carries the folder name and subject, and a readAt from Postgres', async () => {
    const folderId = await aFolder('English', null)
    const snapshot = await loadFolderSnapshot(db, folderId)
    expect(snapshot!.doc.folderName).toBe('English')
    expect(snapshot!.doc.subject).toBeNull()
    expect(snapshot!.readAt).toBeInstanceOf(Date)
  })
})
```

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm test exportSnapshot`
Expected: FAIL — `Failed to resolve import "@/export/snapshot"`.

- [ ] **Step 3: Write it**

```ts
import { eq, sql } from 'drizzle-orm'
import { folders } from '@/db/schema'
import type { Database } from '@/db/client'
import { isUuid } from '@/api/ids'
import type { FolderDoc, DocLecture } from '@/export/render'
import type { NoteSections } from '@/db/types'

/**
 * Everything the Doc is made of, plus the moment the database says it was read.
 *
 * `readAt` is taken **before** the rows, from Postgres rather than from the Node process's clock,
 * and that ordering is deliberate: it becomes `folder_exports.pushed_at` on success, and a
 * `pushed_at` that is slightly *earlier* than the real read leaves the folder looking behind when
 * it is not, which costs one redundant push that writes identical bytes. The other direction
 * leaves a Doc quietly stale. See the watermark note on `pushed_at` in the schema.
 */
export async function loadFolderSnapshot(
  db: Database, folderId: string,
): Promise<{ doc: FolderDoc; readAt: Date } | null> {
  // A malformed id cannot name a folder, and Postgres errors on a bad uuid literal rather than
  // failing to match it — the same reason `getCapture` checks first.
  if (!isUuid(folderId)) return null

  const [folder] = await db.select({ name: folders.name, subject: folders.subject })
    .from(folders).where(eq(folders.id, folderId)).limit(1)
  if (!folder) return null

  const clock = await db.execute(sql`select now() as at`)
  const readAt = new Date(rows<{ at: string | Date }>(clock)[0].at)

  /**
   * `DISTINCT ON` is how "one note per capture" is expressed in one round trip. Doing it in
   * JavaScript would mean pulling every version of every note for the folder across the wire —
   * on a term of 90-minute lectures that is the entire content of the Doc, several times over.
   *
   * The inner `ORDER BY` has to start with the distinct expression, so the reading order is
   * applied by the outer query. `generated_at desc nulls last` picks the newest note and keeps a
   * lecture that has none; `n.id desc` breaks a tie deterministically, which is what stops two
   * notes generated in the same millisecond swapping between pushes.
   */
  const result = await db.execute(sql`
    select * from (
      select distinct on (c.id)
        c.id, c.title, c.started_at, c.duration_seconds, c.status,
        n.sections, n.model, n.generated_at
      from captures c
      left join notes n on n.capture_id = c.id
      where c.folder_id = ${folderId}
      order by c.id, n.generated_at desc nulls last, n.id desc
    ) lecture
    order by lecture.started_at asc, lecture.id asc
  `)

  const lectures: DocLecture[] = rows<{
    id: string; title: string; started_at: string | Date; duration_seconds: number
    status: string; sections: NoteSections | null; model: string | null
    generated_at: string | Date | null
  }>(result).map((row) => ({
    id: row.id,
    title: row.title,
    startedAt: new Date(row.started_at),
    durationSeconds: Number(row.duration_seconds),
    status: row.status,
    note: row.sections && row.model && row.generated_at
      ? { sections: row.sections, model: row.model, generatedAt: new Date(row.generated_at) }
      : null,
  }))

  return { doc: { folderName: folder.name, subject: folder.subject, lectures }, readAt }
}

/**
 * `db.execute` does not return the same thing on every driver — node-postgres hands back a
 * `QueryResult` with `.rows`, and other drivers hand back the array itself. The two existing uses
 * in `tests/` ignore the result entirely, so nothing in this repository pins the shape. Normalised
 * here rather than guessed at the call site, and `exportSnapshot.test.ts` is what proves which one
 * PGlite gives.
 */
function rows<T>(result: unknown): T[] {
  if (Array.isArray(result)) return result as T[]
  return ((result as { rows?: T[] }).rows ?? []) as T[]
}
```

`UNVERIFIED` here, and it is a repository fact rather than a Google one: the return shape of `db.execute`. Confirm by running the test and reading the failure — do not leave `rows()` in place as a guess if it turns out only one branch is ever taken; keep it, but make its comment say which branch PGlite actually took.

- [ ] **Step 4: Run to verify it passes**

Run: `pnpm test exportSnapshot && pnpm typecheck`
Expected: PASS, 8 tests.

- [ ] **Step 5: Commit**

```bash
git add backend/src/export/snapshot.ts backend/tests/exportSnapshot.test.ts
git commit -m "feat(export): one note per lecture, in teaching order"
```

---

### Task 5: The Drive seam

**Files:**
- Create: `backend/src/export/drive.ts`
- Create: `backend/src/export/fake.ts`
- Test: `backend/tests/driveClient.test.ts`

**Interfaces:**
- Produces: `DriveClient` (interface), `DriveError`, `GoogleDriveClient`, `createDriveClient`, `missingDriveConfig()`, `docUrl(docId)`, `redactSecrets(text)`, `PushStage`; `FakeDriveClient`.

**Do not start this task until Task 1's answer is in hand.** If `files.update` does not replace a native Doc in place, `updateDoc` becomes a single `documents.batchUpdate` with `deleteContentRange` + `insertText` in one request — the Docs API applies one batch all-or-nothing, so there is no empty-Doc window either — and the Docs API must be enabled on the Cloud project. Nothing above or below this file changes.

**Every HTTP shape below is `UNVERIFIED`.** The token exchange is the one research is most confident about; the three Drive calls are reconstructions. Check each against Google's current Drive v3 reference and against what Task 1's script actually observed. A wrong signature stated confidently here costs more than an admitted gap — fix the code, not the plan's reputation.

- [ ] **Step 1: Write the failing test**

Note what this file does *not* do: it never constructs `GoogleDriveClient` and calls it. The HTTP layer is exercised with an injected `fetch` double.

```ts
import { describe, it, expect, afterEach, vi } from 'vitest'
import {
  missingDriveConfig, docUrl, redactSecrets, DriveError, GoogleDriveClient,
} from '@/export/drive'
import { FakeDriveClient } from '@/export/fake'

const ENV = ['GOOGLE_CLIENT_ID', 'GOOGLE_CLIENT_SECRET', 'GOOGLE_REFRESH_TOKEN'] as const
afterEach(() => { for (const key of ENV) delete process.env[key] })

function configure(): void {
  // Obvious fakes. A real value must never appear in a test file.
  process.env.GOOGLE_CLIENT_ID = 'test-client-id'
  process.env.GOOGLE_CLIENT_SECRET = 'test-client-secret'
  process.env.GOOGLE_REFRESH_TOKEN = 'test-refresh-token'
}

describe('missingDriveConfig', () => {
  it('names the first missing variable and never quotes a value', () => {
    expect(missingDriveConfig()).toBe('GOOGLE_CLIENT_ID is not set')
    process.env.GOOGLE_CLIENT_ID = 'test-client-id'
    expect(missingDriveConfig()).toBe('GOOGLE_CLIENT_SECRET is not set')
    process.env.GOOGLE_CLIENT_SECRET = 'test-client-secret'
    expect(missingDriveConfig()).toBe('GOOGLE_REFRESH_TOKEN is not set')
    process.env.GOOGLE_REFRESH_TOKEN = 'test-refresh-token'
    expect(missingDriveConfig()).toBeNull()
  })
})

describe('redactSecrets', () => {
  it('removes a configured credential from anything about to be stored', () => {
    configure()
    const redacted = redactSecrets('Drive said: bad token test-refresh-token for test-client-id')
    expect(redacted).not.toContain('test-refresh-token')
    expect(redacted).not.toContain('test-client-id')
    expect(redacted).toContain('[redacted]')
  })

  it('removes a bearer header or a token parameter even when it is not a configured value', () => {
    expect(redactSecrets('Authorization: Bearer ya29.abcdef')).not.toContain('ya29.abcdef')
    expect(redactSecrets('?access_token=ya29.abcdef&x=1')).not.toContain('ya29.abcdef')
  })

  it('leaves a Drive file id alone, because that is what the error is about', () => {
    expect(redactSecrets('404 on 1aBcD_file-id-0123456789')).toContain('1aBcD_file-id-0123456789')
  })

  it('caps the length, so a Drive HTML error page cannot become a column', () => {
    expect(redactSecrets('x'.repeat(5000)).length).toBeLessThanOrEqual(1000)
  })
})

describe('docUrl', () => {
  it('is the thing a client can actually open', () => {
    expect(docUrl('abc')).toBe('https://docs.google.com/document/d/abc/edit')
  })
})

describe('GoogleDriveClient', () => {
  const json = (status: number, body: unknown): Response =>
    new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })

  it('reports invalid_grant with the Production check spelled out', async () => {
    configure()
    const fetcher = vi.fn(async () => json(400, { error: 'invalid_grant' }))
    const client = new GoogleDriveClient({ fetcher })

    const error = await client.ensureParentFolder().catch((e) => e as DriveError)
    expect(error).toBeInstanceOf(DriveError)
    expect((error as DriveError).stage).toBe('token')
    // The single most likely way this breaks weeks after it is built, so the message says what to
    // check rather than being a generic auth failure.
    expect((error as DriveError).message).toContain('invalid_grant')
    expect((error as DriveError).message).toContain('Production')
  })

  it('exchanges the refresh token once and reuses the access token', async () => {
    configure()
    const fetcher = vi.fn(async (input: string | URL | Request) => {
      const url = String(input instanceof Request ? input.url : input)
      if (url.includes('oauth2')) return json(200, { access_token: 'at', expires_in: 3600 })
      if (url.includes('/drive/v3/files?')) return json(200, { files: [{ id: 'parent', createdTime: '2026-01-01T00:00:00Z' }] })
      return json(200, { id: 'doc' })
    })
    const client = new GoogleDriveClient({ fetcher })

    await client.ensureParentFolder()
    await client.ensureParentFolder()

    const exchanges = fetcher.mock.calls.filter(([input]) => String(input).includes('oauth2'))
    expect(exchanges).toHaveLength(1)
  })

  it('creates the parent folder when this app has never made one', async () => {
    configure()
    const created: string[] = []
    const fetcher = vi.fn(async (input: string | URL | Request, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('oauth2')) return json(200, { access_token: 'at', expires_in: 3600 })
      if (url.includes('/drive/v3/files?')) return json(200, { files: [] })
      created.push(String(init?.body))
      return json(200, { id: 'new-parent' })
    })

    expect(await new GoogleDriveClient({ fetcher }).ensureParentFolder()).toBe('new-parent')
    expect(created[0]).toContain('application/vnd.google-apps.folder')
  })

  it('takes the oldest when two invocations have raced, and leaves the other alone', async () => {
    configure()
    const fetcher = vi.fn(async (input: string | URL | Request) => {
      if (String(input).includes('oauth2')) return json(200, { access_token: 'at', expires_in: 3600 })
      return json(200, { files: [
        { id: 'younger', createdTime: '2026-02-01T00:00:00Z' },
        { id: 'older', createdTime: '2026-01-01T00:00:00Z' },
      ] })
    })
    expect(await new GoogleDriveClient({ fetcher }).ensureParentFolder()).toBe('older')
  })

  it('carries a 404 through as a 404, so a caller can tell it from a 403', async () => {
    configure()
    const fetcher = vi.fn(async (input: string | URL | Request) => {
      if (String(input).includes('oauth2')) return json(200, { access_token: 'at', expires_in: 3600 })
      return json(404, { error: { message: 'File not found: doc-1.' } })
    })
    const error = await new GoogleDriveClient({ fetcher })
      .updateDoc({ docId: 'doc-1', name: 'Science', content: 'x' })
      .catch((e) => e as DriveError)
    expect((error as DriveError).status).toBe(404)
    expect((error as DriveError).stage).toBe('update')
  })

  it('never puts a credential in the error it throws', async () => {
    configure()
    const fetcher = vi.fn(async (input: string | URL | Request) => {
      if (String(input).includes('oauth2')) return json(200, { access_token: 'at', expires_in: 3600 })
      return json(403, { error: { message: 'quota exceeded for test-client-id' } })
    })
    const error = await new GoogleDriveClient({ fetcher })
      .updateDoc({ docId: 'd', name: 'n', content: 'c' })
      .catch((e) => e as DriveError)
    expect((error as DriveError).message).not.toContain('test-client-id')
  })
})

describe('FakeDriveClient', () => {
  it('records what it was asked to write and never touches the network', async () => {
    const drive = new FakeDriveClient()
    const parent = await drive.ensureParentFolder()
    const docId = await drive.createDoc({ name: 'Science', parentId: parent, content: 'one' })
    await drive.updateDoc({ docId, name: 'Science', content: 'two' })

    expect(drive.docs.get(docId)).toEqual({ name: 'Science', content: 'two' })
    expect(drive.creates).toBe(1)
    expect(drive.updates).toBe(1)
  })

  it('can be told to fail at a stage, with a status', async () => {
    const drive = new FakeDriveClient()
    drive.failUpdatesWith = new DriveError('gone', 'update', 404)
    await expect(drive.updateDoc({ docId: 'd', name: 'n', content: 'c' })).rejects.toThrow('gone')
  })
})
```

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm test driveClient`
Expected: FAIL — `Failed to resolve import "@/export/drive"`.

- [ ] **Step 3: Write the seam and the client**

`src/export/drive.ts`. Record Task 1's answer in the header comment.

```ts
/**
 * Google Drive, behind an interface, over `fetch`.
 *
 * **An interface rather than a client the push imports directly**, the same arrangement the note
 * generators use, because no test may make a network call — and because the push's failure
 * behaviour (a 404 recreating a Doc, a 403 never doing so) is the part most worth testing and the
 * part hardest to provoke against a live API.
 *
 * **No `googleapis` dependency.** Three documented HTTP requests, against a library that would be
 * loaded on every cold start of a deployment that may never push. Same argument
 * `notes/validate.ts` makes for hand-validating model output.
 *
 * Scope: `drive.file` and nothing else. It covers creating a folder, creating a Doc in it and
 * updating that Doc, which is the entire set of things this does. `documents` is sensitive and the
 * full `drive` scope is restricted; neither is requested. A `files.list` under this scope can only
 * ever return files this app created, which is what makes resolving the parent folder by name safe.
 *
 * TASK 1 RESULT: <record here, verbatim: whether `files.update` with a media body replaced a
 * native Doc in place, on what date, and therefore which path `updateDoc` below takes.>
 */
export type PushStage = 'config' | 'busy' | 'token' | 'folder' | 'create' | 'update'

/**
 * A Drive failure with the stage it happened at and the HTTP status, when there was one.
 *
 * `stage` is what makes the manual push a debugging tool rather than a button: it says whether the
 * deployment is unconfigured, another push holds the folder, the refresh token was rejected, the
 * parent folder could not be resolved, the Doc could not be created, or the content could not be
 * written. `status` is what distinguishes the one failure that may clear `doc_id` (404) from the
 * ones that must never (403, 5xx).
 */
export class DriveError extends Error {
  constructor(message: string, readonly stage: PushStage, readonly status: number | null = null) {
    super(message)
    this.name = 'DriveError'
  }
}

export interface DriveClient {
  /** The `Murmur Notes` folder's id, creating it if this app has never made one. */
  ensureParentFolder(): Promise<string>
  /** Creates the Doc and returns its id. The id is what a NotebookLM source points at. */
  createDoc(input: { name: string; parentId: string; content: string }): Promise<string>
  /** Replaces the Doc's contents and its name, **keeping its id**. */
  updateDoc(input: { docId: string; name: string; content: string }): Promise<void>
}

export const PARENT_FOLDER_NAME = 'Murmur Notes'
const DOC_MIME = 'application/vnd.google-apps.document'
const FOLDER_MIME = 'application/vnd.google-apps.folder'
const CONTENT_MIME = 'text/markdown'

const TOKEN_URL = 'https://oauth2.googleapis.com/token'
const FILES_URL = 'https://www.googleapis.com/drive/v3/files'
const UPLOAD_URL = 'https://www.googleapis.com/upload/drive/v3/files'

/** Opening a Doc is the only thing a client can do with it, so the API returns a URL, not an id. */
export function docUrl(docId: string): string {
  return `https://docs.google.com/document/d/${docId}/edit`
}

const CREDENTIALS = ['GOOGLE_CLIENT_ID', 'GOOGLE_CLIENT_SECRET', 'GOOGLE_REFRESH_TOKEN'] as const

/**
 * What is stopping this deployment pushing, or null when nothing is.
 *
 * Copied from `missingGeneratorConfig` in `notes/factory.ts`, including the part that matters most:
 * it names the variable and **never quotes a value**. A function whose whole purpose is to talk
 * about secrets should never be in the habit.
 */
export function missingDriveConfig(): string | null {
  for (const name of CREDENTIALS) {
    if (!process.env[name]) return `${name} is not set`
  }
  return null
}

/**
 * Strip anything credential-shaped before it reaches `folder_exports.last_error`, a log, or an
 * API response.
 *
 * Scrubs the **configured values** rather than sweeping for token-shaped strings generally, and
 * that choice is deliberate: a Drive file id is a 33-to-44-character run of exactly the same
 * alphabet, and a generic sweep would eat the id out of "the Doc was recreated" — the one message
 * that has to survive intact, because only he can repair the dead NotebookLM source. `Bearer` and
 * `*_token=` fragments are stripped as well, since those are shaped by position rather than by
 * value and cannot be confused with a file id.
 */
export function redactSecrets(text: string): string {
  let out = text
  for (const name of CREDENTIALS) {
    const value = process.env[name]
    if (value && value.length > 4) out = out.split(value).join('[redacted]')
  }
  out = out.replace(/Bearer\s+\S+/gi, 'Bearer [redacted]')
  out = out.replace(/((?:access|refresh|id)_token|client_secret)=[^&\s]+/gi, '$1=[redacted]')
  // A Drive 5xx can answer with an HTML page. A column is not a place for one.
  return out.length > 1000 ? `${out.slice(0, 997)}...` : out
}

type Fetcher = (input: string | URL | Request, init?: RequestInit) => Promise<Response>

export class GoogleDriveClient implements DriveClient {
  private readonly fetcher: Fetcher
  /**
   * Cached in instance memory for fifty minutes of a sixty-minute token, so a cold start pays one
   * exchange and a rotated secret takes effect on the next cold start rather than being remembered
   * somewhere it can disagree with the environment variables.
   */
  private token: { value: string; expiresAt: number } | null = null
  private parentId: string | null = null

  constructor(options: { fetcher?: Fetcher } = {}) {
    this.fetcher = options.fetcher ?? fetch
  }

  async ensureParentFolder(): Promise<string> {
    // Resolved per instance and cached only for its lifetime. The parent's id is deliberately not
    // stored in Postgres: a stale `doc_id` breaks a NotebookLM source, whereas a wrong parent only
    // makes the Docs untidy — so the one that can go stale is the one that is re-derived. He
    // renames the folder, a fresh one is created, and the existing Docs keep their ids and keep
    // working from wherever they now sit.
    if (this.parentId) return this.parentId

    const q = `name = '${PARENT_FOLDER_NAME}' and mimeType = '${FOLDER_MIME}' and trashed = false`
    const listed = await this.call<{ files?: { id: string; createdTime: string }[] }>(
      'folder',
      `${FILES_URL}?q=${encodeURIComponent(q)}&fields=${encodeURIComponent('files(id,createdTime)')}&pageSize=10`,
      { method: 'GET' },
    )

    const files = listed.files ?? []
    if (files.length > 0) {
      // More than one means two invocations raced. Take the oldest and leave the other alone —
      // deleting it would be this app destroying a Drive folder it cannot be sure about.
      const oldest = [...files].sort((a, b) => a.createdTime.localeCompare(b.createdTime))[0]
      this.parentId = oldest.id
      return oldest.id
    }

    const created = await this.call<{ id: string }>('folder', `${FILES_URL}?fields=id`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ name: PARENT_FOLDER_NAME, mimeType: FOLDER_MIME }),
    })
    this.parentId = created.id
    return created.id
  }

  async createDoc(input: { name: string; parentId: string; content: string }): Promise<string> {
    // `mimeType` on the metadata part is what asks Drive to convert the Markdown body into a
    // native Doc rather than storing it as a file. UNVERIFIED — this is one of the shapes Task 1's
    // script observes.
    const part = multipart(
      { name: input.name, parents: [input.parentId], mimeType: DOC_MIME },
      input.content,
    )
    const created = await this.call<{ id: string }>(
      'create',
      `${UPLOAD_URL}?uploadType=multipart&fields=id`,
      { method: 'POST', headers: { 'content-type': part.contentType }, body: part.body },
    )
    return created.id
  }

  async updateDoc(input: { docId: string; name: string; content: string }): Promise<void> {
    // One call, not three. The Docs `batchUpdate` alternative needs a `documents.get` for the end
    // index, then a delete and an insert: three round trips and index arithmetic to express
    // "replace everything", and a crash between the delete and the insert leaves an **empty** Doc,
    // which NotebookLM would faithfully sync as an empty source.
    //
    // The name goes in the same call, so a rename in Murmur renames the Doc without the id moving.
    //
    // UNVERIFIED: whether a media body on `files.update` replaces a native Doc in place is exactly
    // what Task 1 checks. Record the answer in this file's header before trusting this.
    const part = multipart({ name: input.name }, input.content)
    await this.call<{ id: string }>(
      'update',
      `${UPLOAD_URL}/${encodeURIComponent(input.docId)}?uploadType=multipart&fields=id`,
      { method: 'PATCH', headers: { 'content-type': part.contentType }, body: part.body },
    )
  }

  private async accessToken(): Promise<string> {
    if (this.token && this.token.expiresAt > Date.now()) return this.token.value

    const missing = missingDriveConfig()
    if (missing) throw new DriveError(missing, 'config')

    const response = await this.fetcher(TOKEN_URL, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        client_id: process.env.GOOGLE_CLIENT_ID as string,
        client_secret: process.env.GOOGLE_CLIENT_SECRET as string,
        refresh_token: process.env.GOOGLE_REFRESH_TOKEN as string,
        grant_type: 'refresh_token',
      }),
    })

    // The body is never surfaced: a token response carries credential material whether it
    // succeeded or failed. Only Google's own short error code leaves this function.
    const body = await response.json().catch(() => ({})) as {
      access_token?: string; expires_in?: number; error?: string
    }

    if (body.error === 'invalid_grant') {
      // Its own message rather than a generic auth failure, because the likeliest cause is an
      // ordering mistake during setup that takes a week to show itself.
      throw new DriveError(
        'the refresh token was rejected (invalid_grant) — check the OAuth app is still in '
        + 'Production, and that the token was issued after it was published',
        'token',
      )
    }
    if (!response.ok || !body.access_token) {
      throw new DriveError(
        `the token exchange failed (${response.status}${body.error ? `, ${body.error}` : ''})`,
        'token',
        response.status,
      )
    }

    // Ten minutes short of the stated lifetime, so a push that starts just under the wire does
    // not have a token expire mid-call.
    const lifetime = Math.max(0, (body.expires_in ?? 3600) - 600) * 1000
    this.token = { value: body.access_token, expiresAt: Date.now() + lifetime }
    return body.access_token
  }

  private async call<T>(stage: PushStage, url: string, init: RequestInit): Promise<T> {
    const token = await this.accessToken()
    let response: Response
    try {
      response = await this.fetcher(url, {
        ...init,
        headers: { ...(init.headers ?? {}), authorization: `Bearer ${token}` },
      })
    } catch (error) {
      // A network timeout is the ordinary case, and the backoff exists for it.
      throw new DriveError(redactSecrets(`the request failed: ${String(error)}`), stage)
    }

    if (!response.ok) {
      const body = await response.text().catch(() => '')
      const detail = extractMessage(body) ?? `${response.status}`
      throw new DriveError(
        redactSecrets(`Drive answered ${response.status}: ${detail}`), stage, response.status,
      )
    }
    return await response.json() as T
  }
}

/** Google's error bodies are `{ error: { message } }`; anything else comes through as text. */
function extractMessage(body: string): string | null {
  try {
    const parsed = JSON.parse(body) as { error?: { message?: string } | string }
    if (typeof parsed.error === 'string') return parsed.error
    return parsed.error?.message ?? null
  } catch {
    return body.trim() ? body.trim() : null
  }
}

/** A `multipart/related` body: one JSON metadata part, one `text/markdown` media part. */
function multipart(metadata: unknown, content: string): { body: string; contentType: string } {
  const boundary = `murmur-${Math.random().toString(36).slice(2)}-${Date.now().toString(36)}`
  const body = [
    `--${boundary}`,
    'Content-Type: application/json; charset=UTF-8',
    '',
    JSON.stringify(metadata),
    `--${boundary}`,
    `Content-Type: ${CONTENT_MIME}; charset=UTF-8`,
    '',
    content,
    `--${boundary}--`,
    '',
  ].join('\r\n')
  return { body, contentType: `multipart/related; boundary=${boundary}` }
}

/**
 * The one place a deployment becomes a Drive client. Mirrors `createNoteGenerator`: it throws on
 * a missing credential rather than returning something half-built, and callers ask
 * `missingDriveConfig()` first so nothing is ever claimed on an unconfigured deployment.
 */
export function createDriveClient(): DriveClient {
  const missing = missingDriveConfig()
  if (missing) throw new DriveError(missing, 'config')
  return new GoogleDriveClient()
}
```

`src/export/fake.ts`:

```ts
import { DriveError, type DriveClient } from '@/export/drive'

/**
 * Drive, in memory. **Every test's Drive** — the suite makes no network call, which is the same
 * arrangement `FakeNoteGenerator` gives the note pipeline.
 *
 * It keeps the Doc's contents rather than merely counting calls, because the assertions that
 * matter are about content: that two pushes write identical bytes, that a regenerated lecture
 * appears once, that a rename reaches the Doc with its id unchanged.
 */
export class FakeDriveClient implements DriveClient {
  readonly docs = new Map<string, { name: string; content: string }>()
  creates = 0
  updates = 0
  parentCalls = 0
  failUpdatesWith: DriveError | null = null
  failCreatesWith: DriveError | null = null
  failParentWith: DriveError | null = null
  private next = 0

  async ensureParentFolder(): Promise<string> {
    this.parentCalls += 1
    if (this.failParentWith) throw this.failParentWith
    return 'fake-parent'
  }

  async createDoc(input: { name: string; parentId: string; content: string }): Promise<string> {
    this.creates += 1
    if (this.failCreatesWith) throw this.failCreatesWith
    const id = `fake-doc-${++this.next}`
    this.docs.set(id, { name: input.name, content: input.content })
    return id
  }

  async updateDoc(input: { docId: string; name: string; content: string }): Promise<void> {
    this.updates += 1
    if (this.failUpdatesWith) throw this.failUpdatesWith
    // A Doc the fake has never heard of answers 404, so the recreate path can be provoked
    // honestly rather than by flipping a flag.
    if (!this.docs.has(input.docId)) {
      throw new DriveError(`Drive answered 404: File not found: ${input.docId}`, 'update', 404)
    }
    this.docs.set(input.docId, { name: input.name, content: input.content })
  }
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `pnpm test driveClient && pnpm typecheck`
Expected: PASS. Several of these assertions are about shapes nobody has run against Google — when one fails because the real API disagrees, change the code and the comment, not the assertion's intent.

- [ ] **Step 5: Commit**

```bash
git add backend/src/export/drive.ts backend/src/export/fake.ts backend/tests/driveClient.test.ts
git commit -m "feat(export): Drive behind a seam, with the token trap named"
```

---

### Task 6: `pushFolder`

**Files:**
- Create: `backend/src/export/push.ts`
- Test: `backend/tests/pushFolder.test.ts`

**Interfaces:**
- Produces: `pushFolder(db, drive, folderId, options?)`, `PushResult`, `pushOwedFolders(db, drive, options?)`, `MAX_PUSHES_PER_INVOCATION`, `PUSH_BUDGET_MS`.
- Consumes: `loadFolderSnapshot` (Task 4), `renderFolderDoc` / `countWords` / `wordWarning` (Task 3), `DriveClient` / `DriveError` / `PushStage` / `docUrl` / `redactSecrets` (Task 5), `backoffMs` and `STRANDED_AFTER_MS` from `@/notes/job`, `folderExports` (Task 2).

- [ ] **Step 1: Write the failing test**

```ts
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq, sql } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { folders, captures, notes, folderExports } from '@/db/schema'
import { FakeDriveClient } from '@/export/fake'
import { DriveError } from '@/export/drive'
import { pushFolder, pushOwedFolders } from '@/export/push'
import { backoffMs } from '@/notes/job'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>
let drive: FakeDriveClient

beforeEach(async () => {
  ({ db, close } = await createTestDb())
  drive = new FakeDriveClient()
})
afterEach(async () => { await close() })

async function seedFolder(name = 'Science'): Promise<string> {
  const [folder] = await db.insert(folders).values({ name, subject: 'science' })
    .returning({ id: folders.id })
  const [capture] = await db.insert(captures).values({
    clientId: crypto.randomUUID(), type: 'lecture', title: 'Rates of reaction',
    startedAt: new Date('2026-09-18T09:05:00Z'), durationSeconds: 3120, source: 'ios',
    status: 'ready', folderId: folder.id,
  }).returning({ id: captures.id })
  await db.insert(notes).values({
    captureId: capture.id, sections: { summary: 'Collision theory.' },
    model: 'test-model', promptVersion: 'notes-v4',
    generatedAt: new Date('2026-09-18T10:00:00Z'),
  })
  await db.insert(folderExports).values({ folderId: folder.id, owedAt: new Date() })
  return folder.id
}

const row = async (folderId: string) => (await db.select().from(folderExports)
  .where(eq(folderExports.folderId, folderId)))[0]

describe('pushFolder', () => {
  it('creates the Doc on the first push and records its id', async () => {
    const folderId = await seedFolder()
    const result = await pushFolder(db, drive, folderId)

    expect(result.ok).toBe(true)
    expect(drive.creates).toBe(1)
    const after = await row(folderId)
    expect(after.docId).toBe('fake-doc-1')
    expect(after.pushedAt).toBeInstanceOf(Date)
    expect(after.attempts).toBe(0)
    expect(after.lastError).toBeNull()
    expect(after.claimedAt).toBeNull()
    expect(after.words).toBeGreaterThan(0)
  })

  it('updates the same Doc afterwards and never creates a second', async () => {
    const folderId = await seedFolder()
    await pushFolder(db, drive, folderId)
    await pushFolder(db, drive, folderId)

    // The Doc's id is what a NotebookLM source points at, so this is the assertion the whole
    // design exists to protect.
    expect(drive.creates).toBe(1)
    expect(drive.updates).toBe(1)
    expect((await row(folderId)).docId).toBe('fake-doc-1')
  })

  it('writes byte-identical content twice over', async () => {
    const folderId = await seedFolder()
    await pushFolder(db, drive, folderId)
    const first = drive.docs.get('fake-doc-1')!.content
    await pushFolder(db, drive, folderId)
    expect(drive.docs.get('fake-doc-1')!.content).toBe(first)
  })

  it('carries a folder rename into the Doc without changing its id', async () => {
    const folderId = await seedFolder()
    await pushFolder(db, drive, folderId)
    await db.update(folders).set({ name: 'Chemistry' }).where(eq(folders.id, folderId))
    await pushFolder(db, drive, folderId)

    expect(drive.docs.get('fake-doc-1')!.name).toBe('Chemistry')
    expect(drive.docs.get('fake-doc-1')!.content).toContain('Chemistry — Murmur lecture notes')
    expect(drive.creates).toBe(1)
  })

  it('counts a failure, backs off by the same curve note jobs use, and records a reason', async () => {
    const folderId = await seedFolder()
    drive.failCreatesWith = new DriveError('Drive answered 503: try later', 'create', 503)
    const before = Date.now()

    const result = await pushFolder(db, drive, folderId)
    expect(result).toEqual({ ok: false, stage: 'create', detail: expect.stringContaining('503') })

    const after = await row(folderId)
    expect(after.attempts).toBe(1)
    expect(after.lastError).toContain('503')
    expect(after.nextAttemptAt.getTime()).toBeGreaterThanOrEqual(before + backoffMs(1))
    expect(after.claimedAt).toBeNull()   // cleared whether it succeeded or failed
    expect(after.pushedAt).toBeNull()    // success only
  })

  it('resets the attempt count on a later success', async () => {
    const folderId = await seedFolder()
    drive.failCreatesWith = new DriveError('Drive answered 503: try later', 'create', 503)
    await pushFolder(db, drive, folderId)
    drive.failCreatesWith = null
    await db.update(folderExports).set({ nextAttemptAt: new Date(0) })
      .where(eq(folderExports.folderId, folderId))

    await pushFolder(db, drive, folderId)
    const after = await row(folderId)
    expect(after.attempts).toBe(0)
    expect(after.lastError).toBeNull()
  })

  it('clears doc_id on a 404 and says so loudly, then recreates', async () => {
    const folderId = await seedFolder()
    await db.update(folderExports).set({ docId: 'a-doc-he-deleted' })
      .where(eq(folderExports.folderId, folderId))

    const first = await pushFolder(db, drive, folderId)
    expect(first.ok).toBe(false)
    const afterFirst = await row(folderId)
    expect(afterFirst.docId).toBeNull()
    // Only he can repair this: the NotebookLM source is now dead and a fresh Doc has to be added
    // by hand. So the message has to say it rather than read as a transient Drive error.
    expect(afterFirst.lastError).toMatch(/NotebookLM|add/i)

    await db.update(folderExports).set({ nextAttemptAt: new Date(0) })
      .where(eq(folderExports.folderId, folderId))
    const second = await pushFolder(db, drive, folderId)
    expect(second.ok).toBe(true)
    expect((await row(folderId)).docId).toBe('fake-doc-1')
  })

  it('never clears doc_id on a 403 or a 5xx', async () => {
    for (const status of [403, 500]) {
      const folderId = await seedFolder(`F${status}`)
      await db.update(folderExports).set({ docId: 'keep-me' })
        .where(eq(folderExports.folderId, folderId))
      drive.failUpdatesWith = new DriveError(`Drive answered ${status}`, 'update', status)

      await pushFolder(db, drive, folderId)
      // A bad hour would otherwise litter Drive with abandoned Docs, each one a dead source.
      expect((await row(folderId)).docId).toBe('keep-me')
    }
  })

  it('holds a lease, so a second push finds the folder busy', async () => {
    const folderId = await seedFolder()
    await db.update(folderExports).set({ claimedAt: new Date() })
      .where(eq(folderExports.folderId, folderId))

    const result = await pushFolder(db, drive, folderId)
    expect(result).toEqual({ ok: false, stage: 'busy', detail: expect.any(String) })
    expect(drive.creates + drive.updates).toBe(0)
    expect((await row(folderId)).attempts).toBe(0)  // being busy is not a failure
  })

  it('reclaims a lease older than the stranded window', async () => {
    const folderId = await seedFolder()
    await db.update(folderExports).set({ claimedAt: new Date(Date.now() - 6 * 60_000) })
      .where(eq(folderExports.folderId, folderId))
    expect((await pushFolder(db, drive, folderId)).ok).toBe(true)
  })

  it('leaves the folder behind when a note lands between the snapshot and the write', async () => {
    const folderId = await seedFolder()
    await pushFolder(db, drive, folderId)
    // `pushed_at` is the moment the content was READ, so a mark made afterwards still wins.
    await db.update(folderExports).set({ owedAt: sql`clock_timestamp()` })
      .where(eq(folderExports.folderId, folderId))

    const after = await row(folderId)
    expect(after.owedAt!.getTime()).toBeGreaterThan(after.pushedAt!.getTime())
  })

  it('never records credential material', async () => {
    process.env.GOOGLE_REFRESH_TOKEN = 'test-refresh-token'
    try {
      const folderId = await seedFolder()
      drive.failCreatesWith = new DriveError('Drive answered 400: bad test-refresh-token', 'create', 400)
      await pushFolder(db, drive, folderId)
      expect((await row(folderId)).lastError).not.toContain('test-refresh-token')
    } finally {
      delete process.env.GOOGLE_REFRESH_TOKEN
    }
  })

  it('creates the export row for a folder that has never had one', async () => {
    const [folder] = await db.insert(folders).values({ name: 'New' }).returning({ id: folders.id })
    expect((await pushFolder(db, drive, folder.id)).ok).toBe(true)
    expect(await row(folder.id)).toBeDefined()
  })

  it('is not found for an unknown or malformed folder', async () => {
    expect(await pushFolder(db, drive, 'not-a-uuid')).toEqual({
      ok: false, stage: 'folder', detail: expect.any(String),
    })
  })

  it('succeeds past the word threshold, carrying a warning', async () => {
    const folderId = await seedFolder()
    const [capture] = await db.select({ id: captures.id }).from(captures)
      .where(eq(captures.folderId, folderId)).limit(1)
    await db.delete(notes).where(eq(notes.captureId, capture.id))
    await db.insert(notes).values({
      captureId: capture.id,
      sections: { keyPoints: Array.from({ length: 1700 }, () => 'word '.repeat(250).trim()) },
      model: 'm', promptVersion: 'notes-v4',
    })

    const result = await pushFolder(db, drive, folderId)
    expect(result.ok).toBe(true)
    expect((result as { warning: string | null }).warning).toContain('approaching')
  })
})

describe('pushOwedFolders', () => {
  it('pushes a folder that is behind and due', async () => {
    const folderId = await seedFolder()
    expect(await pushOwedFolders(db, drive)).toEqual({ attempted: 1, succeeded: 1, failed: 0 })
    expect((await row(folderId)).docId).toBe('fake-doc-1')
  })

  it('skips a folder that is not behind', async () => {
    const folderId = await seedFolder()
    await pushFolder(db, drive, folderId)
    expect(await pushOwedFolders(db, drive)).toEqual({ attempted: 0, succeeded: 0, failed: 0 })
  })

  it('skips a folder whose backoff gate is in the future', async () => {
    const folderId = await seedFolder()
    await db.update(folderExports).set({ nextAttemptAt: new Date(Date.now() + 600_000) })
      .where(eq(folderExports.folderId, folderId))

    expect(await pushOwedFolders(db, drive)).toEqual({ attempted: 0, succeeded: 0, failed: 0 })
    // …whereas a person pressing a button is not a retry loop.
    expect((await pushFolder(db, drive, folderId, { ignoreBackoff: true })).ok).toBe(true)
  })

  it('counts a failure without throwing', async () => {
    await seedFolder()
    drive.failCreatesWith = new DriveError('Drive answered 500', 'create', 500)
    expect(await pushOwedFolders(db, drive)).toEqual({ attempted: 1, succeeded: 0, failed: 1 })
  })

  it('does nothing at all when there is no budget left for a push', async () => {
    await seedFolder()
    expect(await pushOwedFolders(db, drive, { budgetMs: 0 }))
      .toEqual({ attempted: 0, succeeded: 0, failed: 0 })
    expect(drive.creates).toBe(0)
  })
})
```

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm test pushFolder`
Expected: FAIL — `Failed to resolve import "@/export/push"`.

- [ ] **Step 3: Write it**

Key decisions to get right, all of them tested above:

- The claim is **one conditional `UPDATE`** matching `claimed_at is null or claimed_at < now() - interval`, with the backoff predicate folded in unless `ignoreBackoff`. Zero rows matched means someone else holds it (`stage: 'busy'`) — which is **not** a failure and must not touch `attempts`.
- **The folder is resolved before the row is upserted.** `loadFolderSnapshot` returning null is `stage: 'folder'`, and it has to be asked *first*: upserting `folder_exports` for a folder that does not exist violates the foreign key and throws instead of answering. Once the folder is known to exist, the row is upserted, so a folder that has never been exported can be pushed.
- `pushed_at` comes from the snapshot's `readAt`. Never from `new Date()`, and never from the moment Drive answered.
- `owed_at` is **never cleared** on success.
- The lease is cleared on both paths. Use `try/finally` around the Drive work so an unexpected throw still releases it.
- A `DriveError` with `status === 404` at stage `update` clears `doc_id` and writes a `last_error` that says the Doc was recreated and must be re-added to NotebookLM. Every other status leaves `doc_id` alone.
- `pushOwedFolders` selects `folder_id` where behind and due, ordered by `owed_at asc`, limit `MAX_PUSHES_PER_INVOCATION`, and stops as soon as the remaining budget is under `PUSH_BUDGET_MS`. It never throws.
- Every string written to `last_error` or returned as `detail` goes through `redactSecrets`.

```ts
export const MAX_PUSHES_PER_INVOCATION = 8
export const PUSH_BUDGET_MS = 15_000

export type PushResult =
  | {
      ok: true; docUrl: string; pushedAt: Date
      lectures: number; words: number; warning: string | null; recreated: boolean
    }
  | { ok: false; stage: PushStage; detail: string }
```

`recreated` is on the success shape so the manual route can tell him a fresh Doc exists and the old NotebookLM source is dead — the one outcome that needs action from him.

- [ ] **Step 4: Run to verify it passes**

Run: `pnpm test pushFolder && pnpm typecheck`
Expected: PASS.

- [ ] **Step 5: Run the whole suite**

Run: `pnpm test`
Expected: green, above baseline.

- [ ] **Step 6: Commit**

```bash
git add backend/src/export/push.ts backend/tests/pushFolder.test.ts
git commit -m "feat(export): one operation that rewrites a folder's Doc"
```

---

### Task 7: Marking a folder behind, on every path that changes a byte of it

**Files:**
- Create: `backend/src/export/mark.ts`
- Modify: `backend/src/notes/job.ts`
- Modify: `backend/src/api/captures.ts`
- Modify: `backend/src/api/folders.ts`
- Test: `backend/tests/pushMarks.test.ts`

**Interfaces:**
- Produces: `markFolderOwed(db: DbClient, folderId: string)`, `markFolderOwedForCapture(db: DbClient, captureId: string)`.
- Consumes: `folderExports`, `captures`.

Both take `DbClient`, not `Database`, so they can be called inside a transaction — the same reason `enqueueNoteJob` and `folderExists` take it.

- [ ] **Step 1: Write the failing test**

```ts
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { folders, captures, noteJobs, transcripts, folderExports } from '@/db/schema'
import { FakeNoteGenerator } from '@/notes/fake'
import { drainNoteJobs, enqueueNoteJob } from '@/notes/job'
import { updateCapture, deleteCapture } from '@/api/captures'
import { updateFolder } from '@/api/folders'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

const owedAt = async (folderId: string) => (await db.select().from(folderExports)
  .where(eq(folderExports.folderId, folderId)))[0]?.owedAt ?? null

async function aFolder(name: string): Promise<string> {
  const [row] = await db.insert(folders).values({ name }).returning({ id: folders.id })
  return row.id
}

async function aCapture(folderId: string | null): Promise<string> {
  const [row] = await db.insert(captures).values({
    clientId: crypto.randomUUID(), type: 'lecture', title: 'Lecture',
    startedAt: new Date('2026-09-18T09:00:00Z'), durationSeconds: 600, source: 'ios',
    status: 'ready', folderId,
  }).returning({ id: captures.id })
  return row.id
}

describe('marking a folder behind', () => {
  it('marks when a note lands for a filed capture, inside the job transaction', async () => {
    const folderId = await aFolder('Science')
    const captureId = await aCapture(folderId)
    await db.insert(transcripts).values({
      captureId, fullText: 'a short lecture about rates', engine: 'test',
    })
    await enqueueNoteJob(db, captureId, { reason: 'transcript-changed' })

    // Drain to completion — the note insert and the capture's flip to `ready` are one transaction,
    // and the mark joins it, so there is no window in which a note exists and nothing records
    // that the Doc is behind.
    for (let i = 0; i < 5; i += 1) await drainNoteJobs(db, () => new FakeNoteGenerator())

    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('done')
    expect(await owedAt(folderId)).toBeInstanceOf(Date)
  })

  it('marks nothing when the capture that got notes is unfiled', async () => {
    const captureId = await aCapture(null)
    await db.insert(transcripts).values({ captureId, fullText: 'unfiled', engine: 'test' })
    await enqueueNoteJob(db, captureId, { reason: 'transcript-changed' })
    for (let i = 0; i < 5; i += 1) await drainNoteJobs(db, () => new FakeNoteGenerator())

    // There is no "Unfiled" Doc. Unfiled is a holding pen, not a subject.
    expect(await db.select().from(folderExports)).toHaveLength(0)
  })

  it('marks both folders when a capture is refiled: one gained a lecture, the other lost one', async () => {
    const from = await aFolder('Science')
    const to = await aFolder('Chemistry')
    const captureId = await aCapture(from)

    await updateCapture(db, captureId, { folderId: to })

    expect(await owedAt(from)).toBeInstanceOf(Date)
    expect(await owedAt(to)).toBeInstanceOf(Date)
  })

  it('marks the old folder when a capture is unfiled', async () => {
    const from = await aFolder('Science')
    const captureId = await aCapture(from)
    await updateCapture(db, captureId, { folderId: null })
    expect(await owedAt(from)).toBeInstanceOf(Date)
  })

  it('marks on a title change, because the title is the heading line in the Doc', async () => {
    const folderId = await aFolder('Science')
    const captureId = await aCapture(folderId)
    await updateCapture(db, captureId, { title: 'Rates of reaction' })
    expect(await owedAt(folderId)).toBeInstanceOf(Date)
  })

  it('marks on a delete', async () => {
    const folderId = await aFolder('Science')
    const captureId = await aCapture(folderId)
    await deleteCapture(db, captureId)
    expect(await owedAt(folderId)).toBeInstanceOf(Date)
  })

  it('marks on a rename and on a subject change, because both appear in the Doc', async () => {
    const renamed = await aFolder('Science')
    await updateFolder(db, renamed, { name: 'Chemistry' })
    expect(await owedAt(renamed)).toBeInstanceOf(Date)

    const resubjected = await aFolder('English')
    await updateFolder(db, resubjected, { subject: 'english' })
    expect(await owedAt(resubjected)).toBeInstanceOf(Date)
  })

  it('does not mark on a tint change, which the Doc never shows', async () => {
    const folderId = await aFolder('Science')
    await updateFolder(db, folderId, { tint: 'sage' })
    expect(await owedAt(folderId)).toBeNull()
  })

  it('upserts, so a folder with no export row is marked rather than silently missed', async () => {
    const folderId = await aFolder('Science')
    expect(await db.select().from(folderExports)).toHaveLength(0)
    await updateFolder(db, folderId, { name: 'Renamed' })
    // A mark that silently updated nothing would be the one bug in this design that produces a
    // permanently stale Doc with no error anywhere.
    expect(await owedAt(folderId)).toBeInstanceOf(Date)
  })

  it('moves the mark forward on a second change', async () => {
    const folderId = await aFolder('Science')
    await updateFolder(db, folderId, { name: 'One' })
    const first = await owedAt(folderId)
    await new Promise((resolve) => setTimeout(resolve, 5))
    await updateFolder(db, folderId, { name: 'Two' })
    expect((await owedAt(folderId))!.getTime()).toBeGreaterThanOrEqual(first!.getTime())
  })
})
```

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm test pushMarks`
Expected: FAIL — `Failed to resolve import "@/export/mark"`.

- [ ] **Step 3: Write the marks**

`src/export/mark.ts`:

```ts
import { sql } from 'drizzle-orm'
import { folderExports } from '@/db/schema'
import type { DbClient } from '@/db/client'

/**
 * Say that a folder's Doc is behind.
 *
 * **An upsert, always.** The `folder_exports` row does not exist until a folder has been touched
 * once, and a mark that silently updated nothing would be the one bug in this design that produces
 * a permanently stale Doc with no error anywhere.
 *
 * `clock_timestamp()` rather than `now()`, and the difference matters here: `now()` is the
 * *transaction's* start time, while this statement runs at the end of the transaction that writes
 * the content. Taking the later of the two is the conservative direction — the push's `pushed_at`
 * is deliberately taken early, so `owed_at > pushed_at` is what stays true when a write and a push
 * overlap, and a redundant push that writes identical bytes costs nothing while a missed one
 * leaves a Doc quietly wrong.
 *
 * Takes `DbClient` so it can be called inside a transaction, which is the whole point for
 * `advanceJob` — the same reason `enqueueNoteJob` and `folderExists` take it.
 */
export async function markFolderOwed(db: DbClient, folderId: string): Promise<void> {
  await db.insert(folderExports)
    .values({ folderId, owedAt: sql`clock_timestamp()` })
    .onConflictDoUpdate({
      target: folderExports.folderId,
      set: { owedAt: sql`clock_timestamp()`, updatedAt: sql`clock_timestamp()` },
    })
}

/**
 * Mark whichever folder a capture is filed in, or nothing when it is unfiled.
 *
 * One statement with no network in it, derived from the capture rather than from a `folderId` the
 * caller has to remember to look up — which is what lets `advanceJob` call it without
 * `loadContext` growing a field. An unfiled capture selects no rows and writes nothing: there is
 * no "Unfiled" Doc.
 */
export async function markFolderOwedForCapture(db: DbClient, captureId: string): Promise<void> {
  await db.execute(sql`
    insert into folder_exports (folder_id, owed_at)
    select c.folder_id, clock_timestamp()
    from captures c
    where c.id = ${captureId} and c.folder_id is not null
    on conflict (folder_id) do update
      set owed_at = clock_timestamp(), updated_at = clock_timestamp()
  `)
}
```

`UNVERIFIED` in this repository, not at Google: whether Drizzle accepts `sql\`clock_timestamp()\`` as a value in `.values()` / `.onConflictDoUpdate({ set })` for a `timestamp` column. It does for `version: sql\`${noteJobs.version} + 1\`` in `enqueueNoteJob`, which is the precedent — if the typing fights you, fall back to `db.execute(sql\`...\`)` with the same statement rather than to `new Date()`.

- [ ] **Step 4: Mark inside `advanceJob`'s existing transaction**

In `src/notes/job.ts`, inside step 3's `db.transaction`, **after** the `captures` update and **before** the `fencedUpdate` that checks the fence:

```ts
      // The Doc is now behind, and this is the only Drive-shaped thing that happens inside this
      // transaction: one local UPDATE, no network of any kind. Being in here means there is no
      // window in which a note exists and nothing records that the Doc is stale — and being only
      // an UPDATE means it cannot make the note job wait on Google or fail because of Google.
      //
      // Placed before the fence for the same reason the note insert is: the fence is checked last
      // and inside this transaction, so a lost race rolls this back with everything else rather
      // than leaving a folder marked behind on a note that was never written.
      await markFolderOwedForCapture(tx, job.captureId)
```

Import `markFolderOwedForCapture` from `@/export/mark`. Check the import does not create a cycle: `export/mark.ts` imports only `@/db/schema` and `@/db/client`, so it does not.

- [ ] **Step 5: Mark on the capture mutations**

In `src/api/captures.ts`:

- `updateCapture` — inside the existing transaction. The old folder is **not** available from `.returning()`, which gives post-update values, so read it first:

```ts
    // Read before the write: `.returning()` gives the new folder, and a refile has to mark both —
    // one folder gained a lecture and the other lost one. Inside the transaction, so a rolled-back
    // update cannot leave a folder marked behind for a change that never landed.
    const [before] = await tx.select({ folderId: captures.folderId }).from(captures)
      .where(eq(captures.id, id)).limit(1)
```

  Then after the update succeeds, and still inside the transaction, mark the set `{ before?.folderId, row.folderId }` minus nulls, deduplicated. A title-only change marks the one folder it is in; a refile marks both; an unfile marks the old one.

- `deleteCapture` — the row is gone afterwards, so take the folder from the delete itself:

```ts
  const [deleted] = await db.delete(captures)
    .where(eq(captures.id, id))
    // The deleted row's own values, which is the only place the folder still exists by the time
    // this returns.
    .returning({ id: captures.id, folderId: captures.folderId })
  if (!deleted) return false
  if (deleted.folderId) await markFolderOwed(db, deleted.folderId)
  return true
```

- [ ] **Step 6: Mark on the folder mutations**

In `src/api/folders.ts`, in `updateFolder`, after the update returns a row:

```ts
  // A rename or a subject change alters the Doc's own header, so the Doc is behind. A tint change
  // does not: no colour appears in the Doc. The rule the spec states is "anything that changes a
  // byte of the projection marks the folder", and erring towards marking is cheap — the projection
  // is idempotent, so a redundant push writes identical bytes, while a missed mark leaves a Doc
  // quietly wrong.
  if ('name' in patch || 'subject' in patch) await markFolderOwed(db, id)
```

A folder being **deleted** marks nothing: the row cascades away and the Doc is deliberately left frozen. Add that as a comment in `deleteFolder` so the absence reads as a decision.

- [ ] **Step 7: Run to verify it passes**

```bash
pnpm test pushMarks && pnpm test && pnpm typecheck
```
Expected: all green and above baseline. Watch `captureMutations.test.ts` and `folders.test.ts` especially — they assert the exact shapes these two functions return.

- [ ] **Step 8: Commit**

```bash
git add backend/src/export/mark.ts backend/src/notes/job.ts backend/src/api/captures.ts \
  backend/src/api/folders.ts backend/tests/pushMarks.test.ts
git commit -m "feat(export): every path that changes a Doc says so"
```

---

### Task 8: The automatic trigger, attached after the drain

**Files:**
- Modify: `backend/src/app/api/jobs/run/route.ts`
- Modify: `backend/src/app/api/captures/route.ts`
- Test: `backend/tests/jobRoutes.test.ts` (append)

**Interfaces:**
- Consumes: `pushOwedFolders` (Task 6), `missingDriveConfig` / `createDriveClient` (Task 5).
- Produces: `pushes: { attempted, succeeded, failed }` on `POST /api/jobs/run`'s response.

- [ ] **Step 1: Write the failing test**

Append to `tests/jobRoutes.test.ts`. It already mocks `@/db/client`, `@/notes/factory` and `next/server`; add a mock of `@/export/drive` so `createDriveClient` hands back a `FakeDriveClient` and `missingDriveConfig` is a flippable spy — exactly the shape the existing `missingGeneratorConfig` stub has.

```ts
describe('the push run attached after the drain', () => {
  it('reports what it pushed, and leaves outstanding and retryInMs about notes only', async () => {
    // A folder owing a push must never make the phone keep polling: the poll exists to find out
    // when NOTES are ready, and conflating the two would make a Drive outage look like a lecture
    // still generating.
    const folderId = await seedOwedFolder()
    const response = await runJobs(authed())
    const body = await response.json()

    expect(body.pushes).toEqual({ attempted: 1, succeeded: 1, failed: 0 })
    expect(body.outstanding).toBe(0)
    expect(body.retryInMs).toBeNull()
    expect(drive.docs.size).toBe(1)
  })

  it('leaves the note job done and the capture ready when Drive fails', async () => {
    const { captureId } = await seedOwedFolderWithJob()
    drive.failCreatesWith = new DriveError('Drive answered 500', 'create', 500)

    const response = await runJobs(authed())
    expect(response.status).toBe(200)
    expect((await response.json()).pushes).toEqual({ attempted: 1, succeeded: 0, failed: 1 })

    // Asserted on the rows, not on the response. Getting notes into the database is the product;
    // getting them into a Doc is a convenience on top, and a convenience that can turn a finished
    // lecture into `transcript_only` is not one.
    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(job.status).toBe('done')
    expect(job.attempts).toBe(0)
    expect(job.lastError).toBeNull()
    expect(capture.status).toBe('ready')
  })

  it('answers 200 even when the push run throws outright', async () => {
    await seedOwedFolder()
    // Its own try/catch that logs and never rethrows, because it runs outside anything that owns
    // the note queue's state.
    vi.spyOn(console, 'error').mockImplementation(() => {})
    stub.createDriveClient.mockImplementationOnce(() => { throw new Error('boom') })

    const response = await runJobs(authed())
    expect(response.status).toBe(200)
    expect((await response.json()).pushes).toEqual({ attempted: 0, succeeded: 0, failed: 0 })
  })

  it('claims nothing and writes nothing on an unconfigured deployment', async () => {
    const folderId = await seedOwedFolder()
    stub.missingDriveConfig.mockReturnValue('GOOGLE_REFRESH_TOKEN is not set')
    const warn = vi.spyOn(console, 'error').mockImplementation(() => {})

    const response = await runJobs(authed())
    expect((await response.json()).pushes).toEqual({ attempted: 0, succeeded: 0, failed: 0 })
    // Announced once per invocation, naming the variable, the way `/api/captures` already
    // announces a skipped note drain. Never quoting a value.
    expect(warn.mock.calls.flat().join(' ')).toContain('GOOGLE_REFRESH_TOKEN')
    const [row] = await db.select().from(folderExports)
      .where(eq(folderExports.folderId, folderId))
    expect(row.attempts).toBe(0)
    expect(row.claimedAt).toBeNull()
  })

  it('schedules the push run inside the same after() callback as the post-sync drain', async () => {
    // One callback, not two: the push has to follow the drain, and `after` gives no ordering
    // guarantee between separately-scheduled tasks.
    await syncCaptureRoute(authedSync(aPayload()))
    expect(stub.afterTasks).toHaveLength(1)
    await stub.afterTasks[0]()
    expect(drive.docs.size).toBeGreaterThanOrEqual(0)
  })
})
```

Write `seedOwedFolder` / `seedOwedFolderWithJob` as local helpers next to the file's existing ones, and reuse whatever `authed()` / payload helpers it already has rather than inventing new ones — read the top of that file first.

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm test jobRoutes`
Expected: FAIL — `body.pushes` is `undefined`.

- [ ] **Step 3: Attach it to `/api/jobs/run`**

```ts
  const result = await drainNoteJobs(db, createNoteGenerator, {
    budgetMs: DRAIN_BUDGET_MS - (Date.now() - startedAt),
  })

  /**
   * **After** the drain, never inside it, and in its own try/catch that never rethrows.
   *
   * That placement is the whole of the failure design rather than a convention: running out here
   * means this code cannot reach `note_jobs.attempts`, `last_error`, the version fence or the
   * `transcript_only` terminal state, because it does not run inside anything that owns them. A
   * Drive outage therefore cannot turn a finished lecture into a failed one.
   *
   * `outstanding` and `retryInMs` keep their exact meaning — notes only. A folder owing a push must
   * not make the phone keep polling: the poll exists to find out when notes are ready.
   */
  let pushes = { attempted: 0, succeeded: 0, failed: 0 }
  try {
    const missingDrive = missingDriveConfig()
    if (missingDrive) {
      // Nothing is claimed and nothing is written. Said out loud once per invocation, naming the
      // variable and never quoting a value — the same answer `/api/captures` gives for a skipped
      // note drain.
      console.error(`skipping the folder push run: ${missingDrive}`)
    } else {
      pushes = await pushOwedFolders(db, createDriveClient(), {
        budgetMs: DRAIN_BUDGET_MS - (Date.now() - startedAt),
      })
    }
  } catch (error) {
    console.error('the folder push run failed:', error)
  }

  return Response.json({ ...result, pushes })
```

- [ ] **Step 4: Attach it to the post-sync drain**

In `src/app/api/captures/route.ts`, inside the **existing** `after()` callback, after `await drainNoteJobs(...)`. One callback rather than a second one, because `after` gives no ordering guarantee between separately-scheduled tasks and the push must follow the drain. Its own try/catch, for the reason above — and note that the surrounding `after` callback deliberately has none, so this one must not let anything escape into it.

- [ ] **Step 5: Run to verify it passes**

```bash
pnpm test jobRoutes && pnpm test && pnpm typecheck
```
Expected: all green and above baseline.

- [ ] **Step 6: Commit**

```bash
git add backend/src/app/api/jobs/run/route.ts backend/src/app/api/captures/route.ts \
  backend/tests/jobRoutes.test.ts
git commit -m "feat(export): a lecture's notes reach its Doc without anyone asking"
```

---

### Task 9: Push now, and what the folder list says

**Files:**
- Create: `backend/src/app/api/folders/[id]/push/route.ts`
- Modify: `backend/src/api/folders.ts`
- Test: `backend/tests/pushRoutes.test.ts`
- Test: `backend/tests/folders.test.ts` (append)

**Interfaces:**
- Produces: `POST /api/folders/:id/push`; `FolderSummary.googleDoc`.
- Consumes: `pushFolder` (Task 6), `missingDriveConfig` / `createDriveClient` / `docUrl` (Task 5), `wordWarning` (Task 3).

- [ ] **Step 1: Write the failing test**

Both `describe` blocks below go in the new `tests/pushRoutes.test.ts` — the second one needs a `FakeDriveClient` and `pushFolder`, which `folders.test.ts` has no other reason to grow. What goes into `folders.test.ts` is only the all-null assertion: that `listFolders`, `createFolder` and `updateFolder` carry `googleDoc` on a folder that has never been pushed, which is the regression that would break the phone's decoding.

```ts
describe('POST /api/folders/:id/push', () => {
  it('refuses an unauthenticated request', async () => {
    expect((await push(unauthed(folderId))).status).toBe(401)
  })

  it('404s on an unknown or malformed id', async () => {
    expect((await push(authed('00000000-0000-0000-0000-000000000000'))).status).toBe(404)
    expect((await push(authed('not-a-uuid'))).status).toBe(404)
  })

  it('answers 503 naming the missing variable, and touches nothing', async () => {
    stub.missingDriveConfig.mockReturnValue('GOOGLE_CLIENT_SECRET is not set')
    const response = await push(authed(folderId))

    // 503 rather than 500: nothing is broken, the deployment is incomplete — the same answer
    // `/api/jobs/run` gives, for the same reason.
    expect(response.status).toBe(503)
    expect(await response.json()).toEqual({
      error: 'not_configured', detail: 'GOOGLE_CLIENT_SECRET is not set',
    })
    const [row] = await db.select().from(folderExports)
      .where(eq(folderExports.folderId, folderId))
    expect(row?.attempts ?? 0).toBe(0)
  })

  it('reports what happened, with a URL he can open', async () => {
    const body = await (await push(authed(folderId))).json()
    expect(body.ok).toBe(true)
    expect(body.docUrl).toContain('docs.google.com/document/d/')
    expect(body.lectures).toBe(1)
    expect(body.words).toBeGreaterThan(0)
    expect(body.warning).toBeNull()
  })

  it('is safe to press on a folder that is already up to date', async () => {
    await (await push(authed(folderId))).json()
    const before = drive.docs.get('fake-doc-1')!.content
    const body = await (await push(authed(folderId))).json()
    // Always safe to press, and pressing it answers whether a missing lecture is this pipeline's
    // fault or NotebookLM's.
    expect(body.ok).toBe(true)
    expect(drive.docs.get('fake-doc-1')!.content).toBe(before)
  })

  it('ignores the backoff gate, because a person pressing a button is not a retry loop', async () => {
    await db.insert(folderExports)
      .values({ folderId, owedAt: new Date(), nextAttemptAt: new Date(Date.now() + 600_000) })
      .onConflictDoUpdate({
        target: folderExports.folderId,
        set: { nextAttemptAt: new Date(Date.now() + 600_000) },
      })
    expect((await (await push(authed(folderId))).json()).ok).toBe(true)
  })

  it('names the stage when it fails', async () => {
    drive.failCreatesWith = new DriveError('Drive answered 500', 'create', 500)
    const response = await push(authed(folderId))
    // `stage` is the field that makes this a debugging tool rather than a button.
    expect(await response.json()).toMatchObject({ ok: false, stage: 'create' })
    expect(response.status).toBe(502)
  })

  it('says busy rather than waiting when another push holds the lease', async () => {
    await db.insert(folderExports).values({ folderId, claimedAt: new Date() })
      .onConflictDoUpdate({ target: folderExports.folderId, set: { claimedAt: new Date() } })
    const response = await push(authed(folderId))
    expect(await response.json()).toMatchObject({ ok: false, stage: 'busy' })
    expect(response.status).toBe(409)
  })
})

describe('the googleDoc block on a folder', () => {
  it('is present on every folder response, even when it is all nulls', async () => {
    const [folder] = await listFolders(db)
    // A missing key is indistinguishable from a client that failed to decode one — the documented
    // reason `tint` and `subject` are always present.
    expect(folder.googleDoc).toEqual({
      url: null, pushedAt: null, behind: false, lastError: null, warning: null,
    })
  })

  it('is on a freshly created folder and on an updated one too', async () => {
    const created = await createFolder(db, 'New')
    expect(created.googleDoc.url).toBeNull()
    const updated = await updateFolder(db, created.id, { name: 'Renamed' })
    expect(updated!.googleDoc).toBeDefined()
  })

  it('is behind after a note lands and not behind after a push', async () => {
    await markFolderOwed(db, folderId)
    expect((await listFolders(db)).find((f) => f.id === folderId)!.googleDoc.behind).toBe(true)

    await pushFolder(db, drive, folderId)
    expect((await listFolders(db)).find((f) => f.id === folderId)!.googleDoc.behind).toBe(false)
  })

  it('carries the warning derived from the stored word count, not from lastError', async () => {
    await db.insert(folderExports).values({ folderId, words: 450_000 })
      .onConflictDoUpdate({ target: folderExports.folderId, set: { words: 450_000 } })
    const folder = (await listFolders(db)).find((f) => f.id === folderId)!
    // A folder approaching the word limit has not failed at anything, which is why these are two
    // fields rather than one.
    expect(folder.googleDoc.warning).toContain('approaching')
    expect(folder.googleDoc.lastError).toBeNull()
  })
})
```

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm test pushRoutes`
Expected: FAIL — the route module does not resolve.

- [ ] **Step 3: Add `googleDoc` to `FolderSummary`**

```ts
/**
 * This folder's Google Doc, as a client can use it.
 *
 * **Present on every folder response, including when every field is null**, for the documented
 * reason `tint` and `subject` are: a missing key is indistinguishable from a client that failed to
 * decode one.
 *
 * A URL rather than an id, because opening it is the only thing a client can do with it.
 */
export interface FolderGoogleDoc {
  /** Null until a Doc exists. */
  url: string | null
  pushedAt: Date | null
  /**
   * Derived, never stored, so it cannot drift:
   * `owed_at is not null and (pushed_at is null or owed_at > pushed_at)`.
   */
  behind: boolean
  /** Null when the last attempt succeeded, or none has been made. Never credential material. */
  lastError: string | null
  /**
   * Derived from the stored word count, so the threshold is stated once on the server and the
   * client never has to know a number. Separate from `lastError` on purpose: `lastError` means the
   * last attempt *failed*, and a folder approaching the word limit has not failed at anything.
   */
  warning: string | null
}
```

`listFolders` grows a `leftJoin(folderExports, eq(folderExports.folderId, folders.id))` and selects `docId`, `owedAt`, `pushedAt`, `lastError`, `words` explicitly — the query names its columns, and the comments already in that function say why that must stay deliberate. **Check the `groupBy`**: the existing query groups by `folders.id` with a `count(captures.id)`, so every newly selected `folder_exports` column has to be in the `GROUP BY` too (or be wrapped in an aggregate). Postgres will refuse the query otherwise, and PGlite will refuse it identically — which is the test telling you about it. Grouping by `folders.id, folderExports.folderId` is enough, since the join is on a primary key.

`createFolder` and `updateFolder` both return a `FolderSummary` and must carry the block. `createFolder` can hard-code the all-null form — the row is freshly created, so there is nothing to ask. `updateFolder` must read the export row, because a rename does not clear a Doc.

Write one helper, used by all three, so the derivation exists once:

```ts
export function googleDocFor(row: {
  docId: string | null; owedAt: Date | null; pushedAt: Date | null
  lastError: string | null; words: number | null
} | null): FolderGoogleDoc
```

- [ ] **Step 4: Write the route**

```ts
/**
 * `maxDuration = 60`, not 300.
 *
 * There is no model call here: one `files.list`, one `files.update`, occasionally one
 * `files.create`. A push that cannot finish in a minute is a fault to report, not a budget to
 * extend — which is the opposite of the reasoning on `/api/jobs/run`, deliberately.
 */
export const maxDuration = 60
```

Status codes, each one a different thing for him to do: `401` unauthenticated; `404` unknown or malformed folder (`stage: 'folder'`); `503` + `{ error: 'not_configured', detail }` when `missingDriveConfig()` answers, before anything is claimed; `409` for `stage: 'busy'`, because another push already holds it and retrying in a moment is the right response; `502` for `token` / `create` / `update`, because the upstream refused. The success body is exactly the spec's shape plus `recreated`.

- [ ] **Step 5: Run to verify it passes**

```bash
pnpm test pushRoutes && pnpm test folders && pnpm test && pnpm typecheck
```
Expected: all green and above baseline.

- [ ] **Step 6: Commit**

```bash
git add backend/src/app/api/folders/\[id\]/push/route.ts backend/src/api/folders.ts \
  backend/tests/pushRoutes.test.ts backend/tests/folders.test.ts
git commit -m "feat(export): push now, and a folder that says where its Doc stands"
```

---

### Task 10: Write down the variables, and the trap in getting them

**Files:**
- Modify: `backend/.env.example`
- Modify: `backend/README.md`

**Interfaces:** none.

- [ ] **Step 1: Add the three variables to `.env.example`**

Names and comments, **never values** — `.gitignore` blocks every `.env*` except this one precisely because this one is committed.

```
# One Google Doc per folder, rewritten in full from the database on every push, so the four or
# five Docs added to NotebookLM once keep themselves current. All three are required together:
# without them nothing is claimed and nothing is written, POST /api/folders/:id/push answers 503
# naming the one that is missing, and notes still generate exactly as before.
#
# Scope: drive.file and nothing else. The app creates its own `Murmur Notes` folder in Drive,
# which is what makes that scope sufficient.
#
# PUBLISH THE OAUTH CONSENT SCREEN TO PRODUCTION *BEFORE* AUTHORISING. A refresh token issued
# while the screen is in Testing expires after seven days: pushes land perfectly for a week and
# then stop, with nothing in the app pointing at the cause. If refresh ever fails with
# invalid_grant, check the app is still in Production and that the token was issued after it was
# published. A refresh token also dies if unused for six months; the academic year has no gap
# that long, so nothing is built to keep it warm.
#
# Never commit real values for these; set them in the Vercel dashboard.
GOOGLE_CLIENT_ID=
GOOGLE_CLIENT_SECRET=
GOOGLE_REFRESH_TOKEN=
```

- [ ] **Step 2: Add them to the README's environment table and document the endpoint**

Three rows in the existing table at `## Environment variables`, each "required for Google Docs export only", pointing at the Production-before-token rule. Then a short section covering: `POST /api/folders/:id/push` with an example request and both response shapes (the README documents every endpoint that way already); the `googleDoc` block on a folder; that the Doc is rewritten wholesale and hand edits are destroyed; that the Doc in Drive is *not* deleted when its folder is; and the one-time NotebookLM step.

- [ ] **Step 3: Verify**

```bash
pnpm test && pnpm typecheck
git diff --stat
```
Expected: green; the diff touches only the two documentation files. Read the diff and confirm **no value appears anywhere** — only names.

- [ ] **Step 4: Commit**

```bash
git add backend/.env.example backend/README.md
git commit -m "docs: the three Google variables, and the trap in getting them"
```

---

## Manual verification

None of these can be unit-tested, and the first two cannot be done by an agent at all.

1. **Run Task 1's script** (owner, after prerequisite A) and confirm the Doc's id is unchanged and its text is "version two". If not, Task 5's `updateDoc` takes the `batchUpdate` fallback. Delete the throwaway Doc afterwards.
2. **Apply the migration** (owner): `pnpm db:migrate` from `backend/`.
3. **Press Push now on each folder.** Open each Doc from the returned `docUrl`. Confirm the header names the subject and the lecture count, that the lectures are oldest-first, and that the opening lines warn that hand edits are destroyed.
4. **Add those Docs to NotebookLM as sources.** Once, ever.
5. **Record a lecture into Science and wait for its notes.** Confirm it appears in the Science Doc with nobody opening Drive, and that **the Doc's id in the URL is unchanged**.
6. **Regenerate that lecture.** Confirm the Doc holds **exactly one** section for it, carrying the newer notes.
7. **Delete a lecture** and push. Confirm it is gone from the Doc.
8. **Press Push now on a folder that is already up to date.** It must succeed and change nothing — that is what makes the button a diagnostic: if a lecture is missing from NotebookLM and this succeeds, the problem is NotebookLM's sync.
9. **Trash the Science Doc in Drive and push.** Confirm the first push fails with the recreate message, the second creates a fresh Doc, and the folder says loudly that the NotebookLM source is now dead.
10. **Unset `GOOGLE_REFRESH_TOKEN` in a preview deployment.** Confirm notes still generate, captures still reach `ready`, and Push now answers 503 naming the variable.
11. **Check a NotebookLM source refreshes** after a push. There is no documented latency figure, so this verifies only that it happens at all — the design promises the Doc is correct within seconds and promises nothing about when NotebookLM notices.
