import Anthropic from '@anthropic-ai/sdk'
import {
  SYSTEM_PROMPT, noteSchemaFor, chunkSummarySchema,
  buildChunkPrompt, buildSynthesisPrompt, buildSinglePassPrompt,
  type NoteCaptureType,
} from '@/notes/prompts'
import { validateNoteSections, validateChunkSummary } from '@/notes/validate'
import {
  GenerationError, MAX_GENERATION_MS,
  type GeneratedNote, type NoteGenerator,
} from '@/notes/generator'
import type { GeneratorFactory } from '@/notes/job'
import type { Chunk } from '@/notes/chunking'
import type { ChunkSummary } from '@/db/types'

/**
 * The everyday model. Summarising a lecture is extraction and organisation rather than hard
 * reasoning, which is where the Opus premium buys least — so the automatic pass runs on Sonnet
 * and the user spends Opus money only on lectures they explicitly ask to redo.
 */
export const DEFAULT_MODEL = 'claude-sonnet-5'

/** What a user-requested regeneration runs on. */
export const PREMIUM_MODEL = 'claude-opus-5'

/**
 * Effort drives thinking depth, thinking bills as output, and output dominates the cost of a
 * 90-minute lecture. `medium` rather than the `high` default because this workload is not
 * intelligence-limited; Task 9 measures low/medium/high on a real lecture before this sticks.
 */
export const EFFORT = 'medium'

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
 * Task 9 measures real latency on a real lecture. If a 15,000-character chunk cannot be
 * summarised inside 35s, the fix is a platform with a larger ceiling — not a larger number here,
 * because on Hobby anything larger simply means the kill happens mid-call instead of the timeout.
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
 * The only place in the codebase that talks to a model provider.
 *
 * Spec §9 left the provider open; keeping it to one file behind `NoteGenerator` is what makes
 * that claim true rather than aspirational.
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
    const { value } = await this.ask(buildChunkPrompt(chunk, vocabulary), chunkSummarySchema())
    const validated = validateChunkSummary(value)
    if (!validated.ok) throw new GenerationError(validated.error, true)
    return validated.value
  }

  async synthesise(
    type: NoteCaptureType, summaries: ChunkSummary[], vocabulary: string[],
  ): Promise<GeneratedNote> {
    return this.notes(type, buildSynthesisPrompt(type, summaries, vocabulary))
  }

  async singlePass(
    type: NoteCaptureType, chunk: Chunk, vocabulary: string[],
  ): Promise<GeneratedNote> {
    return this.notes(type, buildSinglePassPrompt(type, chunk, vocabulary))
  }

  private async notes(type: NoteCaptureType, prompt: string): Promise<GeneratedNote> {
    const { value, model } = await this.ask(prompt, noteSchemaFor(type))
    const validated = validateNoteSections(value)
    if (!validated.ok) throw new GenerationError(validated.error, true)
    return { sections: validated.value, ...(model ? { model } : {}) }
  }

  private async ask(
    prompt: string, schema: Record<string, unknown>,
  ): Promise<{ value: unknown; model?: string }> {
    let response: AnthropicResponse
    try {
      // Cast once, here: `MessageCreator.create` returns `unknown` so a stub client never has
      // to match the real response shape, but the rest of this method relies on that shape.
      response = await this.client.beta.messages.create({
        model: this.model,
        max_tokens: MAX_TOKENS,
        system: SYSTEM_PROMPT,
        messages: [{ role: 'user', content: prompt }],
        // Both nest inside output_config. `effort` at the top level is silently ignored, which
        // would quietly leave every call at the `high` default and roughly double the bill.
        output_config: { effort: EFFORT, format: { type: 'json_schema', schema } },
        // A safety classifier can decline a request outright. Opting in means the API re-runs
        // it on a fallback model inside the same call, so a false positive on lecture content
        // costs a little latency rather than a lecture's notes.
        betas: ['server-side-fallback-2026-07-01'],
        fallbacks: 'default',
      }) as AnthropicResponse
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

/**
 * Names the one piece of configuration a generator needs but does not have, or null when the
 * deployment is ready to generate.
 *
 * Exists so a caller can find out *before* it starts doing anything expensive or stateful.
 * `createNoteGenerator` throws, and `drainNoteJobs` calls it only after it has already claimed a
 * job — so on a deployment with no key the throw escapes the drain (whose contract is to return
 * counts, not to throw) and leaves that row in `running` until the five-minute stranded window
 * expires, once per poll, forever. The job endpoints check this first and refuse the request
 * instead; see `app/api/jobs/run/route.ts`.
 *
 * Returns the *name* of the variable and never its value: there is nothing to leak today, but a
 * function whose whole purpose is to talk about secrets should never be in the habit.
 */
export function missingGeneratorConfig(): string | null {
  return process.env.ANTHROPIC_API_KEY ? null : 'ANTHROPIC_API_KEY'
}

/**
 * Turn a job's stored model into a generator. The only place a model name is resolved.
 *
 * Fails loudly on a missing key rather than letting a job burn its three attempts discovering
 * that the deployment was never configured.
 */
export const createNoteGenerator: GeneratorFactory = (model) => {
  const missing = missingGeneratorConfig()
  if (missing) {
    throw new Error(`${missing} is not set`)
  }
  return new AnthropicNoteGenerator({
    model: model ?? process.env.MURMUR_NOTES_MODEL ?? DEFAULT_MODEL,
  })
}

/** The model an explicit regeneration pins its job to. */
export function premiumModel(): string {
  return process.env.MURMUR_NOTES_MODEL_PREMIUM ?? PREMIUM_MODEL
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
