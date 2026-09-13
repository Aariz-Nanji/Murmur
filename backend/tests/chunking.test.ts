import { describe, it, expect } from 'vitest'
import { chunkTranscript, CHUNK_MAX_CHARS } from '@/notes/chunking'
import type { TranscriptSegment } from '@/db/types'

function segment(i: number, text: string): TranscriptSegment {
  return { text, startMs: i * 30_000, endMs: (i + 1) * 30_000 }
}

describe('chunkTranscript', () => {
  it('returns a single chunk for a short transcript', () => {
    const segments = [segment(0, 'Hello there.'), segment(1, 'Second bit.')]
    const chunks = chunkTranscript(segments, 'Hello there. Second bit.')

    expect(chunks).toHaveLength(1)
    expect(chunks[0].index).toBe(0)
    expect(chunks[0].startMs).toBe(0)
    expect(chunks[0].endMs).toBe(60_000)
    expect(chunks[0].text).toContain('Hello there.')
    expect(chunks[0].text).toContain('Second bit.')
  })

  it('never splits inside a segment', () => {
    // Each segment is 60% of the budget, so no two fit together.
    const long = 'x'.repeat(Math.floor(CHUNK_MAX_CHARS * 0.6))
    const segments = [segment(0, long), segment(1, long), segment(2, long)]
    const chunks = chunkTranscript(segments, '')

    expect(chunks).toHaveLength(3)
    for (const chunk of chunks) {
      expect(chunk.text).toContain(long)
    }
  })

  it('numbers chunks from zero and keeps them in time order', () => {
    const long = 'y'.repeat(Math.floor(CHUNK_MAX_CHARS * 0.6))
    const chunks = chunkTranscript([segment(0, long), segment(1, long)], '')

    expect(chunks.map((c) => c.index)).toEqual([0, 1])
    expect(chunks[0].endMs).toBeLessThanOrEqual(chunks[1].startMs)
  })

  it('prefixes each line with its start time in milliseconds', () => {
    const chunks = chunkTranscript([segment(2, 'Later point.')], '')
    // Segment 2 starts at 60000ms.
    expect(chunks[0].text).toBe('[60000] Later point.')
  })

  it('falls back to fullText when there are no segments', () => {
    const chunks = chunkTranscript([], 'Only the flat text survived.')

    expect(chunks).toHaveLength(1)
    expect(chunks[0].text).toBe('Only the flat text survived.')
    expect(chunks[0].startMs).toBe(0)
  })

  it('returns no chunks when there is nothing at all', () => {
    expect(chunkTranscript([], '')).toEqual([])
    expect(chunkTranscript([], '   ')).toEqual([])
  })

  it('budgets the no-segment fallback instead of returning one unbounded chunk', () => {
    // Reachable, not hypothetical: `parseCapturePayload` drops malformed segments while keeping
    // `fullText`, so a client bug or an engine without timings yields a full-length transcript
    // and zero segments. Unbudgeted, `job.ts` would see `chunks.length === 1` and push the whole
    // thing through `singlePass` as one unbounded model call — which would likely truncate, be
    // classified retryable, and burn all three attempts on the same doomed request.
    const lines = Array.from({ length: 400 }, (_, i) => `Line ${i} ${'w'.repeat(200)}`)
    const chunks = chunkTranscript([], lines.join('\n'))

    expect(chunks.length).toBeGreaterThan(1)
    for (const chunk of chunks) {
      expect(chunk.text.length).toBeLessThanOrEqual(CHUNK_MAX_CHARS)
    }
    expect(chunks.map((c) => c.index)).toEqual(chunks.map((_, i) => i))
    // No timings exist anywhere in this input, so every chunk reports 0 for both — "unknown",
    // rather than an interpolated offset the transcript never contained.
    for (const chunk of chunks) {
      expect(chunk.startMs).toBe(0)
      expect(chunk.endMs).toBe(0)
    }
    // And nothing is lost on the way.
    expect(chunks.flatMap((c) => c.text.split('\n'))).toEqual(lines)
  })

  it('splits an oversized fallback line too, not just an oversized segment', () => {
    const huge = 'q'.repeat(CHUNK_MAX_CHARS * 2 + 100)
    const chunks = chunkTranscript([], huge)

    expect(chunks.length).toBeGreaterThan(1)
    expect(chunks.map((c) => c.text).join('')).toBe(huge)
    for (const chunk of chunks) {
      expect(chunk.text.length).toBeLessThanOrEqual(CHUNK_MAX_CHARS)
    }
  })

  it('splits an oversized single segment rather than emitting an unusable chunk', () => {
    const huge = 'z'.repeat(CHUNK_MAX_CHARS * 2 + 100)
    const chunks = chunkTranscript([segment(0, huge)], '')

    expect(chunks.length).toBeGreaterThan(1)
    for (const chunk of chunks) {
      // Exactly the budget, with no slack: `splitOversized` hard-caps every line and the packing
      // guard compares against the exact resulting length, so `maxChars` is a hard bound. Slack
      // here would let a real regression — loosening the guard to `maxChars + 50` — pass green.
      expect(chunk.text.length).toBeLessThanOrEqual(CHUNK_MAX_CHARS)
    }
  })

  it('conserves every line, in order, exactly once', () => {
    // The property a bug in the packing loop would silently violate: no line duplicated across
    // a chunk boundary, none dropped when a chunk is flushed, none reordered.
    const segments = Array.from({ length: 200 }, (_, i) => segment(i, 'w'.repeat(400)))
    const chunks = chunkTranscript(segments, '')
    const expected = segments.map((s) => `[${s.startMs}] ${s.text}`)

    expect(chunks.length).toBeGreaterThan(1)
    expect(chunks.flatMap((c) => c.text.split('\n'))).toEqual(expected)
  })

  it('honours an explicit maxChars', () => {
    const segments = [segment(0, 'a'.repeat(50)), segment(1, 'b'.repeat(50))]
    const chunks = chunkTranscript(segments, '', 60)

    expect(chunks).toHaveLength(2)
    for (const chunk of chunks) {
      expect(chunk.text.length).toBeLessThanOrEqual(60)
    }
    expect(chunks[0].text).toContain('a'.repeat(50))
    expect(chunks[1].text).toContain('b'.repeat(50))
    expect(chunks[0].startMs).toBe(0)
    expect(chunks[1].startMs).toBe(30_000)
  })

  it('rejects a non-positive maxChars instead of looping forever', () => {
    // `splitOversized` advances by `maxChars`, so at 0 it never terminates and at a negative
    // value it runs backwards — in both cases pushing empty strings until the process dies.
    const segments = [segment(0, 'x'.repeat(100))]
    expect(() => chunkTranscript(segments, '', 0)).toThrow(RangeError)
    expect(() => chunkTranscript(segments, '', -10)).toThrow(RangeError)
    expect(() => chunkTranscript(segments, '', 1.5)).toThrow(RangeError)
    expect(() => chunkTranscript(segments, '', Number.NaN)).toThrow(RangeError)
    // The guard is on the parameter, so it fires before any input is inspected.
    expect(() => chunkTranscript([], '', 0)).toThrow(RangeError)
  })
})
