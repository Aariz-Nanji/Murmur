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
      // @ts-expect-error `podcast` is not in the capture_type enum. TypeScript reports the
      // mismatch against the whole object literal rather than the offending property, so the
      // directive has to sit here rather than on the `type` line. Silencing the compiler is
      // the point: the test proves *Postgres* rejects the value, not merely that tsc would.
      clientId: '55555555-5555-5555-5555-555555555555',
      type: 'podcast',
      title: 'x', startedAt: new Date(), durationSeconds: 1, source: 'ios',
    })).rejects.toThrow()
  })
})
