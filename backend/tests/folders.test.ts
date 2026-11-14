import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { folders, captures, transcripts, bookmarks, notes } from '@/db/schema'
import {
  parseFolderCreate, parseFolderUpdate, isFolderTint, isFolderSubject,
  listFolders, createFolder, updateFolder, deleteFolder, folderExists,
} from '@/api/folders'
import { FOLDER_TINTS, FOLDER_SUBJECTS } from '@/db/schema'
import { listCaptures } from '@/api/captures'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb()) })
afterEach(async () => { await close() })

let nextClientId = 0
async function insertCapture(
  options: { title?: string; folderId?: string; startedAt?: Date } = {},
) {
  nextClientId += 1
  const [row] = await db.insert(captures).values({
    clientId: `aaaaaaaa-0000-4000-8000-${String(nextClientId).padStart(12, '0')}`,
    type: 'lecture',
    title: options.title ?? 'Thermodynamics 101',
    startedAt: options.startedAt ?? new Date('2026-08-18T09:00:00Z'),
    durationSeconds: 5400,
    source: 'ios',
    folderId: options.folderId,
  }).returning()
  return row
}

describe('parseFolderCreate', () => {
  it('trims the name before storing it', () => {
    expect(parseFolderCreate({ name: '  Organic Chemistry  ' }))
      .toEqual({ ok: true, value: { name: 'Organic Chemistry', tint: null, subject: null } })
  })

  it('rejects a name that renders as blank', () => {
    // A folder whose name draws as nothing is unpickable in a list and indistinguishable from a
    // rendering bug. Whitespace-only is the case that actually happens: a name typed, then
    // deleted, with the space left behind.
    for (const name of ['', '   ', '\t', '\n  \n']) {
      expect(parseFolderCreate({ name }).ok, JSON.stringify(name)).toBe(false)
    }
  })

  it('rejects a name that is not a string, or absent', () => {
    expect(parseFolderCreate({ name: 7 }).ok).toBe(false)
    expect(parseFolderCreate({ name: null }).ok).toBe(false)
    expect(parseFolderCreate({}).ok).toBe(false)
    expect(parseFolderCreate(null).ok).toBe(false)
    expect(parseFolderCreate('Chem').ok).toBe(false)
  })

  it('defaults an unmentioned tint to null, which is what makes the colour derived', () => {
    // The migration's whole claim: a folder made the way every folder has been made so far comes
    // out with no stored colour, so the phone derives it exactly as before. An explicit null on a
    // create asks the same question and gets the same answer.
    expect(parseFolderCreate({ name: 'Chem' }))
      .toEqual({ ok: true, value: { name: 'Chem', tint: null, subject: null } })
    const explicit = parseFolderCreate({ name: 'Chem', tint: null })
    expect(explicit).toEqual({ ok: true, value: { name: 'Chem', tint: null, subject: null } })
  })

  it('accepts each of the six assignable tints', () => {
    for (const tint of FOLDER_TINTS) {
      expect(parseFolderCreate({ name: 'Chem', tint }), tint)
        .toEqual({ ok: true, value: { name: 'Chem', tint, subject: null } })
    }
  })

  it('refuses `none`, which is unfiled and not a colour a folder may wear', () => {
    // `none` is the seventh case on the phone's `FolderTint` and it means "no folder". A folder
    // tinted `none` would draw as though it belonged to no folder, which is a lie about a folder
    // that plainly exists.
    const rejected = parseFolderCreate({ name: 'Chem', tint: 'none' })
    expect(rejected.ok).toBe(false)
    expect(rejected.ok === false && rejected.error).toContain('tint must be one of')
    // …and the error names what would have worked, rather than just saying no.
    expect(rejected.ok === false && rejected.error).toContain('sage')
    expect(rejected.ok === false && rejected.error).not.toContain('none,')
  })

  it('refuses a tint that is not a tint at all', () => {
    for (const tint of ['banana', 'Sage', 'SAGE', ' sage', 7, true, {}, ['sage']]) {
      expect(parseFolderCreate({ name: 'Chem', tint }).ok, JSON.stringify(tint)).toBe(false)
    }
  })
})

describe('parseFolderUpdate', () => {
  it('carries a key only when the body carried it', () => {
    // The absent/null distinction, at the parse layer. `'tint' in patch` is what `updateFolder`
    // then branches on, so a parser that helpfully filled in `tint: null` here would make every
    // rename a recolour before the database was ever reached.
    const renameOnly = parseFolderUpdate({ name: 'Organic Chemistry' })
    expect(renameOnly).toEqual({ ok: true, value: { name: 'Organic Chemistry' } })
    expect(renameOnly.ok && 'tint' in renameOnly.value).toBe(false)

    const clear = parseFolderUpdate({ tint: null })
    expect(clear).toEqual({ ok: true, value: { tint: null } })
    expect(clear.ok && 'tint' in clear.value).toBe(true)
    expect(clear.ok && 'name' in clear.value).toBe(false)
  })

  it('treats `tint: null` as a real edit rather than an empty body', () => {
    // "Go back to the derived colour" is the only way to undo a colour the user picked. Rejecting
    // it as "you asked for nothing" would make the choice permanent.
    expect(parseFolderUpdate({ tint: null }).ok).toBe(true)
    expect(parseFolderUpdate({}).ok).toBe(false)
    expect(parseFolderUpdate(null).ok).toBe(false)
  })

  it('accepts a name and a tint together', () => {
    expect(parseFolderUpdate({ name: '  Chem  ', tint: 'moss' }))
      .toEqual({ ok: true, value: { name: 'Chem', tint: 'moss' } })
  })

  it('refuses `none` and unknown tints on a patch too', () => {
    for (const tint of ['none', 'banana', 7, {}]) {
      expect(parseFolderUpdate({ tint }).ok, JSON.stringify(tint)).toBe(false)
      expect(parseFolderUpdate({ name: 'Chem', tint }).ok, JSON.stringify(tint)).toBe(false)
    }
  })

  it('refuses a blank name even when the tint is fine', () => {
    expect(parseFolderUpdate({ name: '   ', tint: 'sage' }).ok).toBe(false)
  })
})

describe('isFolderTint', () => {
  it('says yes to the six and no to everything else, `none` included', () => {
    for (const tint of FOLDER_TINTS) expect(isFolderTint(tint), tint).toBe(true)
    for (const other of ['none', '', 'banana', null, undefined, 7]) {
      expect(isFolderTint(other), JSON.stringify(other)).toBe(false)
    }
  })

  it('lists exactly the six the phone calls assignable, in the same order', () => {
    // Pinned rather than derived, so that dropping or reordering a tint here is a test failure
    // instead of a silent disagreement with `FolderTint.assignable` in MurmurKit.
    expect([...FOLDER_TINTS]).toEqual(['sage', 'tan', 'clay', 'slate', 'moss', 'rose'])
  })
})

describe('createFolder and listFolders', () => {
  it('creates a folder that starts empty', async () => {
    const folder = await createFolder(db, 'Organic Chemistry')
    expect(folder.name).toBe('Organic Chemistry')
    expect(folder.captureCount).toBe(0)

    expect(await listFolders(db)).toEqual([expect.objectContaining({
      id: folder.id, name: 'Organic Chemistry', captureCount: 0,
    })])
  })

  it('counts the recordings in each folder', async () => {
    const chem = await createFolder(db, 'Chem')
    const maths = await createFolder(db, 'Maths')
    await insertCapture({ folderId: chem.id })
    await insertCapture({ folderId: chem.id })
    await insertCapture()   // unfiled: belongs to no folder's count

    const listed = await listFolders(db)
    expect(listed.map((f) => [f.name, f.captureCount]))
      .toEqual([['Chem', 2], ['Maths', 0]])
  })

  it('reports an empty folder as empty rather than as holding one recording', async () => {
    // The left join produces one row for an empty folder too, so `count(*)` would say 1. The
    // count is over `captures.id`, which is null in that row.
    await createFolder(db, 'Empty')
    expect((await listFolders(db))[0].captureCount).toBe(0)
  })

  it('lets two folders share a name', async () => {
    // No unique index on `folders.name`, on purpose: two folders called "Week 3" are the user's
    // business, and a unique index would turn a rename into a 500 the phone cannot explain.
    const first = await createFolder(db, 'Week 3')
    const second = await createFolder(db, 'Week 3')
    expect(second.id).not.toBe(first.id)
    expect(await listFolders(db)).toHaveLength(2)
  })
})

describe('updateFolder', () => {
  it('renames the folder without rewriting the recordings in it', async () => {
    // The whole reason folders are a table rather than a `text` column on `captures`: a rename is
    // one write, so there is never a moment when half a term's lectures answer to the old name.
    const folder = await createFolder(db, 'Chem')
    const capture = await insertCapture({ folderId: folder.id })

    const renamed = await updateFolder(db, folder.id, { name: 'Organic Chemistry' })
    expect(renamed?.name).toBe('Organic Chemistry')
    expect(renamed?.captureCount).toBe(1)

    const [stillThere] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(stillThere.folderId).toBe(folder.id)
    expect(stillThere.updatedAt).toEqual(capture.updatedAt)
  })

  it('returns null for an id that names no folder, and for one that could not', async () => {
    expect(await updateFolder(db, '00000000-0000-0000-0000-000000000000', { name: 'x' })).toBeNull()
    // Postgres errors on a malformed uuid literal rather than not matching it, so this would be a
    // 500 instead of a 404 without the shape check.
    expect(await updateFolder(db, 'banana', { name: 'x' })).toBeNull()
  })

  it('**leaves a chosen colour alone when the patch does not mention it**', async () => {
    // The most important assertion about tint in this file, and the one that fails under the
    // natural-looking `tint: patch.tint ?? row.tint` written at the wrong layer — or under any
    // parser that fills the key in. A user picks clay for Chem, later fixes a typo in the name,
    // and the colour they chose must still be clay afterwards. Under a `??` collapse the rename
    // resets it to null and the folder silently changes colour to whatever the hash derives.
    const folder = await createFolder(db, 'Chem', 'clay')

    const renamed = await updateFolder(db, folder.id, { name: 'Organic Chemistry' })

    expect(renamed?.name).toBe('Organic Chemistry')
    expect(renamed?.tint).toBe('clay')
    const [stored] = await db.select().from(folders).where(eq(folders.id, folder.id))
    expect(stored.tint).toBe('clay')
  })

  it('**clears the colour when the patch says `tint: null`**', async () => {
    // The other direction, and the reason absence cannot simply be treated as null: this is how
    // the user says "go back to the derived colour". If absence meant null there would be no way
    // to distinguish this request from a rename, and the undo would be unreachable.
    const folder = await createFolder(db, 'Chem', 'clay')

    const cleared = await updateFolder(db, folder.id, { tint: null })

    expect(cleared?.tint).toBeNull()
    expect(cleared?.name).toBe('Chem')   // …and the name was not disturbed on the way past
    const [stored] = await db.select().from(folders).where(eq(folders.id, folder.id))
    expect(stored.tint).toBeNull()
  })

  it('sets a colour on a folder that had none', async () => {
    const folder = await createFolder(db, 'Chem')
    expect(folder.tint).toBeNull()

    expect((await updateFolder(db, folder.id, { tint: 'rose' }))?.tint).toBe('rose')
  })

  it('changes name and colour in one write', async () => {
    const folder = await createFolder(db, 'Chem', 'sage')
    const updated = await updateFolder(db, folder.id, { name: 'Organic Chemistry', tint: 'moss' })
    expect(updated).toMatchObject({ name: 'Organic Chemistry', tint: 'moss', captureCount: 0 })
  })

  it('leaves the name alone when the patch only recolours', async () => {
    // The mirror of the trap above: `name` has no null case, but a recolour that spread
    // `name: undefined` into the query builder would still be trusting it to drop the key.
    const folder = await createFolder(db, 'Chem')
    expect((await updateFolder(db, folder.id, { tint: 'tan' }))?.name).toBe('Chem')
  })
})

describe('parseFolderCreate and parseFolderUpdate on subject', () => {
  it('defaults an unmentioned subject to null, which is the general note template', () => {
    // The additive claim at the parse layer: a folder made the way every folder has been made so
    // far comes out with no subject, so its lectures keep getting the notes they always got.
    expect(parseFolderCreate({ name: 'Chem' }).ok && parseFolderCreate({ name: 'Chem' }))
      .toEqual({ ok: true, value: { name: 'Chem', tint: null, subject: null } })
    expect(parseFolderCreate({ name: 'Chem', subject: null }))
      .toEqual({ ok: true, value: { name: 'Chem', tint: null, subject: null } })
  })

  it('accepts each of the six subjects on a create, alongside a tint', () => {
    for (const subject of FOLDER_SUBJECTS) {
      expect(parseFolderCreate({ name: 'Chem', tint: 'sage', subject }), subject)
        .toEqual({ ok: true, value: { name: 'Chem', tint: 'sage', subject } })
    }
  })

  it('refuses a subject that has no template behind it', () => {
    // Including the near misses, which are the ones that actually happen: a capitalised value
    // from a picker, a plausible seventh subject, a Swift camelCase spelling of the enum label.
    for (const subject of [
      'physics', 'Maths', 'MATHS', ' maths', 'computerScience', 'computer science', 7, true, {},
      ['maths'],
    ]) {
      expect(parseFolderCreate({ name: 'Chem', subject }).ok, JSON.stringify(subject)).toBe(false)
      expect(parseFolderUpdate({ subject }).ok, JSON.stringify(subject)).toBe(false)
    }
    const rejected = parseFolderCreate({ name: 'Chem', subject: 'physics' })
    expect(rejected.ok === false && rejected.error).toContain('subject must be one of')
  })

  it('**keeps absent and null apart on a patch**', () => {
    // The distinction at the parse layer, where it has to survive first: `'subject' in patch` is
    // what `updateFolder` branches on, so a parser that helpfully filled in `subject: null` here
    // would make every rename unset the user's subject before the query builder ever saw it.
    const renameOnly = parseFolderUpdate({ name: 'Chem' })
    expect(renameOnly.ok && 'subject' in renameOnly.value).toBe(false)

    const clear = parseFolderUpdate({ subject: null })
    expect(clear).toEqual({ ok: true, value: { subject: null } })
    expect(clear.ok && 'subject' in clear.value).toBe(true)
  })

  it('treats `subject: null` alone as a real edit rather than an empty body', () => {
    // "This folder is not a subject any more" is a request, and the only way to undo a subject.
    expect(parseFolderUpdate({ subject: null }).ok).toBe(true)
    expect(parseFolderUpdate({}).ok).toBe(false)
    const empty = parseFolderUpdate({})
    expect(empty.ok === false && empty.error).toContain('subject')
  })

  it('isFolderSubject accepts exactly the six the column was built from', () => {
    for (const subject of FOLDER_SUBJECTS) expect(isFolderSubject(subject), subject).toBe(true)
    for (const other of ['physics', 'Maths', '', null, undefined, 7]) {
      expect(isFolderSubject(other), JSON.stringify(other)).toBe(false)
    }
  })
})

describe('updateFolder on subject', () => {
  it('**leaves a chosen subject alone when the patch does not mention it**', async () => {
    // The assertion this feature's absent-vs-null trap is really about, and the one that fails
    // under `subject: patch.subject ?? row.subject` at the wrong layer. A user sets Chem to
    // science in September, fixes a typo in the name in November, and the January lecture must
    // still come back with equations and misconceptions rather than generic bullets. Under a `??`
    // collapse the rename silently unsets it and nothing on any screen says so.
    const folder = await createFolder(db, 'Chem', null, 'science')

    const renamed = await updateFolder(db, folder.id, { name: 'Organic Chemistry' })

    expect(renamed?.name).toBe('Organic Chemistry')
    expect(renamed?.subject).toBe('science')
    const [stored] = await db.select().from(folders).where(eq(folders.id, folder.id))
    expect(stored.subject).toBe('science')
  })

  it('**clears the subject when the patch says `subject: null`**', async () => {
    // The other direction, and why absence cannot simply be read as null: this is the only way
    // back to the general template once a subject has been chosen.
    const folder = await createFolder(db, 'Chem', 'clay', 'science')

    const cleared = await updateFolder(db, folder.id, { subject: null })

    expect(cleared?.subject).toBeNull()
    expect(cleared?.name).toBe('Chem')
    expect(cleared?.tint).toBe('clay')   // …and the colour was not disturbed on the way past
    const [stored] = await db.select().from(folders).where(eq(folders.id, folder.id))
    expect(stored.subject).toBeNull()
  })

  it('leaves a subject alone when the patch only recolours, and vice versa', async () => {
    // The two nullable columns must not reach through each other: setting one to null is not a
    // statement about the other.
    const folder = await createFolder(db, 'Chem', 'clay', 'science')

    expect((await updateFolder(db, folder.id, { tint: null }))?.subject).toBe('science')
    expect((await updateFolder(db, folder.id, { subject: 'maths' }))?.tint).toBeNull()
  })

  it('changes name, colour and subject in one write', async () => {
    const folder = await createFolder(db, 'Chem', 'sage')
    const updated = await updateFolder(db, folder.id, {
      name: 'Further Maths', tint: 'moss', subject: 'maths',
    })
    expect(updated).toMatchObject({ name: 'Further Maths', tint: 'moss', subject: 'maths' })
  })
})

describe('the subject column itself', () => {
  it('stores the chosen subject, and null when nobody chose', async () => {
    const chosen = await createFolder(db, 'Chem', null, 'science')
    const none = await createFolder(db, 'Miscellany')

    expect(chosen.subject).toBe('science')
    expect(none.subject).toBeNull()

    const listed = await listFolders(db)
    expect(listed.map((f) => [f.name, f.subject]))
      .toEqual([['Chem', 'science'], ['Miscellany', null]])
  })

  it('defaults to null on a raw insert that never heard of subjects', async () => {
    // Additive means additive. Every insert written before this column existed — a seed script,
    // a migration, `createFolder`'s own default — must keep producing a folder whose lectures get
    // the general note template.
    const [row] = await db.insert(folders).values({ name: 'Chem' }).returning()
    expect(row.subject).toBeNull()
  })

  it('**refuses an unknown subject at the database, not merely in the validator**', async () => {
    // The enum has six members, so a subject with no note template behind it is unstorable even
    // by a caller that bypasses `parseFolderUpdate` entirely — psql, a seed script, an endpoint
    // nobody has written yet. Putting the rule only in the API would make it a convention, and
    // the failure mode is a folder whose lectures generate against a template that does not
    // exist.
    await expect(
      db.insert(folders).values({ name: 'Physics', subject: 'physics' as never }).returning(),
    ).rejects.toThrow()
    // The camelCase spelling a client might send, which is *not* the enum label.
    await expect(
      db.insert(folders).values({ name: 'CS', subject: 'computerScience' as never }).returning(),
    ).rejects.toThrow()
    // And on the way in through an update, too.
    const [row] = await db.insert(folders).values({ name: 'Maths' }).returning()
    await expect(
      db.update(folders).set({ subject: 'astrology' as never }).where(eq(folders.id, row.id)),
    ).rejects.toThrow()
    // The folder is untouched by the attempt, rather than left half-set.
    const [after] = await db.select().from(folders).where(eq(folders.id, row.id))
    expect(after.subject).toBeNull()
  })

  it('accepts every subject the API will hand it', async () => {
    // The two lists are one list — `FOLDER_SUBJECTS` builds the Postgres enum and the validator —
    // and this is what would catch them coming apart: a value the validator says yes to and the
    // column says no to is a 500 on a request the API has already accepted.
    for (const subject of FOLDER_SUBJECTS) {
      const folder = await createFolder(db, `Folder ${subject}`, null, subject)
      expect(folder.subject, subject).toBe(subject)
    }
  })
})

describe('the tint column itself', () => {
  it('stores the chosen tint, and null when nobody chose', async () => {
    const chosen = await createFolder(db, 'Chem', 'slate')
    const derived = await createFolder(db, 'Maths')

    expect(chosen.tint).toBe('slate')
    expect(derived.tint).toBeNull()

    const listed = await listFolders(db)
    expect(listed.map((f) => [f.name, f.tint])).toEqual([['Chem', 'slate'], ['Maths', null]])
  })

  it('defaults to null on a raw insert that never heard of colours', async () => {
    // Additive means additive: the `INSERT` every existing caller, seed script and migration
    // writes must keep producing the folder it produced before. A column default would have
    // recoloured the user's whole library on deploy.
    const [row] = await db.insert(folders).values({ name: 'Chem' }).returning()
    expect(row.tint).toBeNull()
  })

  it('**refuses `none` at the database, not merely in the validator**', async () => {
    // The enum has six members, so `none` is unstorable even by a caller that bypasses
    // `parseFolderUpdate` entirely — a seed script, psql, or an endpoint nobody has written yet.
    // Putting the rule only in the API would make it a convention rather than a guarantee.
    await expect(
      db.insert(folders).values({ name: 'Chem', tint: 'none' as never }).returning(),
    ).rejects.toThrow()
  })

  it('refuses a tint the palette has never heard of, at the database', async () => {
    await expect(
      db.insert(folders).values({ name: 'Chem', tint: 'banana' as never }).returning(),
    ).rejects.toThrow()
    // And on the way in through an update, too.
    const [row] = await db.insert(folders).values({ name: 'Maths' }).returning()
    await expect(
      db.update(folders).set({ tint: 'chartreuse' as never }).where(eq(folders.id, row.id)),
    ).rejects.toThrow()
  })

  it('accepts every tint the API will hand it', async () => {
    // The two lists are one list — `FOLDER_TINTS` builds the Postgres enum — and this is what
    // would catch them coming apart: a value the validator says yes to and the column says no to
    // is a 500 on a request the API already accepted.
    for (const tint of FOLDER_TINTS) {
      const folder = await createFolder(db, `Folder ${tint}`, tint)
      expect(folder.tint, tint).toBe(tint)
    }
  })
})

describe('deleteFolder', () => {
  it('leaves every recording in the folder alive and unfiled', async () => {
    // **The most important assertion in this file.** Deleting a folder is a tidying-up gesture —
    // the user is rearranging their library, not saying "destroy the term's lectures". Under
    // `ON DELETE CASCADE` this one call would take the captures, and with them the transcripts,
    // bookmarks and notes that cascade from *those*, none of which can be re-recorded and none of
    // which anything here could undo. `ON DELETE SET NULL` puts the recordings back exactly where
    // they were before anyone made a folder: in the library, unfiled.
    const folder = await createFolder(db, 'Chem')
    const capture = await insertCapture({ folderId: folder.id })
    await db.insert(transcripts).values({
      captureId: capture.id, fullText: 'Entropy always increases.', engine: 'parakeet-tdt-v3',
    })
    await db.insert(bookmarks).values({ captureId: capture.id, atMs: 1_000, label: 'exam hint' })
    await db.insert(notes).values({
      captureId: capture.id, sections: { summary: 'x' }, model: 'fake', promptVersion: '1',
    })

    const result = await deleteFolder(db, folder.id)

    expect(result).toEqual({ unfiled: 1 })
    expect(await db.select().from(folders)).toHaveLength(0)

    const [survivor] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(survivor).toBeDefined()
    expect(survivor.folderId).toBeNull()
    expect(survivor.title).toBe('Thermodynamics 101')

    // And everything that hangs off the capture, since those cascade from `captures` and would
    // have gone with it.
    expect(await db.select().from(transcripts)).toHaveLength(1)
    expect(await db.select().from(bookmarks)).toHaveLength(1)
    expect(await db.select().from(notes)).toHaveLength(1)
  })

  it('unfiles a whole term of lectures without losing one', async () => {
    // The realistic shape of the disaster: a folder is not one recording, it is a term.
    const folder = await createFolder(db, 'Michaelmas')
    for (let i = 0; i < 12; i += 1) await insertCapture({ title: `Week ${i}`, folderId: folder.id })
    const elsewhere = await insertCapture({ title: 'Standup' })

    expect(await deleteFolder(db, folder.id)).toEqual({ unfiled: 12 })

    const remaining = await db.select().from(captures)
    expect(remaining).toHaveLength(13)
    expect(remaining.every((row) => row.folderId === null)).toBe(true)
    // …and the capture that was never in the folder was not touched on the way past.
    expect(remaining.some((row) => row.id === elsewhere.id)).toBe(true)
  })

  it('reports how many recordings it unfiled, counted before the delete', async () => {
    // Counted inside the same transaction and *before* the row goes, because after it the answer
    // is zero — the foreign key has already nulled the references it would have counted. The
    // number exists so the phone can say "3 recordings moved to Unfiled" rather than leaving the
    // user to find out.
    const folder = await createFolder(db, 'Chem')
    await insertCapture({ folderId: folder.id })
    await insertCapture({ folderId: folder.id })
    await insertCapture({ folderId: folder.id })

    expect(await deleteFolder(db, folder.id)).toEqual({ unfiled: 3 })
  })

  it('reports zero for an empty folder', async () => {
    const folder = await createFolder(db, 'Empty')
    expect(await deleteFolder(db, folder.id)).toEqual({ unfiled: 0 })
  })

  it('returns null rather than claiming to have deleted something that was not there', async () => {
    expect(await deleteFolder(db, '00000000-0000-0000-0000-000000000000')).toBeNull()
    expect(await deleteFolder(db, 'banana')).toBeNull()
  })
})

describe('the foreign key itself', () => {
  it('nulls the reference on a raw DELETE, not only through deleteFolder', async () => {
    // The rule lives in the schema rather than in an `UPDATE` inside `deleteFolder`, so it holds
    // for a delete issued from psql, from a migration, or from an endpoint nobody has written
    // yet. This test bypasses `deleteFolder` entirely to prove that is where it lives.
    const folder = await createFolder(db, 'Chem')
    const capture = await insertCapture({ folderId: folder.id })

    await db.delete(folders).where(eq(folders.id, folder.id))

    const [survivor] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(survivor).toBeDefined()
    expect(survivor.folderId).toBeNull()
  })

  it('refuses a capture filed into a folder that does not exist', async () => {
    // The other half of the foreign key. `updateCapture` checks first so the caller gets a
    // readable 400 instead of a 500, but this is what makes a dangling reference impossible
    // even if that check is lost or raced.
    await expect(insertCapture({ folderId: '00000000-0000-0000-0000-000000000000' }))
      .rejects.toThrow()
  })
})

describe('folderExists', () => {
  it('answers for a real folder, an unknown id and a malformed one', async () => {
    const folder = await createFolder(db, 'Chem')
    expect(await folderExists(db, folder.id)).toBe(true)
    expect(await folderExists(db, '00000000-0000-0000-0000-000000000000')).toBe(false)
    expect(await folderExists(db, 'banana')).toBe(false)
  })
})

describe('listCaptures, filtered by folder', () => {
  it('distinguishes "everything", "this folder" and "unfiled"', async () => {
    // Three questions, and the third is the one that needed a spelling of its own: an absent
    // option already means "everything", so without an explicit `null` there is no way to ask
    // "what have I not put away yet?" — which is where every recording sits from the moment it
    // syncs until somebody files it.
    const chem = await createFolder(db, 'Chem')
    await insertCapture({ title: 'Filed', folderId: chem.id })
    await insertCapture({ title: 'Unfiled' })

    expect((await listCaptures(db)).map((c) => c.title).sort())
      .toEqual(['Filed', 'Unfiled'])
    expect((await listCaptures(db, { folderId: chem.id })).map((c) => c.title))
      .toEqual(['Filed'])
    expect((await listCaptures(db, { folderId: null })).map((c) => c.title))
      .toEqual(['Unfiled'])
  })

  it('carries folderId on the summary, so the library can group without fetching details', async () => {
    const chem = await createFolder(db, 'Chem')
    await insertCapture({ folderId: chem.id })
    expect((await listCaptures(db))[0].folderId).toBe(chem.id)
  })

  it('combines a folder filter with a type filter', async () => {
    const chem = await createFolder(db, 'Chem')
    await insertCapture({ title: 'Lecture', folderId: chem.id })
    const [meeting] = await db.insert(captures).values({
      clientId: 'bbbbbbbb-0000-4000-8000-000000000001',
      type: 'meeting', title: 'Standup', startedAt: new Date(),
      durationSeconds: 60, source: 'ios', folderId: chem.id,
    }).returning()

    expect((await listCaptures(db, { folderId: chem.id, type: 'meeting' })).map((c) => c.id))
      .toEqual([meeting.id])
  })

  it('answers an unknown folder with an empty list rather than an error', async () => {
    // The state a second device is in for a moment after a folder is deleted elsewhere. A 404
    // there would turn ordinary sync lag into an error screen.
    await insertCapture()
    expect(await listCaptures(db, { folderId: '00000000-0000-0000-0000-000000000000' }))
      .toEqual([])
  })
})
