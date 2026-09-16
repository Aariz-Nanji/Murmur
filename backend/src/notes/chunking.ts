import type { TranscriptSegment } from '@/db/types'

/**
 * 5,000 characters ≈ 1.25k tokens of transcript per chunk — about six minutes of speech.
 *
 * This number is a measurement, not a preference. It was 15,000 until `pnpm smoke:notes` timed
 * real calls against it for the first time. Every figure below is wall clock from that script
 * against `claude-sonnet-5` at `effort: 'medium'` — the model the automatic pass runs on, at what
 * is now `DEFAULT_EFFORT` (`notes/generator.ts`) — on a chunk packed to the budget the chunker
 * would produce. The `synthesise` column is the exception and is labelled where it appears: that
 * call has since been dropped to `SYNTHESIS_EFFORT_MEASURED_OVER_BUDGET`, precisely because of what this
 * table measured. Runs on
 * 2026-09-14 (15,000 and 6,000, one run each) and 2026-09-14 plus 2026-09-16 (5,000, two runs):
 *
 *   budget   actual   summariseChunk   singlePass     synthesise at 'medium' (over N summaries)
 *   15,000   14,895   36.0s, 37.4s, 46.8s and 55.6s across four calls — all over budget
 *    6,000    5,998   8.7s             27.4s          38.3s  (12)
 *    5,000    4,989   8.0s, 10.8s      25.7s, 26.2s   40.8s, 42.8s  (14)
 *
 * Three things that table says and a median would not:
 *
 *   - The comment that used to live here claimed 15,000 "fits comfortably in one bounded model
 *     call". It did not fit at all: every call was over `MAX_GENERATION_MS` (35s,
 *     `notes/generator.ts`).
 *   - The spread matters more than the middle. 36.0s to 55.6s on identical input is a 1.55×
 *     range, so the budget has to be sized against the *worst* call rather than the typical one.
 *     That is why this sits well under the naive "whatever divides the median into 35s" answer.
 *   - Latency here is essentially output-bound: every call measured came in near 100 output
 *     tokens per second. So this constant governs a call's latency only to the extent it governs
 *     that call's *output*. Which is the caveat below.
 *
 * `MAX_GENERATION_MS` was deliberately *not* raised to meet the latency. It is the last term of a
 * chain that starts at Vercel Hobby's 60s function kill (written out on `REQUEST_TIMEOUT_MS` in
 * `notes/anthropic.ts`); past that ceiling the platform kills the function mid-step, which turns
 * a clean retryable timeout into a job stranded in `running` for five minutes.
 *
 * At 5,000 the two calls this constant controls are comfortably inside the budget: `summariseChunk`
 * worst 10.8s (69% headroom) and `singlePass` worst 26.2s (25% headroom). `synthesise` is not, and
 * shrinking the chunk cannot make it so — its input is the chunk summaries, so fewer characters
 * per chunk means *more* summaries to fold together, and it got worse as the chunk got smaller
 * (38.3s at 6,000, 42.8s at 5,000). It is over `MAX_GENERATION_MS` at every size tried, and a
 * different lever was applied rather than this one: the effort level is now per call, and
 * `synthesise` alone runs at `low`. That helped — 42.8s to 39.2s on sonnet, 48.6s to 42.8s on opus
 * — **without closing the gap**, so the call is still over budget and this constant is still not
 * the reason. See `SYNTHESIS_EFFORT_MEASURED_OVER_BUDGET` in `notes/generator.ts`, which carries
 * that measurement and what is left to try, and the reports in
 * `.superpowers/sdd/2026-09-12-notes-pipeline/` (`retune-report.md`,
 * `synthesis-effort-report.md`).
 *
 * Smaller chunks are not free on the phone either. A 90-minute lecture (~17,000 tokens) is 14
 * chunks, so 14 `summariseChunk` calls plus one `synthesise` — 15 model calls, and since the
 * server runs at most one step per request, 15 separate `/api/jobs/run` invocations. With a
 * couple of iterations lost to post-sync contention that is ~17 against the phone's
 * `maxIterations` of 12 (`NoteQueueBounds` in `Sources/MurmurKit/Sync/NoteJobDriver.swift`), so a
 * long lecture needs **two** nudges rather than one. Deliberate, and the cheaper side of the
 * trade: a deferred step resumes on the next refresh, whereas a killed function strands the job
 * in `running` for five minutes.
 *
 * This bounds what the *model* sees per call; it does not bound what the process holds, which is
 * the whole transcript either way.
 */
export const CHUNK_MAX_CHARS = 5_000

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
