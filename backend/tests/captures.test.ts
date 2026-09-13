import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices, captures, transcripts, bookmarks, notes, noteJobs } from '@/db/schema'
import { generateDeviceKey, hashDeviceKey } from '@/auth/deviceKey'
import { parseCapturePayload, syncCapture, listCaptures, getCapture, isCaptureType } from '@/api/captures'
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

  it('drops a segment whose timestamp no client could decode', () => {
    // Segments are stored as jsonb and handed straight back to the device, where
    // `TranscriptSegment.startMs` is a non-optional Swift `Int`. A value outside that range —
    // `1e21` serialises as `1e+21` — makes decoding the *whole* capture throw, so the detail
    // screen renders its error state with no transcript and no notes at all. That is strictly
    // worse than the missing segment dropping it costs.
    const unusable = [1e21, -1, 1.5, Number.MAX_VALUE, Number.MAX_SAFE_INTEGER + 2, Infinity, NaN, '0', null]

    for (const bad of unusable) {
      const onStart = parseCapturePayload({
        ...validPayload,
        transcript: {
          ...validPayload.transcript,
          segments: [{ text: 'hostile', startMs: bad, endMs: 100 }],
        },
      })
      const onEnd = parseCapturePayload({
        ...validPayload,
        transcript: {
          ...validPayload.transcript,
          segments: [{ text: 'hostile', startMs: 0, endMs: bad }],
        },
      })

      // Dropped, not rejected: the device cannot re-run the recogniser, so losing one segment
      // beats refusing a recording the user can never send again.
      expect(onStart.ok, `startMs ${String(bad)}`).toBe(true)
      expect(onEnd.ok, `endMs ${String(bad)}`).toBe(true)
      if (!onStart.ok || !onEnd.ok) return
      expect(onStart.value.transcript.segments, `startMs ${String(bad)}`).toEqual([])
      expect(onEnd.value.transcript.segments, `endMs ${String(bad)}`).toEqual([])
      // The transcript text itself is kept, which is why `chunkTranscript` has to budget its
      // no-segment fallback.
      expect(onStart.value.transcript.fullText).toBe('Today we cover stereochemistry.')
    }
  })

  it('keeps the good segments alongside a dropped one', () => {
    const result = parseCapturePayload({
      ...validPayload,
      transcript: {
        ...validPayload.transcript,
        segments: [
          { text: 'kept', startMs: 0, endMs: 1000 },
          { text: 'dropped', startMs: 1e21, endMs: 2000 },
          { text: 'also kept', startMs: 2000, endMs: 3000 },
        ],
      },
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.transcript.segments.map((s) => s.text)).toEqual(['kept', 'also kept'])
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

  it('rolls back the whole sync when a later write fails', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)

    // `at_ms` is int4. A value past its range fails at the *last* write in the transaction,
    // after the capture and transcript rows have already been inserted — which is exactly the
    // shape of the bug this guards against. Without the transaction a capture would survive
    // with no transcript: a sync that reports success while having silently lost the recording.
    const doomed = {
      ...parsed.value,
      bookmarks: [{ atMs: 9_999_999_999, label: 'out of int4 range' }],
    }

    await expect(syncCapture(db, deviceId, doomed)).rejects.toThrow()

    expect(await db.select().from(captures)).toHaveLength(0)
    expect(await db.select().from(transcripts)).toHaveLength(0)
    expect(await db.select().from(bookmarks)).toHaveLength(0)
  })

  it('queues exactly one pending note job for the capture', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)

    // A capture can never be left in `generating` with no job that will ever move it out of
    // that state — the enqueue happens inside the same transaction as the transcript write.
    const jobs = await db.select().from(noteJobs).where(eq(noteJobs.captureId, id))
    expect(jobs).toHaveLength(1)
    expect(jobs[0].status).toBe('pending')
  })

  it('resets the note job to pending on a resend rather than adding a second one', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)

    // Simulate the job having progressed (or failed) before the device resends the same
    // capture, e.g. after a corrected transcript.
    await db.update(noteJobs)
      .set({ status: 'done', attempts: 2 })
      .where(eq(noteJobs.captureId, id))

    await syncCapture(db, deviceId, parsed.value)

    const jobs = await db.select().from(noteJobs).where(eq(noteJobs.captureId, id))
    expect(jobs).toHaveLength(1)
    expect(jobs[0].status).toBe('pending')
    expect(jobs[0].attempts).toBe(0)
  })
})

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

  it('lists a capture once even when it has several note versions', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)

    // Notes are versioned rather than overwritten — regeneration inserts a new row — so a
    // capture with two versions is normal, not a corruption. The list query joins to notes to
    // compute `hasNotes`, which fans one capture into one row per note; without the dedup the
    // user's library would show the same lecture twice.
    await db.insert(notes).values([
      { captureId: id, sections: { summary: 'v1' }, model: 'test', promptVersion: '1' },
      { captureId: id, sections: { summary: 'v2' }, model: 'test', promptVersion: '2' },
    ])

    const list = await listCaptures(db)
    expect(list).toHaveLength(1)
    expect(list[0].hasNotes).toBe(true)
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
