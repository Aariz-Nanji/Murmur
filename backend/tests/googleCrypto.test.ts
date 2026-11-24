import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import {
  encryptRefreshToken, decryptRefreshToken, TokenDecryptError, redactSecrets,
} from '@/google/crypto'
import { missingGoogleConfig, googleConfig } from '@/google/config'
import {
  EXPORT_ERROR_CODES, EXPORT_ERROR_MESSAGES, exportErrorJson, isExportErrorMessage,
} from '@/google/errors'
import { TEST_TOKEN_KEY, TEST_PREVIOUS_TOKEN_KEY } from './helpers/google'

const USER_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
const USER_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
// Shaped like a Google refresh token, and obviously not one.
const TOKEN = '1//test-refresh-token-not-real'
const keys = { current: TEST_TOKEN_KEY, previous: null }

describe('refresh token encryption (spec test 28)', () => {
  it('round-trips', () => {
    const blob = encryptRefreshToken(TOKEN, USER_A, TEST_TOKEN_KEY)
    expect(blob.startsWith('v1.')).toBe(true)
    expect(blob.split('.')).toHaveLength(4)
    expect(blob).not.toContain(TOKEN)
    expect(decryptRefreshToken(blob, USER_A, keys)).toBe(TOKEN)
  })

  it('uses a fresh iv every time', () => {
    expect(encryptRefreshToken(TOKEN, USER_A, TEST_TOKEN_KEY))
      .not.toBe(encryptRefreshToken(TOKEN, USER_A, TEST_TOKEN_KEY))
  })

  it("fails for another user's id (the user id is authenticated data; spec test 5)", () => {
    const blob = encryptRefreshToken(TOKEN, USER_B, TEST_TOKEN_KEY)
    expect(() => decryptRefreshToken(blob, USER_A, keys)).toThrow(TokenDecryptError)
  })

  it.each([1, 2, 3])('fails when part %i (iv, tag, ciphertext) is tampered with', (part) => {
    const pieces = encryptRefreshToken(TOKEN, USER_A, TEST_TOKEN_KEY).split('.')
    const bytes = Buffer.from(pieces[part], 'base64url')
    bytes[0] ^= 0x01
    pieces[part] = bytes.toString('base64url')
    expect(() => decryptRefreshToken(pieces.join('.'), USER_A, keys)).toThrow(TokenDecryptError)
  })

  it('fails on a malformed blob or an unknown version, as a TokenDecryptError', () => {
    expect(() => decryptRefreshToken('nonsense', USER_A, keys)).toThrow(TokenDecryptError)
    const blob = encryptRefreshToken(TOKEN, USER_A, TEST_TOKEN_KEY)
    expect(() => decryptRefreshToken(blob.replace(/^v1/, 'v2'), USER_A, keys)).toThrow(TokenDecryptError)
  })

  it('fails under the wrong key', () => {
    const blob = encryptRefreshToken(TOKEN, USER_A, TEST_PREVIOUS_TOKEN_KEY)
    expect(() => decryptRefreshToken(blob, USER_A, keys)).toThrow(TokenDecryptError)
  })

  it('decrypts with the previous key during a rotation', () => {
    const blob = encryptRefreshToken(TOKEN, USER_A, TEST_PREVIOUS_TOKEN_KEY)
    expect(decryptRefreshToken(blob, USER_A, { current: TEST_TOKEN_KEY, previous: TEST_PREVIOUS_TOKEN_KEY })).toBe(TOKEN)
  })

  it('refuses a key that is not exactly 32 bytes', () => {
    expect(() => encryptRefreshToken(TOKEN, USER_A, Buffer.alloc(31))).toThrow(/32 bytes/)
    expect(() => encryptRefreshToken(TOKEN, USER_A, Buffer.alloc(33))).toThrow(/32 bytes/)
  })

  it('never puts the token in an error message', () => {
    try {
      decryptRefreshToken(encryptRefreshToken(TOKEN, USER_B, TEST_TOKEN_KEY), USER_A, keys)
    } catch (e) {
      expect(String((e as Error).message)).not.toContain(TOKEN)
    }
  })
})

describe('missingGoogleConfig', () => {
  const NAMES = [
    'GOOGLE_CLIENT_ID', 'GOOGLE_CLIENT_SECRET', 'GOOGLE_OAUTH_REDIRECT_URI', 'GOOGLE_TOKEN_KEY',
    'GOOGLE_TOKEN_KEY_PREVIOUS', 'GOOGLE_PICKER_API_KEY', 'GOOGLE_CLOUD_PROJECT_NUMBER',
  ]
  const saved: Record<string, string | undefined> = {}
  beforeEach(() => {
    for (const n of NAMES) saved[n] = process.env[n]
    process.env.GOOGLE_CLIENT_ID = 'test-client-id.apps.googleusercontent.com'
    process.env.GOOGLE_CLIENT_SECRET = 'test-client-secret'
    process.env.GOOGLE_OAUTH_REDIRECT_URI = 'https://example.test/api/google/oauth/callback'
    process.env.GOOGLE_TOKEN_KEY = TEST_TOKEN_KEY.toString('base64')
    delete process.env.GOOGLE_TOKEN_KEY_PREVIOUS
    delete process.env.GOOGLE_PICKER_API_KEY
    delete process.env.GOOGLE_CLOUD_PROJECT_NUMBER
  })
  afterEach(() => {
    for (const n of NAMES) {
      if (saved[n] === undefined) delete process.env[n]
      else process.env[n] = saved[n]
    }
  })

  it('is null when everything required is set, and the config parses', () => {
    expect(missingGoogleConfig()).toBeNull()
    const config = googleConfig()
    expect(config.tokenKey.equals(TEST_TOKEN_KEY)).toBe(true)
    expect(config.previousTokenKey).toBeNull()
    expect(config.picker).toBeNull()
  })

  it('names GOOGLE_TOKEN_KEY when it is unset', () => {
    delete process.env.GOOGLE_TOKEN_KEY
    expect(missingGoogleConfig()).toBe('GOOGLE_TOKEN_KEY')
    expect(() => googleConfig()).toThrow(/GOOGLE_TOKEN_KEY/)
  })

  it.each(['GOOGLE_CLIENT_ID', 'GOOGLE_CLIENT_SECRET', 'GOOGLE_OAUTH_REDIRECT_URI'])('names %s when it is unset', (name) => {
    delete process.env[name]
    expect(missingGoogleConfig()).toBe(name)
  })

  it('names GOOGLE_TOKEN_KEY when it does not decode to 32 bytes, without echoing it', () => {
    process.env.GOOGLE_TOKEN_KEY = Buffer.alloc(16, 7).toString('base64')
    const missing = missingGoogleConfig()
    expect(missing).toBe('GOOGLE_TOKEN_KEY')
    expect(missing).not.toContain(process.env.GOOGLE_TOKEN_KEY)
  })

  it('names GOOGLE_TOKEN_KEY_PREVIOUS when it is set but malformed', () => {
    process.env.GOOGLE_TOKEN_KEY_PREVIOUS = 'short'
    expect(missingGoogleConfig()).toBe('GOOGLE_TOKEN_KEY_PREVIOUS')
  })

  it('never echoes a value, even the client secret', () => {
    delete process.env.GOOGLE_OAUTH_REDIRECT_URI
    const message = (() => { try { googleConfig(); return '' } catch (e) { return (e as Error).message } })()
    expect(message).not.toContain('test-client-secret')
    expect(message).not.toContain(TEST_TOKEN_KEY.toString('base64'))
  })

  it('reads the fallback Picker settings only when both are set', () => {
    process.env.GOOGLE_PICKER_API_KEY = 'test-picker-key'
    expect(googleConfig().picker).toBeNull()
    process.env.GOOGLE_CLOUD_PROJECT_NUMBER = '123456789012'
    expect(googleConfig().picker).toEqual({ apiKey: 'test-picker-key', projectNumber: '123456789012' })
    expect(googleConfig().previousTokenKey).toBeNull()
  })
})

describe('redactSecrets', () => {
  it.each([
    ['an access token', 'token ya29.a0AfH6SMBx-test_value.more', 'ya29.a0AfH6SMBx'],
    ['a refresh token', 'refresh 1//0gTestRefresh-Token_value', '1//0gTestRefresh'],
    ['a bearer header', 'Authorization: Bearer abc.DEF-123_xyz', 'abc.DEF-123_xyz'],
    ['a device key', 'key mk_AbCdEf0123456789abcdef', 'mk_AbCdEf0123456789'],
    ['a Google client secret', 'secret GOCSPX-test_Secret-value1', 'GOCSPX-test_Secret'],
    ['an authorization code', 'code=4/0AX4XfWtest-auth-code_value', '4/0AX4XfWtest'],
  ])('removes %s', (_label, text, secret) => {
    const out = redactSecrets(text)
    expect(out).not.toContain(secret)
    expect(out).toContain('[redacted]')
  })

  it('removes the configured client secret by value, whatever its shape', () => {
    const saved = process.env.GOOGLE_CLIENT_SECRET
    process.env.GOOGLE_CLIENT_SECRET = 'test-client-secret'
    try {
      expect(redactSecrets('error: bad client test-client-secret')).not.toContain('test-client-secret')
    } finally {
      if (saved === undefined) delete process.env.GOOGLE_CLIENT_SECRET
      else process.env.GOOGLE_CLIENT_SECRET = saved
    }
  })

  it('leaves ordinary text alone', () => {
    expect(redactSecrets('404 File not found: drv-math')).toBe('404 File not found: drv-math')
  })
})

describe('the closed error table (spec test 22)', () => {
  it('has exactly the codes of the spec\'s Error taxonomy', () => {
    expect([...EXPORT_ERROR_CODES]).toEqual([
      'not_configured', 'not_connected', 'no_default_folder', 'needs_reconnect', 'account_mismatch',
      'session_expired', 'export_in_progress', 'destination_missing', 'destination_no_access',
      'storage_full', 'rate_limited', 'drive_unavailable', 'notes_not_ready', 'no_notes',
      'capture_deleted', 'folder_not_exported', 'cancelled', 'unknown',
    ])
  })

  it('has a sentence for every code', () => {
    for (const code of EXPORT_ERROR_CODES) expect(EXPORT_ERROR_MESSAGES[code].length).toBeGreaterThan(10)
  })

  it('copies the spec verbatim', () => {
    expect(EXPORT_ERROR_MESSAGES.destination_missing)
      .toBe('The Drive folder “{name}” can\'t be found. It may have been deleted or moved to the bin. Choose another folder.')
    expect(EXPORT_ERROR_MESSAGES.account_mismatch)
      .toBe('That\'s a different Google account. Pick a folder from {email}, or disconnect and connect the other account.')
    expect(EXPORT_ERROR_MESSAGES.needs_reconnect)
      .toBe('Murmur can\'t reach your Google Drive any more. Connect again to carry on. Docs already exported are still in your Drive.')
  })

  it('fills placeholders only from its arguments', () => {
    expect(exportErrorJson('destination_missing', { name: 'Math' })).toEqual({
      code: 'destination_missing',
      message: 'The Drive folder “Math” can\'t be found. It may have been deleted or moved to the bin. Choose another folder.',
    })
    expect(exportErrorJson('account_mismatch', { email: 'a@example.com' }).message).toContain('from a@example.com,')
    expect(exportErrorJson('rate_limited')).toEqual({ code: 'rate_limited', message: EXPORT_ERROR_MESSAGES.rate_limited })
    // A fill for a code with no placeholder changes nothing.
    expect(exportErrorJson('unknown', { name: 'ya29.secret' }).message).toBe(EXPORT_ERROR_MESSAGES.unknown)
  })

  it('never leaves a raw placeholder in a message', () => {
    for (const code of EXPORT_ERROR_CODES) {
      expect(exportErrorJson(code).message).not.toMatch(/\{(name|email)\}/)
    }
  })

  it('recognises its own messages, filled or not, and nothing else', () => {
    for (const code of EXPORT_ERROR_CODES) {
      expect(isExportErrorMessage(exportErrorJson(code, { name: 'Math', email: 'a@example.com' }).message)).toBe(true)
      expect(isExportErrorMessage(exportErrorJson(code).message)).toBe(true)
    }
    expect(isExportErrorMessage('403 insufficientFilePermissions')).toBe(false)
  })
})
