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
vi.mock('@/notes/factory', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/notes/factory')>()),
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
    const { createNoteGenerator, missingGeneratorConfig } = await import('@/notes/factory')
    const { after } = await import('next/server')

    expect(getDb()).toBe(db)                      // not a pg Pool
    expect(createNoteGenerator(null, 'automatic')).toBe(generator)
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
    stub.missingGeneratorConfig.mockReturnValue('ANTHROPIC_API_KEY is not set')
    const captureId = await seedCapture()

    const response = await runJobs(request('/api/jobs/run'))

    // 503, not 500: the deployment is incomplete, nothing is broken.
    expect(response.status).toBe(503)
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

  it('does not throw away a part-finished job, and says it did not', async () => {
    // The finding, end to end through the route. Six chunks in on a 90-minute lecture means six
    // model calls already billed and banked on the row; the old handler cleared them
    // unconditionally and re-pinned the job to the premium model, so the single most likely
    // user action — pressing the button again because nothing on screen had changed — cost the
    // most it possibly could and started over.
    const captureId = await seedCapture()
    const banked = [
      { index: 0, startMs: 0, endMs: 30_000, summary: 'one', points: ['a'] },
      { index: 1, startMs: 30_000, endMs: 60_000, summary: 'two', points: ['b'] },
    ]
    await db.update(noteJobs)
      .set({ status: 'running', chunksTotal: 6, chunkSummaries: banked, model: 'cheap-model' })
      .where(eq(noteJobs.captureId, captureId))

    const response = await regenerate(
      request(`/api/captures/${captureId}/notes`),
      { params: Promise.resolve({ id: captureId }) },
    )

    // 202 and `queued: true`: from the caller's point of view the request was accepted and
    // notes are on their way, which is true. `alreadyRunning` is what stops the phone from
    // claiming it queued something on a stronger model when it did not.
    expect(response.status).toBe(202)
    expect(await response.json())
      .toEqual({ queued: true, alreadyRunning: true, model: 'cheap-model' })

    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.chunkSummaries).toEqual(banked)
    expect(job.chunksTotal).toBe(6)
    expect(job.model).toBe('cheap-model')     // not silently upgraded
    expect(job.status).toBe('running')        // and not knocked back to pending underneath a worker
  })

  it('still queues a premium job when the previous one finished', async () => {
    const captureId = await seedCapture()
    await db.update(noteJobs).set({ status: 'done' }).where(eq(noteJobs.captureId, captureId))

    const response = await regenerate(
      request(`/api/captures/${captureId}/notes`),
      { params: Promise.resolve({ id: captureId }) },
    )

    expect(response.status).toBe(202)
    expect(await response.json())
      .toEqual({ queued: true, alreadyRunning: false, model: 'premium-model' })

    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('pending')
    expect(job.model).toBe('premium-model')
    // The other half of "with a better model": the path, which is what decides the effort level
    // the worker will send (`EFFORT_BY_PROFILE`, src/notes/generator.ts). Asserted separately
    // from `model` because the route sets them separately and on purpose — a deployment whose
    // premium model equals its automatic one still gets a genuinely different generation here.
    expect(job.profile).toBe('premium')
  })

  it('refuses, and queues nothing, when the premium provider has no key', async () => {
    // The regenerate path can be unconfigured while the automatic path is fine — two providers,
    // two keys, and `missingGeneratorConfig()` with no argument truthfully reports an
    // OpenAI-only deployment as ready. So this route asks about the premium model *by name*, and
    // it is the only place that can refuse a regenerate before a job exists.
    stub.missingGeneratorConfig.mockReturnValue('ANTHROPIC_API_KEY is not set')
    const captureId = await seedCapture()
    await db.update(captures)
      .set({ status: 'transcript_only' }).where(eq(captures.id, captureId))
    await db.update(noteJobs)
      .set({ status: 'failed', attempts: 3, model: null }).where(eq(noteJobs.captureId, captureId))

    const response = await regenerate(
      request(`/api/captures/${captureId}/notes`),
      { params: Promise.resolve({ id: captureId }) },
    )

    // 503, not 500: the deployment is incomplete, nothing is broken.
    expect(response.status).toBe(503)
    expect(await response.json())
      .toEqual({ error: 'not_configured', detail: 'ANTHROPIC_API_KEY is not set' })

    // The assertion that actually matters. A 503 that still queued the job would be worse than
    // no check at all: the caller is told the request was refused while a job pinned to a
    // provider no worker can build a client for sits in the queue, failing every drain that
    // picks it up. The row must be exactly as it was.
    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, captureId))
    expect(job.status).toBe('failed')
    expect(job.attempts).toBe(3)
    expect(job.model).toBeNull()          // not repinned to the premium model
    expect(job.version).toBe(0)           // no write of any kind landed

    // …and the capture was not flipped to `generating`, which would have the phone show a
    // regeneration in progress that nothing will ever perform.
    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('transcript_only')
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

  it('says so, and claims nothing, when there is no API key', async () => {
    stub.missingGeneratorConfig.mockReturnValue('ANTHROPIC_API_KEY is not set')
    const logged = vi.spyOn(console, 'error').mockImplementation(() => {})

    const response = await syncCaptureRoute(request('/api/captures', true, payload))
    expect(response.status).toBe(201)
    const { id } = await response.json() as { id: string }

    await stub.afterTasks[0]()

    // The sync itself still succeeded; only the eager generation was skipped, and the job is
    // left pending rather than claimed and stranded.
    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, id))
    expect(job.status).toBe('pending')
    expect(job.version).toBe(0)

    // Skipping generation on every single sync is not something to do quietly. The name of the
    // variable, never a value.
    expect(logged).toHaveBeenCalledWith(
      'skipping the post-sync note drain: ANTHROPIC_API_KEY is not set',
    )
    logged.mockRestore()
  })

  it('still resets an in-flight job, because the transcript it was working on has changed', async () => {
    // The other half of the distinction, through the route that has to keep it. A regenerate
    // must not clear banked chunk summaries; a re-sync must. The summaries on this row describe
    // the transcript `syncCapture` just deleted and rewrote, so keeping them would synthesise a
    // lecture the user no longer has.
    const first = await syncCaptureRoute(request('/api/captures', true, payload))
    const { id } = await first.json() as { id: string }
    await db.update(noteJobs)
      .set({
        status: 'running',
        chunksTotal: 4,
        chunkSummaries: [
          { index: 0, startMs: 0, endMs: 1_000, summary: 'about the old transcript', points: [] },
        ],
      })
      .where(eq(noteJobs.captureId, id))

    const resend = await syncCaptureRoute(request('/api/captures', true, {
      ...payload,
      transcript: { ...payload.transcript, fullText: 'A corrected transcript.' },
    }))
    expect(resend.status).toBe(200)   // idempotent on clientId

    const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, id))
    expect(job.status).toBe('pending')
    expect(job.chunkSummaries).toEqual([])
    expect(job.chunksTotal).toBe(0)
  })

  it('resets a premium regeneration back to the automatic path when the transcript changes',
    async () => {
      // A re-sync invalidates the notes the user was dissatisfied with, so it invalidates the
      // premium regeneration they asked for of them too. Leaving `profile` at `premium` would
      // silently run every future automatic pass on this capture — including ones triggered by
      // nothing more than a corrected transcript — on the premium path's terms, which is the
      // expensive direction for a stale field to fail in whenever that row is above the other.
      const first = await syncCaptureRoute(request('/api/captures', true, payload))
      const { id } = await first.json() as { id: string }
      // The sync left a pending job, and a regenerate deliberately leaves one of those alone; the
      // case this test is about starts from a *finished* generation the user disliked.
      await db.update(noteJobs).set({ status: 'done' }).where(eq(noteJobs.captureId, id))

      await regenerate(
        request(`/api/captures/${id}/notes`),
        { params: Promise.resolve({ id }) },
      )
      const [queued] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, id))
      expect(queued.profile).toBe('premium')
      expect(queued.model).toBe('premium-model')

      await syncCaptureRoute(request('/api/captures', true, {
        ...payload,
        transcript: { ...payload.transcript, fullText: 'A corrected transcript.' },
      }))

      const [job] = await db.select().from(noteJobs).where(eq(noteJobs.captureId, id))
      // Both pins cleared together, by the same reset, for the same reason.
      expect(job.profile).toBe('automatic')
      expect(job.model).toBeNull()
    })

  it('lets a failing drain escape the callback, so Next reports it', async () => {
    const response = await syncCaptureRoute(request('/api/captures', true, payload))
    expect(response.status).toBe(201)

    // Whatever the drain trips over — a pool at its connection limit is the realistic one — has
    // to reach somebody. Next wraps an `after` callback and `console.error`s what it throws, so
    // the callback's job is to not swallow it: a catch here would turn "too many clients" into
    // captures stuck in `generating` with nothing on the server to say why.
    await db.execute(sql`DROP TABLE note_jobs CASCADE`)

    await expect(stub.afterTasks[0]()).rejects.toThrow(/note_jobs/)
  })

  it('still answers when there is no request scope for `after` to attach to', async () => {
    // E468, the one expected failure: a handler called directly, as these tests do. A sync that
    // has already committed must not become a 500 the device will retry because scheduling the
    // follow-up work failed — and this one is routine, so it is not worth logging.
    const logged = vi.spyOn(console, 'error').mockImplementation(() => {})
    stub.after.mockImplementationOnce(() => {
      throw Object.defineProperty(
        new Error('`after` was called outside a request scope.'),
        '__NEXT_ERROR_CODE', { value: 'E468', enumerable: false },
      )
    })

    const response = await syncCaptureRoute(request('/api/captures', true, payload))
    expect(response.status).toBe(201)

    const [job] = await db.select().from(noteJobs)
    expect(job.status).toBe('pending')   // queued regardless; /api/jobs/run will pick it up
    expect(logged).not.toHaveBeenCalled()
    logged.mockRestore()
  })

  it('reports the other reasons `after` can fail instead of treating them as routine', async () => {
    // E91 — `waitUntil` is unavailable on this runtime — means eager generation is off for every
    // sync, forever. Indistinguishable from E468 to a bare `catch {}`, which is why this is
    // checked by error code rather than by "something threw".
    const logged = vi.spyOn(console, 'error').mockImplementation(() => {})
    stub.after.mockImplementationOnce(() => {
      throw Object.defineProperty(
        new Error('`after()` will not work correctly, because `waitUntil` is not available in the current environment.'),
        '__NEXT_ERROR_CODE', { value: 'E91', enumerable: false },
      )
    })

    const response = await syncCaptureRoute(request('/api/captures', true, payload))

    // Still a 201: the capture is committed, and failing the request would have the device
    // retry a write that succeeded.
    expect(response.status).toBe(201)
    expect(logged).toHaveBeenCalledWith(
      'could not schedule the post-sync note drain:',
      expect.objectContaining({ message: expect.stringContaining('waitUntil') }),
    )
    logged.mockRestore()
  })
})

describe('vercel.json', () => {
  it('declares no cron on a POST-only, device-authenticated endpoint', async () => {
    // A cron here provably could not work: Vercel crons issue `GET` and this route exports only
    // `POST` (405), and it is device-authenticated anyway (401). Shipping it bought one expected
    // error a day in the logs, which is how people learn to stop reading logs. If a `GET` that
    // accepts `Bearer $CRON_SECRET` is ever added, delete this test along with the reasoning in
    // backend/README.md — until then it is what keeps the entry from drifting back in.
    const { readFileSync } = await import('node:fs')
    const config = JSON.parse(readFileSync('vercel.json', 'utf8')) as Record<string, unknown>
    const { GET } = await import('@/app/api/jobs/run/route') as Record<string, unknown>

    expect(config.crons).toBeUndefined()
    expect(GET).toBeUndefined()
  })
})

describe('the timing constants hang together', () => {
  // The chain written out on `REQUEST_TIMEOUT_MS` in notes/anthropic.ts, asserted rather than
  // described, because six constants in five files drift silently otherwise. Each `it` below is
  // one link, so a failure names which link broke rather than "the timing test".
  //
  // Since 2026-09-17 the chain has two branches — `MAX_GENERATION_MS` and `MAX_STEP_MS` are one
  // number per `GenerationProfile` — so the links that are true of every path iterate over
  // `GENERATION_PROFILES` and the ones that are true of only one say which and why. The three that
  // are genuinely about the *difference* between the paths are new: that the premium budget
  // exceeds the automatic one, that it is far larger than any emission this pipeline has actually
  // been observed to make, and that it is deliberately *smaller* than a full-token-cap call would
  // need — a gap this platform cannot close and which is asserted so that nobody meets it as a
  // surprise.

  const COLD_START_MS = 5_000
  const FLUSH_MARGIN_MS = 5_000

  it('spends the whole function ceiling and no more than the whole function ceiling', async () => {
    const { maxDuration } = await import('@/app/api/jobs/run/route')
    const { DRAIN_BUDGET_MS } = await import('@/notes/job')

    // Equality, not an inequality. A `<=` passes with `maxDuration` raised to 300 and the drain
    // budget left at Hobby's 50,000 — the exact half-migration this whole retune exists to
    // prevent — and it passes just as happily with the budget left too large for a lowered
    // ceiling. The reserve is 5s of cold start (module init and pool construction, before the
    // handler's clock starts) and 5s of margin (response flush, platform overhead, clock skew).
    expect(DRAIN_BUDGET_MS).toBe(maxDuration * 1_000 - COLD_START_MS - FLUSH_MARGIN_MS)
  })

  it('puts both routes that drain the queue under the same ceiling', async () => {
    // `/api/captures` runs its drain in `after()`, inside the same invocation and so under its
    // own `maxDuration`. If the two disagree, `DRAIN_BUDGET_MS` is derived from one of them and
    // lethal on the other — and the failure is invisible until a sync is killed mid-step.
    const { maxDuration: jobs } = await import('@/app/api/jobs/run/route')
    const { maxDuration: captures } = await import('@/app/api/captures/route')
    expect(captures).toBe(jobs)
  })

  it('costs a step exactly one model call plus one step of database round trips, on every path',
    async () => {
      const { MAX_STEP_MS, STEP_DB_OVERHEAD_MS } = await import('@/notes/job')
      const { MAX_GENERATION_MS, GENERATION_PROFILES } = await import('@/notes/generator')

      // Iterated rather than spelled out per path, so a third profile is covered the day it is
      // added rather than the day somebody remembers this file exists.
      for (const profile of GENERATION_PROFILES) {
        expect(MAX_STEP_MS[profile], profile)
          .toBe(MAX_GENERATION_MS[profile] + STEP_DB_OVERHEAD_MS)
      }
    })

  it('gives a user-requested regeneration a longer budget than the automatic pass', async () => {
    const { MAX_GENERATION_MS } = await import('@/notes/generator')
    const { MAX_STEP_MS } = await import('@/notes/job')

    // The point of the split, asserted as a relationship rather than as two numbers. On
    // 2026-09-17 a live regenerate on `gpt-5.5-pro` came back `Request timed out.` because both
    // paths shared the automatic pass's 90,000ms — a budget measured on a different model, for a
    // pass that runs on every recording, inherited by a path that runs when somebody taps. The
    // automatic pass must stay tight (every second here is thrown away as throughput, see the
    // steps-per-invocation test below) and the premium path must be allowed to be slow.
    //
    // Strictly greater, both levels: a change that made them equal again would restore exactly the
    // failure, and would do it silently.
    expect(MAX_GENERATION_MS.premium).toBeGreaterThan(MAX_GENERATION_MS.automatic)
    expect(MAX_STEP_MS.premium).toBeGreaterThan(MAX_STEP_MS.automatic)
  })

  // The emission arithmetic both premium tests below share. Every number is a measurement with a
  // date, or it says that it is not one.
  //
  // The slowest emission rate ever measured on this pipeline, rounded down: claude-opus-5 wrote
  // 1,646 output tokens in 19.2s (85.7 t/s, `summariseChunk` on a full chunk, `pnpm smoke:notes`
  // 2026-09-16). Every other observation is faster — gpt-5.6-luna 115 and 121 t/s, the same model
  // at `max` effort 87 t/s, claude-sonnet-5 97 t/s — and the clustering is the long-standing
  // finding that latency here is output-bound at roughly 100 t/s on both providers.
  const SLOWEST_TOKENS_PER_SECOND = 85
  // Connection setup, prompt prefill and time to first token. The largest overhead on record is
  // ~2.5s (opus's small probe: 14.7s for 1,047 tokens, of which 12.2s is emission at the rate
  // above). Four times that.
  const CONNECTION_OVERHEAD_MS = 10_000

  it('funds the premium path far past every emission this pipeline has actually made', async () => {
    const { MAX_GENERATION_MS } = await import('@/notes/generator')
    const { MAX_TOKENS } = await import('@/notes/anthropic')
    const { MAX_OUTPUT_TOKENS } = await import('@/notes/openai')

    // The premium budget is not a measurement — the configured premium model has never been timed,
    // and `pnpm smoke:notes` costs the owner real money. Nor is it derived from the providers'
    // token cap; the test below says why that derivation is impossible on this platform. What is
    // left, and what is asserted here, is the only defensible claim about a chosen number: that it
    // is far larger than anything this pipeline has been *observed* to need.

    // Both providers must cap at the same number, or every sentence in the chain comments about
    // "the largest call the pipeline can make" has two answers depending on which provider ran,
    // and a reader reasons about the budget from whichever file they happened to open.
    expect(MAX_OUTPUT_TOKENS).toBe(MAX_TOKENS)

    // The largest number of output tokens any call here has ever actually emitted: gpt-5.6-luna
    // `singlePass` at effort `max`, `in=4,002 out=8,225` (`pnpm smoke:notes` 2026-09-16). The
    // strictest bar available, and deliberately so: `max` is a level this pipeline does not ship,
    // and the largest emission recorded below it is 5,492 (claude-sonnet-5 `singlePass` at effort
    // `high`, 2026-09-14). Neither was measured on the premium model — nothing ever has been —
    // so this bounds what the *pipeline* has been seen to need, not what that model needs.
    const LARGEST_OBSERVED_EMISSION_TOKENS = 8_225

    // What the premium budget buys at the worst rate anyone has seen: ~16,150 tokens today.
    const fundedTokens =
      ((MAX_GENERATION_MS.premium - CONNECTION_OVERHEAD_MS) / 1_000) * SLOWEST_TOKENS_PER_SECOND

    // 1.96× today. Written as a multiple rather than as a token count so that the *margin* is what
    // is defended rather than the arithmetic that produced it. The bar is not arbitrary: 90,000ms
    // — the single budget both paths shared until a real regeneration timed out against it on
    // 2026-09-17 — scores 0.83 here and fails, which is the whole point of the number moving.
    expect(fundedTokens / LARGEST_OBSERVED_EMISSION_TOKENS).toBeGreaterThanOrEqual(1.9)
  })

  it('leaves a deliberate gap below a full-token-cap call, because no value could close it',
    async () => {
      const { MAX_GENERATION_MS } = await import('@/notes/generator')
      const { MAX_TOKENS } = await import('@/notes/anthropic')
      const { MAX_STEP_MS, STEP_DB_OVERHEAD_MS, STRANDED_AFTER_MS } = await import('@/notes/job')

      // **This test asserts the absence of a guarantee, on purpose.**
      //
      // Until 2026-09-17 the chain comments claimed the premium budget was sized so that no call
      // the pipeline could structurally make would exceed it, on a first term written as 16,000
      // output tokens. `MAX_TOKENS` is 32,000 and always was, so the claim was wrong by 2× — and
      // it is not repairable by choosing a larger budget, which is what this test records.
      const maximalCallMs =
        (MAX_TOKENS / SLOWEST_TOKENS_PER_SECOND) * 1_000 + CONNECTION_OVERHEAD_MS

      // The largest premium budget this chain admits, derived from the real constants rather than
      // restated: a step must leave one whole automatic step of margin inside the stranded window
      // (see the stranded test below), and a step is a model call plus its database round trips.
      // 300,000 − 95,000 − 5,000 = 200,000, which is exactly what `MAX_GENERATION_MS.premium` is.
      // `DRAIN_BUDGET_MS` binds later (275,000) and `maxDuration` later still, so this is the one
      // that sets the ceiling.
      const largestAdmissibleBudgetMs =
        STRANDED_AFTER_MS - MAX_STEP_MS.automatic - STEP_DB_OVERHEAD_MS
      expect(
        MAX_GENERATION_MS.premium,
        'the premium budget is documented as sitting exactly on this ceiling with no headroom '
        + 'above it — see `MAX_GENERATION_MS` in notes/generator.ts. It no longer does. Lowering '
        + 'it is a legitimate throughput decision, but say so in that comment rather than leaving '
        + 'it claiming a ceiling it is no longer at.',
      ).toBe(largestAdmissibleBudgetMs)

      // And the budget is on the short side of a maximal call. Together with the line above —
      // premium *is* the ceiling — this is what makes the gap structural rather than a choice
      // anyone can revisit by editing one number: 200,000ms is all there is, and a full-cap
      // emission wants 386,471.
      //
      // The two lines fail in different directions on purpose, and both are live. Raise the
      // platform's stranded window and the line above fails, saying the budget may now rise.
      // Lower `MAX_TOKENS` — to 16,000, say, which is what the chain comments wrongly claimed it
      // already was — and this line fails instead, saying the gap has closed and the prose that
      // documents it needs rewriting. A third assertion comparing `maximalCallMs` against
      // `largestAdmissibleBudgetMs` directly was written and removed: given the equality above it
      // is the same statement as this one, and an assertion that cannot fail on its own is
      // decoration.
      expect(
        MAX_GENERATION_MS.premium,
        'the premium budget now covers a full-token-cap emission. The chain comments document it '
        + 'as deliberately NOT covering one — see `REQUEST_TIMEOUT_MS` in notes/anthropic.ts and '
        + '`MAX_GENERATION_MS` in notes/generator.ts. Go make that prose claim the stronger '
        + 'guarantee it can now make, rather than deleting this.',
      ).toBeLessThan(maximalCallMs)

      // Why the gap is accepted rather than closed from the other end, recorded here because it is
      // the decision a future reader is most likely to re-open: halving `MAX_TOKENS` to 16,000
      // would make a maximal call fit, and was rejected. Both providers document the cap as
      // covering reasoning tokens as well as the reply, so halving it trades a rare timeout — the
      // SDK gives up cleanly and the job machine retries — for mid-object JSON truncation on the
      // most reasoning-heavy path in the pipeline. Worse failure, harder to diagnose.
    })

  it('leaves a caller room to spend before the drain can no longer fit a step', async () => {
    const { MAX_STEP_MS, DRAIN_BUDGET_MS } = await import('@/notes/job')
    const { GENERATION_PROFILES } = await import('@/notes/generator')

    // Strictly greater, or "is there room for a step?" is a coin flip on the millisecond the
    // deadline was computed and the drain does nothing about half the time. The gap is a budget
    // of its own: how long a caller — a sync, before its `after` drain — may spend and still fit
    // a step. It was exactly 10,000 under Vercel Hobby, which a 90-minute lecture's transcript
    // transaction could genuinely eat; 10,000 remains the floor.
    //
    // Per path, because a step reserve that no longer fits inside the drain budget at all is a
    // path whose jobs can never be claimed by anybody — a queue that silently never drains.
    for (const profile of GENERATION_PROFILES) {
      expect(DRAIN_BUDGET_MS, profile).toBeGreaterThan(MAX_STEP_MS[profile])
      expect(DRAIN_BUDGET_MS - MAX_STEP_MS[profile], profile).toBeGreaterThanOrEqual(10_000)
    }
  })

  it('keeps the automatic path at several whole steps per invocation, not one', async () => {
    const { MAX_STEP_MS, DRAIN_BUDGET_MS } = await import('@/notes/job')

    // The relationship the move from Hobby to Pro is *for*, and the one a naive re-derivation
    // loses. `drainNoteJobs` reserves `MAX_STEP_MS[profile]` before each step, so the step reserve
    // is the drain's granularity: sized as "whatever is left of the budget" it would fit exactly
    // one step per invocation — Hobby's throughput out of five times Hobby's ceiling — and the
    // phone would still need one round trip per model call. Three is the guaranteed floor;
    // measured step cost puts it at six to eight.
    //
    // **This is the test that says why the drain does not simply reserve the largest budget for
    // every job.** Doing so would price every automatic step at 205,000ms and collapse this to
    // one, on the path that runs for every recording, to accommodate the path that runs when
    // somebody taps. The premium path is deliberately not held to the same floor: one guaranteed
    // step is what a 205,000ms reserve buys, and a regeneration is rare enough to afford it.
    expect(Math.floor(DRAIN_BUDGET_MS / MAX_STEP_MS.automatic)).toBeGreaterThanOrEqual(3)
    expect(Math.floor(DRAIN_BUDGET_MS / MAX_STEP_MS.premium)).toBeGreaterThanOrEqual(1)
  })

  it('finishes a full-length step long before its own row looks stranded', async () => {
    const { MAX_STEP_MS, STRANDED_AFTER_MS } = await import('@/notes/job')
    const { GENERATION_PROFILES } = await import('@/notes/generator')

    // The second constraint on `MAX_STEP_MS`, and the one that binds *before* the ceiling now
    // that the ceiling (300,000ms) and the stranded window (300,000ms) are the same size. A step
    // reserve that approached the window would let `claimNextJob` reclaim a row from a worker
    // that is merely slow, and two workers would generate the same note.
    //
    // A healthy worker leaves its row untouched for at most one step, so the margin that matters
    // is `STRANDED_AFTER_MS − MAX_STEP_MS`. The floor is one whole *automatic* step: the largest
    // uninterrupted stretch the common path can put between two touches of a row, and so a
    // generous allowance for a worker that is paused, throttled or clock-skewed. That floor is
    // also what caps the premium budget — 300,000 − 95,000 = 205,000 is the largest step reserve
    // any path may have, i.e. 200,000 of generation, which is exactly what the premium branch of
    // the chain derives. Raising a budget past it fails here.
    for (const profile of GENERATION_PROFILES) {
      expect(STRANDED_AFTER_MS - MAX_STEP_MS[profile], profile)
        .toBeGreaterThanOrEqual(MAX_STEP_MS.automatic)
    }

    // The sharper form, kept, and true only of the common path: a full-length automatic step
    // spends under a third of the stranded window.
    expect(MAX_STEP_MS.automatic * 3).toBeLessThanOrEqual(STRANDED_AFTER_MS)
  })

  it('tells a caller to come back several times inside one held step, not dozens', async () => {
    const { MAX_STEP_MS, HELD_JOB_POLL_MS } = await import('@/notes/job')

    // `queueOutlook` answers `retryInMs = HELD_JOB_POLL_MS` when the only work left is in another
    // worker's hands, and the phone spends one of `NoteQueueBounds.maxIterations` on each poll.
    // So this is not free-floating: it has to scale with the step it is waiting out. Holding it
    // at Hobby's 5,000 while `MAX_STEP_MS` went from 40,000 to 95,000 would have turned "eight
    // polls to wait out a step" into nineteen, and the phone's iteration cap would have been
    // spent on polling rather than on work.
    //
    // Keyed to the *automatic* step. `queueOutlook` counts rows and cannot see which path a held
    // row is on, and the automatic step is the one a caller is overwhelmingly likely to be waiting
    // out — every recording produces one. What waiting out a full-length *premium* step costs the
    // phone is asserted on the client side, in `NotesAPITests`, against the bound it actually
    // spends: `NoteQueueBounds.maxIterations`.
    expect(HELD_JOB_POLL_MS * 4).toBeLessThanOrEqual(MAX_STEP_MS.automatic)
    expect(HELD_JOB_POLL_MS * 12).toBeGreaterThanOrEqual(MAX_STEP_MS.automatic)
  })

  it('leaves the worst measured model call at least 25% of the budget spare', async () => {
    const { MAX_GENERATION_MS } = await import('@/notes/generator')
    const { CHUNK_MAX_CHARS } = await import('@/notes/chunking')

    // The link between the budget and the chunk size, which nothing else in the suite can see —
    // `CHUNK_MAX_CHARS` governs how much a call has to write, and latency here is output-bound at
    // ~100 output tokens/second on both providers. These are the slowest calls ever recorded on a
    // chunk packed to this budget, from `pnpm smoke:notes`; the bar is the one the smoke check
    // itself applies. Raising `CHUNK_MAX_CHARS` without re-measuring, or lowering
    // `MAX_GENERATION_MS` without shrinking the chunk, fails here.
    //
    // Against the *automatic* budget, because every latency in the table below was measured on the
    // automatic path and the premium path has no measurement at all — that is the whole reason its
    // budget is derived from a cap instead. Checking the premium budget against these numbers
    // would pass for free (200,000 is more than twice the worst of them) and would assert nothing
    // about the model that path actually runs.
    const WORST_MEASURED_MS: Record<number, number> = {
      // 14,895-char chunk, claude-sonnet-5: 55.6s at effort medium (2026-09-14), 56.9s at high.
      15_000: 56_900,
      // 4,989-char chunk, claude-sonnet-5 singlePass: 25.7s, 26.2s (2026-09-14, 2026-09-16).
      5_000: 26_200,
    }
    const worst = WORST_MEASURED_MS[CHUNK_MAX_CHARS]
    expect(
      worst,
      `no measured latency on record for CHUNK_MAX_CHARS=${CHUNK_MAX_CHARS}. Run `
      + '`pnpm smoke:notes` and add the worst call to this table rather than deleting the check.',
    ).toBeDefined()
    expect(worst / MAX_GENERATION_MS.automatic).toBeLessThanOrEqual(0.75)
  })
})
