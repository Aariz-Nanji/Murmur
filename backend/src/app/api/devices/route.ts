import { getDb } from '@/db/client'
import { devices } from '@/db/schema'
import { generateDeviceKey, hashDeviceKey, hasBootstrapSecret } from '@/auth/deviceKey'

/**
 * Register a device and return its key.
 *
 * The key is returned exactly once and never retrievable again — only its hash is stored.
 * Losing it means registering a new device, which is the correct trade for not keeping
 * credentials in the database.
 *
 * Gated on `BOOTSTRAP_SECRET`: this endpoint mints credentials, so leaving it open on a public
 * URL would let anyone enrol a device and read every capture. The 403 deliberately says nothing
 * about whether the secret is unset or merely wrong.
 */
export async function POST(request: Request): Promise<Response> {
  if (!hasBootstrapSecret(request)) {
    return Response.json({ error: 'forbidden' }, { status: 403 })
  }

  let name = 'Unnamed device'
  try {
    const body = await request.json()
    if (typeof body?.name === 'string' && body.name.trim()) name = body.name.trim()
  } catch {
    // No body is fine; the default name stands.
  }

  const key = generateDeviceKey()
  const [device] = await getDb().insert(devices)
    .values({ name, keyHash: hashDeviceKey(key) })
    .returning()

  return Response.json(
    { id: device.id, name: device.name, key },
    { status: 201 },
  )
}
