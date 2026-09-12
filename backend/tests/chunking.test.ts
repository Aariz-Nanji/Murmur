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

  it('splits an oversized single segment rather than emitting an unusable chunk', () => {
    const huge = 'z'.repeat(CHUNK_MAX_CHARS * 2 + 100)
    const chunks = chunkTranscript([segment(0, huge)], '')

    expect(chunks.length).toBeGreaterThan(1)
    for (const chunk of chunks) {
      expect(chunk.text.length).toBeLessThanOrEqual(CHUNK_MAX_CHARS + 64)
    }
  })
})
