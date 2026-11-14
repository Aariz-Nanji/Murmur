import type { TranscriptSegment } from '@/db/types'

/**
 * 15,000 characters ≈ 3.75k tokens of transcript per chunk — about twenty minutes of speech.
 *
 * **This number was 5,000 for two days, and putting it back up is deliberate. Read the history
 * before lowering it again.** The short version: 5,000 was a treatment for a 35,000ms model-call
 * budget that no longer exists. Vercel Pro's 300s function ceiling took `MAX_GENERATION_MS` to
 * 90,000ms on 2026-09-16, and 15,000 fits that with margin measured rather than assumed. (That
 * constant became one number per path on 2026-09-17; every headroom figure below is against the
 * `automatic` entry, still 90,000ms, because every latency below was measured on that path. The
 * premium entry is larger, so a chunk that fits the automatic budget fits the premium one too.)
 *
 * **The measurement that justifies 15,000.** Wall clock from `pnpm smoke:notes` on 2026-09-14
 * against `claude-sonnet-5` at `effort: 'medium'`, on a chunk the chunker packed to 14,895
 * characters — the real worst case, not a sample:
 *
 *   singlePass   36.0s, 37.4s, 46.8s, 55.6s   across four calls on identical input
 *   singlePass   56.9s at effort 'high'       (in=6602 out=5492) — the slowest call on record
 *
 * Against `MAX_GENERATION_MS.automatic = 90,000`: the worst production-effort call leaves **38% headroom**
 * and the slowest call ever recorded leaves **37%**, both clear of the 25% bar the smoke check
 * applies. Sized against the worst observation and not the median on purpose — see below.
 *
 * **Re-measured at 15,000 on 2026-09-16**, at `DEFAULT_EFFORT`, on the models actually deployed:
 *
 *   model            summariseChunk   synthesise (5 summaries)   singlePass
 *   gpt-5.6-luna      4.5s  (95%)     17.4s  (81%)               22.4s  (75%)
 *   claude-opus-5    19.2s  (79%)     42.9s  (52%)               not measured — see the report
 *
 * Headroom under 90,000ms in brackets; the worst of them is 52%. `gpt-5.6-luna` is the model the
 * automatic pass runs on and had never been measured at full chunk size before that run. It is
 * not *faster* than the Anthropic models so much as more concise — 519 output tokens for the
 * chunk summary against opus's 1,646 — which is the output-bound rule below doing exactly what it
 * says.
 *
 * The opus figure also confirms the mechanism in the direction that matters here: `synthesise`
 * measured 48.6s over 14 summaries at 5,000 chars and **42.9s over 5 summaries at 15,000**, at the
 * same effort. Raising this constant made the synthesis call faster.
 *
 * **Why it was briefly 5,000, and why that is not a reason to go back.** Those same four numbers
 * were all *over* the 35,000ms budget the Hobby ceiling allowed, so the chunk came down. At 5,000
 * (4,989 actual) the two calls this constant controls did fit — `summariseChunk` 8.0s and 10.8s,
 * `singlePass` 25.7s and 26.2s — at a cost of 14 chunks per 90-minute lecture instead of 5. The
 * cut was correct under that ceiling and is obsolete under this one. The thing that changed is the
 * platform, not the model; the latencies above have not been contradicted.
 *
 * **Three findings from that era that survive and constrain this number:**
 *
 *   - **Size against the worst observation, never the median.** 36.0s to 55.6s on *identical*
 *     input is a 1.55× spread, and `claude-opus-5` `singlePass` drifted 28.8s → 33.8s on the same
 *     input two days apart (2026-09-14, 2026-09-16). Provider latency is not stable enough for a
 *     median to be safe, which is why 90,000ms is the worst call times that spread rather than
 *     anything tighter, and why 15,000 is not pushed higher just because 55.6s < 90,000.
 *   - **Latency is output-bound** — every call measured came in near 100 output tokens per second
 *     on both models. So this constant governs a call's latency only to the extent it governs
 *     that call's *output*.
 *   - **It therefore does not govern `synthesise` at all, and moves it the wrong way.** That call
 *     folds chunk *summaries*: fewer characters per chunk means more summaries. Measured at
 *     `medium`, sonnet: 38.3s over 12 summaries at 6,000 chars, 42.8s over 14 at 5,000. Raising
 *     this constant makes synthesis *better* — a 90-minute lecture is 5 chunks at 15,000, so
 *     `synthesise` now folds five summaries rather than fourteen. Anyone who reaches for this
 *     knob to fix a synthesis timeout will make it worse; see `EFFORT_BY_CALL` in
 *     `notes/generator.ts`.
 *
 * Neither entry of `MAX_GENERATION_MS` is a free parameter and neither must ever be raised to
 * meet a latency: both are bounded by the function ceiling and by `claimNextJob`'s stranded-job
 * window, and past either the platform kills the function mid-step and the job strands in
 * `running` for five minutes. The whole chain, both branches, is written out on
 * `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`.
 *
 * **What it costs the phone, which is the other half of the trade.** A 90-minute lecture (~17,000
 * tokens) is 5 chunks, so 5 `summariseChunk` calls plus one `synthesise` — 6 model calls, 7 job
 * steps counting the free chunk-count step. One `/api/jobs/run` invocation now fits at least three
 * steps and six to eight at measured cost, so that is one or two invocations inside a single nudge
 * (`NoteQueueBounds` in `Sources/MurmurKit/Sync/NoteJobDriver.swift`). At 5,000 the same lecture
 * was 15 model calls across 15 one-step invocations and needed **two** nudges; it is **one** now.
 *
 * Reports: `.superpowers/sdd/2026-09-12-notes-pipeline/` — `retune-report.md` (the cut to 5,000),
 * `synthesis-effort-report.md`, `pro-retune-report.md` (this restoration).
 *
 * This bounds what the *model* sees per call; it does not bound what the process holds, which is
 * the whole transcript either way.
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
