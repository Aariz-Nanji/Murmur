import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices, captures, transcripts, bookmarks, notes, noteJobs } from '@/db/schema'
import { generateDeviceKey, hashDeviceKey } from '@/auth/deviceKey'
import {
  parseCapturePayload, syncCapture, listCaptures, getCapture, isCaptureType,
  NOTE_SUMMARY_LIMIT,
} from '@/api/captures'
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

  it('drops a bookmark whose offset no client could decode, or no column could hold', () => {
    // Exactly the hardening `segments` got, applied to the field that was left behind.
    // `CaptureBookmark.atMs` is a non-optional Swift `Int` with identical exposure, so an
    // undecodable value fails the *whole* detail fetch on the device.
    //
    // And one failure segments cannot have: `bookmarks.at_ms` is a Postgres `integer`, 32-bit
    // signed, while segments live in jsonb. A value above 2^31−1 passes every "is this a sane
    // millisecond offset" check and then raises `integer out of range` inside `syncCapture`'s
    // transaction — which rolls back the *transcript* too, so the device gets a 500 and retries
    // the same payload forever. Dropping the bookmark turns a lost lecture into a lost marker.
    const unusable = [
      1e21, -1, 1.5, Number.MAX_VALUE, Number.MAX_SAFE_INTEGER, Infinity, NaN, '0', null,
      2_147_483_648,   // one past what the column can hold
    ]

    for (const bad of unusable) {
      const result = parseCapturePayload({
        ...validPayload,
        bookmarks: [{ atMs: bad, label: 'hostile' }],
      })
      expect(result.ok, `atMs ${String(bad)}`).toBe(true)
      if (!result.ok) return
      expect(result.value.bookmarks, `atMs ${String(bad)}`).toEqual([])
    }
  })

  it('keeps a bookmark right at the edge of what the column holds', () => {
    // The boundary belongs in the test, because an off-by-one here silently discards a real
    // bookmark rather than raising anything. 2^31−1 ms is a little under 25 days.
    const result = parseCapturePayload({
      ...validPayload,
      bookmarks: [
        { atMs: 0 },
        { atMs: 2_147_483_647, label: 'the last legal millisecond' },
      ],
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.bookmarks.map((b) => b.atMs)).toEqual([0, 2_147_483_647])
  })

  it('keeps the good bookmarks alongside a dropped one', () => {
    const result = parseCapturePayload({
      ...validPayload,
      bookmarks: [
        { atMs: 1_000, label: 'kept' },
        { atMs: 1e21, label: 'dropped' },
        { atMs: 2_000, label: 'also kept' },
      ],
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.bookmarks.map((b) => b.label)).toEqual(['kept', 'also kept'])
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

  it('gives the limit to captures, not to note versions', async () => {
    // The bug this replaces: the query left-joined `notes` to compute `hasNotes`, and `LIMIT`
    // counts *rows*. A capture regenerated twice therefore consumed three of the hundred before
    // being collapsed back to one entry — so a library of captures that had all been regenerated
    // returned a third of them, and the missing ones were at the far end of the list where
    // nobody would look. `hasNotes` stayed right the whole time, which is why this survived.
    for (let i = 0; i < 4; i += 1) {
      const parsed = parseCapturePayload({
        ...validPayload,
        clientId: `1111111${i}-1111-4111-8111-111111111111`,
        title: `Lecture ${i}`,
        startedAt: new Date(Date.UTC(2026, 7, 10 + i)).toISOString(),
      })
      if (!parsed.ok) throw new Error(parsed.error)
      const { id } = await syncCapture(db, deviceId, parsed.value)
      await db.insert(notes).values([
        { captureId: id, sections: { summary: 'v1' }, model: 'test', promptVersion: '1' },
        { captureId: id, sections: { summary: 'v2' }, model: 'test', promptVersion: '2' },
        { captureId: id, sections: { summary: 'v3' }, model: 'test', promptVersion: '3' },
      ])
    }

    const list = await listCaptures(db, { limit: 3 })

    // Three captures, not "three rows' worth of captures" — which with three versions each was
    // exactly one.
    expect(list).toHaveLength(3)
    expect(list.map((row) => row.title)).toEqual(['Lecture 3', 'Lecture 2', 'Lecture 1'])
    expect(list.every((row) => row.hasNotes)).toBe(true)
  })

  it('carries the reason a capture gave up on notes', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)
    await db.update(noteJobs)
      .set({ status: 'failed', lastError: 'declined (safety)' })
      .where(eq(noteJobs.captureId, id))

    const [row] = await listCaptures(db)

    // Without this field the row is identical to a capture nobody ever asked to regenerate.
    expect(row.noteFailure).toBeTruthy()
    // And it is a sentence, not the stored operator text.
    expect(row.noteFailure).not.toContain('declined (safety)')
  })

  it('says nothing about note failure for a job that has not failed', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    await syncCapture(db, deviceId, parsed.value)

    const [row] = await listCaptures(db)
    expect(row.noteFailure).toBeNull()
  })

  it('carries the newest note version\'s summary, so a row can say what the lecture was', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)

    // Explicit timestamps rather than two `defaultNow()` inserts: notes are versioned, the list
    // promises the newest one, and rows written in the same statement share a timestamp to the
    // microsecond — which would make this pass or fail on the order Postgres happened to return.
    await db.insert(notes).values([
      {
        captureId: id, model: 'test', promptVersion: '1',
        generatedAt: new Date('2026-08-18T10:00:00Z'),
        sections: { summary: 'An older reading of stereochemistry.' },
      },
      {
        captureId: id, model: 'test', promptVersion: '2',
        generatedAt: new Date('2026-08-18T11:00:00Z'),
        sections: { summary: 'Chirality, and why a mirror image is a different molecule.' },
      },
    ])

    const [row] = await listCaptures(db)
    expect(row.noteSummary).toBe('Chirality, and why a mirror image is a different molecule.')
  })

  it('answers null, not an empty string, for a capture with no notes', async () => {
    // The distinction this codebase has been bitten by three times. Null is "there is no note
    // yet", which is every capture for the first minutes of its life; `''` would be a claim that
    // a note exists and summarises to nothing, and the client draws those two differently.
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    await syncCapture(db, deviceId, parsed.value)

    const [row] = await listCaptures(db)
    expect(row.hasNotes).toBe(false)
    expect(row.noteSummary).toBeNull()
    expect(row.noteSummary).not.toBe('')
  })

  it('answers null for a note whose summary is missing or blank, and still says it has notes', async () => {
    // A note shaped by a template that emits no summary — `validateNoteSections` drops an empty
    // one rather than storing it — must not be mistaken for a capture with no notes at all. The
    // regenerate button and the "notes haven't been written yet" state both read `hasNotes`.
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)
    await db.insert(notes).values([
      { captureId: id, model: 'test', promptVersion: '1', sections: { keyPoints: ['Chirality'] } },
    ])

    const [withoutKey] = await listCaptures(db)
    expect(withoutKey.hasNotes).toBe(true)
    expect(withoutKey.noteSummary).toBeNull()

    await db.update(notes).set({ sections: { summary: '   ' } }).where(eq(notes.captureId, id))

    const [blank] = await listCaptures(db)
    expect(blank.noteSummary).toBeNull()
  })

  it('clips a long summary rather than letting one row set the size of the response', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)
    const long = 'Stereochemistry. '.repeat(100)
    await db.insert(notes).values([
      { captureId: id, model: 'test', promptVersion: '1', sections: { summary: long } },
    ])

    const [row] = await listCaptures(db)
    expect(row.noteSummary).toHaveLength(NOTE_SUMMARY_LIMIT)
    expect(long.startsWith(row.noteSummary!)).toBe(true)
  })

  it('leaves the sections and the transcript where they are', async () => {
    // The whole point of the field: the list gained a sentence, not a note. A list row carrying
    // `sections` would be the detail endpoint with extra steps, and a hundred of them would carry
    // a hundred lectures' worth of notes to draw a hundred lines of text.
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)
    await db.insert(notes).values([
      { captureId: id, model: 'test', promptVersion: '1', sections: { summary: 'Chirality.' } },
    ])

    const [row] = await listCaptures(db)
    expect(Object.keys(row).sort()).toEqual([
      'durationSeconds', 'folderId', 'hasNotes', 'id', 'noteFailure', 'noteSummary',
      'startedAt', 'status', 'title', 'type',
    ])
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

  it('tells the device that a regeneration failed, over an otherwise unchanged capture', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)
    await db.insert(notes).values({
      captureId: id, sections: { summary: 'Perfectly good notes.' },
      model: 'gpt-5.6-luna', promptVersion: 'notes-v1',
    })
    await db.update(captures).set({ status: 'ready' }).where(eq(captures.id, id))
    await db.update(noteJobs)
      .set({ status: 'failed', attempts: 3, lastError: 'response failed (server_error)' })
      .where(eq(noteJobs.captureId, id))

    const detail = await getCapture(db, id)

    // Everything else on this response is byte-for-byte what it was before the user pressed
    // regenerate — the status, the note, its model, its timestamp. That is precisely why a
    // failed regeneration was invisible, and why this one field is the entire fix on the read
    // side.
    expect(detail?.status).toBe('ready')
    expect(detail?.notes).toHaveLength(1)
    expect(detail?.noteFailure).toBeTruthy()
    expect(detail?.noteFailure).not.toContain('server_error')
  })

  it('reports no failure for a capture whose job is still running', async () => {
    const parsed = parseCapturePayload(validPayload)
    if (!parsed.ok) throw new Error(parsed.error)
    const { id } = await syncCapture(db, deviceId, parsed.value)
    await db.update(noteJobs)
      .set({ status: 'running', lastError: 'a blip that was recovered from' })
      .where(eq(noteJobs.captureId, id))

    // `last_error` survives a recovered retry, so keying off its presence rather than off the
    // job's status would report a failure to a user whose notes are on their way.
    expect((await getCapture(db, id))?.noteFailure).toBeNull()
  })
})
