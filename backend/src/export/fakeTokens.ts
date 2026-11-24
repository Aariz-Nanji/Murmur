import { eq } from 'drizzle-orm'
import type { Database } from '@/db/client'
import { googleConnections } from '@/db/schema'
import type { ExportTokenSource } from '@/export/deps'

/**
 * A token source for tests, alongside `FakeDriveClient`: no OAuth, no refresh token, no network.
 *
 * It answers from the user's real `google_connections` row, so a test that deletes or marks a
 * connection `needs_reconnect` sees the runner react exactly as it would to W1-5's
 * `accessTokenFor`. Each user's token is `token-<userId>` unless set, so a test can assert which
 * user's token every Drive call carried.
 */
export class FakeTokenSource implements ExportTokenSource {
  tokens = new Map<string, string>()
  /** Users whose next token request answers `needs_reconnect`, as an `invalid_grant` would. */
  revoked = new Set<string>()
  invalidated: string[] = []

  constructor(private readonly db: Database) {}

  tokenFor(userId: string): string {
    return this.tokens.get(userId) ?? `token-${userId}`
  }

  async accessTokenFor(userId: string) {
    const [connection] = await this.db.select().from(googleConnections)
      .where(eq(googleConnections.userId, userId)).limit(1)
    if (!connection) return { ok: false as const, code: 'not_connected' as const }
    if (connection.status === 'needs_reconnect' || this.revoked.has(userId)) {
      return { ok: false as const, code: 'needs_reconnect' as const }
    }
    return { ok: true as const, token: this.tokenFor(userId), connection }
  }

  invalidate(connectionId: string): void {
    this.invalidated.push(connectionId)
  }
}
