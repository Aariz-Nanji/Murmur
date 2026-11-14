import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { updateFolder, deleteFolder, parseFolderUpdate } from '@/api/folders'

/**
 * Rename a folder, recolour it, set what is taught in it, or all three — the edit sheet's one
 * request.
 *
 * Cheap and total: the folder row is the only thing that carries the name, so no capture is
 * rewritten and there is no window in which half a term's lectures answer to the old name.
 *
 * **`tint` absent and `tint: null` are different requests**, and the difference is the whole
 * reason this endpoint takes a patch rather than a pair of values. Absent leaves the colour where
 * it is; null returns the folder to the derived colour. A client that fills `tint` in from a
 * possibly-empty local value will wipe colours it did not mean to — the same trap
 * `PATCH /api/captures/:id` documents for `folderId`.
 *
 * **`subject` behaves identically, and costs more when it is got wrong.** Absent leaves the
 * subject alone; `null` clears it, returning the folder's lectures to the general note template.
 * A client that always sends its local `subject` will unset one on the next rename.
 *
 * **Changing the subject never rewrites notes that already exist.** The new subject applies to
 * the next generation and nothing before it, so a mis-tap here cannot restructure a term of
 * lectures. See `updateFolder`.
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

  const parsed = parseFolderUpdate(body)
  if (!parsed.ok) {
    return Response.json({ error: 'invalid_payload', detail: parsed.error }, { status: 400 })
  }

  const { id } = await params
  const folder = await updateFolder(db, id, parsed.value)
  if (!folder) return Response.json({ error: 'not_found' }, { status: 404 })

  return Response.json(folder)
}

/**
 * Delete a folder. **The recordings in it survive, unfiled.**
 *
 * This is the one endpoint in the app where the obvious implementation destroys something
 * irreplaceable: a cascade from `folders` would take every capture filed there, and with it every
 * transcript and note that cascades from those. Deleting a folder is a tidying-up gesture, not a
 * statement about the recordings, so `captures.folder_id` is `ON DELETE SET NULL` and the rule
 * lives in the schema where a future caller cannot forget it.
 *
 * `unfiled` is how many recordings moved back to the unfiled view, so the phone can say where they
 * went rather than leaving the user to discover it.
 */
export async function DELETE(
  request: Request,
  { params }: { params: Promise<{ id: string }> },
): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  const { id } = await params
  const result = await deleteFolder(db, id)
  if (!result) return Response.json({ error: 'not_found' }, { status: 404 })

  return Response.json({ deleted: true, id, unfiled: result.unfiled })
}
