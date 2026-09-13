import { eq } from 'drizzle-orm'
import { getDb } from '@/db/client'
import { captures } from '@/db/schema'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { enqueueNoteJob } from '@/notes/job'
import { premiumModel } from '@/notes/anthropic'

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
