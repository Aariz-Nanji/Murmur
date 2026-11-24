import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized, type AuthResult } from '@/auth/deviceKey'
import { missingGoogleConfig } from '@/google/config'
import type { GoogleDeps } from '@/google/connection'

/**
 * The seam between a thin `route.ts` and the logic it wraps (plan W1-6, step 2).
 *
 * A `route.ts` passes the production factory (`googleDeps`), and a test passes ready-made fakes.
 * Only the factory path checks the environment: a test's fakes carry their own config, and the
 * 503 tests go through the real `route.ts` files to prove the factory path refuses.
 */
export type DepsSource = GoogleDeps | (() => GoogleDeps)

export type Authed = Extract<AuthResult, { ok: true }>

export function json(body: unknown, status = 200): Response {
  return Response.json(body, { status })
}

export const notFound = () => json({ error: 'not_found' }, 404)
export const invalidPayload = (detail: string) => json({ error: 'invalid_payload', detail }, 400)

/** Names the variable, never its value: the same rule as the note pipeline's 503. */
function notConfigured(missing: string): Response {
  return json({ error: 'not_configured', detail: missing }, 503)
}

/** For the one unauthenticated route (the OAuth callback): config check, then the work. */
export async function withGoogle(source: DepsSource, fn: (deps: GoogleDeps) => Promise<Response>): Promise<Response> {
  if (typeof source === 'function') {
    const missing = missingGoogleConfig()
    if (missing) return notConfigured(missing)
    return fn(source())
  }
  return fn(source)
}

/**
 * Device authentication, then the configuration check, then the work. Authentication comes first
 * so an anonymous caller learns nothing about how the deployment is set up; the configuration
 * check comes before anything is written, so an unconfigured deployment touches nothing.
 */
export async function withAuthedGoogle(
  request: Request,
  source: DepsSource,
  fn: (deps: GoogleDeps, auth: Authed) => Promise<Response>,
): Promise<Response> {
  const db = typeof source === 'function' ? getDb() : source.db
  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)
  return withGoogle(source, (deps) => fn(deps, auth))
}

/**
 * The body as an object. An empty body is `{}` (several routes take `{}`); anything that is not
 * JSON is `null`, answered `400 invalid_json` as `POST /api/folders` does.
 */
export async function readBody(request: Request): Promise<Record<string, unknown> | null> {
  const text = await request.text()
  if (!text.trim()) return {}
  try {
    const parsed = JSON.parse(text)
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null
  } catch {
    return null
  }
}

export const invalidJson = () => json({ error: 'invalid_json' }, 400)
