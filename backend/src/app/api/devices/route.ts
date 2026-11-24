import { eq } from 'drizzle-orm'
import { getDb } from '@/db/client'
import { devices, users } from '@/db/schema'
import { generateDeviceKey, hashDeviceKey, hasBootstrapSecret } from '@/auth/deviceKey'
import { isUuid } from '@/api/ids'

/** Same bound as a folder name: long enough for any real name, short enough to not be a payload. */
const MAX_USER_NAME = 200

type Owner = { kind: 'default' } | { kind: 'existing'; userId: string } | { kind: 'new'; name: string }

function invalid(detail: string): Response {
  return Response.json({ error: 'invalid_payload', detail }, { status: 400 })
}

/**
 * Which user the new device joins. Neither field is today's behaviour (the default user); both is
 * refused rather than guessed between, because joining the wrong person is not a mistake anyone
 * would notice until they saw someone else's Drive.
 */
function parseOwner(body: Record<string, unknown>): { ok: true; owner: Owner } | { ok: false; detail: string } {
  const hasUserId = body.userId !== undefined
  const hasNewUser = body.newUser !== undefined
  if (hasUserId && hasNewUser) return { ok: false, detail: 'Give userId or newUser, not both.' }
  if (hasUserId) {
    if (!isUuid(body.userId)) return { ok: false, detail: 'userId must be a user id.' }
    return { ok: true, owner: { kind: 'existing', userId: body.userId } }
  }
  if (hasNewUser) {
    const name = (body.newUser as { name?: unknown } | null)?.name
    if (typeof name !== 'string' || !name.trim()) return { ok: false, detail: 'newUser.name must be a non-empty string.' }
    if (name.trim().length > MAX_USER_NAME) return { ok: false, detail: `newUser.name must be at most ${MAX_USER_NAME} characters.` }
    return { ok: true, owner: { kind: 'new', name: name.trim() } }
  }
  return { ok: true, owner: { kind: 'default' } }
}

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
 *
 * **Which user.** Optional `userId` (an existing user) or `newUser: { name }`. With neither, the
 * device joins the default user — every device ever registered before users existed did, so this
 * is unchanged behaviour. Both sit behind the same bootstrap secret, so choosing a user is no
 * new credential: whoever holds the secret could already enrol a device that reads everything.
 * An unknown `userId` is a 400 rather than a silent fall back to the default user.
 */
export async function POST(request: Request): Promise<Response> {
  if (!hasBootstrapSecret(request)) {
    return Response.json({ error: 'forbidden' }, { status: 403 })
  }

  let body: Record<string, unknown> = {}
  try {
    const parsed = await request.json()
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) body = parsed
  } catch {
    // No body is fine; the default name and the default user stand.
  }

  const name = typeof body.name === 'string' && body.name.trim() ? body.name.trim() : 'Unnamed device'
  const owner = parseOwner(body)
  if (!owner.ok) return invalid(owner.detail)

  const db = getDb()
  const key = generateDeviceKey()

  // One transaction, so a `newUser` whose device insert fails does not leave an orphan user.
  const result = await db.transaction(async (tx) => {
    let userId: string | undefined
    if (owner.owner.kind === 'existing') {
      const [found] = await tx.select({ id: users.id }).from(users)
        .where(eq(users.id, owner.owner.userId)).limit(1)
      if (!found) return null
      userId = found.id
    } else if (owner.owner.kind === 'new') {
      const [created] = await tx.insert(users).values({ name: owner.owner.name }).returning()
      userId = created.id
    }
    // `userId` undefined leaves the column to its default: the default user.
    const [device] = await tx.insert(devices)
      .values({ name, keyHash: hashDeviceKey(key), ...(userId ? { userId } : {}) })
      .returning()
    return device
  })

  if (!result) return invalid('userId does not name a user.')

  return Response.json(
    { id: result.id, name: result.name, key, userId: result.userId },
    { status: 201 },
  )
}
