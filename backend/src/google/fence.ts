import { and, asc, eq, inArray } from 'drizzle-orm'
import type { DbClient } from '@/db/client'
import {
  users, googleConnections, exportRuns,
  type GoogleConnectionRow, type ExportRunRow,
} from '@/db/schema'

/*
 * The one lock discipline of the Drive export (`google/*` and `export/*`).
 *
 * THE RULE. Every transaction in these modules, and every statement that can lock more than one
 * row (a multi-row update, a delete that cascades, an insert whose foreign key points at a row a
 * fenced transaction may delete), runs inside `withUserFence`. Nothing else opens a transaction.
 *
 * The fence takes, in this order, always, before anything else:
 *
 *   1. the user's `users` row, FOR NO KEY UPDATE: the per-user mutex. Two fenced transactions of
 *      one user are therefore serial. The row always exists, unlike the connection. NO KEY UPDATE
 *      rather than UPDATE so that it does not block the FOR KEY SHARE a foreign-key check takes
 *      on `users` from anywhere else in the backend; it conflicts only with itself, with an
 *      update of the user's row, and with deleting the user.
 *   2. the user's `google_connections` row, FOR UPDATE, if there is one. It is handed to the
 *      callback: that is the connection as it is now, and it cannot change until commit.
 *
 * Inside, a transaction locks what it reads to decide, still top-down:
 *
 *   3. `export_runs` rows, FOR UPDATE, in id order when several (`lockRun`, `lockUserRuns`);
 *   4. `export_items`, `drive_folders`, `folder_mappings` rows, by writing them.
 *
 * There is no FOR SHARE anywhere, so no lock is ever upgraded.
 *
 * WHY THIS CANNOT DEADLOCK. All of these rows belong to one user, so fenced transactions of
 * different users share no row. Those of one user are serial (1). What runs outside the fence is
 * only a single-row compare-and-set update (an item or a run on its `version`, the stored refresh
 * token on its old value, an OAuth session on `consumed_at`, a folder's name) that changes no key
 * or foreign-key column: it asks for exactly one row lock while holding none, so it can wait on a
 * fenced transaction but nothing can wait on it in turn. The locks Postgres takes implicitly are
 * covered by the same rule: every insert into a table that references `google_connections` or
 * `export_runs`, and every delete that cascades or sets null (`google_connections` to
 * `export_runs`, `drive_folders`, `folder_mappings`; `drive_folders` to `folder_mappings`), is
 * made inside the fence. A fenced transaction can meet no unique-index wait either: the one
 * index two of them could race for (one active bulk run per user) is only written inside it.
 *
 * WHY NO DECISION IS STALE. A fenced transaction decides from the connection it is handed and
 * from runs it has locked, and acts before it commits. Whatever must hold across a Drive or OAuth
 * call (no transaction is ever open across one) is a compare-and-set on a value read before the
 * call, and every fenced change of a run bumps its `version`.
 *
 * This relies on READ COMMITTED, Postgres's default and what the pool uses: each statement after
 * the mutex is granted sees everything the previous holder committed.
 *
 * WHAT HOLDS AT EVERY COMMIT (I1). An active run (`pending`, `preparing`, `running`,
 * `paused_reconnect`) belongs to a user whose connection row is the run's `connection_id` and is
 * for the run's `google_account_id`. Admission, retry and resume establish it under the fence;
 * disconnect and replace cancel every active run in the transaction that deletes the connection.
 */

declare const fencedBrand: unique symbol
/** A transaction handle inside `withUserFence`. Only the fence can make one. */
export type Fenced = DbClient & { readonly [fencedBrand]: true }

/**
 * Runs `fn` in a transaction holding the user's mutex and connection row (see above). `connection`
 * is the row as it is now, or null when the user has none.
 */
export async function withUserFence<T>(
  db: DbClient, userId: string, fn: (tx: Fenced, connection: GoogleConnectionRow | null) => Promise<T>,
): Promise<T> {
  return db.transaction(async (tx) => {
    await tx.select({ id: users.id }).from(users).where(eq(users.id, userId)).for('no key update')
    const [connection] = await tx.select().from(googleConnections)
      .where(eq(googleConnections.userId, userId)).limit(1).for('update')
    return fn(tx as unknown as Fenced, connection ?? null)
  })
}

/** One run of the user's, locked FOR UPDATE: its row as it is now. Null if it is not theirs. */
export async function lockRun(tx: Fenced, userId: string, runId: string): Promise<ExportRunRow | null> {
  const [run] = await tx.select().from(exportRuns)
    .where(and(eq(exportRuns.id, runId), eq(exportRuns.userId, userId))).limit(1).for('update')
  return run ?? null
}

/** The user's runs (in `statuses`, or all of them), locked FOR UPDATE in id order. */
export async function lockUserRuns(
  tx: Fenced, userId: string, statuses?: readonly ExportRunRow['status'][],
): Promise<ExportRunRow[]> {
  return tx.select().from(exportRuns)
    .where(and(eq(exportRuns.userId, userId), statuses ? inArray(exportRuns.status, [...statuses]) : undefined))
    .orderBy(asc(exportRuns.id)).for('update')
}
