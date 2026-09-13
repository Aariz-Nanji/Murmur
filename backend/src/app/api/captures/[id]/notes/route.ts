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
 * Runs on the premium model. The automatic pass is deliberately the cheaper one, so "these
 * notes are not good enough" is exactly the moment worth spending more on — and because notes
 * are versioned, both results survive for comparison.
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
  // Regeneration is the path that is not, and this is the only moment it can be refused cleanly.
  // Enqueueing anyway would pin a job to a provider that cannot be built: `createNoteGenerator`
  // throws, but the drain calls it *after* claiming the row, so the throw escapes `drainNoteJobs`
  // with that row left in `running` — stranded for five minutes, reclaimed, stranded again,
  // forever, and taking out every `/api/jobs/run` call behind it. Same 503 and the same reasoning
  // as `/api/jobs/run`: nothing is broken, the deployment is incomplete. The variable's name
  // only, never its value.
  const missing = missingGeneratorConfig(model)
  if (missing) {
    return Response.json(
      { error: 'not_configured', detail: `${missing} is not set` },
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
  await db.transaction(async (tx) => {
    await enqueueNoteJob(tx, id, { model })
    await tx.update(captures)
      .set({ status: 'generating', updatedAt: new Date() })
      .where(eq(captures.id, id))
  })

  return Response.json({ queued: true, model }, { status: 202 })
}
