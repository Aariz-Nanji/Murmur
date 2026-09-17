import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { listFolders, createFolder, parseFolderName } from '@/api/folders'

/**
 * Every folder, with how many recordings are in each.
 *
 * Unpaged, unlike `GET /api/captures`: folders are made by hand, so there are tens of them. A
 * limit here would buy nothing and would make the library's folder list a thing that can be
 * incomplete without saying so.
 */
export async function GET(request: Request): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  return Response.json({ items: await listFolders(db) })
}

/**
 * Make a folder.
 *
 * Not idempotent on the name, and deliberately not: two folders called "Week 3" are the user's
 * business, and silently returning an existing folder instead of making the one that was asked for
 * would file the next recording somewhere the user did not choose.
 */
export async function POST(request: Request): Promise<Response> {
  const db = getDb()

  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  let body: unknown
  try {
    body = await request.json()
  } catch {
    return Response.json({ error: 'invalid_json' }, { status: 400 })
  }

  const parsed = parseFolderName(body)
  if (!parsed.ok) {
    return Response.json({ error: 'invalid_payload', detail: parsed.error }, { status: 400 })
  }

  return Response.json(await createFolder(db, parsed.value), { status: 201 })
}
