import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { getCapture, deleteCapture, parseCaptureUpdate, updateCapture } from '@/api/captures'

export async function GET(
  request: Request,
  { params }: { params: Promise<{ id: string }> },
): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  const { id } = await params
  const capture = await getCapture(db, id)
  if (!capture) return Response.json({ error: 'not_found' }, { status: 404 })

  return Response.json(capture)
}

/**
 * Rename a recording, file it into a folder, or take it out of one.
 *
 * `{ title?, folderId? }`, and **the two ways of not naming a folder are different requests**:
 * omitting `folderId` leaves the recording where it is, `folderId: null` unfiles it. A rename
 * sends the title alone and must not move anything. See `CaptureUpdate` in `api/captures.ts` for
 * why that distinction is worth spelling out rather than inferring.
 *
 * Answers with the fields that can have changed, not the whole capture — the caller already has
 * the rest, and a rename must not pull a 90-minute lecture's transcript back across the wire.
 */
export async function PATCH(
  request: Request,
  { params }: { params: Promise<{ id: string }> },
): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  let body: unknown
  try {
    body = await request.json()
  } catch {
    return Response.json({ error: 'invalid_json' }, { status: 400 })
  }

  const parsed = parseCaptureUpdate(body)
  if (!parsed.ok) {
    return Response.json({ error: 'invalid_payload', detail: parsed.error }, { status: 400 })
  }

  const { id } = await params
  const result = await updateCapture(db, id, parsed.value)

  if (!result.ok) {
    // A folder that does not exist is the caller's mistake, not a missing capture, so it gets its
    // own error rather than being folded into the 404 — otherwise a phone whose folder list is one
    // sync out of date learns only that "something" was not found, and retries the same request.
    if (result.error === 'unknown_folder') {
      return Response.json(
        { error: 'unknown_folder', detail: 'no folder has that id' },
        { status: 400 },
      )
    }
    return Response.json({ error: 'not_found' }, { status: 404 })
  }

  return Response.json(result.value)
}

/**
 * Delete a recording, with its transcript, bookmarks, notes and note job.
 *
 * No soft delete and no confirmation step here: the confirmation belongs on the device, next to
 * the person who can still see what they are about to lose. What the server owes is that the
 * delete is complete — nothing left pointing at a capture that is gone — which the schema's
 * cascades provide and `tests/captureMutations.test.ts` checks rather than assumes.
 *
 * 404 for an unknown id, including a malformed one. Not 204: the id comes back in the body so a
 * client draining a queue of deletions can tell which one this answers.
 */
export async function DELETE(
  request: Request,
  { params }: { params: Promise<{ id: string }> },
): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  const { id } = await params
  const deleted = await deleteCapture(db, id)
  if (!deleted) return Response.json({ error: 'not_found' }, { status: 404 })

  return Response.json({ deleted: true, id })
}
