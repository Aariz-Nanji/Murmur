import {
  pgTable, pgEnum, uuid, text, integer, timestamp, jsonb, boolean, index, uniqueIndex,
} from 'drizzle-orm/pg-core'
import type { TranscriptSegment, NoteSections, ChunkSummary } from './types'
import { GENERATION_PROFILES } from '@/notes/generator'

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

/**
 * The tints a user may actually assign to a folder, in the library's fixed order.
 *
 * **Six, and deliberately not seven.** The phone's `FolderTint` has a seventh case, `none`, and it
 * is *not* on this list: `none` is the unfiled slice, drawn as a raised neutral because "no
 * folder" is an absence rather than a seventh category. Letting a folder be tinted `none` would
 * make a filed recording render as though it belonged to no folder — so the exclusion is enforced
 * by the enum below rather than by a validator someone can forget to call.
 *
 * Exported so `api/folders.ts` validates an untrusted body against the same list the column is
 * built from. Two lists would be two facts, and the drift would only show up as a 500 from
 * Postgres on a value the API had already said yes to.
 *
 * Order matches `FolderTint.assignable` on the phone. That is a convenience for reading the two
 * side by side, not a contract: nothing here indexes into this array — the *derivation* that does
 * lives on the device, and NULL is what defers to it.
 */
export const FOLDER_TINTS = ['sage', 'tan', 'clay', 'slate', 'moss', 'rose'] as const

export const folderTintEnum = pgEnum('folder_tint', FOLDER_TINTS)

/**
 * A folder the user made, to group recordings after the fact.
 *
 * Not a category the server infers and not a property of a capture: the user creates one, names
 * it, and files recordings into it whenever they feel like it. So it is its own table with its own
 * lifetime rather than a `text` column on `captures` — renaming "Chem" to "Organic Chemistry"
 * is then one write, not an update across every recording that ever carried the string.
 *
 * No `user_id`, for the same reason `devices` has none: v1 is single-user and adding accounts
 * later is a nullable column, not a rewrite. See the README's "What this is and isn't".
 *
 * Deliberately no unique index on `name`. Two folders called "Week 3" are the user's business,
 * and a unique index would turn a rename into a 500 the phone cannot explain.
 */
export const folders = pgTable('folders', {
  id: uuid('id').primaryKey().defaultRandom(),
  name: text('name').notNull(),
  /**
   * The tint the user picked, or **null to mean "derive it"**.
   *
   * Nullable with no default, and that is the entire design. Before this column, a folder's colour
   * was derived on the phone by hashing its id onto one of six tints (`FolderTint.derived`), which
   * is why Physics has always been sage without anyone choosing it. Null keeps exactly that
   * behaviour, so this migration is purely additive: every folder that already exists, and every
   * folder created without an explicit choice, comes out of it the colour it already was. A
   * non-null default — even a sensible-looking `'sage'` — would have recoloured the user's whole
   * library on deploy, and there is no way to tell that apart from a bug.
   *
   * A value means a person opened the edit sheet and chose. The phone honours it and skips the
   * derivation; setting it back to null is how the user says "go back to whatever you had".
   *
   * An enum, not `text`, and the members are `FOLDER_TINTS` — so a tint the palette has never
   * heard of cannot be stored at all, not merely rejected by whichever validator happened to run.
   * `none` is not a member on purpose; see `FOLDER_TINTS`.
   */
  tint: folderTintEnum('tint'),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
})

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
  /**
   * Which folder the user filed this recording into, or null for unfiled.
   *
   * **`set null`, never `cascade`.** Deleting a folder is a tidying-up gesture — the user is
   * rearranging their library, not saying "destroy the term's lectures". Under `cascade` that one
   * tap would take every capture in the folder, and with them their transcripts, bookmarks and
   * notes, all of which cascade from `captures`; the recordings cannot be re-made, so it is the
   * single most destructive thing this app could do and there would be no undo. `set null` puts
   * the recordings back where they were before anyone made a folder: unfiled, and still in the
   * library. `deleteFolder` in `api/folders.ts` reports how many were unfiled so the phone can say
   * so out loud. `tests/folders.test.ts` proves the captures survive.
   *
   * Nullable is not a soft default either — "unfiled" is the state every capture starts in and the
   * state a sync leaves it in, since the device files things afterwards.
   */
  folderId: uuid('folder_id').references(() => folders.id, { onDelete: 'set null' }),
  deviceId: uuid('device_id').references(() => devices.id),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  uniqueIndex('captures_client_id_idx').on(t.clientId),
  index('captures_started_at_idx').on(t.startedAt),
  // The library's folder view filters on this, and `deleteFolder` counts on it. Also what keeps
  // a folder delete from sequentially scanning every capture to find the rows to null out.
  index('captures_folder_id_idx').on(t.folderId),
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

export const noteJobStatusEnum = pgEnum('note_job_status', [
  'pending', 'running', 'done', 'failed',
])

/**
 * The paths a job can be queued on, taken from the seam rather than restated.
 *
 * `GENERATION_PROFILES` lives in `notes/generator.ts` because that is where the effort table keyed
 * by it lives. Importing it here is what makes the column and the type one fact: a path added to
 * the union with no migration fails to generate one, and a value in the database that the seam has
 * never heard of cannot be written in the first place.
 */
export const noteJobProfileEnum = pgEnum('note_job_profile', GENERATION_PROFILES)

/**
 * One note-generation job per capture, as a resumable step machine.
 *
 * The partial results live here rather than in memory because a generation run spans several
 * model calls and several HTTP invocations: a serverless function that dies halfway through a
 * 90-minute lecture must resume at the next unsummarised chunk, not start the whole lecture
 * again. `attempts` counts *consecutive* failures at whatever step the job is currently stuck
 * on: `advanceJob` resets it to 0 on every successful step, so a transient failure that is later
 * recovered from does not spend down the same budget a later, unrelated transient failure also
 * draws on — see `MAX_ATTEMPTS` in `notes/job.ts`. A retry always keeps the chunk summaries
 * already paid for regardless.
 */
export const noteJobs = pgTable('note_jobs', {
  id: uuid('id').primaryKey().defaultRandom(),
  captureId: uuid('capture_id').notNull()
    .references(() => captures.id, { onDelete: 'cascade' }),
  status: noteJobStatusEnum('status').notNull().default('pending'),
  attempts: integer('attempts').notNull().default(0),
  /** Backoff gate. A pending job is only eligible once this moment has passed. */
  nextAttemptAt: timestamp('next_attempt_at', { withTimezone: true }).notNull().defaultNow(),
  /** 0 until the chunking step has run. */
  chunksTotal: integer('chunks_total').notNull().default(0),
  chunkSummaries: jsonb('chunk_summaries').$type<ChunkSummary[]>().notNull().default([]),
  /**
   * Which model to use, or null for the configured default.
   *
   * Lives on the job rather than being passed to the worker because the job outlives the
   * request that queued it: a user taps regenerate, the request returns immediately, and some
   * later invocation does the work. That invocation has no other way to know the user asked
   * for the expensive model.
   */
  model: text('model'),
  /**
   * Which path queued this job, and therefore how hard the model is asked to think — see
   * `EFFORT_BY_PROFILE` in `notes/generator.ts`.
   *
   * Here for exactly the reason `model` above is here: the job outlives the request that queued
   * it, and the invocation that eventually runs it has no other way to know a person asked for
   * this one. It is a *separate* column rather than something read off `model`, because "which
   * model" and "how hard to think" are two decisions the caller makes independently. Deriving the
   * second from the first would mean that pointing `MURMUR_NOTES_MODEL_PREMIUM` at the model the
   * automatic pass already uses silently downgrades every regeneration, and that changing either
   * variable retroactively reinterprets jobs already queued under the old value.
   *
   * An enum rather than free text, and its members come from `GENERATION_PROFILES` on the seam, so
   * the column and the type cannot drift. Adding a third path is then an `ALTER TYPE` — a
   * deliberate migration rather than a string that happens to appear in an insert.
   */
  profile: noteJobProfileEnum('profile').notNull().default('automatic'),
  /** Operator-facing only. Never contains credential material or raw model output. */
  lastError: text('last_error'),
  /**
   * Optimistic-concurrency token. Every fenced write in `notes/job.ts` matches on the version it
   * read and sets `version + 1`, so a worker whose view of the row is stale matches no row.
   *
   * Do not "simplify" this away in favour of fencing on `updated_at` — that is what this replaced,
   * and it was broken in two ways. First, correctness: Drizzle serialises a JS `Date` at
   * millisecond precision while Postgres `now()` produces microseconds, so any row whose
   * `updated_at` came from the column default (a seed script, an operator requeue, a plain
   * `INSERT` that omits the column) round-trips truncated and can never satisfy
   * `eq(updatedAt, job.updatedAt)`. Such a row is permanently unclaimable, and because
   * `claimNextJob` orders by `created_at ASC` and `drainNoteJobs` aborts after three consecutive
   * misses, one of them at the head of the queue stops the entire queue on every subsequent
   * drain. Second, resolution: two writes inside the same millisecond both satisfy a timestamp
   * fence. An integer counter has neither problem at any clock resolution.
   *
   * `updated_at` is still written on every update — `claimNextJob` uses it to spot a worker
   * stranded past `STRANDED_AFTER_MS` — it is just no longer the fence.
   */
  version: integer('version').notNull().default(0),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  uniqueIndex('note_jobs_capture_id_idx').on(t.captureId),
  index('note_jobs_status_idx').on(t.status, t.nextAttemptAt),
])
