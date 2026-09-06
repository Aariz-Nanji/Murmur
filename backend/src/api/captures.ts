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
