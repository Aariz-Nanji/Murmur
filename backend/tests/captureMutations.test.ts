import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { captures, transcripts, bookmarks, notes, noteJobs } from '@/db/schema'
import {
  deleteCapture, parseCaptureUpdate, updateCapture, getCapture,
} from '@/api/captures'
import { createFolder } from '@/api/folders'
import { claimNextJob, advanceJob, drainNoteJobs } from '@/notes/job'
import { FakeNoteGenerator } from '@/notes/fake'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>

beforeEach(async () => { ({ db, close } = await createTestDb())  })
afterEach(async () => { await close() })

let nextClientId = 0
/** A capture with everything that hangs off one: transcript, bookmark, note and note job. */
async function seedCapture(options: { title?: string; folderId?: string } = {}) {
  nextClientId += 1
  const [capture] = await db.insert(captures).values({
    clientId: `cccccccc-0000-4000-8000-${String(nextClientId).padStart(12, '0')}`,
    type: 'lecture',
    title: options.title ?? 'Organic Chemistry — Week 3',
    startedAt: new Date('2026-08-18T09:00:00Z'),
    durationSeconds: 5400,
    source: 'ios',
    status: 'generating',
    folderId: options.folderId,
  }).returning()

  await db.insert(transcripts).values({
    captureId: capture.id,
    fullText: 'Today we cover stereochemistry.',
    segments: [{ text: 'Today we cover stereochemistry.', startMs: 0, endMs: 3_100 }],
    engine: 'parakeet-tdt-v3',
  })
  await db.insert(bookmarks).values({ captureId: capture.id, atMs: 120_000, label: 'exam hint' })
  await db.insert(notes).values({
    captureId: capture.id, sections: { summary: 'x' }, model: 'fake-model', promptVersion: '1',
  })
  await db.insert(noteJobs).values({ captureId: capture.id })

  return capture
}

describe('deleteCapture', () => {
  it('takes the transcript, bookmarks, notes and note job with it', async () => {
    // Asserted rather than assumed. Every one of these declares `onDelete: 'cascade'` on its
    // `capture_id`, but a cascade quietly dropped from one of them would leave rows pointing at a
    // capture that no longer exists — and in `note_jobs` that means the queue keeps working a job
    // for a recording nobody can read.
    const capture = await seedCapture()

    expect(await deleteCapture(db, capture.id)).toBe(true)

    expect(await db.select().from(captures)).toHaveLength(0)
    expect(await db.select().from(transcripts)).toHaveLength(0)
    expect(await db.select().from(bookmarks)).toHaveLength(0)
    expect(await db.select().from(notes)).toHaveLength(0)
    expect(await db.select().from(noteJobs)).toHaveLength(0)
  })

  it('leaves every other capture alone', async () => {
    const doomed = await seedCapture({ title: 'Delete me' })
    const kept = await seedCapture({ title: 'Keep me' })

    await deleteCapture(db, doomed.id)

    expect((await db.select().from(captures)).map((c) => c.id)).toEqual([kept.id])
    expect(await db.select().from(notes)).toHaveLength(1)
  })

  it('leaves the folder it was in standing, with its other recordings', async () => {
    // Deletion runs the opposite way from a folder delete and must be just as unsurprising: the
    // recording goes, the folder and its siblings stay.
    const folder = await createFolder(db, 'Chem')
    const doomed = await seedCapture({ folderId: folder.id })
    const sibling = await seedCapture({ folderId: folder.id })

    await deleteCapture(db, doomed.id)

    const remaining = await db.select().from(captures)
    expect(remaining.map((c) => c.id)).toEqual([sibling.id])
    expect(remaining[0].folderId).toBe(folder.id)
  })

  it('says false for an unknown id, and for one no capture could have', async () => {
    expect(await deleteCapture(db, '00000000-0000-0000-0000-000000000000')).toBe(false)
    expect(await deleteCapture(db, 'banana')).toBe(false)
  })
})

describe('parseCaptureUpdate', () => {
  it('trims a title and rejects one that renders as blank', async () => {
    // A recording with a blank name is unfindable: an empty row the user cannot search for, tell
    // apart from its neighbours, or repair without remembering which one it was.
    expect(parseCaptureUpdate({ title: '  Lecture 4  ' }))
      .toEqual({ ok: true, value: { title: 'Lecture 4' } })

    for (const title of ['', '   ', '\t\n', 7, null]) {
      expect(parseCaptureUpdate({ title }).ok, JSON.stringify(title)).toBe(false)
    }
  })

  it('keeps an absent folderId absent and a null folderId null', async () => {
    // The distinction, at the parse boundary: the key is copied onto the result only if the body
    // carried it, so `in` downstream means what it says.
    expect('folderId' in (parseCaptureUpdate({ title: 'x' }) as { value: object }).value)
      .toBe(false)

    const unfiling = parseCaptureUpdate({ folderId: null })
    expect(unfiling.ok).toBe(true)
    if (!unfiling.ok) return
    expect('folderId' in unfiling.value).toBe(true)
    expect(unfiling.value.folderId).toBeNull()
  })

  it('rejects a folderId that could not name a folder', async () => {
    expect(parseCaptureUpdate({ folderId: 'banana' }).ok).toBe(false)
    expect(parseCaptureUpdate({ folderId: 7 }).ok).toBe(false)
  })

  it('rejects a body that asks for nothing', async () => {
    expect(parseCaptureUpdate({}).ok).toBe(false)
    expect(parseCaptureUpdate({ nickname: 'Chem' }).ok).toBe(false)
    expect(parseCaptureUpdate(null).ok).toBe(false)
  })
})

describe('updateCapture', () => {
  it('renames a recording', async () => {
    const capture = await seedCapture()
    const result = await updateCapture(db, capture.id, { title: 'Stereochemistry' })

    expect(result).toEqual({
      ok: true, value: { id: capture.id, title: 'Stereochemistry', folderId: null },
    })
    expect((await getCapture(db, capture.id))?.title).toBe('Stereochemistry')
  })

  it('files a recording into a folder', async () => {
    const folder = await createFolder(db, 'Chem')
    const capture = await seedCapture()

    const result = await updateCapture(db, capture.id, { folderId: folder.id })

    expect(result.ok && result.value.folderId).toBe(folder.id)
    expect((await getCapture(db, capture.id))?.folderId).toBe(folder.id)
  })

  it('unfiles a recording when folderId is explicitly null', async () => {
    const folder = await createFolder(db, 'Chem')
    const capture = await seedCapture({ folderId: folder.id })

    const result = await updateCapture(db, capture.id, { folderId: null })

    expect(result.ok && result.value.folderId).toBeNull()
    const [row] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(row.folderId).toBeNull()
  })

  it('leaves the folder alone when folderId is absent', async () => {
    // **The trap this whole distinction exists for.** A rename sends a title and nothing else.
    // `body.folderId ?? existing` reads an absent key as `null`, so every rename would quietly
    // unfile the recording it renamed — and nothing on the screen would say so until the user
    // next opened the folder and found it empty.
    const folder = await createFolder(db, 'Chem')
    const capture = await seedCapture({ folderId: folder.id })

    const result = await updateCapture(db, capture.id, { title: 'Renamed, still filed' })

    expect(result.ok && result.value.folderId).toBe(folder.id)
    const [row] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(row.title).toBe('Renamed, still filed')
    expect(row.folderId).toBe(folder.id)
  })

  it('moves a recording straight from one folder to another', async () => {
    const chem = await createFolder(db, 'Chem')
    const maths = await createFolder(db, 'Maths')
    const capture = await seedCapture({ folderId: chem.id })

    const result = await updateCapture(db, capture.id, { folderId: maths.id })
    expect(result.ok && result.value.folderId).toBe(maths.id)
  })

  it('renames and files in one write', async () => {
    const folder = await createFolder(db, 'Chem')
    const capture = await seedCapture()

    const result = await updateCapture(db, capture.id, {
      title: 'Stereochemistry', folderId: folder.id,
    })

    expect(result).toEqual({
      ok: true, value: { id: capture.id, title: 'Stereochemistry', folderId: folder.id },
    })
  })

  it('refuses a folder that does not exist, and stores nothing', async () => {
    // A dangling reference is impossible either way — the foreign key sees to that — but a named
    // error is something the phone can show a person, and a constraint violation is a 500 it
    // cannot. The assertion that matters is the second one: the title must not have landed
    // either, or a half-applied patch would leave the caller's optimistic UI and the row
    // disagreeing about what happened.
    const capture = await seedCapture({ title: 'Untouched' })

    const result = await updateCapture(db, capture.id, {
      title: 'Renamed', folderId: '00000000-0000-0000-0000-000000000000',
    })

    expect(result).toEqual({ ok: false, error: 'unknown_folder' })
    const [row] = await db.select().from(captures).where(eq(captures.id, capture.id))
    expect(row.title).toBe('Untouched')
    expect(row.folderId).toBeNull()
  })

  it('is not_found for an unknown id, and for one no capture could have', async () => {
    expect(await updateCapture(db, '00000000-0000-0000-0000-000000000000', { title: 'x' }))
      .toEqual({ ok: false, error: 'not_found' })
    expect(await updateCapture(db, 'banana', { title: 'x' }))
      .toEqual({ ok: false, error: 'not_found' })
  })

  it('leaves the transcript, notes and status untouched', async () => {
    // A rename is metadata. It must not disturb the note pipeline's view of the capture — a
    // capture knocked out of `generating` here would have the phone stop polling for notes that
    // are still on their way.
    const capture = await seedCapture()
    await updateCapture(db, capture.id, { title: 'Renamed' })

    const detail = await getCapture(db, capture.id)
    expect(detail?.status).toBe('generating')
    expect(detail?.transcript?.fullText).toBe('Today we cover stereochemistry.')
    expect(detail?.notes).toHaveLength(1)
  })
})

describe('a capture deleted while its note job is mid-step', () => {
  // The race the phone can actually produce: the user deletes a recording on the detail screen
  // while `/api/jobs/run` — kicked off by the sync that created it, or by the polling loop — is
  // partway through a step on its note job. The claim happened, the model call is in flight, and
  // the row the worker is holding stops existing underneath it.
  //
  // Nothing coordinates the two, deliberately. `note_jobs.capture_id` cascades, so the job row
  // goes with the capture, and every write in `notes/job.ts` is fenced on `job.version` — a write
  // against a row that is gone matches nothing, exactly like a write against a row someone else
  // reclaimed. What these tests confirm is that this is what *actually* happens rather than what
  // the design says should: no resurrected row, no orphan note, no exception out of the drain.

  it('lets the in-flight worker finish without resurrecting the row or crashing', async () => {
    const capture = await seedCapture()
    const job = await claimNextJob(db)
    expect(job).not.toBeNull()
    if (!job) return

    await deleteCapture(db, capture.id)

    const outcome = await advanceJob(db, job, new FakeNoteGenerator())

    // `progressed`, not `failed`: this worker's fenced write landed on nothing, which is the
    // same signal it gets when another worker took the row. There is nothing left to mark failed.
    expect(outcome).toBe('progressed')
    // The write must not have recreated what the delete removed. An `insert … on conflict` or an
    // unfenced upsert anywhere on this path would leave a job row for a capture that is gone,
    // and every subsequent drain would claim it.
    expect(await db.select().from(noteJobs)).toHaveLength(0)
    expect(await db.select().from(captures)).toHaveLength(0)
  })

  it('spends no model call on a recording that is gone', async () => {
    // Where the worker actually notices, which is earlier than the fence: `advanceJob` loads the
    // capture and transcript before it does anything else, and a deleted capture makes that
    // return null. So the step ends before the generator is touched — the user deleted the
    // recording, and nobody is billed for notes about it.
    //
    // A note was one step from being written; what stops an orphan one is the foreign key on
    // `notes.capture_id`, asserted separately below because this path never reaches the insert.
    const capture = await seedCapture()
    const job = await claimNextJob(db)
    if (!job) throw new Error('nothing to claim')
    await deleteCapture(db, capture.id)

    const generator = new FakeNoteGenerator()
    await expect(advanceJob(db, job, generator)).resolves.toBe('progressed')

    expect(generator.calls).toEqual([])
    expect(await db.select().from(notes)).toHaveLength(0)
  })

  it('could not store an orphan note even if a worker tried', async () => {
    // The backstop under the check above. There is no unique index on `notes.capture_id` —
    // versioning is deliberate — so the foreign key is the only thing that would catch a note
    // written for a capture that no longer exists.
    const capture = await seedCapture()
    await deleteCapture(db, capture.id)

    await expect(db.insert(notes).values({
      captureId: capture.id, sections: { summary: 'about a deleted recording' },
      model: 'fake-model', promptVersion: '1',
    })).rejects.toThrow()
  })

  it('does not strand or stall the drain that comes after it', async () => {
    const capture = await seedCapture()
    const job = await claimNextJob(db)
    if (!job) throw new Error('nothing to claim')
    await deleteCapture(db, capture.id)
    await advanceJob(db, job, new FakeNoteGenerator())

    // The next `/api/jobs/run`. A stranded row would show up here as `outstanding: 1` that never
    // moves; an exception would take the whole drain — and with it any unrelated capture's job
    // queued behind this one.
    const result = await drainNoteJobs(db, () => new FakeNoteGenerator(), { stepMs: 1 })
    expect(result).toMatchObject({ steps: 0, done: 0, failed: 0, outstanding: 0 })
  })

  it('keeps draining the other captures in the queue', async () => {
    // The consequence that matters most: one user deleting one recording must not cost an
    // unrelated recording its notes.
    const doomed = await seedCapture({ title: 'Deleted mid-flight' })
    const survivor = await seedCapture({ title: 'Still wants notes' })

    const job = await claimNextJob(db)
    if (!job) throw new Error('nothing to claim')
    expect(job.captureId).toBe(doomed.id)   // oldest first
    await deleteCapture(db, doomed.id)
    await advanceJob(db, job, new FakeNoteGenerator())

    await drainNoteJobs(db, () => new FakeNoteGenerator(), { stepMs: 1 })

    const [capture] = await db.select().from(captures).where(eq(captures.id, survivor.id))
    expect(capture.status).toBe('ready')
    expect(await db.select().from(notes).where(eq(notes.captureId, survivor.id)))
      .toHaveLength(2)   // the seeded one, plus the generated one
  })

  it('removes a job that was only ever pending', async () => {
    // The ordinary case, for completeness: a delete before anything claimed the job leaves
    // nothing for a drain to find.
    const capture = await seedCapture()
    await deleteCapture(db, capture.id)

    expect(await db.select().from(noteJobs)).toHaveLength(0)
    expect(await claimNextJob(db)).toBeNull()
  })
})
