import { eq, desc, and } from 'drizzle-orm'
import { captures, transcripts, bookmarks, notes } from '@/db/schema'
import type { Database } from '@/db/client'
import type { TranscriptSegment } from '@/db/types'
import { enqueueNoteJob } from '@/notes/job'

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

    // Inside the same transaction as the transcript write, so a capture can never be left in
    // `generating` with no job that will ever move it out of that state. `enqueueNoteJob`
    // takes `DbClient` rather than `Database`, so `tx` — Drizzle's transaction handle — is
    // accepted directly here with no cast.
    await enqueueNoteJob(tx, captureId)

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

// Reuses the `CAPTURE_TYPES` declared above (with `CapturePayload`) as the runtime value to
// check a query string against — declaring it a second time here would redeclare the same
// block-scoped identifier and fail to compile.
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
