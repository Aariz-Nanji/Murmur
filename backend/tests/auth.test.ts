import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices } from '@/db/schema'
import {
  generateDeviceKey, hashDeviceKey, authenticateRequest, hasBootstrapSecret,
} from '@/auth/deviceKey'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

function requestWith(header?: string): Request {
  return new Request('https://example.test/api/captures', {
    headers: header ? { authorization: header } : {},
  })
}

async function registerDevice(name = 'iPhone') {
  const key = generateDeviceKey()
  const [row] = await db.insert(devices)
    .values({ name, keyHash: hashDeviceKey(key) })
    .returning()
  return { key, row }
}

describe('generateDeviceKey', () => {
  it('produces a prefixed, high-entropy key', () => {
    const key = generateDeviceKey()
    expect(key.startsWith('mk_')).toBe(true)
    expect(key.length).toBeGreaterThanOrEqual(46)
  })

  it('never repeats', () => {
    const keys = new Set(Array.from({ length: 500 }, generateDeviceKey))
    expect(keys.size).toBe(500)
  })
})

describe('hashDeviceKey', () => {
  it('is deterministic', () => {
    const key = generateDeviceKey()
    expect(hashDeviceKey(key)).toBe(hashDeviceKey(key))
  })

  it('does not contain the key', () => {
    const key = generateDeviceKey()
    expect(hashDeviceKey(key)).not.toContain(key.slice(3))
  })
})

describe('authenticateRequest', () => {
  it('accepts a registered key', async () => {
    const { key, row } = await registerDevice()
    const result = await authenticateRequest(requestWith(`Bearer ${key}`), db)
    expect(result).toEqual({ ok: true, deviceId: row.id })
  })

  it('rejects a missing header', async () => {
    const result = await authenticateRequest(requestWith(), db)
    expect(result).toEqual({ ok: false, reason: 'missing' })
  })

  it('rejects a header that is not a bearer token', async () => {
    const result = await authenticateRequest(requestWith('Basic abc123'), db)
    expect(result).toEqual({ ok: false, reason: 'malformed' })
  })

  it('rejects an unregistered key', async () => {
    const result = await authenticateRequest(
      requestWith(`Bearer ${generateDeviceKey()}`), db,
    )
    expect(result).toEqual({ ok: false, reason: 'unknown' })
  })

  it('rejects a revoked device', async () => {
    const { key, row } = await registerDevice()
    await db.update(devices)
      .set({ revokedAt: new Date() })
      .where(eq(devices.id, row.id))
    const result = await authenticateRequest(requestWith(`Bearer ${key}`), db)
    expect(result).toEqual({ ok: false, reason: 'revoked' })
  })

  it('updates lastSeenAt on a successful call', async () => {
    const { key, row } = await registerDevice()
    await authenticateRequest(requestWith(`Bearer ${key}`), db)
    const [after] = await db.select().from(devices).where(eq(devices.id, row.id))
    expect(after.lastSeenAt).not.toBeNull()
  })
})

describe('hasBootstrapSecret', () => {
  const original = process.env.BOOTSTRAP_SECRET
  afterEach(() => {
    if (original === undefined) delete process.env.BOOTSTRAP_SECRET
    else process.env.BOOTSTRAP_SECRET = original
  })

  function requestWithSecret(secret?: string): Request {
    return new Request('https://example.test/api/devices', {
      method: 'POST',
      headers: secret ? { 'x-bootstrap-secret': secret } : {},
    })
  }

  it('fails closed when no secret is configured', () => {
    delete process.env.BOOTSTRAP_SECRET
    expect(hasBootstrapSecret(requestWithSecret('anything'))).toBe(false)
  })

  it('rejects a wrong secret', () => {
    process.env.BOOTSTRAP_SECRET = 'correct-horse'
    expect(hasBootstrapSecret(requestWithSecret('wrong-horse'))).toBe(false)
  })

  it('rejects a missing header', () => {
    process.env.BOOTSTRAP_SECRET = 'correct-horse'
    expect(hasBootstrapSecret(requestWithSecret())).toBe(false)
  })

  it('accepts the configured secret', () => {
    process.env.BOOTSTRAP_SECRET = 'correct-horse'
    expect(hasBootstrapSecret(requestWithSecret('correct-horse'))).toBe(true)
  })
})
