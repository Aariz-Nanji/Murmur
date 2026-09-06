import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { parseCapturePayload, syncCapture } from '@/api/captures'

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
