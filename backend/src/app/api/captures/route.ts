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
  // drain's budget, and a sync slow enough to spend all of it leaves a budget too small for one
  // step — at which point the drain claims nothing and returns, rather than starting work the
  // platform will kill halfway through. Either way the job stays queued and `/api/jobs/run`
  // picks it up.
  //
  // `after` throws outright when there is no request scope — a handler called directly, as the
  // tests do, or any non-Next runtime — and an unguarded call would turn a sync that has already
  // committed into a 500 the device would pointlessly retry. Scheduling is best-effort; the work
  // is not.
  try {
    after(async () => {
      // Same reasoning as `/api/jobs/run`: on a deployment with no key the factory throws from
      // inside the drain, after a row has been flipped to `running`. Nothing here can report
      // that, so the only useful thing to do is not claim the row in the first place.
      if (missingGeneratorConfig()) return
      try {
        await drainNoteJobs(db, createNoteGenerator, {
          budgetMs: DRAIN_BUDGET_MS - (Date.now() - startedAt),
        })
      } catch {
        // The job row is durable and already queued, so a failure here costs latency, not work.
        // Deliberately silent: anything thrown from `after` would be an unhandled rejection.
      }
    })
  } catch {
    // No request scope. The job is queued either way; only the eager start is lost.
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
