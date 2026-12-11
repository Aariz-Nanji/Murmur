import { eq, asc, inArray, sql } from 'drizzle-orm'
import { folders, captures, driveFolders, folderMappings, FOLDER_TINTS, FOLDER_SUBJECTS } from '@/db/schema'
import { withUsersFence, type Reach } from '@/google/fence'
import type { Database, DbClient } from '@/db/client'
import { isUuid } from '@/api/ids'

/** One of the six tints a folder can be given. Never `none`; see `FOLDER_TINTS`. */
export type FolderTint = (typeof FOLDER_TINTS)[number]

/**
 * One of the six subjects a folder can be given, or null for "no subject".
 *
 * Derived from `FOLDER_SUBJECTS` — the array the Postgres enum is built from — rather than
 * restated, so the type, the validator and the column are one fact. See `FOLDER_SUBJECTS`.
 */
export type FolderSubject = (typeof FOLDER_SUBJECTS)[number]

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
  /**
   * The tint the user picked, or null for "derive it" — the phone's existing behaviour.
   *
   * On every folder response, including the ones that carry null, and the null is not an omission
   * to be tidied away: it is the instruction that tells the phone to fall back to
   * `FolderTint.derived`. A folder whose `tint` were simply missing from the JSON would be
   * indistinguishable from one the client failed to decode.
   */
  tint: FolderTint | null
  /**
   * What is taught in this folder, or null for "no subject" — which is what every folder says
   * until somebody chooses, and what keeps the general note template in force.
   *
   * Returned on every folder response including the ones carrying null, for the same reason
   * `tint` is: a missing key is indistinguishable from a client that failed to decode one, and
   * here the difference decides the shape of the next set of notes.
   */
  subject: FolderSubject | null
  captureCount: number
  createdAt: Date
  updatedAt: Date
}

export type FolderParseResult<T> =
  | { ok: true; value: T }
  | { ok: false; error: string }

/**
 * What a `POST /api/folders` body may say. `tint` absent means null, which means derived;
 * `subject` absent means null, which means the general note template.
 */
export interface FolderCreate {
  name: string
  tint: FolderTint | null
  subject: FolderSubject | null
}

/**
 * What a `PATCH /api/folders/:id` may change.
 *
 * **Absent and `null` are different instructions for `tint`, and conflating them recolours the
 * user's library.** Absent means "I am not saying anything about the colour" — a rename sends only
 * a name. `null` means "go back to the derived colour". The natural-looking
 * `body.tint ?? folder.tint` collapses the two, so every rename would silently throw away a colour
 * the user had chosen, and nothing on screen would say so. This is the same trap `CaptureUpdate`
 * documents for `folderId`, and it is answered the same way: `in`, not `??`, and both directions
 * are tested.
 *
 * `name` has no such problem: there is no "no name", so absent is the only way to leave it alone
 * and an explicit null is simply invalid.
 *
 * `subject` carries the same absent/null distinction, and the cost of collapsing it is larger
 * than a colour: absent means "I am renaming the folder", `null` means "this folder is not a
 * subject any more, go back to the general note template". `body.subject ?? folder.subject` would
 * make every rename silently unset a subject the user chose, and nothing on screen would say so —
 * they would only find out weeks later when a lecture's notes came back the wrong shape.
 */
export interface FolderUpdate {
  name?: string
  tint?: FolderTint | null
  subject?: FolderSubject | null
}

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
function parseName(name: unknown): FolderParseResult<string> {
  if (typeof name !== 'string' || !name.trim()) {
    return { ok: false, error: 'name must be a non-empty string' }
  }
  return { ok: true, value: name.trim() }
}

/** The error a bad tint gets, naming the values that would have worked. */
const TINT_ERROR =
  `tint must be one of ${FOLDER_TINTS.join(', ')}, or null for the derived colour`

/**
 * Whether an untrusted value names an assignable tint.
 *
 * Checked against `FOLDER_TINTS` — the same array the Postgres enum is built from — so the API and
 * the column cannot disagree about what a tint is. The enum is still the thing that makes a bad
 * value impossible; this exists so a typo comes back as a 400 naming the field rather than as a
 * 500 out of the driver, which is the difference between something the phone can show a person and
 * something it cannot.
 *
 * `'none'` fails here exactly as `'banana'` does, and that is deliberate: `none` is the unfiled
 * slice, not a colour a folder may wear. See `FOLDER_TINTS`.
 */
export function isFolderTint(value: unknown): value is FolderTint {
  return typeof value === 'string' && (FOLDER_TINTS as readonly string[]).includes(value)
}

/** The error a bad subject gets, naming the values that would have worked. */
const SUBJECT_ERROR =
  `subject must be one of ${FOLDER_SUBJECTS.join(', ')}, or null for no subject`

/**
 * Whether an untrusted value names a subject with a note template behind it.
 *
 * Checked against `FOLDER_SUBJECTS`, the same array the Postgres enum is built from, exactly as
 * `isFolderTint` is checked against `FOLDER_TINTS`. The enum remains the thing that makes an
 * unknown subject unstorable; this exists so `"Maths"` or `"physics"` comes back as a 400 naming
 * the field rather than as a 500 out of the driver.
 *
 * Case-sensitive, and deliberately: `'Maths'` fails. A case-insensitive match here would accept
 * a value the column then rejects, which is the drift this whole arrangement exists to prevent.
 */
export function isFolderSubject(value: unknown): value is FolderSubject {
  return typeof value === 'string' && (FOLDER_SUBJECTS as readonly string[]).includes(value)
}

/**
 * Validates a create body: a name, and optionally a tint.
 *
 * Absent `tint` and `tint: null` both come out as null, because on a create they *are* the same
 * request — "I did not choose a colour", which is the state every folder that already exists is in
 * and the one that leaves the phone deriving. The two only diverge on `PATCH`, where a folder
 * already has a colour that absence must not disturb; see `FolderUpdate`.
 */
export function parseFolderCreate(input: unknown): FolderParseResult<FolderCreate> {
  if (typeof input !== 'object' || input === null) {
    return { ok: false, error: 'body must be a JSON object' }
  }
  const body = input as Record<string, unknown>

  const name = parseName(body.name)
  if (!name.ok) return name

  if ('tint' in body && body.tint !== null && !isFolderTint(body.tint)) {
    return { ok: false, error: TINT_ERROR }
  }
  if ('subject' in body && body.subject !== null && !isFolderSubject(body.subject)) {
    return { ok: false, error: SUBJECT_ERROR }
  }
  return {
    ok: true,
    value: {
      name: name.value,
      tint: isFolderTint(body.tint) ? body.tint : null,
      // Absent and null collapse to null on a create for the same reason `tint` does: both say
      // "I did not choose a subject", which is the state every folder in the library is already
      // in and the one that leaves the general note template in force.
      subject: isFolderSubject(body.subject) ? body.subject : null,
    },
  }
}

/**
 * Validates a patch body, preserving the absent/null distinction described on `FolderUpdate`: a
 * key is copied onto the result only if the body actually carried it.
 *
 * A body mentioning none of the three fields is rejected; it is a request that cannot have been
 * meant. Note that `{ tint: null }` and `{ subject: null }` *are* such mentions — "go back to
 * derived" and "this is not a subject any more" are real edits, and treating them as an empty
 * body would leave the user no way to undo a choice they had made.
 */
export function parseFolderUpdate(input: unknown): FolderParseResult<FolderUpdate> {
  if (typeof input !== 'object' || input === null) {
    return { ok: false, error: 'body must be a JSON object' }
  }
  const body = input as Record<string, unknown>
  const patch: FolderUpdate = {}

  if ('name' in body) {
    const name = parseName(body.name)
    if (!name.ok) return name
    patch.name = name.value
  }

  if ('tint' in body) {
    if (body.tint !== null && !isFolderTint(body.tint)) {
      return { ok: false, error: TINT_ERROR }
    }
    patch.tint = body.tint as FolderTint | null
  }

  if ('subject' in body) {
    if (body.subject !== null && !isFolderSubject(body.subject)) {
      return { ok: false, error: SUBJECT_ERROR }
    }
    patch.subject = body.subject as FolderSubject | null
  }

  if (!('name' in patch) && !('tint' in patch) && !('subject' in patch)) {
    return { ok: false, error: 'body must contain name, tint or subject' }
  }
  return { ok: true, value: patch }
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
    // Selected explicitly, because this query names its columns rather than taking the row. A
    // folder the user has coloured would otherwise come back off the list endpoint with no tint at
    // all, and the phone — which cannot tell "not chosen" from "not returned" — would derive over
    // the top of the choice on every launch.
    tint: folders.tint,
    // Selected explicitly for the same reason `tint` is, and with a larger consequence: a phone
    // that cannot see a folder's subject cannot show the user that their maths folder is set to
    // maths, and would offer to "set" a subject that is already set.
    subject: folders.subject,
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

/**
 * Make a folder.
 *
 * `tint` defaults to null — "the user did not choose" — so every existing caller keeps making
 * exactly the folder it made before, coloured by the phone's derivation. That default is the same
 * fact the column's nullability states, spelled here so a call site that predates colours cannot
 * accidentally start asserting one.
 */
export async function createFolder(
  db: Database,
  name: string,
  tint: FolderTint | null = null,
  // Defaulted to null — "no subject" — so every call site that predates subjects keeps making
  // exactly the folder it made before, with notes in the general shape.
  subject: FolderSubject | null = null,
): Promise<FolderSummary> {
  const [row] = await db.insert(folders).values({ name, tint, subject }).returning()
  // Freshly created, so the count is known without asking.
  return { ...row, captureCount: 0 }
}

/**
 * Rename a folder, recolour it, change what is taught in it, or any combination. Null when no
 * folder has that id — including a malformed one, which cannot name a folder.
 *
 * **Changing the subject changes nothing that already exists.** Notes are read out of the `notes`
 * table, which this never touches; the subject is consulted only by `loadContext` when a
 * generation job runs. So a folder switched from maths to physics keeps every note already
 * written, in the shape it was written, until the user asks for a regeneration. The alternative —
 * rewriting stored notes to match a new subject — would mean a mis-tap on a folder sheet silently
 * restructured a term of lectures, and the old notes are not recoverable.
 *
 * Renaming and recolouring are one operation on one row for the same reason renaming and refiling
 * a capture are: the edit sheet lets the user change both before tapping done, and splitting that
 * into two requests invents a state where one of them landed and the other did not.
 *
 * A rename still touches only the folder row. This is the whole reason folders are a table rather
 * than a `text` column on `captures`: the recordings filed into it are not rewritten, so there is
 * no window in which half a term's lectures say "Chem" and half say "Organic Chemistry".
 */
export async function updateFolder(
  db: Database, id: string, patch: FolderUpdate,
): Promise<FolderSummary | null> {
  if (!isUuid(id)) return null

  const [row] = await db.update(folders)
    .set({
      ...(patch.name === undefined ? {} : { name: patch.name }),
      // `in`, not `??`. See `FolderUpdate`: `tint: null` is an instruction ("go back to derived"),
      // not a missing value, and spreading conditionally means "leave it alone" never reaches the
      // query builder as a value it has to be trusted to drop.
      ...('tint' in patch ? { tint: patch.tint ?? null } : {}),
      // `in`, not `??`, for the same reason and a steeper cost: `subject: null` means "go back to
      // the general note template", and collapsing it into absence would make every rename quietly
      // unset the subject the user chose. Both directions are tested.
      ...('subject' in patch ? { subject: patch.subject ?? null } : {}),
      updatedAt: new Date(),
    })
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

  // The delete reaches other tables through the folder's foreign keys: `captures.folder_id` and
  // `drive_folders.murmur_folder_id` are set to null, and `folder_mappings` rows are deleted.
  // Those rows are written by transactions that hold them and then wait for this folder's row
  // (a foreign-key check), so deleting the folder first and reaching them second can deadlock.
  // `withUsersFence` (`google/fence.ts`) takes the Drive export's per-user lock for every user
  // with a Drive folder or pairing for this folder before the folder row is touched; the
  // captures filed in it are locked, in id order, before it too, which is the order
  // `updateCapture` takes them in (capture, then folder).
  const reach = async (c: DbClient): Promise<Reach> => {
    const mirrored = await c.selectDistinct({ userId: driveFolders.userId }).from(driveFolders)
      .where(eq(driveFolders.murmurFolderId, id))
    const paired = await c.selectDistinct({ userId: folderMappings.userId }).from(folderMappings)
      .where(eq(folderMappings.folderId, id))
    const filed = await c.select({ id: captures.id }).from(captures).where(eq(captures.folderId, id))
    return { userIds: [...mirrored, ...paired].map((r) => r.userId), rows: filed.map((r) => r.id) }
  }
  const lockParent = async (tx: DbClient, reached: Reach): Promise<void> => {
    const filed = reached.rows ?? []
    if (filed.length > 0) {
      await tx.select({ id: captures.id }).from(captures)
        .where(inArray(captures.id, filed)).orderBy(asc(captures.id)).for('update')
    }
    await tx.select({ id: folders.id }).from(folders).where(eq(folders.id, id)).for('update')
  }

  return withUsersFence(db, reach, lockParent, async (tx) => {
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
