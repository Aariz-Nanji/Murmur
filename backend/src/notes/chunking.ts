import type { TranscriptSegment } from '@/db/types'

/**
 * Roughly 15k characters ≈ 4k tokens of transcript per chunk.
 *
 * Chosen so a chunk plus its prompt and reply fits comfortably in one bounded model call, which
 * is what keeps a single job step well inside a serverless function's time limit. This bounds
 * what the *model* sees per call; it does not bound what the process holds, which is the whole
 * transcript either way.
 */
export const CHUNK_MAX_CHARS = 15_000

export interface Chunk {
  index: number
  startMs: number
  endMs: number
  /** Lines of `[startMs] text`, so the model can cite a real timestamp rather than invent one. */
  text: string
}

/**
 * Split a transcript into chunks on segment boundaries.
 *
 * Splitting mid-sentence costs the model the context it needs to summarise a passage, so a
 * segment is never cut — a chunk grows past the soft budget rather than break one. The one
 * exception is a single segment larger than the whole budget, which has to be cut somewhere;
 * a recogniser should not produce those, but a fixed budget that cannot be honoured is worse
 * than an ugly split.
 */
export function chunkTranscript(
  segments: TranscriptSegment[],
  fullText: string,
  maxChars: number = CHUNK_MAX_CHARS,
): Chunk[] {
  if (segments.length === 0) {
    const text = fullText.trim()
    return text ? [{ index: 0, startMs: 0, endMs: 0, text }] : []
  }

  const chunks: Chunk[] = []
  let lines: string[] = []
  let length = 0
  let startMs = segments[0].startMs
  let endMs = segments[0].endMs

  const flush = () => {
    if (lines.length === 0) return
    chunks.push({ index: chunks.length, startMs, endMs, text: lines.join('\n') })
    lines = []
    length = 0
  }

  for (const segment of segments) {
    for (const piece of splitOversized(`[${segment.startMs}] ${segment.text}`, maxChars)) {
      if (length > 0 && length + piece.length > maxChars) {
        flush()
        startMs = segment.startMs
      }
      if (lines.length === 0) startMs = segment.startMs
      lines.push(piece)
      length += piece.length + 1
      endMs = segment.endMs
    }
  }
  flush()

  return chunks
}

/** Cut a line that alone exceeds the budget. Returns `[line]` unchanged in the normal case. */
function splitOversized(line: string, maxChars: number): string[] {
  if (line.length <= maxChars) return [line]
  const pieces: string[] = []
  for (let i = 0; i < line.length; i += maxChars) {
    pieces.push(line.slice(i, i + maxChars))
  }
  return pieces
}
