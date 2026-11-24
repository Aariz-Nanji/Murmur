import { buildAuthorizeUrl, DRIVE_FILE_SCOPE, GoogleOAuthError, type GoogleOAuth } from '@/google/oauth'

type Method = keyof GoogleOAuth

/**
 * Google's OAuth endpoints, in memory. Every test uses this, never `GoogleOAuthClient`.
 *
 * - `issueCode(code, grant)` makes a code the next `exchangeCode` accepts, once.
 * - `refresh(rt)` returns `ya29.fake-for-<rt>-<n>`, `n` counting refreshes on this instance, so a
 *   test can tell which refresh token (which user) a Drive call's token came from.
 * - A refresh token in `invalidRefreshTokens` answers `invalid_grant`, as a revoked one does.
 * - `rotateRefreshTokens` makes each refresh also return `<rt>-rotated-<n>`.
 */
export class FakeGoogleOAuth implements GoogleOAuth {
  calls: { method: Method; args: unknown }[] = []
  grants = new Map<string, { refreshToken: string; accessToken: string; scope?: string }>()
  invalidRefreshTokens = new Set<string>()
  revoked: string[] = []
  revokeThrows = false
  rotateRefreshTokens = false
  expiresInS = 3600

  private failures = new Map<Method, Error[]>()
  private refreshes = 0

  issueCode(code: string, grant: { refreshToken: string; accessToken: string; scope?: string }): void {
    this.grants.set(code, grant)
  }

  failNext(method: Method, error: Error, times = 1): void {
    const queue = this.failures.get(method) ?? []
    for (let i = 0; i < times; i++) queue.push(error)
    this.failures.set(method, queue)
  }

  count(method: Method): number {
    return this.calls.filter((c) => c.method === method).length
  }

  authorizeUrl(a: Parameters<GoogleOAuth['authorizeUrl']>[0]): string {
    this.calls.push({ method: 'authorizeUrl', args: a })
    return buildAuthorizeUrl({
      clientId: 'test-client-id.apps.googleusercontent.com',
      redirectUri: 'https://example.test/api/google/oauth/callback',
    }, a)
  }

  async exchangeCode(code: string, codeVerifier: string) {
    this.record('exchangeCode', { code, codeVerifier })
    const grant = this.grants.get(code)
    if (!grant) throw new GoogleOAuthError('invalid_grant', 'fake: unknown or used code')
    this.grants.delete(code)   // codes are single-use, as Google's are
    return { ...grant, expiresInS: this.expiresInS, scope: grant.scope ?? DRIVE_FILE_SCOPE }
  }

  async refresh(refreshToken: string) {
    this.record('refresh', { refreshToken })
    if (this.invalidRefreshTokens.has(refreshToken)) {
      throw new GoogleOAuthError('invalid_grant', 'fake: Token has been expired or revoked.')
    }
    this.refreshes += 1
    return {
      accessToken: `ya29.fake-for-${refreshToken}-${this.refreshes}`,
      expiresInS: this.expiresInS,
      ...(this.rotateRefreshTokens ? { refreshToken: `${refreshToken}-rotated-${this.refreshes}` } : {}),
    }
  }

  async revoke(token: string) {
    this.record('revoke', { token })
    if (this.revokeThrows) throw new GoogleOAuthError('unavailable', 'fake: revoke failed')
    this.revoked.push(token)
    this.invalidRefreshTokens.add(token)
    return true
  }

  private record(method: Method, args: unknown): void {
    this.calls.push({ method, args })
    const failure = this.failures.get(method)?.shift()
    if (failure) throw failure
  }
}
