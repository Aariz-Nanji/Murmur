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
 * segment is never cut where a chunk boundary will do. The one exception is a single segment
 * larger than the whole budget, which has to be cut somewhere; a recogniser should not produce
 * those, but a fixed budget that cannot be honoured is worse than an ugly split.
 *
 * The budget is hard, not soft: `splitOversized` caps every line at `maxChars`, and the packing
 * guard below compares against the exact resulting length, so no returned chunk's `text` is ever
 * longer than `maxChars`. That is the property the whole of `CHUNK_MAX_CHARS` rests on — one
 * chunk is one bounded model call.
 *
 * `maxChars` is validated rather than trusted: it is an exported parameter, and a non-positive
 * value would make the packing loop unable to make progress.
 */
export function chunkTranscript(
  segments: TranscriptSegment[],
  fullText: string,
  maxChars: number = CHUNK_MAX_CHARS,
): Chunk[] {
  if (!Number.isSafeInteger(maxChars) || maxChars <= 0) {
    throw new RangeError(`maxChars must be a positive integer, got ${maxChars}`)
  }

  if (segments.length === 0) {
    // No segments means no timings anywhere in this input, so every chunk reports `startMs: 0`
    // and `endMs: 0` — "unknown", not "the recording is zero milliseconds long". Interpolating
    // plausible-looking offsets from the chunk index would be inventing timing data the
    // transcript does not contain, and those numbers would end up quoted to the model (and from
    // there into the notes' `startMs` fields) as if they were real.
    //
    // This path is reachable in practice, not just in theory: `parseCapturePayload` drops
    // malformed segments while keeping `fullText`, so a client bug or a transcription engine
    // with no timings yields a full-length transcript and zero segments. It therefore gets the
    // same budget as the segmented path — returning the whole text as one chunk would hand
    // `singlePass` an unbounded model call, which is exactly what `CHUNK_MAX_CHARS` exists to
    // prevent.
    const text = fullText.trim()
    if (!text) return []
    return pack(text.split('\n').map((line) => ({ text: line, startMs: 0, endMs: 0 })), maxChars)
  }

  return pack(
    segments.map((s) => ({
      // The `[startMs]` prefix is what lets the model cite a real timestamp rather than invent
      // one, so it is part of the line and counts against the budget.
      text: `[${s.startMs}] ${s.text}`,
      startMs: s.startMs,
      endMs: s.endMs,
    })),
    maxChars,
  )
}

/** One transcript line with whatever timing is known about it. */
interface TimedLine {
  text: string
  startMs: number
  endMs: number
}

/**
 * Greedily pack lines into chunks without exceeding `maxChars`.
 *
 * `length` is kept as `text.length + 1` for the chunk built so far (each line contributes its
 * own length plus the newline that joins it to the next), which is what makes the guard exact:
 * `length + piece.length` is precisely the `text.length` the chunk would have if `piece` were
 * added, so a chunk can never overshoot the budget.
 *
 * Every input line appears in exactly one chunk, in order, with nothing added or dropped.
 */
function pack(lines: TimedLine[], maxChars: number): Chunk[] {
  const chunks: Chunk[] = []
  let buffer: string[] = []
  let length = 0
  let startMs = 0
  let endMs = 0

  const flush = () => {
    if (buffer.length === 0) return
    chunks.push({ index: chunks.length, startMs, endMs, text: buffer.join('\n') })
    buffer = []
    length = 0
  }

  for (const line of lines) {
    for (const piece of splitOversized(line.text, maxChars)) {
      if (length > 0 && length + piece.length > maxChars) flush()
      if (buffer.length === 0) startMs = line.startMs
      buffer.push(piece)
      length += piece.length + 1
      endMs = line.endMs
    }
  }
  flush()

  return chunks
}

/**
 * Cut a line that alone exceeds the budget. Returns `[line]` unchanged in the normal case.
 *
 * `maxChars` is guaranteed positive by `chunkTranscript`; at zero this loop would never advance
 * and at a negative value it would run backwards, in both cases appending empty strings forever.
 */
function splitOversized(line: string, maxChars: number): string[] {
  if (line.length <= maxChars) return [line]
  const pieces: string[] = []
  for (let i = 0; i < line.length; i += maxChars) {
    pieces.push(line.slice(i, i + maxChars))
  }
  return pieces
}
