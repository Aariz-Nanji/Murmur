import { createHash, timingSafeEqual } from 'node:crypto'
import { after } from 'next/server'
import { and, eq } from 'drizzle-orm'
import { driveFolders } from '@/db/schema'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { docUrl } from '@/google/drive'
import { redactSecrets } from '@/google/crypto'
import type { ExportDeps } from '@/export/deps'
import { createRun, parseExportRequest, userCapture } from '@/export/runs'
import {
  cancelRun, drainExports, EXPORT_DRAIN_BUDGET_MS, listRuns, retryRun, runItems, runSummary, sweepExports,
} from '@/export/run'
import { exportsForCapture } from '@/export/records'
import { driveFolderRefJson } from '@/export/destinations'

/**
 * The export routes' handlers, each `handle…(request, deps)`. The `route.ts` files are thin
 * wrappers that check configuration and build production deps; tests call these directly with
 * W1's `fakeGoogleDeps` (`FakeDriveClient`, `FakeGoogleOAuth`). Handlers live here, not in `route.ts`, because Next
 * refuses a route module that exports anything but its methods and config.
 *
 * Every handler takes the user from authentication only, and every id that is not this user's
 * answers `404 not_found`, never `403`, so a response never confirms that someone else's id exists.
 */

const notFound = () => Response.json({ error: 'not_found' }, { status: 404 })
const invalid = (detail: string) => Response.json({ error: 'invalid_payload', detail }, { status: 400 })

async function readJson(request: Request): Promise<{ ok: true; body: unknown } | { ok: false }> {
  const text = await request.text()
  if (text.trim() === '') return { ok: true, body: {} }
  try {
    return { ok: true, body: JSON.parse(text) }
  } catch {
    return { ok: false }
  }
}

/**
 * Schedule a drain after the response, the same shape as the post-sync note drain. E468 ("outside
 * a request scope") is what a directly-invoked handler hits in tests; anything else is a
 * deployment fault worth logging, and none of them fails the request, because the run is
 * already durably created and the client's `POST /api/exports/run` loop does the work regardless.
 */
function drainAfterResponse(deps: ExportDeps, userId: string, startedAt: number): void {
  try {
    after(async () => {
      await drainExports(deps, userId, { budgetMs: EXPORT_DRAIN_BUDGET_MS - (Date.now() - startedAt) })
    })
  } catch (error) {
    if ((error as { __NEXT_ERROR_CODE?: string } | null)?.__NEXT_ERROR_CODE !== 'E468') {
      console.error('could not schedule the export drain:', redactSecrets(error instanceof Error ? error.message : String(error)))
    }
  }
}

/** `POST /api/exports` */
export async function handleCreateExport(request: Request, deps: ExportDeps): Promise<Response> {
  const startedAt = Date.now()
  const auth = await authenticateRequest(request, deps.db)
  if (!auth.ok) return unauthorized(auth.reason)
  const json = await readJson(request)
  if (!json.ok) return invalid('Body must be valid JSON.')
  const parsed = parseExportRequest(json.body)
  if (!parsed.ok) return invalid(parsed.error)

  const created = await createRun(deps, auth.userId, auth.deviceId, parsed.value)
  if (!created.ok) {
    return Response.json(
      created.runId ? { error: created.error, runId: created.runId } : { error: created.error },
      { status: created.status },
    )
  }
  drainAfterResponse(deps, auth.userId, startedAt)
  return Response.json({ run: await runSummary(deps.db, auth.userId, created.run.id) }, { status: 202 })
}

/** `GET /api/exports?active=true&limit=20` */
export async function handleListExports(request: Request, deps: ExportDeps): Promise<Response> {
  const auth = await authenticateRequest(request, deps.db)
  if (!auth.ok) return unauthorized(auth.reason)
  const url = new URL(request.url)
  const limit = Number(url.searchParams.get('limit') ?? 20)
  if (!Number.isInteger(limit) || limit < 1) return invalid('limit must be a positive integer.')
  const items = await listRuns(deps.db, auth.userId, { active: url.searchParams.get('active') === 'true', limit })
  return Response.json({ items })
}

/** `GET /api/exports/:id?items=failed|skipped|all&limit=500` */
export async function handleGetExport(request: Request, deps: ExportDeps, id: string): Promise<Response> {
  const auth = await authenticateRequest(request, deps.db)
  if (!auth.ok) return unauthorized(auth.reason)
  const url = new URL(request.url)
  const filter = url.searchParams.get('items') ?? 'failed'
  if (filter !== 'failed' && filter !== 'skipped' && filter !== 'all') {
    return invalid('items must be "failed", "skipped" or "all".')
  }
  const limit = Number(url.searchParams.get('limit') ?? 500)
  if (!Number.isInteger(limit) || limit < 1) return invalid('limit must be a positive integer.')
  const run = await runSummary(deps.db, auth.userId, id)
  if (!run) return notFound()
  const items = await runItems(deps.db, auth.userId, id, filter, limit)
  return Response.json({ run, items })
}

/** `POST /api/exports/run`: work this user's runs for one budget, then report. */
export async function handleRunExports(request: Request, deps: ExportDeps, startedAt = Date.now()): Promise<Response> {
  const auth = await authenticateRequest(request, deps.db)
  if (!auth.ok) return unauthorized(auth.reason)
  const result = await drainExports(deps, auth.userId, {
    budgetMs: EXPORT_DRAIN_BUDGET_MS - (Date.now() - startedAt),
  })
  const runs = await listRuns(deps.db, auth.userId, { active: true, limit: 20 })
  return Response.json({ steps: result.steps, active: result.active, runs })
}

/**
 * `GET /api/exports/sweep`: the scheduled sweep (`sweepExports`), for a Vercel Cron.
 *
 * **Not scheduled.** No `crons` entry in `vercel.json` names this path and no deployment has
 * `CRON_SECRET` set, so today nothing calls it and it answers `503` to anyone who does. Turning
 * it on is the owner's decision, because it changes spec decision 16 ("an export advances only
 * while an app is open"): set `CRON_SECRET` in the project environment, and add
 * `{ "crons": [{ "path": "/api/exports/sweep", "schedule": "*\/10 * * * *" }] }` to `vercel.json`.
 *
 * `GET`, because that is what a Vercel Cron sends, with `Authorization: Bearer $CRON_SECRET`.
 * That secret is the only credential accepted: a device key is not, since this works every
 * user's exports. It fails closed: with `CRON_SECRET` unset the route refuses everyone, and the
 * check comes before the configuration is read or anything is claimed. `deps` is a factory so
 * that an unauthorised caller learns nothing about the deployment's Google configuration.
 */
export async function handleSweepExports(
  request: Request, deps: ExportDeps | (() => ExportDeps | Response), startedAt = Date.now(),
): Promise<Response> {
  const expected = process.env.CRON_SECRET
  if (!expected) return Response.json({ error: 'not_configured', detail: 'CRON_SECRET' }, { status: 503 })
  const supplied = request.headers.get('authorization') ?? ''
  // Fixed-length digests, so the comparison leaks neither the secret's length nor a prefix.
  const digest = (s: string) => createHash('sha256').update(s).digest()
  if (!timingSafeEqual(digest(supplied), digest(`Bearer ${expected}`))) return unauthorized('invalid_cron_secret')

  const resolved = typeof deps === 'function' ? deps() : deps
  if (resolved instanceof Response) return resolved
  return Response.json(await sweepExports(resolved, { budgetMs: EXPORT_DRAIN_BUDGET_MS - (Date.now() - startedAt) }))
}

/** `POST /api/exports/:id/retry` with `{ itemIds?: string[] }` */
export async function handleRetryExport(request: Request, deps: ExportDeps, id: string): Promise<Response> {
  const startedAt = Date.now()
  const auth = await authenticateRequest(request, deps.db)
  if (!auth.ok) return unauthorized(auth.reason)
  const json = await readJson(request)
  if (!json.ok) return invalid('Body must be valid JSON.')
  const body = (json.body ?? {}) as { itemIds?: unknown }
  if (body.itemIds !== undefined
    && !(Array.isArray(body.itemIds) && body.itemIds.every((x) => typeof x === 'string'))) {
    return invalid('itemIds must be an array of item ids.')
  }
  const result = await retryRun(deps.db, auth.userId, id, body.itemIds as string[] | undefined)
  if (!result.ok) {
    return Response.json(
      result.runId ? { error: result.error, runId: result.runId } : { error: result.error },
      { status: result.status },
    )
  }
  drainAfterResponse(deps, auth.userId, startedAt)
  return Response.json({ run: result.run }, { status: 202 })
}

/** `POST /api/exports/:id/cancel` */
export async function handleCancelExport(request: Request, deps: ExportDeps, id: string): Promise<Response> {
  const auth = await authenticateRequest(request, deps.db)
  if (!auth.ok) return unauthorized(auth.reason)
  const run = await cancelRun(deps.db, auth.userId, id)
  if (!run) return notFound()
  return Response.json({ run })
}

/** `GET /api/captures/:id/exports`: where this lecture is in Drive, for the "In Drive" line. */
export async function handleCaptureExports(request: Request, deps: ExportDeps, captureId: string): Promise<Response> {
  const auth = await authenticateRequest(request, deps.db)
  if (!auth.ok) return unauthorized(auth.reason)
  const capture = await userCapture(deps.db, auth.userId, captureId)
  if (!capture) return notFound()
  const records = await exportsForCapture(deps.db, auth.userId, capture.id)
  const items = []
  for (const r of records) {
    const [row] = await deps.db.select().from(driveFolders).where(and(
      eq(driveFolders.userId, auth.userId), eq(driveFolders.driveFolderId, r.parentDriveFolderId),
    )).limit(1)
    items.push({
      destination: row ? driveFolderRefJson(row)
        : r.parentDriveFolderId === 'root' ? driveFolderRefJson(null)
          : { driveFolderId: r.parentDriveFolderId, name: null },
      docUrl: docUrl(r.driveFileId),
      exportedAt: r.exportedAt.toISOString(),
    })
  }
  return Response.json({ items })
}
