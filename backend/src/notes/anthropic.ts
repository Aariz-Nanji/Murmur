import Anthropic from '@anthropic-ai/sdk'
import type {
  MessageCreateParamsNonStreaming,
} from '@anthropic-ai/sdk/resources/beta/messages/messages'
import {
  SYSTEM_PROMPT, noteSchemaFor, chunkSummarySchema,
  buildChunkPrompt, buildSynthesisPrompt, buildSinglePassPrompt,
  type NoteCaptureType,
} from '@/notes/prompts'
import { validateNoteSections, validateChunkSummary } from '@/notes/validate'
import {
  GenerationError, MAX_GENERATION_MS, EFFORT_BY_CALL,
  type GeneratedNote, type NoteGenerator, type GenerationEffort,
} from '@/notes/generator'
import type { Chunk } from '@/notes/chunking'
import type { ChunkSummary } from '@/db/types'

/**
 * This provider's everyday model — what a `claude-` job with no more specific pin runs on.
 *
 * No longer the pipeline's default: the automatic pass moved to OpenAI (see `notes/openai.ts`
 * and the routing table in `notes/factory.ts`), so on a stock deployment this model is reached
 * only by pointing `MURMUR_NOTES_MODEL` at it. Summarising a lecture is extraction and
 * organisation rather than hard reasoning, which is where the Opus premium buys least, so it
 * remains the right *Claude* model for the everyday job if the everyday job comes back here.
 */
export const DEFAULT_MODEL = 'claude-sonnet-5'

/** What a user-requested regeneration runs on. */
export const PREMIUM_MODEL = 'claude-opus-5'

/**
 * Effort is no longer a constant of this file.
 *
 * It used to be one — a single `EFFORT = 'medium'` applied to all three calls, with an OpenAI
 * counterpart that had to be kept in step by hand. Measurement killed that: `synthesise` is over
 * `MAX_GENERATION_MS` at `medium` on both models and the other two calls are comfortably inside
 * it, so the level belongs to the call rather than to the provider. It now lives on the seam, in
 * `EFFORT_BY_CALL` (`notes/generator.ts`), which is also where the measurement that set it is
 * recorded. This file's job is only to spell it the way this API spells it: `output_config.effort`.
 */

/**
 * Generous on purpose. On these models `max_tokens` caps thinking *and* the reply together, so
 * a budget sized to the JSON alone truncates the answer mid-object and wastes the whole call.
 */
const MAX_TOKENS = 16_000

/**
 * How long one model call may take before the SDK gives up.
 *
 * The SDK's own default is ten minutes, which is wrong here in every direction it can be wrong.
 * This number is not chosen for what a model needs; it is what is left over after the platform
 * has taken its share, and it is the last term in a chain that starts at the function ceiling:
 *
 *    60_000  Vercel Hobby's hard kill for a function invocation (`maxDuration = 60`)
 *    −5_000  cold start: module init and pool construction, before the handler's clock starts
 *    −5_000  margin: flushing the response, platform overhead, clock skew, a GC pause
 *   =50_000  DRAIN_BUDGET_MS — the wall clock a request may spend, measured from the top of the
 *            handler. Everything the handler itself does — the auth query, a sync's transaction
 *            — comes out of this rather than out of the reserve above, because each caller
 *            subtracts its own elapsed time from the budget it passes       (notes/job.ts)
 *   −10_000  headroom: how long a caller may spend before there is no longer room for a step
 *   =40_000  MAX_STEP_MS — the worst case for one whole step               (notes/job.ts)
 *    −5_000  STEP_DB_OVERHEAD_MS: the round trips a step makes around its model call
 *   =35_000  MAX_GENERATION_MS — what is left for the model call itself    (notes/generator.ts)
 *
 * Worst case end to end: a 5s cold start plus the full 50s budget is 55s, five seconds under the
 * kill. Nothing is counted twice — the reserve covers only what happens outside the handler's
 * own clock.
 *
 * The drain reserves MAX_STEP_MS *before* starting a step, so a step that runs its full length
 * still lands inside the budget instead of being killed halfway through and leaving the job
 * stranded in `running` for five minutes — the exact outcome these numbers exist to prevent.
 *
 * The same number also has to stay well inside `claimNextJob`'s five-minute stranded window, so
 * a worker that is merely slow is never declared dead while it is still working. At 35s it is
 * nowhere near it; the ceiling is what binds.
 *
 * Measured rather than assumed, and the assumption lost. `pnpm smoke:notes` on 2026-09-14 timed
 * this model at `DEFAULT_EFFORT` on a chunk packed to the then-current `CHUNK_MAX_CHARS` of 15,000
 * (14,895 characters in practice): 36.0s, 37.4s, 46.8s and 55.6s across four calls, plus 56.9s
 * at `high` (`in=6602 out=5492`). Every one of them is over the 35s above, and the 1.55× spread
 * between the fastest and the slowest means no timeout could have been sized against them anyway.
 *
 * The number above did not move, because it cannot: on Hobby a larger value here does not buy
 * time, it only moves the deadline past the platform's, so the kill happens mid-call instead of
 * the timeout firing — which is a job stranded in `running` for five minutes instead of a clean
 * retry. What moved was `CHUNK_MAX_CHARS` (`notes/chunking.ts`), from 15,000 to 5,000, since
 * latency tracks output length and output length tracks input length. The re-measurement at
 * 5,000 is recorded on that constant.
 *
 * One caveat, because this comment used to imply the chunk size was a general-purpose fix and
 * the re-measurement proved it is not. Latency here is essentially output-bound — every call
 * measured on 2026-09-14 came in around 100 output tokens per second, on both models — so the
 * chunk size only governs the calls whose output the chunk governs. It does: `summariseChunk`
 * fell from over budget to 8.0s, and `singlePass` to 25.7s. It does not govern `synthesise`,
 * whose input is the chunk summaries and whose output is a whole note. Shrinking the chunk made
 * that call *worse* — 38.3s at 6,000 chars/12 summaries, 40.8s at 5,000 chars/14 summaries —
 * because fewer characters per chunk means more chunks and so more summaries to fold together.
 * `synthesise` is therefore over `MAX_GENERATION_MS` at every chunk size tried, and no value of
 * `CHUNK_MAX_CHARS` will bring it under. The lever applied instead was the effort level, lowered
 * for that one call only — see `SYNTHESIS_EFFORT_MEASURED_OVER_BUDGET` in `notes/generator.ts`,
 * which carries the measurement and the fact that it helped without closing the gap. See also
 * the reports in
 * `.superpowers/sdd/2026-09-12-notes-pipeline/`: `retune-report.md` and
 * `synthesis-effort-report.md`.
 */
const REQUEST_TIMEOUT_MS = MAX_GENERATION_MS

/**
 * Retries are the job machine's job, not the SDK's.
 *
 * The SDK defaults to two retries, which *multiplies* with `MAX_ATTEMPTS = 3` in `job.ts`: nine
 * API calls and, at the default timeout, up to thirty minutes of wall clock for what the job
 * machine believes is three attempts. Worse, the SDK's retries are immediate-ish, while the job
 * machine's backoff (30s, 60s, 120s, …) is what actually lets a 529 clear. Zero here leaves one
 * call per attempt and exactly one retry policy in the codebase.
 */
const MAX_RETRIES = 0

/**
 * The fields of a response this file reads.
 *
 * `content` is typed as loosely as the code treats it: the real `BetaContentBlock` union includes
 * thinking, redacted-thinking, fallback and future block types, none of which carry `text`, so
 * `ask` filters on `type` rather than indexing.
 */
interface AnthropicResponse {
  stop_reason?: string
  stop_details?: { category?: string | null } | null
  content?: { type: string; text?: string }[]
  /** Which model actually produced this message — not necessarily the one requested. */
  model?: string
}

/**
 * The slice of the SDK this class uses. Narrow so a test can stub it in four lines.
 *
 * The return type is deliberately `unknown` rather than `AnthropicResponse`: a stub only needs
 * to hand back whatever shape a test wants to react to, and typing it as the real response would
 * force every stub to satisfy a shape it has no reason to know about. `ask` below casts once, at
 * the one place that actually reads the fields.
 */
export interface MessageCreator {
  beta: { messages: { create(body: Record<string, unknown>): Promise<unknown> } }
}

/**
 * One of the two places in the codebase that talks to a model provider; the other is
 * `notes/openai.ts`, and `notes/factory.ts` is the only thing that knows both exist.
 *
 * Spec §9 left the provider open; keeping each one to a single file behind `NoteGenerator` is
 * what made that claim true rather than aspirational, and adding the second provider without
 * touching the interface, the job machine, the chunker, the validator or the schemas is what
 * demonstrated it.
 */
export class AnthropicNoteGenerator implements NoteGenerator {
  readonly model: string
  private readonly client: MessageCreator

  constructor(options: { client?: MessageCreator; model?: string } = {}) {
    this.model = options.model ?? DEFAULT_MODEL
    this.client = options.client ?? (new Anthropic({
      timeout: REQUEST_TIMEOUT_MS,
      maxRetries: MAX_RETRIES,
    }) as unknown as MessageCreator)
  }

  /**
   * The responding model is not reported here: a chunk summary is an intermediate that never
   * reaches the `notes` row, so there is nothing to attribute. What a note records is the model
   * that produced the note — the synthesis or single-pass call below.
   */
  async summariseChunk(
    chunk: Chunk, vocabulary: string[],
  ): Promise<{ summary: string; points: string[] }> {
    const { value } = await this.ask(
      buildChunkPrompt(chunk, vocabulary), chunkSummarySchema(), EFFORT_BY_CALL.summariseChunk,
    )
    const validated = validateChunkSummary(value)
    if (!validated.ok) throw new GenerationError(validated.error, true)
    return validated.value
  }

  async synthesise(
    type: NoteCaptureType, summaries: ChunkSummary[], vocabulary: string[],
  ): Promise<GeneratedNote> {
    return this.notes(
      type, buildSynthesisPrompt(type, summaries, vocabulary), EFFORT_BY_CALL.synthesise,
    )
  }

  async singlePass(
    type: NoteCaptureType, chunk: Chunk, vocabulary: string[],
  ): Promise<GeneratedNote> {
    return this.notes(
      type, buildSinglePassPrompt(type, chunk, vocabulary), EFFORT_BY_CALL.singlePass,
    )
  }

  /**
   * `effort` is passed down rather than looked up here, because `notes` serves two different
   * calls — `synthesise` and `singlePass` — which no longer run at the same level.
   */
  private async notes(
    type: NoteCaptureType, prompt: string, effort: GenerationEffort,
  ): Promise<GeneratedNote> {
    const { value, model } = await this.ask(prompt, noteSchemaFor(type), effort)
    const validated = validateNoteSections(value)
    if (!validated.ok) throw new GenerationError(validated.error, true)
    return { sections: validated.value, ...(model ? { model } : {}) }
  }

  private async ask(
    prompt: string, schema: Record<string, unknown>, effort: GenerationEffort,
  ): Promise<{ value: unknown; model?: string }> {
    // Annotated with the SDK's own parameter type rather than built inline. `MessageCreator`
    // below takes `Record<string, unknown>` so a stub client can be four lines, and that
    // looseness is exactly what let this file ship a stale API assumption twice — a field that
    // has been renamed, or that belongs one level deeper than it is written, type-checks fine
    // against `Record<string, unknown>` and is only caught by a live call. Every field below is
    // checked against `MessageCreateParamsNonStreaming` at compile time instead, and
    // `pnpm typecheck` is what enforces it. `notes/openai.ts` does the same.
    const body: MessageCreateParamsNonStreaming = {
      model: this.model,
      max_tokens: MAX_TOKENS,
      system: SYSTEM_PROMPT,
      messages: [{ role: 'user', content: prompt }],
      // Both nest inside output_config. `effort` at the top level is silently ignored, which
      // would quietly leave every call at the `high` default and roughly double the bill —
      // and, being ignored rather than rejected, is precisely the class of mistake the
      // annotation above exists to catch. This assignment is also the compile-time check that
      // every level `GenerationEffort` admits is one this SDK's `BetaOutputConfig.effort` accepts.
      output_config: { effort, format: { type: 'json_schema', schema } },
      // A safety classifier can decline a request outright. Opting in means the API re-runs
      // it on a fallback model inside the same call, so a false positive on lecture content
      // costs a little latency rather than a lecture's notes.
      betas: ['server-side-fallback-2026-07-01'],
      fallbacks: 'default',
    }

    let response: AnthropicResponse
    try {
      // Cast twice, here and nowhere else: out of the SDK's param type because the injectable
      // client interface is deliberately looser than it, and into `AnthropicResponse` because
      // `create` returns `unknown` so a stub never has to match the real response shape.
      response = await this.client.beta.messages.create(
        body as unknown as Record<string, unknown>,
      ) as AnthropicResponse
    } catch (error) {
      throw new GenerationError(message(error), isRetryableStatus(error))
    }

    // Check the stop reason before touching `content`: on a refusal the array is empty, and
    // indexing into it would turn a handled outcome into a crash.
    if (response.stop_reason === 'refusal') {
      throw new GenerationError(
        `declined (${response.stop_details?.category ?? 'unspecified'})`,
        false,
      )
    }
    if (response.stop_reason === 'max_tokens') {
      throw new GenerationError('reply was cut off before the JSON was complete', true)
    }

    // Filter, never index. Thinking is on by default on these models and `fallbacks: 'default'`
    // can insert a `fallback` block, so `content[0]` is very often not the text block — and none
    // of the non-text block types carry `text` at all.
    const text = (response.content ?? [])
      .filter((block) => block.type === 'text')
      .map((block) => block.text ?? '')
      .join('')

    try {
      // The response's own `model` is the only thing that knows whether a fallback answered.
      // Anything else the caller could consult names the model that was *asked*.
      return {
        value: JSON.parse(text),
        ...(typeof response.model === 'string' && response.model
          ? { model: response.model }
          : {}),
      }
    } catch {
      throw new GenerationError('reply was not valid JSON', true)
    }
  }
}

/** 429 and 5xx pass; a 4xx means the request itself is wrong and resending will not fix it. */
function isRetryableStatus(error: unknown): boolean {
  const status = (error as { status?: number } | null)?.status
  if (typeof status !== 'number') return true   // network failure — worth another go
  return status === 429 || status >= 500
}

function message(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}
