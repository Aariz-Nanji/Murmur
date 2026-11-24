import { DriveError } from '@/google/drive'
import { GoogleOAuthError } from '@/google/oauth'
import type { ExportErrorCode } from '@/google/errors'

/**
 * The closed user-facing table lives in `google/errors.ts` (W1), so the OAuth callback can name
 * codes without importing the export runner. Re-exported here so export code has one import.
 */
export {
  EXPORT_ERROR_CODES, EXPORT_ERROR_MESSAGES, exportErrorJson, isExportErrorCode, type ExportErrorCode,
} from '@/google/errors'

/** After this many transient failures an item fails with the last transient code (spec "Rate limits"). */
export const MAX_ITEM_ATTEMPTS = 5

/** Google's recommended ceiling for exponential backoff on Drive. */
const BACKOFF_CAP_MS = 64_000

export type DriveFailure = { code: ExportErrorCode; transient: boolean; stopRun: boolean }

/**
 * What a failed Drive call means for one item, as the spec's "Rate limits, quotas, partial
 * failure" section lays out.
 *
 * - Rate limits (429, 403 rate reasons) and 5xx/network are **transient**: the item backs off and
 *   the run carries on with others.
 * - A full Drive **stops the run**, because every later upload would fail the same way.
 * - A 404 or 403-no-access reaching here is about the *parent folder* (a missing Doc is handled
 *   before this, in `records.ts`, by recreating it), so only that item fails, with the
 *   destination code, and the rest continue.
 * - A 401 here is one that survived the refresh-and-retry, which is odd enough to retry but not
 *   to name: it is `unknown`. An `invalid_grant` never reaches here; it pauses the run instead.
 * - Anything that is not a `DriveError` is a bug or a database hiccup: `unknown`, and retried,
 *   because `MAX_ITEM_ATTEMPTS` bounds it.
 */
export function classifyDriveError(e: unknown): DriveFailure {
  // Google's token endpoint unreachable while refreshing is the same outage, seen one hop earlier.
  if (e instanceof GoogleOAuthError && e.kind === 'unavailable') {
    return { code: 'drive_unavailable', transient: true, stopRun: false }
  }
  if (!(e instanceof DriveError)) return { code: 'unknown', transient: true, stopRun: false }
  switch (e.kind) {
    case 'rate_limited': return { code: 'rate_limited', transient: true, stopRun: false }
    case 'unavailable': return { code: 'drive_unavailable', transient: true, stopRun: false }
    case 'storage_full': return { code: 'storage_full', transient: false, stopRun: true }
    case 'not_found': return { code: 'destination_missing', transient: false, stopRun: false }
    case 'no_access': return { code: 'destination_no_access', transient: false, stopRun: false }
    case 'unauthorized': return { code: 'unknown', transient: true, stopRun: false }
    case 'bad_request': return { code: 'unknown', transient: false, stopRun: false }
  }
}

/**
 * `min(1000 · 2^n + jitter(0–1000), 64_000)`, Google's recommended curve. `random` is injectable
 * so a test can pin the jitter.
 */
export function driveBackoffMs(attempts: number, random: () => number = Math.random): number {
  const n = Math.max(0, attempts)
  return Math.min(1000 * 2 ** n + Math.floor(random() * 1000), BACKOFF_CAP_MS)
}
