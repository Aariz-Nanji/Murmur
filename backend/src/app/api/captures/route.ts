import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { parseCapturePayload, syncCapture, listCaptures, isCaptureType } from '@/api/captures'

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

  const parsed = parseCapturePayload(body)
  if (!parsed.ok) {
    return Response.json({ error: 'invalid_payload', detail: parsed.error }, { status: 400 })
  }

  const { id, created } = await syncCapture(db, auth.deviceId, parsed.value)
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
