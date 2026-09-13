import { describe, it, expect, beforeAll, afterAll } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices, captures, noteJobs } from '@/db/schema'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeAll(async () => { ({ db, close } = await createTestDb()) })
afterAll(async () => { await close() })

async function makeCapture(clientId: string): Promise<string> {
  const [device] = await db.insert(devices)
    .values({ name: 'test', keyHash: 'hash-' + clientId }).returning()
  const [capture] = await db.insert(captures).values({
    clientId,
    type: 'lecture',
    title: 'Test',
    startedAt: new Date(),
    durationSeconds: 60,
    source: 'ios',
    deviceId: device.id,
  }).returning()
  return capture.id
}

describe('note_jobs', () => {
  it('defaults a new job to pending, zero attempts, due immediately', async () => {
    const captureId = await makeCapture('11111111-1111-1111-1111-111111111111')
    const [job] = await db.insert(noteJobs).values({ captureId }).returning()

    expect(job.status).toBe('pending')
    expect(job.attempts).toBe(0)
    expect(job.chunksTotal).toBe(0)
    expect(job.chunkSummaries).toEqual([])
    expect(job.lastError).toBeNull()
    // Null means "whatever the configured default is when this runs", not a frozen copy of
    // today's default — so changing the env var changes queued work too.
    expect(job.model).toBeNull()
    expect(job.nextAttemptAt.getTime()).toBeLessThanOrEqual(Date.now() + 1000)
    // The optimistic-concurrency token starts at zero, so a row inserted without one (this test,
    // a seed script, an operator requeue) is still fenceable rather than permanently stuck.
    expect(job.version).toBe(0)
  })

  it('can pin a job to a specific model', async () => {
    const captureId = await makeCapture('44444444-4444-4444-4444-444444444444')
    const [job] = await db.insert(noteJobs)
      .values({ captureId, model: 'claude-opus-5' }).returning()

    expect(job.model).toBe('claude-opus-5')
  })

  it('allows at most one job per capture', async () => {
    const captureId = await makeCapture('22222222-2222-2222-2222-222222222222')
    await db.insert(noteJobs).values({ captureId })
    await expect(db.insert(noteJobs).values({ captureId })).rejects.toThrow()
  })

  it('deletes the job when its capture is deleted', async () => {
    const captureId = await makeCapture('33333333-3333-3333-3333-333333333333')
    await db.insert(noteJobs).values({ captureId })
    await db.delete(captures).where(eq(captures.id, captureId))

    const rows = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(rows).toHaveLength(0)
  })
})
