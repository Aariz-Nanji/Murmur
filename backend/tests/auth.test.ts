import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices, users } from '@/db/schema'
import {
  generateDeviceKey, hashDeviceKey, authenticateRequest, hasBootstrapSecret,
} from '@/auth/deviceKey'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

vi.mock('@/db/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/db/client')>()),
  getDb: () => db,
}))

const { POST: registerDeviceRoute } = await import('@/app/api/devices/route')

async function defaultUserId(): Promise<string> {
  const [row] = await db.select().from(users).where(eq(users.isDefault, true))
  return row.id
}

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
    expect(result).toEqual({ ok: true, deviceId: row.id, userId: row.userId })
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

  it('names the user the device belongs to', async () => {
    const [other] = await db.insert(users).values({ name: 'Other' }).returning()
    const key = generateDeviceKey()
    await db.insert(devices).values({ name: 'p', keyHash: hashDeviceKey(key), userId: other.id })
    const result = await authenticateRequest(requestWith(`Bearer ${key}`), db)
    expect(result).toMatchObject({ ok: true, userId: other.id })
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

describe('POST /api/devices', () => {
  const original = process.env.BOOTSTRAP_SECRET
  beforeEach(() => { process.env.BOOTSTRAP_SECRET = 'test-bootstrap-secret' })
  afterEach(() => {
    if (original === undefined) delete process.env.BOOTSTRAP_SECRET
    else process.env.BOOTSTRAP_SECRET = original
  })

  function register(body?: unknown, secret: string | null = 'test-bootstrap-secret'): Promise<Response> {
    return registerDeviceRoute(new Request('https://example.test/api/devices', {
      method: 'POST',
      headers: {
        ...(secret ? { 'x-bootstrap-secret': secret } : {}),
        ...(body === undefined ? {} : { 'content-type': 'application/json' }),
      },
      ...(body === undefined ? {} : { body: JSON.stringify(body) }),
    }))
  }

  async function userOfDevice(id: string): Promise<string> {
    const [row] = await db.select().from(devices).where(eq(devices.id, id))
    return row.userId
  }

  it('with no user fields, joins the default user', async () => {
    const res = await register({ name: 'iPhone' })
    expect(res.status).toBe(201)
    const body = await res.json()
    expect(body.userId).toBe(await defaultUserId())
    expect(await userOfDevice(body.id)).toBe(await defaultUserId())
  })

  it('with no body at all, still joins the default user', async () => {
    const res = await register()
    expect(res.status).toBe(201)
    expect(await userOfDevice((await res.json()).id)).toBe(await defaultUserId())
  })

  it('with an existing userId, joins that user', async () => {
    const [other] = await db.insert(users).values({ name: 'Second person' }).returning()
    const res = await register({ name: 'Mac', userId: other.id })
    expect(res.status).toBe(201)
    const body = await res.json()
    expect(body.userId).toBe(other.id)
    expect(await userOfDevice(body.id)).toBe(other.id)
  })

  it('with an unknown userId, is a 400 and registers nothing', async () => {
    const res = await register({ userId: '99999999-9999-4999-8999-999999999999' })
    expect(res.status).toBe(400)
    expect((await res.json()).error).toBe('invalid_payload')
    expect(await db.select().from(devices)).toHaveLength(0)
  })

  it('with a malformed userId, is a 400', async () => {
    const res = await register({ userId: 'banana' })
    expect(res.status).toBe(400)
    expect((await res.json()).error).toBe('invalid_payload')
  })

  it('with newUser, creates a user and joins it', async () => {
    const res = await register({ name: 'iPad', newUser: { name: 'Sam' } })
    expect(res.status).toBe(201)
    const body = await res.json()
    const [created] = await db.select().from(users).where(eq(users.id, body.userId))
    expect(created.name).toBe('Sam')
    expect(created.isDefault).toBe(false)
    expect(await userOfDevice(body.id)).toBe(created.id)
  })

  it('with a newUser that has no name, is a 400', async () => {
    const res = await register({ newUser: { name: '  ' } })
    expect(res.status).toBe(400)
    expect(await db.select().from(users)).toHaveLength(1)
  })

  it('with both userId and newUser, is a 400 and creates nothing', async () => {
    const res = await register({ userId: await defaultUserId(), newUser: { name: 'Sam' } })
    expect(res.status).toBe(400)
    expect((await res.json()).error).toBe('invalid_payload')
    expect(await db.select().from(users)).toHaveLength(1)
    expect(await db.select().from(devices)).toHaveLength(0)
  })

  it('stays behind the bootstrap secret', async () => {
    const res = await register({ newUser: { name: 'Sam' } }, null)
    expect(res.status).toBe(403)
    expect(await db.select().from(users)).toHaveLength(1)
    expect(await db.select().from(devices)).toHaveLength(0)
  })
})
