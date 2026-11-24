import {
  pgTable, pgEnum, uuid, text, integer, timestamp, jsonb, boolean, index, uniqueIndex, primaryKey,
} from 'drizzle-orm/pg-core'
import { sql } from 'drizzle-orm'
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
 * The person a device belongs to: the owner the "room for accounts later" comments promised.
 *
 * Deliberately nothing but a name. No email, no password, no session: there is still no login,
 * and a device still authenticates with its own `mk_` key. What this row buys is that "a user"
 * finally has an id, so the Drive export can say *whose* Google connection, tokens, picked
 * folders and export runs a row is — two devices of one person share them, two people do not.
 *
 * The library itself (`captures`, `folders`) is still unscoped; see the Drive export spec's
 * "What this does not isolate". This table is the first step on that path, not the whole of it.
 */
export const users = pgTable('users', {
  id: uuid('id').primaryKey().defaultRandom(),
  name: text('name').notNull(),
  /**
   * Exactly one row is the default: the user every device that existed before this table joins,
   * and every device registered without naming a user. That is what makes the migration a no-op
   * for the current owner — one person, one user, every device theirs.
   *
   * "Exactly one" is the partial unique index below, not a convention: two defaults would make
   * `murmur_default_user_id()` ambiguous, and a device would join whichever Postgres found first.
   */
  isDefault: boolean('is_default').notNull().default(false),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  uniqueIndex('users_is_default_idx').on(t.isDefault).where(sql`${t.isDefault}`),
])

/**
 * A registered device, and since migration 0007 the user it belongs to.
 *
 * A device row is still the *credential*: the key authenticates a device, and the device names
 * its user. `authenticateRequest` reads both from the same row, so scoping by user costs no
 * extra query.
 */
export const devices = pgTable('devices', {
  id: uuid('id').primaryKey().defaultRandom(),
  name: text('name').notNull(),
  // SHA-256 of the key. The key itself is shown once at creation and never stored.
  keyHash: text('key_hash').notNull(),
  /**
   * Whose device this is. Not null: a device with no user would be a credential that belongs to
   * nobody, and every scoped query would quietly answer it with nothing.
   *
   * **Defaults to the default user, in the database.** `murmur_default_user_id()` is a SQL
   * function the 0007 migration creates (Postgres does not allow a subquery in a `DEFAULT`, but
   * it does allow a function call). The default is in Postgres rather than in
   * `POST /api/devices` because a device is inserted from more places than one route — scripts,
   * operator repairs, and every test fixture written before users existed — and each of those is
   * "a device for the one person this deployment has served so far". Putting the rule in the
   * column means none of them can forget it.
   */
  userId: uuid('user_id').notNull().default(sql`murmur_default_user_id()`)
    .references(() => users.id),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  lastSeenAt: timestamp('last_seen_at', { withTimezone: true }),
  revokedAt: timestamp('revoked_at', { withTimezone: true }),
}, (t) => [
  uniqueIndex('devices_key_hash_idx').on(t.keyHash),
  // Bulk export joins captures to devices on this, to read only the user's captures.
  index('devices_user_id_idx').on(t.userId),
])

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
 * The subjects a folder may be given, which is what decides the *shape* of the notes generated
 * for the lectures filed in it — see `noteSchemaFor` in `notes/prompts.ts`.
 *
 * **Why the folder and not the capture.** A subject is a property of a term's worth of lectures,
 * not of a recording: the user already made a "Maths" folder and already files into it, so asking
 * them to pick a subject on every recording would be asking the same question forty times. The
 * folder is where they said it once.
 *
 * **Why these six and no more.** They are the user's actual subjects. This is deliberately not an
 * open vocabulary: every member here has a hand-written note template behind it, and a value with
 * no template would generate notes shaped like nothing at all. Adding a seventh is a migration
 * *and* a template, together, which is exactly the coupling this enum makes impossible to forget.
 *
 * Labels are snake_case to match `capture_status`'s `transcript_only`; the API transports them
 * verbatim.
 *
 * Exported for the same reason `FOLDER_TINTS` is: `api/folders.ts` validates an untrusted body
 * against the same array the Postgres enum is built from, so the validator and the column cannot
 * drift into a 500 on a request the API already said yes to.
 */
export const FOLDER_SUBJECTS = [
  'maths', 'science', 'history', 'english', 'economics', 'computer_science',
] as const

export const folderSubjectEnum = pgEnum('folder_subject', FOLDER_SUBJECTS)

/**
 * A folder the user made, to group recordings after the fact.
 *
 * Not a category the server infers and not a property of a capture: the user creates one, names
 * it, and files recordings into it whenever they feel like it. So it is its own table with its own
 * lifetime rather than a `text` column on `captures` — renaming "Chem" to "Organic Chemistry"
 * is then one write, not an update across every recording that ever carried the string.
 *
 * No `user_id` yet. `devices` gained one in 0007 for the Drive export, but scoping the library
 * (`captures`, `folders`) is a separate decision the export spec lists, and it must be made
 * before a second real person is enrolled. Until then a folder is visible to every device.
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
  /**
   * What is taught in this folder, or **null to mean "no subject"**.
   *
   * Nullable with no default, exactly as `tint` above is, and for the same reason: null is the
   * state every folder that already exists is in, and it maps to the general note template — the
   * shape every note in the database was written to before this column existed. So the migration
   * is purely additive; nothing that does not opt in changes behaviour. A non-null default would
   * have silently restructured the next set of notes generated for every folder in the library.
   *
   * A value means a person opened the edit sheet and said "this folder is maths", and the next
   * generation for a lecture in it is asked for results, worked examples, pitfalls and practice
   * questions instead of generic bullets.
   *
   * **Read at generation time, never written back into a note.** `loadContext` in `notes/job.ts`
   * joins this column when a job runs, so a folder whose subject changes after notes exist keeps
   * those notes exactly as they are until someone regenerates. The alternative — rewriting stored
   * notes on a folder edit — would destroy a lecture's notes as a side effect of a filing
   * decision, and `notes` is append-only precisely so that cannot happen.
   */
  subject: folderSubjectEnum('subject'),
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

// ---------------------------------------------------------------------------------------------
// Google Drive export (spec: docs/superpowers/specs/2026-11-20-drive-export-design.md)
//
// Every table below carries `user_id not null`, and every query in `src/google/` and
// `src/export/` filters on it. That column is the isolation; nothing else is.
// ---------------------------------------------------------------------------------------------

/**
 * `needs_reconnect` is what an `invalid_grant` on refresh turns a connection into: Google has
 * stopped honouring the refresh token (the person removed Murmur, six months of disuse, or the
 * 100-tokens-per-client limit). The row is kept rather than deleted so that a reconnect can check
 * it is the *same* account before resuming the runs that paused.
 */
export const googleConnectionStatusEnum = pgEnum('google_connection_status', ['active', 'needs_reconnect'])

/**
 * One Google account per user (v1), and the encrypted credential that reaches it.
 *
 * **Why the default folder lives here and not on the user.** A Drive folder id only means
 * something inside one Google account. On the connection, connecting a different account replaces
 * the row and the default goes with it; on the user, it would survive and point into an account
 * Murmur can no longer see.
 */
export const googleConnections = pgTable('google_connections', {
  id: uuid('id').primaryKey().defaultRandom(),
  userId: uuid('user_id').notNull().references(() => users.id, { onDelete: 'cascade' }),
  /** Drive `about.user.permissionId`: the account's stable id. The email can change; this cannot. */
  googleAccountId: text('google_account_id').notNull(),
  /** For display only. Never used to decide which account a row is. */
  googleEmail: text('google_email').notNull(),
  /**
   * `v1.<iv>.<tag>.<ciphertext>`, AES-256-GCM under `GOOGLE_TOKEN_KEY`, with this row's
   * `user_id` as authenticated data — so a ciphertext copied onto another user's row fails to
   * decrypt rather than handing that user the first one's Drive. See `google/crypto.ts`.
   */
  refreshTokenEnc: text('refresh_token_enc').notNull(),
  /** Space-separated, as Google granted them. Kept so a scope change is visible per connection. */
  scopes: text('scopes').notNull(),
  status: googleConnectionStatusEnum('status').notNull().default('active'),
  /** A Drive folder id that also has a `drive_folders` row for this connection; null until chosen. */
  defaultDriveFolderId: text('default_drive_folder_id'),
  /** Operator-facing, redacted through `redactSecrets`. Never shown to a device. */
  lastError: text('last_error'),
  connectedAt: timestamp('connected_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [uniqueIndex('google_connections_user_id_idx').on(t.userId)])

/** How the app came to be allowed to write into a folder: the person picked it, or the app made it. */
export const driveFolderOriginEnum = pgEnum('drive_folder_origin', ['picked', 'created'])

/**
 * Every Drive folder this connection may write into.
 *
 * Under `drive.file` the app cannot list the person's Drive, so this table *is* the app's view of
 * it: folders picked through Google's Picker, and folders the app created (mirror-mode children,
 * "Create folder" on the export screen). Cascades from the connection, because a folder id is
 * meaningless once the account it lives in is disconnected.
 */
export const driveFolders = pgTable('drive_folders', {
  id: uuid('id').primaryKey().defaultRandom(),
  userId: uuid('user_id').notNull().references(() => users.id, { onDelete: 'cascade' }),
  connectionId: uuid('connection_id').notNull()
    .references(() => googleConnections.id, { onDelete: 'cascade' }),
  driveFolderId: text('drive_folder_id').notNull(),
  /** As last seen: refreshed on every successful `files.get`, so error copy names it correctly. */
  name: text('name').notNull(),
  origin: driveFolderOriginEnum('origin').notNull(),
  /** Set for mirror-created folders: which Murmur folder this Drive folder stands for. */
  murmurFolderId: uuid('murmur_folder_id').references(() => folders.id, { onDelete: 'set null' }),
  /** Set for created folders: where the app created it. Part of the mirror dedupe key. */
  parentDriveFolderId: text('parent_drive_folder_id'),
  /** The client's idempotency key for "Create folder", so a retried tap returns the same folder. */
  requestId: uuid('request_id'),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  uniqueIndex('drive_folders_connection_drive_id_idx').on(t.connectionId, t.driveFolderId),
  // Mirror mode: one created Drive folder per (Murmur folder, parent). The database, not a
  // read-then-write, is what stops two prepares from each creating "Math".
  uniqueIndex('drive_folders_mirror_idx').on(t.connectionId, t.murmurFolderId, t.parentDriveFolderId)
    .where(sql`${t.origin} = 'created' and ${t.murmurFolderId} is not null`),
  uniqueIndex('drive_folders_request_id_idx').on(t.connectionId, t.requestId)
    .where(sql`${t.requestId} is not null`),
  index('drive_folders_user_id_idx').on(t.userId),
])

/**
 * Map mode's pairings: Murmur folder → an existing Drive folder. Lectures in the Murmur folder go
 * *directly* into the paired Drive folder, with no extra subfolder.
 *
 * Keyed on the connection rather than the user, so a different account starts with no pairings
 * instead of inheriting ones that point into the old account.
 */
export const folderMappings = pgTable('folder_mappings', {
  userId: uuid('user_id').notNull().references(() => users.id, { onDelete: 'cascade' }),
  connectionId: uuid('connection_id').notNull()
    .references(() => googleConnections.id, { onDelete: 'cascade' }),
  folderId: uuid('folder_id').notNull().references(() => folders.id, { onDelete: 'cascade' }),
  driveFolderRef: uuid('drive_folder_ref').notNull()
    .references(() => driveFolders.id, { onDelete: 'cascade' }),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  primaryKey({ columns: [t.connectionId, t.folderId] }),
  index('folder_mappings_user_id_idx').on(t.userId),
])

/** What one Google browser trip is for. */
export const oauthPurposeEnum = pgEnum('oauth_purpose', ['connect', 'pick'])

/**
 * Where a pick's folders go once the callback has them.
 * `destination` only records the picks (a mirror root, or a single lecture's override).
 */
export type PickTarget =
  | { kind: 'default' }
  | { kind: 'mapping'; folderId: string }
  | { kind: 'destination' }

/** A finished session, as `GET /api/google/sessions/:id` reports it. `folders` are `drive_folders.id`s. */
export type OAuthSessionResult = {
  status: 'ok' | 'cancelled' | 'error'
  folders?: string[]
  errorCode?: string
}

/**
 * One trip through Google's consent (and, for `pick`, the Picker), from `…/start` to the callback.
 *
 * The state Google round-trips is the credential the unauthenticated callback carries, so only
 * its SHA-256 is stored: a database read does not yield a state anyone could replay. The session
 * binds that state to a user at creation, which is what makes "a callback for B writes only B's
 * rows" true whichever browser completes it.
 */
export const oauthSessions = pgTable('oauth_sessions', {
  id: uuid('id').primaryKey().defaultRandom(),
  userId: uuid('user_id').notNull().references(() => users.id, { onDelete: 'cascade' }),
  deviceId: uuid('device_id').notNull().references(() => devices.id, { onDelete: 'cascade' }),
  stateHash: text('state_hash').notNull(),
  /** PKCE verifier. Lives at most `OAUTH_SESSION_TTL_MS`; useless without the matching code. */
  codeVerifier: text('code_verifier').notNull(),
  purpose: oauthPurposeEnum('purpose').notNull(),
  /** A `PickTarget` for `pick`, `{}` for `connect`. */
  target: jsonb('target').$type<PickTarget | Record<string, never>>().notNull(),
  expiresAt: timestamp('expires_at', { withTimezone: true }).notNull(),
  /** Set by one conditional UPDATE at callback; a second callback with the same state matches nothing. */
  consumedAt: timestamp('consumed_at', { withTimezone: true }),
  result: jsonb('result').$type<OAuthSessionResult>(),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  uniqueIndex('oauth_sessions_state_hash_idx').on(t.stateHash),
  index('oauth_sessions_user_id_idx').on(t.userId),
])

export const exportKindEnum = pgEnum('export_kind', ['bulk', 'single'])
export const exportModeEnum = pgEnum('export_mode', ['mirror', 'map', 'single'])
export const EXPORT_RUN_STATUSES = [
  'pending', 'preparing', 'running', 'finished', 'paused_reconnect', 'failed', 'cancelled',
] as const
export const exportRunStatusEnum = pgEnum('export_run_status', EXPORT_RUN_STATUSES)
/**
 * The statuses that hold the one-bulk-run-per-user slot; everything else is history. The same
 * list is spelled out in `export_runs_active_bulk_idx` below, which cannot import it.
 */
export const ACTIVE_EXPORT_RUN_STATUSES = ['pending', 'preparing', 'running', 'paused_reconnect'] as const
export const exportItemStatusEnum = pgEnum('export_item_status', ['pending', 'running', 'done', 'skipped', 'failed'])
export const EXPORT_OUTCOMES = ['created', 'updated', 'unchanged', 'recreated', 'adopted'] as const
export type ExportOutcome = (typeof EXPORT_OUTCOMES)[number]

/** A prepared run's destinations: Murmur folder id → Drive folder id, or `'skip'`. */
export type ExportRunPlan = {
  rootDriveFolderId: string
  folders: Record<string, string>
  unfiled: string
  /** Pairings that no longer resolved and were treated as unmapped. Warnings, not failures. */
  warnings?: string[]
}

/**
 * One export: a bulk "everything" or a single lecture. The runner in `export/run.ts` works it
 * with the same lease-and-fence shape `note_jobs` uses.
 *
 * `connection_id` is `set null` rather than `cascade` so the history survives a disconnect, and
 * `google_account_id` is a snapshot so a run can never write into an account other than the one
 * it was started against.
 */
export const exportRuns = pgTable('export_runs', {
  id: uuid('id').primaryKey().defaultRandom(),
  userId: uuid('user_id').notNull().references(() => users.id, { onDelete: 'cascade' }),
  connectionId: uuid('connection_id').references(() => googleConnections.id, { onDelete: 'set null' }),
  googleAccountId: text('google_account_id').notNull(),
  kind: exportKindEnum('kind').notNull(),
  mode: exportModeEnum('mode').notNull(),
  status: exportRunStatusEnum('status').notNull().default('pending'),
  /** The validated POST body, kept for "Export again". Its type is `ExportRequest` in `export/runs.ts`. */
  request: jsonb('request').$type<Record<string, unknown>>().notNull(),
  plan: jsonb('plan').$type<ExportRunPlan>(),
  /** Closed set (`EXPORT_ERROR_CODES`), run-level only. */
  errorCode: text('error_code'),
  /** Operator-facing, redacted. */
  lastError: text('last_error'),
  /** Optimistic-concurrency token, for exactly the reasons given on `note_jobs.version`. */
  version: integer('version').notNull().default(0),
  createdByDeviceId: uuid('created_by_device_id').references(() => devices.id, { onDelete: 'set null' }),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
  finishedAt: timestamp('finished_at', { withTimezone: true }),
}, (t) => [
  // At most one active bulk run per user, so two devices cannot both start "export everything".
  // In the database rather than a check-then-insert, which two devices could both pass.
  uniqueIndex('export_runs_active_bulk_idx').on(t.userId)
    .where(sql`${t.kind} = 'bulk' and ${t.status} in ('pending', 'preparing', 'running', 'paused_reconnect')`),
  index('export_runs_user_status_idx').on(t.userId, t.status),
])

/** One capture within one run. */
export const exportItems = pgTable('export_items', {
  id: uuid('id').primaryKey().defaultRandom(),
  runId: uuid('run_id').notNull().references(() => exportRuns.id, { onDelete: 'cascade' }),
  /** Denormalised from the run so every item query can filter on it without a join. */
  userId: uuid('user_id').notNull().references(() => users.id, { onDelete: 'cascade' }),
  captureId: uuid('capture_id').notNull().references(() => captures.id, { onDelete: 'cascade' }),
  /** Resolved at plan time; null when the plan skipped this capture's folder. */
  parentDriveFolderId: text('parent_drive_folder_id'),
  status: exportItemStatusEnum('status').notNull().default('pending'),
  outcome: text('outcome').$type<ExportOutcome>(),
  attempts: integer('attempts').notNull().default(0),
  nextAttemptAt: timestamp('next_attempt_at', { withTimezone: true }).notNull().defaultNow(),
  /** Closed set (`EXPORT_ERROR_CODES`). */
  errorCode: text('error_code'),
  /** Operator-facing, redacted. */
  lastError: text('last_error'),
  driveFileId: text('drive_file_id'),
  version: integer('version').notNull().default(0),
  createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  // A re-run prepare inserts with `on conflict do nothing` against this.
  uniqueIndex('export_items_run_capture_idx').on(t.runId, t.captureId),
  index('export_items_status_idx').on(t.status, t.nextAttemptAt),
  index('export_items_run_status_idx').on(t.runId, t.status),
])

/**
 * The durable idempotency record: "this capture, for this user, in this Google account, under
 * this Drive folder, is this Doc".
 *
 * **Keyed on `google_account_id`, not `connection_id`.** Disconnecting deletes the connection,
 * and reconnecting makes a new one; keyed on the connection, every record would be orphaned and
 * the next export would make a second copy of every Doc. Keyed on the account, reconnecting the
 * same account updates the same Docs, and a different account starts afresh — which is right,
 * because the old Docs are in a Drive the new account cannot see.
 *
 * Kept on disconnect for the same reason: no FK to the connection at all.
 */
export const captureExports = pgTable('capture_exports', {
  id: uuid('id').primaryKey().defaultRandom(),
  userId: uuid('user_id').notNull().references(() => users.id, { onDelete: 'cascade' }),
  googleAccountId: text('google_account_id').notNull(),
  captureId: uuid('capture_id').notNull().references(() => captures.id, { onDelete: 'cascade' }),
  parentDriveFolderId: text('parent_drive_folder_id').notNull(),
  driveFileId: text('drive_file_id').notNull(),
  /** Which note version was exported. */
  noteId: uuid('note_id').references(() => notes.id, { onDelete: 'set null' }),
  /** sha256 of the rendered name and HTML: unchanged means no Drive write at all. */
  contentHash: text('content_hash').notNull(),
  exportedAt: timestamp('exported_at', { withTimezone: true }).notNull().defaultNow(),
  updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
}, (t) => [
  uniqueIndex('capture_exports_key_idx')
    .on(t.userId, t.googleAccountId, t.captureId, t.parentDriveFolderId),
  // "Where is this lecture in Drive?" — the lecture screen's "In Drive" line.
  index('capture_exports_user_capture_idx').on(t.userId, t.captureId),
])

export type UserRow = typeof users.$inferSelect
export type GoogleConnectionRow = typeof googleConnections.$inferSelect
export type DriveFolderRow = typeof driveFolders.$inferSelect
export type FolderMappingRow = typeof folderMappings.$inferSelect
export type OAuthSessionRow = typeof oauthSessions.$inferSelect
export type ExportRunRow = typeof exportRuns.$inferSelect
export type ExportItemRow = typeof exportItems.$inferSelect
export type CaptureExportRow = typeof captureExports.$inferSelect
