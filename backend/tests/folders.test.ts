import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { folders, captures, transcripts, bookmarks, notes } from '@/db/schema'
import {
  parseFolderName, listFolders, createFolder, renameFolder, deleteFolder, folderExists,
} from '@/api/folders'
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

describe('parseFolderName', () => {
  it('trims the name before storing it', () => {
    expect(parseFolderName({ name: '  Organic Chemistry  ' }))
      .toEqual({ ok: true, value: 'Organic Chemistry' })
  })

  it('rejects a name that renders as blank', () => {
    // A folder whose name draws as nothing is unpickable in a list and indistinguishable from a
    // rendering bug. Whitespace-only is the case that actually happens: a name typed, then
    // deleted, with the space left behind.
    for (const name of ['', '   ', '\t', '\n  \n']) {
      expect(parseFolderName({ name }).ok, JSON.stringify(name)).toBe(false)
    }
  })

  it('rejects a name that is not a string, or absent', () => {
    expect(parseFolderName({ name: 7 }).ok).toBe(false)
    expect(parseFolderName({ name: null }).ok).toBe(false)
    expect(parseFolderName({}).ok).toBe(false)
    expect(parseFolderName(null).ok).toBe(false)
    expect(parseFolderName('Chem').ok).toBe(false)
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

describe('renameFolder', () => {
  it('renames the folder without rewriting the recordings in it', async () => {
    // The whole reason folders are a table rather than a `text` column on `captures`: a rename is
    // one write, so there is never a moment when half a term's lectures answer to the old name.
    const folder = await createFolder(db, 'Chem')
    const capture = await insertCapture({ folderId: folder.id })

    const renamed = await renameFolder(db, folder.id, 'Organic Chemistry')
    expect(renamed?.name).toBe('Organic Chemistry')
    expect(renamed?.captureCount).toBe(1)

    const [stillThere] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(stillThere.folderId).toBe(folder.id)
    expect(stillThere.updatedAt).toEqual(capture.updatedAt)
  })

  it('returns null for an id that names no folder, and for one that could not', async () => {
    expect(await renameFolder(db, '00000000-0000-0000-0000-000000000000', 'x')).toBeNull()
    // Postgres errors on a malformed uuid literal rather than not matching it, so this would be a
    // 500 instead of a 404 without the shape check.
    expect(await renameFolder(db, 'banana', 'x')).toBeNull()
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
