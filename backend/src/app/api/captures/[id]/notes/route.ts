import { eq } from 'drizzle-orm'
import { getDb } from '@/db/client'
import { captures } from '@/db/schema'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { enqueueNoteJob } from '@/notes/job'
import { premiumModel, missingGeneratorConfig } from '@/notes/factory'

const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

/**
 * Regenerate the notes for one capture.
 *
 * Queues rather than generates: generation takes minutes and the caller is a phone that must
 * not hold a connection open that long. Existing notes are left alone — a new version is
 * inserted when the job finishes, so a regeneration that produces something worse has not
 * destroyed what it replaced.
 *
 * Runs on the premium model, and pins the job to the premium *path*. The automatic pass is
 * deliberately the cheaper model, so "these notes are not good enough" is exactly the moment worth
 * spending more on — and because notes are versioned, both results survive for comparison.
 *
 * The path decides two things, and only one of them is settled. **How hard the model is asked to
 * think** comes from `EFFORT_BY_PROFILE` (`notes/generator.ts`), and as of 2026-09-16 that table
 * gives the premium path the same levels as the automatic one, because `max` measured over the
 * budget and did not ship. **How long the model is allowed to take** comes from
 * `MAX_GENERATION_MS`, which became one number per path on 2026-09-17: 200,000ms here against
 * 90,000ms for the automatic pass. That one is the reason this pin is load-bearing today rather
 * than merely recorded — a job written without it gets the automatic path's clock, which is what
 * timed out a live regeneration on `gpt-5.5-pro`. The worker reads the column, builds the
 * generator for that path, and the drain reserves that path's step before it claims the row; see
 * the chain on `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`.
 */
export async function POST(
  request: Request,
  context: { params: Promise<{ id: string }> },
): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  const { id } = await context.params
  // A malformed id cannot name a capture, and Postgres errors rather than not-matching on a
  // bad uuid literal — so this is a 404, not a 500.
  if (!UUID_PATTERN.test(id)) {
    return Response.json({ error: 'not_found' }, { status: 404 })
  }

  const [capture] = await db.select().from(captures).where(eq(captures.id, id)).limit(1)
  if (!capture) return Response.json({ error: 'not_found' }, { status: 404 })

  const model = premiumModel()

  // The premium model is on a different provider from the automatic pass, so a deployment can
  // legitimately have the key for one and not the other — `missingGeneratorConfig()` with no
  // argument reports such a deployment as ready, because the automatic path genuinely is.
  // Regeneration is the path that is not, and this is the moment it can be refused most cheaply:
  // enqueueing anyway pins a job to a provider no worker can build a client for, which costs a
  // claim, a wasted attempt and a `transcript_only` capture before the user learns anything.
  //
  // This is a fast path, not the safety net. It only catches "this deployment has never had the
  // key"; it cannot catch a key removed *after* the job was queued, which is the likelier fault.
  // `drainNoteJobs` is what makes that case survivable — it catches the factory throw rather than
  // letting it escape and strand the claimed row. Both are needed: this one keeps the queue clean
  // and answers the user immediately, that one keeps an already-queued job from poisoning every
  // drain behind it.
  //
  // Same 503 and the same reasoning as `/api/jobs/run`: nothing is broken, the deployment is
  // incomplete. The detail names the variable and never quotes a key's value.
  const missing = missingGeneratorConfig(model)
  if (missing) {
    return Response.json(
      { error: 'not_configured', detail: missing },
      { status: 503 },
    )
  }

  // One transaction, because the queued job and the capture's status are one fact stated twice:
  // "this capture is being regenerated". Crashing between two separate statements would leave a
  // pending job under a capture still showing `ready` or `transcript_only`, so the phone would
  // show no regeneration in progress right up until notes silently changed under it. The drain
  // does eventually reconcile the two, so this is a cosmetic window rather than a corrupting
  // one — but `enqueueNoteJob` takes a `DbClient` precisely so it can be wrapped, and a
  // transaction around two writes costs nothing.
  //
  // `user-requested` is what stops this from being a destructive operation. Unconditional
  // re-enqueue cleared `chunkSummaries` and `chunksTotal` on whatever job was there — so a
  // 90-minute lecture six chunks in threw away six summaries that had *already been billed* and
  // restarted at zero, pinned to a premium model the user had not chosen. With the reason
  // supplied, an unfinished job is left exactly as it is and reported back instead. A finished or
  // abandoned job still resets, which is the case a regenerate is actually for.
  const enqueued = await db.transaction(async (tx) => {
    // `profile: 'premium'` is stated here rather than inferred downstream from `model`. The two
    // are independent on purpose: an operator who points MURMUR_NOTES_MODEL_PREMIUM at the same
    // model the automatic pass uses is asking for a second opinion at whatever the premium path's
    // levels are, which a model-derived profile could not express at all; and an operator who
    // changes that variable does not retroactively reinterpret jobs already queued under the old
    // value. This is the only place in the codebase that asks for the premium path; the sync path
    // omits the option and gets `automatic`.
    const result = await enqueueNoteJob(tx, id, {
      model, profile: 'premium', reason: 'user-requested',
    })
    await tx.update(captures)
      .set({ status: 'generating', updatedAt: new Date() })
      .where(eq(captures.id, id))
    return result
  })

  if (enqueued.outcome === 'already-queued') {
    // Still 202, and still `queued: true`, because from the caller's point of view the request
    // was accepted and notes are on their way — refusing would be an error message about an
    // outcome the user wanted anyway. `alreadyRunning` is how the device knows to say "a version
    // is already being generated" rather than "queued on a better model", which would be a lie:
    // the in-flight job keeps whatever model it was queued with, named here so the phone can
    // report the truth rather than the model it asked for.
    return Response.json(
      { queued: true, alreadyRunning: true, model: enqueued.model },
      { status: 202 },
    )
  }

  return Response.json({ queued: true, alreadyRunning: false, model }, { status: 202 })
}
