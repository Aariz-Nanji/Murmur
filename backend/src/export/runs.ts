import { and, asc, eq, inArray, isNull, or, sql, type SQL } from 'drizzle-orm'
import type { DbClient } from '@/db/client'
import {
  captures, devices, users, exportRuns, googleConnections, folderMappings, ACTIVE_EXPORT_RUN_STATUSES,
  type ExportRunRow, type GoogleConnectionRow,
} from '@/db/schema'
import { isUuid } from '@/api/ids'
import type { ExportDeps } from '@/export/deps'
import { driveFolderByRef, ROOT_REF } from '@/export/destinations'

export type ExportRequest =
  | { kind: 'bulk'; mode: 'mirror' | 'map'; destination?: string; unmapped?: 'default' | 'create' | 'skip';
      includeTranscript?: boolean; timeZone?: string }
  | { kind: 'single'; captureId: string; destination?: string; includeTranscript?: boolean; timeZone?: string }

/** Only these capture types are exported. Dictation is a voice memo, not a lecture (decision 6). */
export const EXPORTABLE_TYPES = ['lecture', 'meeting'] as const

function validTimeZone(tz: string): boolean {
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: tz })
    return true
  } catch {
    return false
  }
}

/**
 * Validate the `POST /api/exports` body. Unknown keys are ignored rather than refused, so an
 * older server tolerates a newer client. The result is what `export_runs.request` stores, so
 * "Export again" replays exactly what was asked.
 */
export function parseExportRequest(body: unknown): { ok: true; value: ExportRequest } | { ok: false; error: string } {
  if (!body || typeof body !== 'object' || Array.isArray(body)) return { ok: false, error: 'Body must be a JSON object.' }
  const b = body as Record<string, unknown>

  const common: { destination?: string; includeTranscript?: boolean; timeZone?: string } = {}
  if (b.destination !== undefined && b.destination !== null) {
    if (typeof b.destination !== 'string' || !(isUuid(b.destination) || b.destination === ROOT_REF)) {
      return { ok: false, error: 'destination must be a Drive folder id from /api/drive/folders, or "root".' }
    }
    common.destination = b.destination
  }
  if (b.includeTranscript !== undefined) {
    if (typeof b.includeTranscript !== 'boolean') return { ok: false, error: 'includeTranscript must be a boolean.' }
    common.includeTranscript = b.includeTranscript
  }
  if (b.timeZone !== undefined) {
    if (typeof b.timeZone !== 'string' || !validTimeZone(b.timeZone)) {
      return { ok: false, error: 'timeZone must be an IANA time zone such as Europe/London.' }
    }
    common.timeZone = b.timeZone
  }

  if (b.kind === 'bulk') {
    if (b.mode !== 'mirror' && b.mode !== 'map') return { ok: false, error: 'mode must be "mirror" or "map".' }
    const value: ExportRequest = { kind: 'bulk', mode: b.mode, ...common }
    if (b.unmapped !== undefined) {
      if (b.unmapped !== 'default' && b.unmapped !== 'create' && b.unmapped !== 'skip') {
        return { ok: false, error: 'unmapped must be "default", "create" or "skip".' }
      }
      if (b.mode !== 'map') return { ok: false, error: 'unmapped applies to map mode only.' }
      value.unmapped = b.unmapped
    }
    return { ok: true, value }
  }
  if (b.kind === 'single') {
    if (typeof b.captureId !== 'string' || !isUuid(b.captureId)) return { ok: false, error: 'captureId must be a uuid.' }
    return { ok: true, value: { kind: 'single', captureId: b.captureId, ...common } }
  }
  return { ok: false, error: 'kind must be "bulk" or "single".' }
}

/**
 * The condition "this capture belongs to `userId`": synced by one of the user's devices, or (for
 * the nullable `device_id` no row should have) owned by the default user.
 */
function ownedBy(userId: string): SQL {
  return or(
    eq(devices.userId, userId),
    and(isNull(captures.deviceId),
      sql`exists (select 1 from ${users} where ${users.id} = ${userId} and ${users.isDefault})`),
  ) as SQL
}

/** The user's exportable captures, oldest first, tie-broken on id (spec "Prepare", step 3). */
export async function userCaptureIds(db: DbClient, userId: string): Promise<string[]> {
  const rows = await db.select({ id: captures.id }).from(captures)
    .leftJoin(devices, eq(captures.deviceId, devices.id))
    .where(and(ownedBy(userId), inArray(captures.type, [...EXPORTABLE_TYPES])))
    .orderBy(asc(captures.startedAt), asc(captures.id))
  return rows.map((r) => r.id)
}

/** One capture, only if it is the user's. */
export async function userCapture(db: DbClient, userId: string, captureId: string) {
  if (!isUuid(captureId)) return null
  const [row] = await db.select({ capture: captures }).from(captures)
    .leftJoin(devices, eq(captures.deviceId, devices.id))
    .where(and(eq(captures.id, captureId), ownedBy(userId)))
    .limit(1)
  return row?.capture ?? null
}

export async function activeBulkRun(db: DbClient, userId: string): Promise<ExportRunRow | null> {
  const [row] = await db.select().from(exportRuns).where(and(
    eq(exportRuns.userId, userId), eq(exportRuns.kind, 'bulk'),
    inArray(exportRuns.status, [...ACTIVE_EXPORT_RUN_STATUSES]),
  )).limit(1)
  return row ?? null
}

const isUniqueViolation = (e: unknown) => {
  const err = e as { code?: string; cause?: { code?: string } }
  return err?.code === '23505' || err?.cause?.code === '23505'
}

/**
 * Create a run in `pending`. Nothing touches Drive here; `prepareRun` does that on the first
 * drain. The checks are the ones a person can act on at once: not connected, needs reconnect,
 * no default folder, a destination or lecture that is not theirs (404), or an export already
 * running (409 with its id, so the app opens it).
 */
export async function createRun(deps: ExportDeps, userId: string, deviceId: string, req: ExportRequest): Promise<
  { ok: true; run: ExportRunRow } | { ok: false; status: 404 | 409; error: string; runId?: string }
> {
  try {
    // Admission holds the connection row FOR SHARE until the run is inserted, so it is fenced
    // against a disconnect or a replace (which lock it FOR UPDATE, cancel, then delete it): a
    // run either exists before they cancel, and is cancelled, or finds no connection at all.
    return await deps.db.transaction(async (tx) => {
      const [connection] = await tx.select().from(googleConnections)
        .where(eq(googleConnections.userId, userId)).limit(1).for('share')
      return admit(tx, connection, userId, deviceId, req)
    })
  } catch (error) {
    // Two devices pressing "Export all" at once: the partial unique index lets one through.
    if (req.kind === 'bulk' && isUniqueViolation(error)) {
      const active = await activeBulkRun(deps.db, userId)
      return { ok: false, status: 409, error: 'export_in_progress', runId: active?.id }
    }
    throw error
  }
}

async function admit(
  db: DbClient, connection: GoogleConnectionRow | undefined, userId: string, deviceId: string, req: ExportRequest,
): Promise<{ ok: true; run: ExportRunRow } | { ok: false; status: 404 | 409; error: string; runId?: string }> {
  if (!connection) return { ok: false, status: 409, error: 'not_connected' }
  if (connection.status === 'needs_reconnect') return { ok: false, status: 409, error: 'needs_reconnect' }

  if (req.destination && req.destination !== ROOT_REF) {
    const row = await driveFolderByRef(db, userId, connection.id, req.destination)
    if (!row) return { ok: false, status: 404, error: 'not_found' }
  }
  if (req.kind === 'single') {
    const capture = await userCapture(db, userId, req.captureId)
    if (!capture) return { ok: false, status: 404, error: 'not_found' }
    // With no destination and no default, the folder's pairing is the only place it can go.
    if (!req.destination && !connection.defaultDriveFolderId) {
      const paired = capture.folderId
        ? (await db.select().from(folderMappings).where(and(
          eq(folderMappings.userId, userId), eq(folderMappings.connectionId, connection.id),
          eq(folderMappings.folderId, capture.folderId),
        )).limit(1))[0]
        : undefined
      if (!paired) return { ok: false, status: 409, error: 'no_default_folder' }
    }
  } else if (!req.destination && !connection.defaultDriveFolderId) {
    return { ok: false, status: 409, error: 'no_default_folder' }
  }

  if (req.kind === 'bulk') {
    const active = await activeBulkRun(db, userId)
    if (active) return { ok: false, status: 409, error: 'export_in_progress', runId: active.id }
  }

  const [run] = await db.insert(exportRuns).values({
    userId, connectionId: connection.id, googleAccountId: connection.googleAccountId,
    kind: req.kind, mode: req.kind === 'single' ? 'single' : req.mode,
    request: req as unknown as Record<string, unknown>, createdByDeviceId: deviceId,
  }).returning()
  return { ok: true, run }
}
