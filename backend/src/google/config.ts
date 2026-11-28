import { TOKEN_KEY_BYTES } from '@/google/crypto'

/**
 * Everything the Google side of the Drive export needs from the environment.
 *
 * `picker` is the fallback hosted Picker's settings, and is null unless both of its variables are
 * set: the primary path (Google's OAuth one-pick Picker) needs neither, so a deployment without
 * them is fully configured.
 */
export type GoogleConfig = {
  clientId: string
  clientSecret: string
  redirectUri: string
  tokenKey: Buffer
  previousTokenKey: Buffer | null
  picker: { apiKey: string; projectNumber: string } | null
}

const REQUIRED = ['GOOGLE_CLIENT_ID', 'GOOGLE_CLIENT_SECRET', 'GOOGLE_OAUTH_REDIRECT_URI', 'GOOGLE_TOKEN_KEY'] as const

/** A base64 key of exactly 32 bytes, or null. Never throws, so it cannot leak the value in a stack. */
function decodeKey(value: string | undefined): Buffer | null {
  if (!value) return null
  const buf = Buffer.from(value, 'base64')
  return buf.length === TOKEN_KEY_BYTES ? buf : null
}

/**
 * The first variable that is missing or unusable, by **name**, or null when the deployment is
 * configured. Never a value: this string goes into a `503 not_configured` body and into logs,
 * the same rule as `missingGeneratorConfig` in `notes/factory.ts`.
 *
 * A token key that does not decode to 32 bytes counts as missing, because a route that went ahead
 * would fail on the first encrypt with a message the operator would have to dig for.
 */
export function missingGoogleConfig(): string | null {
  for (const name of REQUIRED) if (!process.env[name]) return name
  if (!decodeKey(process.env.GOOGLE_TOKEN_KEY)) return 'GOOGLE_TOKEN_KEY'
  if (process.env.GOOGLE_TOKEN_KEY_PREVIOUS && !decodeKey(process.env.GOOGLE_TOKEN_KEY_PREVIOUS)) {
    return 'GOOGLE_TOKEN_KEY_PREVIOUS'
  }
  return null
}

export function googleConfig(): GoogleConfig {
  const missing = missingGoogleConfig()
  if (missing) throw new Error(`Google is not configured: ${missing} is missing or invalid`)
  const env = process.env as unknown as Record<(typeof REQUIRED)[number], string>
  const apiKey = process.env.GOOGLE_PICKER_API_KEY
  const projectNumber = process.env.GOOGLE_CLOUD_PROJECT_NUMBER
  return {
    clientId: env.GOOGLE_CLIENT_ID,
    clientSecret: env.GOOGLE_CLIENT_SECRET,
    redirectUri: env.GOOGLE_OAUTH_REDIRECT_URI,
    tokenKey: decodeKey(env.GOOGLE_TOKEN_KEY)!,
    previousTokenKey: decodeKey(process.env.GOOGLE_TOKEN_KEY_PREVIOUS),
    picker: apiKey && projectNumber ? { apiKey, projectNumber } : null,
  }
}
