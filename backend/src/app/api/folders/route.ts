import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { listFolders, createFolder, parseFolderCreate } from '@/api/folders'

/**
 * Every folder, with how many recordings are in each, and the tint the user picked for it.
 *
 * Unpaged, unlike `GET /api/captures`: folders are made by hand, so there are tens of them. A
 * limit here would buy nothing and would make the library's folder list a thing that can be
 * incomplete without saying so.
 *
 * `tint` is null on every folder nobody has coloured, which is all of them until somebody starts.
 * Null is an instruction, not an omission: it means "derive it", the behaviour the phone already
 * had. See `folders.tint` in the schema.
 *
 * `subject` is null the same way, and means "no subject" — the general note template, i.e. the
 * shape every note in the database already has. See `folders.subject`.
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
 *
 * `tint` is optional and absent means null, which means the phone derives the colour as it always
 * has. The server picks no default: choosing one here would mean a folder made from a quick
 * "new folder" tap arrives wearing a colour nobody selected, and the user could not tell that from
 * the derivation.
 *
 * `subject` is optional in the same way and absent means null, which means the general note
 * template. The server infers nothing from the folder's name: a folder called "Maths" is not
 * silently made a maths folder, because a guess that lands wrong reshapes a term of notes and
 * there is nowhere on screen the user could have seen it being made.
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

  const parsed = parseFolderCreate(body)
  if (!parsed.ok) {
    return Response.json({ error: 'invalid_payload', detail: parsed.error }, { status: 400 })
  }

  const { name, tint, subject } = parsed.value
  return Response.json(await createFolder(db, name, tint, subject), { status: 201 })
}
