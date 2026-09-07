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
})
