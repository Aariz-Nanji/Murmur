import { describe, it, expect } from 'vitest'
import { DriveError } from '@/google/drive'
import { classifyDriveError, driveBackoffMs, EXPORT_ERROR_MESSAGES } from '@/export/failure'

describe('classifyDriveError', () => {
  const cases: [string, DriveError, ReturnType<typeof classifyDriveError>][] = [
    ['429', new DriveError('rate_limited', 429, 'x', 'rateLimitExceeded'),
      { code: 'rate_limited', transient: true, stopRun: false }],
    ['403 userRateLimitExceeded', new DriveError('rate_limited', 403, 'x', 'userRateLimitExceeded'),
      { code: 'rate_limited', transient: true, stopRun: false }],
    ['5xx', new DriveError('unavailable', 503, 'x'),
      { code: 'drive_unavailable', transient: true, stopRun: false }],
    ['network', new DriveError('unavailable', 0, 'x'),
      { code: 'drive_unavailable', transient: true, stopRun: false }],
    ['storage full', new DriveError('storage_full', 403, 'x', 'storageQuotaExceeded'),
      { code: 'storage_full', transient: false, stopRun: true }],
    ['parent gone', new DriveError('not_found', 404, 'x', 'notFound'),
      { code: 'destination_missing', transient: false, stopRun: false }],
    ['no access', new DriveError('no_access', 403, 'x', 'insufficientFilePermissions'),
      { code: 'destination_no_access', transient: false, stopRun: false }],
    ['401 after the refresh retry', new DriveError('unauthorized', 401, 'x'),
      { code: 'unknown', transient: true, stopRun: false }],
    ['400', new DriveError('bad_request', 400, 'x'),
      { code: 'unknown', transient: false, stopRun: false }],
  ]
  for (const [name, error, expected] of cases) {
    it(`classifies ${name}`, () => expect(classifyDriveError(error)).toEqual(expected))
  }

  it('treats anything that is not a DriveError as unknown and retryable', () => {
    expect(classifyDriveError(new Error('boom'))).toEqual({ code: 'unknown', transient: true, stopRun: false })
    expect(classifyDriveError('string')).toEqual({ code: 'unknown', transient: true, stopRun: false })
  })

  it('re-exports the closed message table', () => {
    expect(EXPORT_ERROR_MESSAGES.rate_limited).toContain('slow down')
  })
})

describe('driveBackoffMs', () => {
  it('doubles from one second, adds up to a second of jitter, and caps at 64s', () => {
    expect(driveBackoffMs(0, () => 0)).toBe(1000)
    expect(driveBackoffMs(1, () => 0)).toBe(2000)
    expect(driveBackoffMs(3, () => 0.5)).toBe(8500)
    expect(driveBackoffMs(5, () => 0.999)).toBe(32_999)
    expect(driveBackoffMs(6, () => 0.999)).toBe(64_000)
    expect(driveBackoffMs(20, () => 0)).toBe(64_000)
  })

  it('never goes negative or past the cap with real randomness', () => {
    for (let n = 0; n < 10; n++) {
      const ms = driveBackoffMs(n)
      expect(ms).toBeGreaterThanOrEqual(Math.min(1000 * 2 ** n, 64_000))
      expect(ms).toBeLessThanOrEqual(64_000)
    }
  })
})
