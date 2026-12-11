import { eq, desc, inArray, isNull, and, sql } from 'drizzle-orm'
import { captures, transcripts, bookmarks, notes, noteJobs, exportItems, captureExports } from '@/db/schema'
import type { Database, DbClient } from '@/db/client'
import { withUsersFence, type Reach } from '@/google/fence'
import type { TranscriptSegment } from '@/db/types'
import { enqueueNoteJob } from '@/notes/job'
import { describeNoteFailure } from '@/notes/failure'
import { folderExists } from '@/api/folders'
import { isUuid } from '@/api/ids'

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

/**
 * Generic over what was parsed, with the original payload as the default so every existing
 * annotation still reads `ParseResult`. Every hand-written validator in this file returns this
 * shape, and they all owe the caller the same two things: the value, or a string naming the field
 * a device developer got wrong.
 */
export type ParseResult<T = CapturePayload> =
  | { ok: true; value: T }
  | { ok: false; error: string }

/**
 * A millisecond offset a client can actually read back.
 *
 * `typeof value === 'number'` is not enough. Segments are stored as jsonb and handed straight
 * back to the device, where `TranscriptSegment.startMs` is a non-optional Swift `Int`: a value
 * outside that range (or `NaN`/`Infinity`, or a fractional one) makes decoding the *whole*
 * capture throw, so the detail screen renders its error state with no transcript and no notes.
 * A negative offset is meaningless as a position in a recording. Either way the segment carries
 * no usable timing, so it counts as malformed and is dropped.
 */
function isOffsetMs(value: unknown): boolean {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
}

/**
 * The largest value `bookmarks.at_ms` can hold. Postgres `integer` is 32-bit signed.
 *
 * Segments live in `jsonb` and so have no column-imposed ceiling; a bookmark does, and the
 * consequence of ignoring it is worse than a dropped bookmark. An `at_ms` of 1e15 passes
 * `isOffsetMs`, reaches the `INSERT` inside `syncCapture`'s transaction, and Postgres raises
 * `integer out of range` — which aborts the whole transaction, so the *transcript* never lands
 * either and the device gets a 500 it will retry forever with the same payload. Validating here
 * turns a lost lecture into a lost bookmark.
 *
 * 2^31−1 ms is a little under 25 days, which is not a recording.
 */
const MAX_BOOKMARK_MS = 2_147_483_647

/**
 * A bookmark offset the database can store and the device can read back.
 *
 * Same reasoning as `isOffsetMs`, which this extends: `CaptureBookmark.atMs` is a non-optional
 * Swift `Int`, so a present-but-undecodable number makes the whole detail fetch throw and the
 * screen renders its error state with no transcript and no notes at all.
 */
function isBookmarkOffsetMs(value: unknown): boolean {
  return isOffsetMs(value) && (value as number) <= MAX_BOOKMARK_MS
}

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

  // A malformed segment is dropped rather than failing the whole sync: the device cannot re-run
  // the recogniser, so losing one segment's timing is much better than rejecting a recording the
  // user can never send again. "Malformed" includes an unusable timestamp, not just a missing
  // one — see `isOffsetMs`.
  const segments: TranscriptSegment[] = Array.isArray(transcript.segments)
    ? (transcript.segments as TranscriptSegment[]).filter(
        (s) => typeof s?.text === 'string'
          && isOffsetMs(s?.startMs)
          && isOffsetMs(s?.endMs),
      )
    : []

  // Dropped rather than rejected, for the same reason a malformed segment is — see above and
  // `isBookmarkOffsetMs`, which is where the "why not just `typeof === 'number'`" argument lives.
  const marks = Array.isArray(body.bookmarks)
    ? (body.bookmarks as { atMs: number; label?: string }[])
        .filter((b) => isBookmarkOffsetMs(b?.atMs))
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

    // Inside the same transaction as the transcript write, so a capture can never be left in
    // `generating` with no job that will ever move it out of that state. `enqueueNoteJob`
    // takes `DbClient` rather than `Database`, so `tx` — Drizzle's transaction handle — is
    // accepted directly here with no cast.
    //
    // `transcript-changed` is the reason that resets unconditionally, and this is the call site
    // it exists for: the transcript rows above were just deleted and rewritten, so any chunk
    // summaries a job has banked describe a document that is gone. A regenerate uses the other
    // reason and must not reset a job that is mid-flight; see `EnqueueReason`.
    await enqueueNoteJob(tx, captureId, { reason: 'transcript-changed' })

    return { id: captureId, created: !existing }
  })
}

export interface CaptureSummary {
  id: string
  type: CapturePayload['type']
  title: string
  startedAt: Date
  durationSeconds: number
  status: string
  hasNotes: boolean
  /**
   * Why the most recent note job gave up, in a sentence meant for the person who recorded this,
   * or null when the job did not give up.
   *
   * The only channel by which a failed generation reaches the device at all. Before it existed,
   * an abandoned regeneration was completely invisible: the reason sat in `note_jobs.last_error`
   * and no endpoint returned it, so the screen after a failed regenerate was byte-for-byte the
   * screen before the button was pressed. Derived by `describeNoteFailure`, which classifies
   * `last_error` and returns one of its own fixed sentences — the raw string is never echoed.
   */
  noteFailure: string | null
  /**
   * The first part of the note's summary, or null when there is no note to summarise.
   *
   * Here so a library row can say what the lecture was about without a detail fetch each. The
   * phone's list and the Mac's three-pane window both draw a line under the title, and the only
   * other way to fill it is one `GET /api/captures/{id}` per row — nine round trips to draw nine
   * rows, each of them dragging a 90-minute transcript back to fill a single line of text.
   *
   * **A list field, and it stays one.** Sections are not here and the transcript is not here;
   * what travels is `sections->>'summary'`, clipped by Postgres to `NOTE_SUMMARY_LIMIT` before
   * it is ever a row in a result set. That clip is a bound on the response, not a display
   * decision — it sits far above the fifty-odd characters a one-line row has space for, so the
   * seam is never what the reader sees, and a model that writes six sentences one day cannot
   * grow the list response with it.
   *
   * **Null, never `''`.** A capture recorded four minutes ago has no note, a capture whose
   * generation failed may have none either, and both say null — the same thing `noteFailure`
   * says when there is nothing to report. An empty string would be a claim that the note exists
   * and summarises to nothing, which is a different sentence and one no row should draw. A
   * summary that is present but blank or whitespace is normalised to null for that reason.
   */
  noteSummary: string | null
  /**
   * Which folder the user filed this recording into, or null for unfiled.
   *
   * On the summary rather than only on the detail, because the library screen groups by it and
   * would otherwise have to fetch every capture's detail to draw a folder's contents.
   */
  folderId: string | null
}

export interface CaptureDetail extends CaptureSummary {
  transcript: { fullText: string; segments: TranscriptSegment[]; engine: string } | null
  bookmarks: { atMs: number; label: string | null }[]
  notes: { id: string; sections: unknown; model: string; generatedAt: Date }[]
}

export interface ListCaptureOptions {
  limit?: number
  type?: CapturePayload['type']
  /**
   * Which folder to list, where **absent and `null` are different questions**:
   *
   * - key absent — every capture, filed or not. What the library's All view asks.
   * - `folderId: null` — the *unfiled* ones specifically. A real view the library needs, and one
   *   that has no other spelling: "everything" already owns the absent case, so without an
   *   explicit null there is no way to ask "what have I not put away yet?" at all.
   * - `folderId: '…uuid…'` — that folder's contents.
   *
   * An unknown uuid is answered with an empty list rather than an error. It is the truthful answer
   * (no captures are in that folder), and it is the state a second device lands in for a moment
   * after a folder is deleted elsewhere — a 404 there would turn an ordinary sync lag into an
   * error screen.
   */
  folderId?: string | null
}

/**
 * How much of a note's summary a *list* row carries.
 *
 * Chosen as a ceiling on the response rather than as a line length. One row has room for fifty
 * characters or so, so no reader ever reaches this cut; what it bounds is a hundred-row list
 * against a summary whose length only the model decides. Postgres applies it with `left()`, so
 * the discarded text never becomes a row in a result set in the first place.
 */
export const NOTE_SUMMARY_LIMIT = 280

/**
 * A stored summary as a list row should carry it: trimmed, and null rather than empty.
 *
 * The one rule worth naming is the last: absent, null, `''` and `'   '` all answer null, because
 * a row either has something to say about the lecture or it has nothing, and `''` is a third
 * state that every client would then have to learn to disbelieve.
 */
function listSummary(value: string | null | undefined): string | null {
  const trimmed = (value ?? '').trim()
  return trimmed.length > 0 ? trimmed.slice(0, NOTE_SUMMARY_LIMIT) : null
}

/**
 * Summaries only — the library view shows dozens of captures and must not drag their full
 * transcripts across the wire. The detail endpoint fetches the text.
 *
 * Three queries rather than one join, and the count is the point. `LIMIT` applies to *rows*, and
 * a join against `notes` produces one row per note — so with multi-version notes (which this
 * branch introduced) a capture regenerated twice consumed three of the hundred before being
 * collapsed back to one entry. `hasNotes` stayed correct; the number of captures returned did
 * not, and the ones silently missing were at the far end of the list where nobody would notice.
 * Limiting the capture query alone and then asking two questions *about those ids* makes the
 * limit mean what it says. The follow-ups are keyed on a bounded id list, so they cost a single
 * index scan each and never grow with the number of note versions.
 *
 * The notes query answers two things at once — whether a capture has notes, and the newest one's
 * summary — which is why it is no longer a `SELECT DISTINCT` of ids. It selects the summary
 * already clipped by `left()`, so what crosses from Postgres is one short string per note
 * version and never a `sections` object; a capture's own notes are what the detail endpoint is
 * for.
 */
export async function listCaptures(
  db: Database,
  options: ListCaptureOptions = {},
): Promise<CaptureSummary[]> {
  // The null/absent distinction, on the read side. `'folderId' in options` rather than
  // `options.folderId ?? …`, because `null` is a *selection* here — "the unfiled ones" — and the
  // coalescing form would silently turn the library's Unfiled view into its All view. Same trap
  // and same answer as `updateCapture`; see `ListCaptureOptions`.
  const folderFilter = 'folderId' in options
    ? (options.folderId === null
        ? isNull(captures.folderId)
        : eq(captures.folderId, options.folderId as string))
    : undefined

  const rows = await db.select({
    id: captures.id,
    type: captures.type,
    title: captures.title,
    startedAt: captures.startedAt,
    durationSeconds: captures.durationSeconds,
    status: captures.status,
    folderId: captures.folderId,
  })
    .from(captures)
    .where(and(
      options.type ? eq(captures.type, options.type) : undefined,
      folderFilter,
    ))
    .orderBy(desc(captures.startedAt))
    .limit(options.limit ?? 100)

  if (rows.length === 0) return []
  const ids = rows.map((row) => row.id)

  // Newest first, and the first row seen for a capture wins — the same version `getCapture`
  // returns as `notes[0]` and the same one the phone reads as `latestNotes`. A row with no
  // summary still proves the capture *has* notes, so the set and the map are filled from
  // separate conditions rather than from one.
  const noted = new Set<string>()
  const summaries = new Map<string, string>()
  const noteRows = await db.select({
    captureId: notes.captureId,
    summary: sql<string | null>`left(${notes.sections} ->> 'summary', ${NOTE_SUMMARY_LIMIT})`,
  }).from(notes)
    .where(inArray(notes.captureId, ids))
    .orderBy(desc(notes.generatedAt))
  for (const row of noteRows) {
    noted.add(row.captureId)
    if (summaries.has(row.captureId)) continue
    const summary = listSummary(row.summary)
    if (summary) summaries.set(row.captureId, summary)
  }

  const failures = new Map<string, string>()
  const jobs = await db.select({
    captureId: noteJobs.captureId,
    status: noteJobs.status,
    lastError: noteJobs.lastError,
  }).from(noteJobs).where(inArray(noteJobs.captureId, ids))
  for (const job of jobs) {
    const message = describeNoteFailure(job)
    if (message) failures.set(job.captureId, message)
  }

  return rows.map((row) => ({
    id: row.id,
    type: row.type,
    title: row.title,
    startedAt: row.startedAt,
    durationSeconds: row.durationSeconds,
    status: row.status,
    hasNotes: noted.has(row.id),
    noteFailure: failures.get(row.id) ?? null,
    noteSummary: summaries.get(row.id) ?? null,
    folderId: row.folderId,
  }))
}

// Reuses the `CAPTURE_TYPES` declared above (with `CapturePayload`) as the runtime value to
// check a query string against — declaring it a second time here would redeclare the same
// block-scoped identifier and fail to compile.
export function isCaptureType(value: unknown): value is CapturePayload['type'] {
  return typeof value === 'string' && (CAPTURE_TYPES as readonly string[]).includes(value)
}

export async function getCapture(
  db: Database,
  id: string,
): Promise<CaptureDetail | null> {
  // A malformed id cannot name a capture, so this is "not found" rather than an error. Postgres
  // errors on a bad uuid literal rather than not matching it; see `isUuid`.
  if (!isUuid(id)) return null

  const [capture] = await db.select().from(captures).where(eq(captures.id, id)).limit(1)
  if (!capture) return null

  const [transcript] = await db.select().from(transcripts)
    .where(eq(transcripts.captureId, id)).limit(1)
  const marks = await db.select().from(bookmarks).where(eq(bookmarks.captureId, id))
  const noteRows = await db.select().from(notes)
    .where(eq(notes.captureId, id)).orderBy(desc(notes.generatedAt))
  const [job] = await db.select({
    status: noteJobs.status,
    lastError: noteJobs.lastError,
  }).from(noteJobs).where(eq(noteJobs.captureId, id)).limit(1)

  return {
    id: capture.id,
    type: capture.type,
    title: capture.title,
    startedAt: capture.startedAt,
    durationSeconds: capture.durationSeconds,
    status: capture.status,
    hasNotes: noteRows.length > 0,
    // The whole of finding 3's fix on the read side: a regeneration that failed leaves the
    // capture's notes, status and timestamps exactly as they were, so this field is the only
    // thing on the response that differs from the screen the user was already looking at.
    noteFailure: describeNoteFailure(job),
    // The detail already carries the summary inside `notes[0].sections`, so this is the same
    // sentence twice. It is here because `CaptureDetail extends CaptureSummary` and a field that
    // the list has and the detail quietly drops is a field a client cannot rely on: a screen
    // built on the list's row would read nil the moment it was handed a freshly fetched detail.
    noteSummary: listSummary(noteRows[0]?.sections?.summary),
    transcript: transcript
      ? { fullText: transcript.fullText, segments: transcript.segments, engine: transcript.engine }
      : null,
    bookmarks: marks.map((m) => ({ atMs: m.atMs, label: m.label })),
    notes: noteRows.map((n) => ({
      id: n.id, sections: n.sections, model: n.model, generatedAt: n.generatedAt,
    })),
    folderId: capture.folderId,
  }
}

/**
 * Delete a capture and everything that belongs to it. Returns whether a row was actually deleted,
 * so the route can 404 instead of reporting a deletion that did not happen.
 *
 * One statement, because there is nothing here to make atomic with anything else:
 * `transcripts`, `bookmarks`, `notes` and `note_jobs` all declare `onDelete: 'cascade'` on their
 * `capture_id`, so Postgres removes them as part of this same statement. That is asserted in
 * `tests/captureMutations.test.ts` rather than assumed — a cascade that was quietly dropped from
 * one of those tables would leave rows pointing at a capture that no longer exists, and the note
 * queue would keep working a job for a recording nobody can read.
 *
 * A note job for this capture may be `running` in another invocation at this very moment. That is
 * safe and deliberately not coordinated with here: the job row goes with the capture, so the
 * worker's next fenced write matches no row and it moves on. See the concurrency test in
 * `tests/captureMutations.test.ts` and `fencedUpdate` in `notes/job.ts`.
 */
export async function deleteCapture(db: Database, id: string): Promise<boolean> {
  if (!isUuid(id)) return false

  // The cascade also reaches the Drive export's tables: `export_items` and `capture_exports`
  // rows for this capture are deleted, and deleting its notes nulls `capture_exports.note_id`.
  // The export writes those rows in transactions that then wait on this capture (or its note)
  // for a foreign-key check, so the delete takes the export's per-user lock first, for every
  // user with such a row, and only then the capture (`withUsersFence` in `google/fence.ts`).
  // It is still the one statement described above; the transaction is only there for the locks.
  const reach = async (c: DbClient): Promise<Reach> => {
    const items = await c.selectDistinct({ userId: exportItems.userId }).from(exportItems)
      .where(eq(exportItems.captureId, id))
    const records = await c.selectDistinct({ userId: captureExports.userId }).from(captureExports)
      .where(eq(captureExports.captureId, id))
    return { userIds: [...items, ...records].map((r) => r.userId) }
  }
  const lockParent = async (tx: DbClient): Promise<void> => {
    await tx.select({ id: captures.id }).from(captures).where(eq(captures.id, id)).for('update')
  }
  return withUsersFence(db, reach, lockParent, async (tx) => {
    const [deleted] = await tx.delete(captures)
      .where(eq(captures.id, id))
      .returning({ id: captures.id })
    return !!deleted
  })
}

/**
 * What a `PATCH` may change about a capture.
 *
 * **Absent and `null` are different instructions for `folderId`, and conflating them loses the
 * user's filing.** Absent means "I am not saying anything about the folder" — a rename sends only
 * a title. `null` means "take this out of its folder". The natural-looking
 * `body.folderId ?? capture.folderId` collapses the two, so every rename would silently unfile the
 * recording it renamed, and nothing on the screen would say so until the user next opened the
 * folder and found it empty. `updateCapture` distinguishes them with `in`, and both directions are
 * tested.
 *
 * `title` has no such problem: there is no "no title", so absent is the only way to leave it alone
 * and an explicit null is simply invalid.
 */
export interface CaptureUpdate {
  title?: string
  folderId?: string | null
}

export type CaptureUpdateResult =
  | { ok: true; value: { id: string; title: string; folderId: string | null } }
  | { ok: false; error: 'not_found' | 'unknown_folder' }

/**
 * Validates a `PATCH` body, preserving the absent/null distinction described on `CaptureUpdate`:
 * a key is copied onto the result only if the body actually carried it.
 *
 * An empty or whitespace-only title is rejected rather than stored, because a recording with a
 * blank name is unfindable — it renders as an empty row the user cannot search for, tell apart
 * from its neighbours, or repair without remembering which one it was. Trimmed for the same
 * reason: " Lecture 4 " and "Lecture 4" must not sort as two different things. A body that
 * mentions neither field is rejected too; it is a request that cannot have been meant.
 */
export function parseCaptureUpdate(input: unknown): ParseResult<CaptureUpdate> {
  if (typeof input !== 'object' || input === null) {
    return { ok: false, error: 'body must be a JSON object' }
  }
  const body = input as Record<string, unknown>
  const patch: CaptureUpdate = {}

  if ('title' in body) {
    if (typeof body.title !== 'string' || !body.title.trim()) {
      return { ok: false, error: 'title must be a non-empty string' }
    }
    patch.title = body.title.trim()
  }

  if ('folderId' in body) {
    if (body.folderId !== null && !isUuid(body.folderId)) {
      return { ok: false, error: 'folderId must be a folder id, or null to unfile' }
    }
    patch.folderId = body.folderId as string | null
  }

  if (!('title' in patch) && !('folderId' in patch)) {
    return { ok: false, error: 'body must contain title or folderId' }
  }
  return { ok: true, value: patch }
}

/**
 * Apply a parsed patch. Renaming and filing are the same endpoint because they are the same
 * operation on the same row, and a client that does both at once should not have to make two
 * requests that can half-fail.
 *
 * The folder is checked to exist before the reference is stored, rather than letting the foreign
 * key raise: a dangling `folderId` is impossible either way, but a 400 that says which field was
 * wrong is something the phone can show a person, and a constraint violation is a 500 that it
 * cannot. The check and the write share a transaction, so the only way to lose that race is for
 * the folder to be deleted between the two statements — a single-user app, one statement wide —
 * and the foreign key is still what makes the outcome safe when it happens: the write fails, the
 * transaction rolls back, and no dangling reference is stored. The same reasoning `enqueueNoteJob`
 * applies to its own unfenced read-then-write.
 *
 * Returns the fields that can have changed rather than the whole capture. A rename must not drag a
 * 90-minute lecture's transcript back across the wire to confirm itself, and nothing else about
 * the capture moved — the caller is holding the rest already.
 */
export async function updateCapture(
  db: Database, id: string, patch: CaptureUpdate,
): Promise<CaptureUpdateResult> {
  if (!isUuid(id)) return { ok: false, error: 'not_found' }

  return db.transaction(async (tx) => {
    // `in`, not `??`. See `CaptureUpdate`: `folderId: null` is an instruction, not a missing value.
    const refiling = 'folderId' in patch
    const target = patch.folderId ?? null

    if (refiling && target !== null && !await folderExists(tx, target)) {
      return { ok: false, error: 'unknown_folder' } as const
    }

    const [row] = await tx.update(captures)
      .set({
        ...(patch.title === undefined ? {} : { title: patch.title }),
        // Spread conditionally rather than passing `folderId: undefined`, so that "leave it alone"
        // never reaches the query builder as a value it has to be trusted to drop.
        ...(refiling ? { folderId: target } : {}),
        updatedAt: new Date(),
      })
      .where(eq(captures.id, id))
      .returning({
        id: captures.id, title: captures.title, folderId: captures.folderId,
      })

    if (!row) return { ok: false, error: 'not_found' } as const
    return { ok: true, value: row } as const
  })
}
