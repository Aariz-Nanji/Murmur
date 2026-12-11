import type { GoogleDeps } from '@/google/connection'

/**
 * What the export runner and its routes touch: W1's `GoogleDeps` (database, OAuth, Drive,
 * config). Tests pass `fakeGoogleDeps(db)` from `tests/helpers/google.ts`, so the token path a
 * test exercises (`accessTokenFor`, its cache, `invalid_grant` pausing runs) is production's.
 */
export type ExportDeps = GoogleDeps

/**
 * Every Drive call goes through W1-5's `withDriveRetryOn401`: the user's token, refreshed once
 * and retried once on a 401. `ConnectionUnavailableError` is what it throws when the connection
 * is gone or needs reconnecting; the runner pauses rather than counting an attempt.
 */
export {
  withDriveRetryOn401 as withDrive,
  ConnectionUnavailableError as ConnectionLostError,
  AccountMismatchError,
  type DriveCallGuard,
} from '@/google/connection'
