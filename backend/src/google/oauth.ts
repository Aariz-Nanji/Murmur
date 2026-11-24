import { redactSecrets } from '@/google/crypto'
import type { GoogleConfig } from '@/google/config'

/**
 * Google's OAuth endpoints, for the server's **Web application** client: authorization code with
 * PKCE (S256), `access_type=offline` and `prompt=consent`, so every consent returns a refresh
 * token.
 *
 * **The only scope is `drive.file`.** It is non-sensitive, needs no security assessment, and
 * covers everything the export does (spec, "Scope: drive.file only"). Spec test 25 greps
 * `src/google` for any other `googleapis.com/auth/` string, so adding one is a test failure, not a
 * review comment. If W1-0 Q2 shows `about.get` refuses `drive.file` alone, the fix is to add
 * `openid email` to the *connect* request only — and to that test.
 *
 * UNVERIFIED until W1-0: the token and revoke endpoints' request and response shapes, and that a
 * Web client may use the one-pick Picker parameters at all (Q1).
 */

export const DRIVE_FILE_SCOPE = 'https://www.googleapis.com/auth/drive.file'

// UNVERIFIED until W1-0: endpoints.
const AUTHORIZE_URL = 'https://accounts.google.com/o/oauth2/v2/auth'
const TOKEN_URL = 'https://oauth2.googleapis.com/token'
const REVOKE_URL = 'https://oauth2.googleapis.com/revoke'

export interface GoogleOAuth {
  authorizeUrl(a: { state: string; codeChallenge: string; pick?: { multiple: boolean }; loginHint?: string }): string
  exchangeCode(code: string, codeVerifier: string): Promise<{
    refreshToken: string; accessToken: string; expiresInS: number; scope: string
  }>
  refresh(refreshToken: string): Promise<{ accessToken: string; expiresInS: number; refreshToken?: string }>
  /** True when Google accepted the revocation. May throw on a network failure. */
  revoke(token: string): Promise<boolean>
}

/**
 * `invalid_grant` is the one the caller acts on: the refresh token (or authorization code) is no
 * longer honoured, so the connection needs the person to connect again. `unavailable` is
 * transient. Everything else is `bad_request` — a configuration fault, not the person's.
 */
export class GoogleOAuthError extends Error {
  kind: 'invalid_grant' | 'unavailable' | 'bad_request'

  constructor(kind: GoogleOAuthError['kind'], message: string) {
    super(redactSecrets(message))
    this.name = 'GoogleOAuthError'
    this.kind = kind
  }
}

/**
 * The authorize URL. The connect URL and the pick URL differ only by the four one-pick parameters
 * and the login hint (spec, "The authorize URL for picking").
 *
 * UNVERIFIED until W1-0 (Q1): `trigger_onepick`, `allow_folder_selection`, `mimetypes` and
 * `allow_multiple` are documented for desktop and mobile clients; whether Google honours them for
 * a Web client is what Q1 asks. If not, W1-6's hosted Picker replaces this for picking.
 */
export function buildAuthorizeUrl(
  client: { clientId: string; redirectUri: string },
  a: { state: string; codeChallenge: string; pick?: { multiple: boolean }; loginHint?: string },
): string {
  const url = new URL(AUTHORIZE_URL)
  const p = url.searchParams
  p.set('client_id', client.clientId)
  p.set('redirect_uri', client.redirectUri)
  p.set('response_type', 'code')
  p.set('scope', DRIVE_FILE_SCOPE)
  p.set('access_type', 'offline')
  p.set('prompt', 'consent')
  if (a.pick) {
    p.set('trigger_onepick', 'true')
    p.set('allow_folder_selection', 'true')
    p.set('mimetypes', 'application/vnd.google-apps.folder')
    p.set('allow_multiple', a.pick.multiple ? 'true' : 'false')
  }
  if (a.loginHint) p.set('login_hint', a.loginHint)
  p.set('state', a.state)
  p.set('code_challenge', a.codeChallenge)
  p.set('code_challenge_method', 'S256')
  return url.toString()
}

type TokenResponse = {
  access_token?: string; refresh_token?: string; expires_in?: number; scope?: string
  error?: string; error_description?: string
}

export class GoogleOAuthClient implements GoogleOAuth {
  private readonly fetchImpl: typeof fetch

  constructor(
    private readonly config: Pick<GoogleConfig, 'clientId' | 'clientSecret' | 'redirectUri'>,
    fetchImpl?: typeof fetch,
  ) {
    this.fetchImpl = fetchImpl ?? ((...args) => fetch(...args))
  }

  authorizeUrl(a: Parameters<GoogleOAuth['authorizeUrl']>[0]): string {
    return buildAuthorizeUrl(this.config, a)
  }

  /** One form POST, with every failure turned into a redacted `GoogleOAuthError`. */
  private async post(url: string, form: Record<string, string>, secrets: string[]): Promise<{ status: number; body: TokenResponse }> {
    let res: Response
    try {
      res = await this.fetchImpl(url, {
        method: 'POST',
        headers: { 'content-type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams(form).toString(),
      })
    } catch (e) {
      throw new GoogleOAuthError('unavailable', this.scrub(`OAuth network error: ${e instanceof Error ? e.message : String(e)}`, secrets))
    }
    const text = await res.text().catch(() => '')
    let body: TokenResponse = {}
    try { body = text ? JSON.parse(text) : {} } catch { /* not JSON: classified by status below */ }
    if (res.ok) return { status: res.status, body }

    const detail = this.scrub(`OAuth ${res.status} ${body.error ?? ''} ${body.error_description ?? text.slice(0, 200)}`, secrets)
    if (body.error === 'invalid_grant') throw new GoogleOAuthError('invalid_grant', detail)
    if (res.status >= 500 || res.status === 429) throw new GoogleOAuthError('unavailable', detail)
    throw new GoogleOAuthError('bad_request', detail)
  }

  private scrub(text: string, secrets: string[]): string {
    let out = text
    for (const s of [...secrets, this.config.clientSecret]) if (s && s.length >= 4) out = out.split(s).join('[redacted]')
    return redactSecrets(out)
  }

  async exchangeCode(code: string, codeVerifier: string) {
    const { body } = await this.post(TOKEN_URL, {
      grant_type: 'authorization_code',
      code,
      code_verifier: codeVerifier,
      client_id: this.config.clientId,
      client_secret: this.config.clientSecret,
      redirect_uri: this.config.redirectUri,
    }, [code, codeVerifier])
    if (!body.access_token || !body.refresh_token || typeof body.expires_in !== 'number') {
      // `prompt=consent` with `access_type=offline` should always return a refresh token. One
      // that did not cannot be used for a background export, so it is refused rather than stored.
      throw new GoogleOAuthError('bad_request', 'OAuth exchange returned no refresh token')
    }
    return {
      refreshToken: body.refresh_token,
      accessToken: body.access_token,
      expiresInS: body.expires_in,
      scope: body.scope ?? '',
    }
  }

  async refresh(refreshToken: string) {
    const { body } = await this.post(TOKEN_URL, {
      grant_type: 'refresh_token',
      refresh_token: refreshToken,
      client_id: this.config.clientId,
      client_secret: this.config.clientSecret,
    }, [refreshToken])
    if (!body.access_token || typeof body.expires_in !== 'number') {
      throw new GoogleOAuthError('bad_request', 'OAuth refresh returned no access token')
    }
    return {
      accessToken: body.access_token,
      expiresInS: body.expires_in,
      ...(body.refresh_token ? { refreshToken: body.refresh_token } : {}),
    }
  }

  async revoke(token: string): Promise<boolean> {
    try {
      await this.post(REVOKE_URL, { token }, [token])
      return true
    } catch (e) {
      // A 4xx means Google no longer knows the token (already revoked or expired): nothing left
      // to cancel, so the answer is "not revoked by us" rather than an error. A network failure
      // propagates, and the caller reports `revoked: false`.
      if (e instanceof GoogleOAuthError && e.kind !== 'unavailable') return false
      throw e
    }
  }
}
