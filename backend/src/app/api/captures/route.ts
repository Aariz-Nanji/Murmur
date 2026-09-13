import { after } from 'next/server'
import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { parseCapturePayload, syncCapture, listCaptures, isCaptureType } from '@/api/captures'
import { drainNoteJobs, DRAIN_BUDGET_MS } from '@/notes/job'
import { createNoteGenerator, missingGeneratorConfig } from '@/notes/anthropic'

/**
 * A sync now carries generation on its back — the `after` callback below keeps working once the
 * response has gone — so this route lives under the same ceiling as `/api/jobs/run`, and under
 * the same rule: sixty seconds is Vercel Hobby's limit, and the drain's budget and step reserve
 * are derived from it. See `app/api/jobs/run/route.ts` and `notes/anthropic.ts`.
 */
export const maxDuration = 60

export async function POST(request: Request): Promise<Response> {
  const startedAt = Date.now()
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  let body: unknown
  try {
    body = await request.json()
  } catch {
    return Response.json({ error: 'invalid_json' }, { status: 400 })
  }

  const parsed = parseCapturePayload(body)
  if (!parsed.ok) {
    return Response.json({ error: 'invalid_payload', detail: parsed.error }, { status: 400 })
  }

  const { id, created } = await syncCapture(db, auth.deviceId, parsed.value)

  // Generation starts the moment the transcript lands, without making the phone wait for it:
  // `after` runs the callback once the response has been flushed, inside the same invocation and
  // so under the same `maxDuration`. Whatever the sync itself spent is therefore gone from the
  // drain's budget.
  //
  // This is a fast path, not the mechanism. The budget left over has to cover a whole step or
  // the drain claims nothing — `DRAIN_BUDGET_MS − MAX_STEP_MS`, ten seconds at today's numbers —
  // and a 90-minute lecture's transcript insert against a cold pool can plausibly spend that on
  // its own. So the common case is that this runs, and the large-capture case is that it quietly
  // does not and `/api/jobs/run` (the phone polls it after a sync) does the work instead. Either
  // way the job is already durably queued by `syncCapture`'s transaction.
  //
  // No try/catch around the drain itself: Next wraps an `after` callback and reports what it
  // throws (`reportTaskError` → `console.error` plus the `onTaskError` hook), so catching here
  // would convert a logged failure into silence. A pool at its connection limit would then look
  // like captures stuck in `generating` with nothing on the server to say why.
  try {
    after(async () => {
      // Same reasoning as `/api/jobs/run`: on a deployment with no key the factory throws from
      // inside the drain, after a row has been flipped to `running` — so check before claiming
      // anything. Said out loud, because the alternative is every sync silently skipping
      // generation. The variable's name only, never its value.
      const missing = missingGeneratorConfig()
      if (missing) {
        console.error(`skipping the post-sync note drain: ${missing} is not set`)
        return
      }
      await drainNoteJobs(db, createNoteGenerator, {
        budgetMs: DRAIN_BUDGET_MS - (Date.now() - startedAt),
      })
    })
  } catch (error) {
    // `after` has four throw paths and only one of them is expected here: E468, "called outside
    // a request scope", which is what a directly-invoked handler hits — every route test in this
    // repo, and any non-Next runtime. The others are deployment faults that turn eager
    // generation off for every sync — E91 (`waitUntil` unavailable), E1376 (a broken `onClose`),
    // E50 (a bad argument) — and a bare catch would hide them completely.
    //
    // None of them is rethrown: the sync has already committed, so failing the request would
    // have the device retry a write that succeeded. Scheduling is best-effort; the work is not.
    if ((error as { __NEXT_ERROR_CODE?: string } | null)?.__NEXT_ERROR_CODE !== 'E468') {
      console.error('could not schedule the post-sync note drain:', error)
    }
  }

  return Response.json({ id, created }, { status: created ? 201 : 200 })
}

export async function GET(request: Request): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  const url = new URL(request.url)

  // `type` reaches an enum column, and Postgres errors on a value outside the enum rather than
  // returning nothing. Validating here turns `?type=garbage` into a 400 the client can read
  // instead of a 500 it cannot.
  const rawType = url.searchParams.get('type')
  if (rawType !== null && !isCaptureType(rawType)) {
    return Response.json(
      { error: 'invalid_type', detail: 'type must be lecture, meeting or dictation' },
      { status: 400 },
    )
  }

  const limitParam = Number(url.searchParams.get('limit'))
  const limit = Number.isFinite(limitParam) && limitParam > 0
    ? Math.min(limitParam, 200)
    : undefined

  const items = await listCaptures(db, { type: rawType ?? undefined, limit })
  return Response.json({ items })
}
