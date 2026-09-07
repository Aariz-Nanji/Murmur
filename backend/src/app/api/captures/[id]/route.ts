import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { getCapture } from '@/api/captures'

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
