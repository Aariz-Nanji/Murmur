import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto'

/**
 * Refresh tokens at rest: AES-256-GCM under `GOOGLE_TOKEN_KEY`, with the owning `user_id` as
 * authenticated data.
 *
 * **Why the user id is the AAD.** It binds a ciphertext to its row's owner. If a bug, an operator
 * repair or an attacker with write access copies user B's `refresh_token_enc` onto user A's row,
 * decrypting it as A fails instead of quietly giving A a working key to B's Drive. The tag check
 * is what refuses it, so there is no comparison here for anyone to forget.
 *
 * Stored as `v1.<iv>.<tag>.<ciphertext>`, each part base64url. `v1` names the format (12-byte iv,
 * 16-byte tag, the user id as AAD), so a later format can be read alongside it.
 */
const FORMAT = 'v1'
const ALGORITHM = 'aes-256-gcm'
const IV_BYTES = 12
const TAG_BYTES = 16
export const TOKEN_KEY_BYTES = 32

/** A stored token that will not decrypt. The message never carries any part of the blob. */
export class TokenDecryptError extends Error {
  constructor(reason: string) {
    super(`refresh token could not be decrypted: ${reason}`)
    this.name = 'TokenDecryptError'
  }
}

function requireKey(key: Buffer): void {
  if (key.length !== TOKEN_KEY_BYTES) {
    throw new Error(`token key must be exactly ${TOKEN_KEY_BYTES} bytes`)
  }
}

export function encryptRefreshToken(token: string, userId: string, key: Buffer): string {
  requireKey(key)
  const iv = randomBytes(IV_BYTES)
  const cipher = createCipheriv(ALGORITHM, key, iv, { authTagLength: TAG_BYTES })
  cipher.setAAD(Buffer.from(userId))
  const ciphertext = Buffer.concat([cipher.update(token, 'utf8'), cipher.final()])
  const tag = cipher.getAuthTag()
  return [FORMAT, iv, tag, ciphertext].map((p) => typeof p === 'string' ? p : p.toString('base64url')).join('.')
}

function tryDecrypt(iv: Buffer, tag: Buffer, ciphertext: Buffer, userId: string, key: Buffer): string | null {
  try {
    const decipher = createDecipheriv(ALGORITHM, key, iv, { authTagLength: TAG_BYTES })
    decipher.setAAD(Buffer.from(userId))
    decipher.setAuthTag(tag)
    return Buffer.concat([decipher.update(ciphertext), decipher.final()]).toString('utf8')
  } catch {
    return null
  }
}

/**
 * Tries the current key, then the previous one: during a rotation every row written before it
 * is under `GOOGLE_TOKEN_KEY_PREVIOUS` until the next refresh rewrites it under the new key.
 */
export function decryptRefreshToken(
  blob: string,
  userId: string,
  keys: { current: Buffer; previous: Buffer | null },
): string {
  const parts = blob.split('.')
  if (parts.length !== 4) throw new TokenDecryptError('malformed')
  if (parts[0] !== FORMAT) throw new TokenDecryptError('unknown format')
  const [iv, tag, ciphertext] = parts.slice(1).map((p) => Buffer.from(p, 'base64url'))
  if (iv.length !== IV_BYTES || tag.length !== TAG_BYTES) throw new TokenDecryptError('malformed')

  for (const key of [keys.current, keys.previous]) {
    if (!key || key.length !== TOKEN_KEY_BYTES) continue
    const plain = tryDecrypt(iv, tag, ciphertext, userId, key)
    if (plain !== null) return plain
  }
  throw new TokenDecryptError('authentication failed')
}

/**
 * Strips every credential shape this feature can meet, before text goes into a log line or a
 * `last_error` column. Applied to anything that may contain a Google response body or a request
 * we built, because Google error bodies have been known to echo what they were sent.
 *
 * Shapes, not values, so it works on tokens this process has never seen: `ya29.` (access
 * tokens), `1//` (refresh tokens), `4/` (authorisation codes), `GOCSPX-` (client secrets),
 * `Bearer …` headers, and Murmur's own `mk_` device keys. The configured client secret and token
 * keys are also removed by value, in case one does not have the usual shape.
 */
export function redactSecrets(text: string): string {
  let out = text
    .replace(/ya29\.[\w.\-~+/=]+/g, 'ya29.[redacted]')
    .replace(/1\/\/[\w.\-~+/=]+/g, '1//[redacted]')
    .replace(/\b4\/[\w.\-~+/=]{8,}/g, '4/[redacted]')
    .replace(/GOCSPX-[\w-]+/g, 'GOCSPX-[redacted]')
    .replace(/Bearer\s+[\w.\-~+/=]+/gi, 'Bearer [redacted]')
    .replace(/mk_[\w-]+/g, 'mk_[redacted]')
  for (const name of ['GOOGLE_CLIENT_SECRET', 'GOOGLE_TOKEN_KEY', 'GOOGLE_TOKEN_KEY_PREVIOUS', 'GOOGLE_PICKER_API_KEY']) {
    const value = process.env[name]
    // A very short value would redact ordinary words; real ones are never this short.
    if (value && value.length >= 8) out = out.split(value).join('[redacted]')
  }
  return out
}
