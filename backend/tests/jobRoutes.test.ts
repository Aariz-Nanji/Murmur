import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { eq, sql } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices, captures, transcripts, noteJobs, notes } from '@/db/schema'
import { generateDeviceKey, hashDeviceKey } from '@/auth/deviceKey'
import { FakeNoteGenerator } from '@/notes/fake'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>
let key: string

/**
 * State the mock factories below close over. `vi.hoisted` because vitest lifts every `vi.mock`
 * call above the imports, so anything a factory reads has to exist up there too — and because
 * `missingGeneratorConfig` has to be a spy one test can flip to simulate an unconfigured
 * deployment.
 */
const stub = vi.hoisted(() => {
  /** Every callback the route handed to `after`, in the order it handed them over. */
  const afterTasks: (() => unknown)[] = []
  return {
    afterTasks,
    missingGeneratorConfig: vi.fn((): string | null => null),
    after: vi.fn((task: () => unknown) => { afterTasks.push(task) }),
  }
})

// The routes reach for the real database and the real generator; point both at test doubles.
const generator = new FakeNoteGenerator()
vi.mock('@/db/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/db/client')>()),
  getDb: () => db,
}))
vi.mock('@/notes/anthropic', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/notes/anthropic')>()),
  // Matches the GeneratorFactory shape: the drain calls this once per job, with that job's model.
  createNoteGenerator: () => generator,
  premiumModel: () => 'premium-model',
  missingGeneratorConfig: stub.missingGeneratorConfig,
}))
/**
 * `after` is not merely inconvenient outside a request scope — it throws ("`after` was called
 * outside a request scope"), because it looks the current request up in async-local storage and
 * finds nothing. So a handler called directly, as every route test here does, can neither run
 * the callback nor pretend it did. Capturing the callback instead lets the test assert both
 * halves honestly: that the route scheduled exactly one, and what that one does when run.
 */
vi.mock('next/server', async (importOriginal) => ({
  ...(await importOriginal<typeof import('next/server')>()),
  after: stub.after,
}))

const { POST: runJobs } = await import('@/app/api/jobs/run/route')
const { POST: regenerate } = await import('@/app/api/captures/[id]/notes/route')
const { POST: syncCaptureRoute } = await import('@/app/api/captures/route')

beforeEach(async () => {
  ;({ db, close } = await createTestDb())
  key = generateDeviceKey()
  await db.insert(devices).values({ name: 'phone', keyHash: hashDeviceKey(key) })
  stub.missingGeneratorConfig.mockReturnValue(null)
  stub.after.mockClear()
  stub.afterTasks.length = 0
})
afterEach(async () => { await close() })

function request(path: string, auth = true, body?: unknown): Request {
  return new Request(`https://example.test${path}`, {
    method: 'POST',
    headers: auth ? { authorization: `Bearer ${key}` } : {},
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  })
}

async function seedCapture(): Promise<string> {
  const [device] = await db.select().from(devices).limit(1)
  const [capture] = await db.insert(captures).values({
    clientId: '44444444-4444-4444-4444-444444444444',
    type: 'lecture', title: 'Cells', startedAt: new Date(),
    durationSeconds: 60, source: 'ios', deviceId: device.id, status: 'generating',
  }).returning()
  await db.insert(transcripts).values({
    captureId: capture.id, fullText: 'Cells make energy.',
    segments: [{ text: 'Cells make energy.', startMs: 0, endMs: 5000 }], engine: 'parakeet',
  })
  await db.insert(noteJobs).values({ captureId: capture.id })
  return capture.id
}

/**
 * The mocks are the whole foundation of this file: if one silently failed to apply, the routes
 * would talk to a real `getDb` (which throws without DATABASE_URL) or a real generator (which
 * would try to reach the network), and several tests below would be asserting on the wrong
 * thing entirely. Checked here rather than assumed.
 */
describe('the routes see the test doubles', () => {
  it('resolves the same mocked modules the routes import', async () => {
    const { getDb } = await import('@/db/client')
    const { createNoteGenerator, missingGeneratorConfig } = await import('@/notes/anthropic')
    const { after } = await import('next/server')

    expect(getDb()).toBe(db)                      // not a pg Pool
    expect(createNoteGenerator(null)).toBe(generator)
    expect(vi.isMockFunction(missingGeneratorConfig)).toBe(true)

    // And `after` is the capturing stub, not the real one — which would have thrown here.
    after(() => {})
    expect(stub.afterTasks).toHaveLength(1)
  })
})

describe('POST /api/jobs/run', () => {
  it('rejects an unauthenticated caller', async () => {
    expect((await runJobs(request('/api/jobs/run', false))).status).toBe(401)
  })

  it('drains pending work and reports what it did', async () => {
    const captureId = await seedCapture()
    const response = await runJobs(request('/api/jobs/run'))

    expect(response.status).toBe(200)
    expect(await response.json()).toMatchObject({ done: 1, failed: 0 })

    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('ready')
    // Written through the mocked `getDb`, so the notes landed in this test's database and
    // nowhere else — the behavioural half of the mock check above.
    expect(await db.select().from(notes).where(eq(notes.captureId, captureId))).toHaveLength(1)
  })

  it('is harmless when there is nothing to do', async () => {
    const response = await runJobs(request('/api/jobs/run'))
    expect(response.status).toBe(200)
    expect(await response.json()).toMatchObject({ steps: 0, done: 0 })
  })

  it('refuses before claiming anything when the deployment has no API key', async () => {
    stub.missingGeneratorConfig.mockReturnValue('ANTHROPIC_API_KEY')
    const captureId = await seedCapture()

    const response = await runJobs(request('/api/jobs/run'))

    expect(response.status).toBe(500)
    const body = await response.json()
    expect(body).toEqual({ error: 'not_configured', detail: 'ANTHROPIC_API_KEY is not set' })

    // The point of failing at the boundary: the queue is untouched. Discovering the missing key
    // inside the drain would leave this row `running` — unclaimable by anyone else for five
    // minutes — and would do it again on every poll.
    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('pending')
    expect(job.version).toBe(0)
  })
})

describe('POST /api/captures/:id/notes', () => {
  it('rejects an unauthenticated caller', async () => {
    const response = await regenerate(
      request('/api/captures/x/notes', false),
      { params: Promise.resolve({ id: 'x' }) },
    )
    expect(response.status).toBe(401)
  })

  it('404s a malformed id instead of erroring on the uuid column', async () => {
    const response = await regenerate(
      request('/api/captures/banana/notes'),
      { params: Promise.resolve({ id: 'banana' }) },
    )
    expect(response.status).toBe(404)
  })

  it('404s an id that names no capture', async () => {
    const response = await regenerate(
      request('/api/captures/55555555-5555-5555-5555-555555555555/notes'),
      { params: Promise.resolve({ id: '55555555-5555-5555-5555-555555555555' }) },
    )
    expect(response.status).toBe(404)
  })

  it('re-queues a capture that had given up, without destroying its existing notes', async () => {
    const captureId = await seedCapture()
    await db.insert(notes).values({
      captureId, sections: { summary: 'Old notes.' }, model: 'fake-model',
      promptVersion: 'notes-v0',
    })
    await db.update(captures)
      .set({ status: 'transcript_only' }).where(eq(captures.id, captureId))
    await db.update(noteJobs)
      .set({ status: 'failed', attempts: 3 }).where(eq(noteJobs.captureId, captureId))

    const response = await regenerate(
      request(`/api/captures/${captureId}/notes`),
      { params: Promise.resolve({ id: captureId }) },
    )

    expect(response.status).toBe(202)

    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('pending')
    expect(job.attempts).toBe(0)
    // A user-requested redo is the moment worth spending the premium model on.
    expect(job.model).toBe('premium-model')

    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('generating')

    // Versioned, not overwritten: the previous note must still be there.
    const noteRows = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(noteRows).toHaveLength(1)
  })

  it('queues the job and marks the capture as one write or neither', async () => {
    const captureId = await seedCapture()
    await db.update(captures)
      .set({ status: 'transcript_only' }).where(eq(captures.id, captureId))
    await db.update(noteJobs)
      .set({ status: 'failed', attempts: 3 }).where(eq(noteJobs.captureId, captureId))

    // "Queued" and "generating" are one fact stated twice, so neither may survive without the
    // other. The only way to observe that from outside the handler is to make the second write
    // fail: a check constraint that forbids exactly the status the route is about to set turns
    // the capture update into an error, with the enqueue already done inside the same statement
    // batch. Without the transaction the job would be left pending under a capture that still
    // reads `transcript_only`.
    await db.execute(sql`
      ALTER TABLE captures ADD CONSTRAINT no_generating CHECK (status <> 'generating')
    `)

    await expect(
      regenerate(
        request(`/api/captures/${captureId}/notes`),
        { params: Promise.resolve({ id: captureId }) },
      ),
    ).rejects.toThrow()

    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(job.status).toBe('failed')          // the enqueue rolled back with the update
    expect(job.attempts).toBe(3)
    expect(job.model).toBeNull()
    expect(capture.status).toBe('transcript_only')
  })
})

describe('POST /api/captures', () => {
  const payload = {
    clientId: '66666666-6666-6666-6666-666666666666',
    type: 'lecture',
    title: 'Mitochondria',
    startedAt: '2026-08-18T09:00:00.000Z',
    durationSeconds: 90,
    source: 'ios',
    transcript: {
      fullText: 'Cells make energy.',
      segments: [{ text: 'Cells make energy.', startMs: 0, endMs: 5000 }],
      engine: 'parakeet-tdt-v3',
    },
  }

  it('answers the phone first and schedules the drain for afterwards', async () => {
    const response = await syncCaptureRoute(request('/api/captures', true, payload))
    expect(response.status).toBe(201)
    const { id } = await response.json() as { id: string }

    // Nothing has generated yet — the response went out while the capture was still `generating`,
    // which is the whole point of deferring the drain.
    const [before] = await db.select().from(captures).where(eq(captures.id, id))
    expect(before.status).toBe('generating')
    expect(stub.afterTasks).toHaveLength(1)

    await stub.afterTasks[0]()

    const [afterwards] = await db.select().from(captures).where(eq(captures.id, id))
    expect(afterwards.status).toBe('ready')
    expect(await db.select().from(notes).where(eq(notes.captureId, id))).toHaveLength(1)
  })

  it('schedules nothing that would claim a job when there is no API key', async () => {
    stub.missingGeneratorConfig.mockReturnValue('ANTHROPIC_API_KEY')

    const response = await syncCaptureRoute(request('/api/captures', true, payload))
    expect(response.status).toBe(201)
    const { id } = await response.json() as { id: string }

    await stub.afterTasks[0]()

    // The sync itself still succeeded; only the eager generation was skipped, and the job is
    // left pending rather than claimed and stranded.
    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, id))
    expect(job.status).toBe('pending')
    expect(job.version).toBe(0)
  })

  it('still answers when there is no request scope for `after` to attach to', async () => {
    // `after` throws outside a request scope. A sync that has already committed must not become
    // a 500 the device will retry because scheduling the follow-up work failed.
    stub.after.mockImplementationOnce(() => {
      throw new Error('`after` was called outside a request scope.')
    })

    const response = await syncCaptureRoute(request('/api/captures', true, payload))
    expect(response.status).toBe(201)

    const [job] = await db.select().from(noteJobs)
    expect(job.status).toBe('pending')   // queued regardless; /api/jobs/run will pick it up
  })
})
