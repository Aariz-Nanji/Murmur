import { randomBytes, createHash, timingSafeEqual } from 'node:crypto'
import { eq } from 'drizzle-orm'
import { devices } from '@/db/schema'
import type { Database } from '@/db/client'

/** `mk_` makes a leaked key greppable and identifiable in a support conversation. */
const KEY_PREFIX = 'mk_'
const KEY_BYTES = 32

/**
 * `userId` is the device's owner, read from the same row as the key, so it costs no extra query.
 * It is the only place a route may learn which user is asking: no request body or query string
 * can name a user (Drive export spec, "The scoping this spec adds").
 */
export type AuthResult =
  | { ok: true; deviceId: string; userId: string }
  | { ok: false; reason: 'missing' | 'malformed' | 'unknown' | 'revoked' }

export function generateDeviceKey(): string {
  return KEY_PREFIX + randomBytes(KEY_BYTES).toString('base64url')
}

/**
 * Keys are stored hashed, never in plaintext, so a database dump does not hand over device
 * access. SHA-256 without a salt is correct here — unlike a password, the key is 256 bits of
 * randomness, so there is no dictionary to attack and per-row salting would only prevent the
 * single indexed lookup that makes verification fast.
 */
export function hashDeviceKey(key: string): string {
  return createHash('sha256').update(key).digest('hex')
}

export async function authenticateRequest(
  request: Request,
  db: Database,
): Promise<AuthResult> {
  const header = request.headers.get('authorization')
  if (!header) return { ok: false, reason: 'missing' }

  const [scheme, token] = header.split(' ')
  if (scheme !== 'Bearer' || !token?.startsWith(KEY_PREFIX)) {
    return { ok: false, reason: 'malformed' }
  }

  // Look the row up by hash. Equality on an indexed hash is both fast and free of the timing
  // leak a manual string comparison would introduce.
  const [device] = await db.select().from(devices)
    .where(eq(devices.keyHash, hashDeviceKey(token)))
    .limit(1)

  if (!device) return { ok: false, reason: 'unknown' }
  if (device.revokedAt) return { ok: false, reason: 'revoked' }

  await db.update(devices)
    .set({ lastSeenAt: new Date() })
    .where(eq(devices.id, device.id))

  return { ok: true, deviceId: device.id, userId: device.userId }
}

/** A 401 that names the reason without echoing any part of the supplied credential. */
export function unauthorized(reason: string): Response {
  return Response.json({ error: 'unauthorized', reason }, { status: 401 })
}

/**
 * Gate for device registration.
 *
 * `POST /api/devices` mints a credential, so on a public URL it cannot be open — anyone who
 * found it could enrol their own device and read every capture. v1 is single-user, so rather
 * than build a login system we require a shared secret set only in the deployment environment.
 *
 * Fails closed: if `BOOTSTRAP_SECRET` is unset or empty, registration is refused entirely
 * rather than silently allowed. A misconfigured deploy should be unusable, not unguarded.
 */
export function hasBootstrapSecret(request: Request): boolean {
  const expected = process.env.BOOTSTRAP_SECRET
  if (!expected) return false

  const supplied = request.headers.get('x-bootstrap-secret')
  if (!supplied) return false

  // Compare fixed-length digests so the comparison cannot leak the secret's length or a
  // matching prefix through timing. `timingSafeEqual` throws on unequal lengths, which is
  // exactly why we hash first instead of comparing the raw strings.
  const a = createHash('sha256').update(supplied).digest()
  const b = createHash('sha256').update(expected).digest()
  return timingSafeEqual(a, b)
}
