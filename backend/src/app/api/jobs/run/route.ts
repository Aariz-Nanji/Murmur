import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { drainNoteJobs, DRAIN_BUDGET_MS } from '@/notes/job'
import { createNoteGenerator, missingGeneratorConfig } from '@/notes/factory'

/**
 * Vercel Pro kills a function at three hundred seconds, and that ceiling is the root of every
 * other timing number in the pipeline: `DRAIN_BUDGET_MS` (notes/job.ts) is what is left of it
 * after startup and margin, and `MAX_STEP_MS` / `MAX_GENERATION_MS` are what one step and one
 * model call may take inside that budget — each of those two being one number *per path* since
 * 2026-09-17, because a user-requested regeneration is worth a longer wait than the pass every
 * recording gets. The arithmetic is written out on `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`.
 * Raising this alone buys nothing and raising one of the others alone makes the function die
 * mid-step, so they move together or not at all — which is what `tests/jobRoutes.test.ts` ("the
 * timing constants hang together") asserts, now once per path.
 *
 * This was 60 until 2026-09-16, when the project moved from Hobby to Pro. The move is not a free
 * five-times speedup: past `DRAIN_BUDGET_MS / MAX_STEP_MS[path]` steps an invocation stops
 * claiming work of that path, and `MAX_STEP_MS` is separately bounded by `claimNextJob`'s
 * stranded-job window rather than by this number — which is in fact what caps the premium budget
 * today, not this ceiling. Both are spelled out in the chain comment.
 */
export const maxDuration = 300

/**
 * Work the note queue.
 *
 * Device-authenticated rather than public: it spends money per call, so an open endpoint would
 * be a way for a stranger to run up a bill. The phone calls this after a sync and whenever it
 * sees a capture still generating; a scheduled trigger can call the same endpoint.
 *
 * The response is `{steps, done, failed, outstanding, retryInMs}`. The first three describe what
 * this invocation did; the last two describe what the queue still owes and are the ones a looping
 * caller should read. The counts alone cannot tell a caller whether to ask again — all three are
 * zero both when the queue is empty and when every claim lost a race to another worker, which on
 * this deployment is routine rather than rare. `outstanding: 0` is the only thing that means
 * "stop"; see `queueOutlook` in `notes/job.ts`.
 */
export async function POST(request: Request): Promise<Response> {
  const startedAt = Date.now()
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  // Before anything is claimed, not after. `createNoteGenerator` throws on a missing key, and
  // the drain builds a generator only once it owns a job — so on an unconfigured deployment the
  // throw would escape the drain with a row already flipped to `running`, stranding it for five
  // minutes and doing the same again on every poll. Refusing up front leaves the queue untouched
  // and says plainly what is wrong. Names the variable; never quotes a key's value.
  // 503 rather than 500: nothing here is broken, the deployment is incomplete. The distinction
  // is the difference between "look at the logs" and "set the variable", for both a client and
  // whatever is watching the status codes.
  const missing = missingGeneratorConfig()
  if (missing) {
    return Response.json(
      { error: 'not_configured', detail: missing },
      { status: 503 },
    )
  }

  // The factory, not a generator: each queued job carries the model it should run on. The budget
  // is what remains of the drain's share of the request after the auth round trip.
  const result = await drainNoteJobs(db, createNoteGenerator, {
    budgetMs: DRAIN_BUDGET_MS - (Date.now() - startedAt),
  })
  return Response.json(result)
}
