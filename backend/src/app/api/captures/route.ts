import { after } from 'next/server'
import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import {
  parseCapturePayload, syncCapture, listCaptures, isCaptureType,
  type ListCaptureOptions,
} from '@/api/captures'
import { isUuid } from '@/api/ids'
import { drainNoteJobs, DRAIN_BUDGET_MS } from '@/notes/job'
import { createNoteGenerator, missingGeneratorConfig } from '@/notes/factory'

/**
 * A sync now carries generation on its back — the `after` callback below keeps working once the
 * response has gone — so this route lives under the same ceiling as `/api/jobs/run`, and under
 * the same rule: three hundred seconds is Vercel Pro's limit (sixty on Hobby until 2026-09-16),
 * and the drain's budget and step reserve are derived from it. The two routes must carry the
 * *same* number or the drain's budget is safe on one and lethal on the other; a test asserts it.
 * See `app/api/jobs/run/route.ts` and `notes/anthropic.ts`.
 */
export const maxDuration = 300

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
  // The budget left over has to cover a whole step or the drain claims nothing —
  // `DRAIN_BUDGET_MS − MAX_STEP_MS.automatic`, 195 seconds at today's numbers. On Hobby that gap
  // was ten seconds, which a 90-minute lecture's transcript insert against a cold pool could
  // plausibly spend on its own, so this was documented as a fast path that a large capture would
  // quietly skip. At 300s it is no longer marginal: the sync would have to spend over three
  // minutes before this drain stops being able to start a step, and the drain that does run now
  // fits several steps rather than one.
  //
  // Keyed to the automatic step, and that is the honest number for a *sync's* budget: this
  // callback follows a transcript write, so the job it is most likely to find is the automatic one
  // it just queued. The premium step's own gap is 85 seconds, and a sync slower than that does not
  // lose the eager drain — it loses only the ability to claim a *premium* row, which the next
  // `/api/jobs/run` picks up with the whole budget in hand. See `drainNoteJobs`, which computes
  // what it can afford per path rather than reserving one number for everything.
  //
  // It is still best-effort — if it does nothing,
  // `/api/jobs/run` (the phone polls it after a sync) does the work instead, and either way the
  // job is already durably queued by `syncCapture`'s transaction.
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
      // generation. Names the variable, never quotes a key's value.
      const missing = missingGeneratorConfig()
      if (missing) {
        console.error(`skipping the post-sync note drain: ${missing}`)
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

  /**
   * How to ask for a folder, and how to ask for "unfiled".
   *
   * An absent `folderId` already means "everything", so the unfiled view — which the library
   * genuinely needs, since that is where a recording sits from the moment it syncs until somebody
   * files it — has to be spelled some other way. A query string cannot carry the `null` the JSON
   * body of `PATCH` uses, so the reserved word `none` stands in for it. No uuid can collide with
   * it, and `?folderId=` (empty) is rejected rather than quietly treated as one of the three
   * cases, because a client that built its URL from an empty variable means to ask a question it
   * has not got an answer for yet.
   *
   *   (absent)          every capture, filed or not
   *   ?folderId=none    the unfiled ones
   *   ?folderId=<uuid>  that folder's contents
   *
   * An unknown uuid answers with an empty list rather than a 404 — see `ListCaptureOptions`.
   */
  const rawFolderId = url.searchParams.get('folderId')
  const folder: Pick<ListCaptureOptions, 'folderId'> = rawFolderId === null
    ? {}
    : rawFolderId === 'none'
      ? { folderId: null }
      : { folderId: rawFolderId }

  if (folder.folderId !== undefined && folder.folderId !== null && !isUuid(folder.folderId)) {
    return Response.json(
      { error: 'invalid_folder_id', detail: 'folderId must be a folder id, or none for unfiled' },
      { status: 400 },
    )
  }

  const items = await listCaptures(db, { type: rawType ?? undefined, limit, ...folder })
  return Response.json({ items })
}
