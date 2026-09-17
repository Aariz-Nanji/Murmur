import { eq, asc, sql } from 'drizzle-orm'
import { folders, captures } from '@/db/schema'
import type { Database, DbClient } from '@/db/client'
import { isUuid } from '@/api/ids'

/**
 * A folder, with how many recordings are in it.
 *
 * The count is on the list response rather than left to the client to derive, because the client
 * cannot: the library fetches captures a page at a time (`?limit=`, capped at 200), so counting
 * the rows it happens to be holding would report a folder of 500 lectures as holding however many
 * of them made this page.
 */
export interface FolderSummary {
  id: string
  name: string
  captureCount: number
  createdAt: Date
  updatedAt: Date
}

export type FolderNameResult =
  | { ok: true; value: string }
  | { ok: false; error: string }

/**
 * Validates a folder name off an untrusted body, by hand and in one place, so `POST` and `PATCH`
 * cannot end up disagreeing about what a name is.
 *
 * Trimmed before storing and rejected when nothing is left, for the same reason a capture title
 * is: a folder whose name renders as blank is unpickable in a list and unfindable by search, and
 * the user has no way to tell it from a rendering bug. Whitespace-only is the case that actually
 * happens — a name typed and then deleted, with the space left behind.
 *
 * No length cap, matching `title` in `parseCapturePayload`. The column is `text`, and inventing a
 * ceiling here would be a limit the phone has to learn about from a 400.
 */
export function parseFolderName(input: unknown): FolderNameResult {
  if (typeof input !== 'object' || input === null) {
    return { ok: false, error: 'body must be a JSON object' }
  }
  const { name } = input as Record<string, unknown>

  if (typeof name !== 'string' || !name.trim()) {
    return { ok: false, error: 'name must be a non-empty string' }
  }
  return { ok: true, value: name.trim() }
}

/**
 * Every folder, with its capture count.
 *
 * The join is safe here in a way it was not in `listCaptures` — see the comment there about
 * `LIMIT` counting rows. `GROUP BY` collapses each folder back to one row before anything is
 * returned, and this query has no limit at all: folders are things a person makes by hand, so
 * there are tens of them, not thousands.
 *
 * Ordered by name, because that is the order the library lists them in and the server is the only
 * place that can make every client agree on it. `createdAt` breaks a tie, since two folders may
 * legitimately share a name (see the `folders` table — no unique index, on purpose).
 */
export async function listFolders(db: Database): Promise<FolderSummary[]> {
  return db.select({
    id: folders.id,
    name: folders.name,
    createdAt: folders.createdAt,
    updatedAt: folders.updatedAt,
    // `count(captures.id)`, not `count(*)`: the join is a left join, so an empty folder still
    // produces one row and `count(*)` would report it as holding one recording.
    captureCount: sql<number>`count(${captures.id})`.mapWith(Number),
  })
    .from(folders)
    .leftJoin(captures, eq(captures.folderId, folders.id))
    .groupBy(folders.id)
    .orderBy(asc(folders.name), asc(folders.createdAt))
}

export async function createFolder(db: Database, name: string): Promise<FolderSummary> {
  const [row] = await db.insert(folders).values({ name }).returning()
  // Freshly created, so the count is known without asking.
  return { ...row, captureCount: 0 }
}

/**
 * Rename a folder. Null when no folder has that id — including a malformed one, which cannot name
 * a folder.
 *
 * A rename touches only the folder row. This is the whole reason folders are a table rather than a
 * `text` column on `captures`: the recordings filed into it are not rewritten, so there is no
 * window in which half a term's lectures say "Chem" and half say "Organic Chemistry".
 */
export async function renameFolder(
  db: Database, id: string, name: string,
): Promise<FolderSummary | null> {
  if (!isUuid(id)) return null

  const [row] = await db.update(folders)
    .set({ name, updatedAt: new Date() })
    .where(eq(folders.id, id))
    .returning()
  if (!row) return null

  const [counted] = await db.select({
    captureCount: sql<number>`count(${captures.id})`.mapWith(Number),
  }).from(captures).where(eq(captures.folderId, id))

  return { ...row, captureCount: counted?.captureCount ?? 0 }
}

/**
 * Delete a folder, leaving every recording that was in it alive and unfiled.
 *
 * **The unfiling is the foreign key's doing, not this function's** — `captures.folder_id` is
 * `ON DELETE SET NULL`, and that is deliberately where the behaviour lives rather than in an
 * `UPDATE` here. A cascade would make deleting a folder destroy a term of lectures along with
 * their transcripts, bookmarks and notes, which is the worst thing this app could do and has no
 * undo; putting the rule in the schema means it holds for a `DELETE` issued from psql, a future
 * endpoint, or a migration, not only for callers who remember to unfile first.
 *
 * So the count is taken *before* the delete, inside the same transaction, purely so the phone can
 * say "3 recordings moved to Unfiled" instead of leaving the user to wonder what happened to them.
 * Counting after would report zero, and counting outside the transaction would be a different
 * number than the one the delete acted on.
 *
 * Returns null when no folder has that id, so the route can 404 rather than claim it deleted
 * something.
 */
export async function deleteFolder(
  db: Database, id: string,
): Promise<{ unfiled: number } | null> {
  if (!isUuid(id)) return null

  return db.transaction(async (tx) => {
    const [counted] = await tx.select({
      unfiled: sql<number>`count(${captures.id})`.mapWith(Number),
    }).from(captures).where(eq(captures.folderId, id))

    const [deleted] = await tx.delete(folders)
      .where(eq(folders.id, id))
      .returning({ id: folders.id })
    if (!deleted) return null

    return { unfiled: counted?.unfiled ?? 0 }
  })
}

/**
 * Whether a folder id names a real folder. A malformed id names nothing.
 *
 * Takes `DbClient` rather than `Database` so `updateCapture` can ask this *inside* the transaction
 * that then stores the reference — asking outside it would answer about a different moment than
 * the one the write lands in.
 */
export async function folderExists(db: DbClient, id: string): Promise<boolean> {
  if (!isUuid(id)) return false
  const [row] = await db.select({ id: folders.id }).from(folders)
    .where(eq(folders.id, id)).limit(1)
  return !!row
}
