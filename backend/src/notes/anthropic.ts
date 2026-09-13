import Anthropic from '@anthropic-ai/sdk'
import {
  SYSTEM_PROMPT, noteSchemaFor, chunkSummarySchema,
  buildChunkPrompt, buildSynthesisPrompt, buildSinglePassPrompt,
  type NoteCaptureType,
} from '@/notes/prompts'
import { validateNoteSections, validateChunkSummary } from '@/notes/validate'
import { GenerationError, type NoteGenerator } from '@/notes/generator'
import type { GeneratorFactory } from '@/notes/job'
import type { Chunk } from '@/notes/chunking'
import type { NoteSections, ChunkSummary } from '@/db/types'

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

interface AnthropicResponse {
  stop_reason?: string
  stop_details?: { category?: string | null } | null
  content?: { type: string; text?: string }[]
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
    this.client = options.client ?? (new Anthropic() as unknown as MessageCreator)
  }

  async summariseChunk(
    chunk: Chunk, vocabulary: string[],
  ): Promise<{ summary: string; points: string[] }> {
    const raw = await this.ask(buildChunkPrompt(chunk, vocabulary), chunkSummarySchema())
    const validated = validateChunkSummary(raw)
    if (!validated.ok) throw new GenerationError(validated.error, true)
    return validated.value
  }

  async synthesise(
    type: NoteCaptureType, summaries: ChunkSummary[], vocabulary: string[],
  ): Promise<NoteSections> {
    return this.notes(type, buildSynthesisPrompt(type, summaries, vocabulary))
  }

  async singlePass(
    type: NoteCaptureType, chunk: Chunk, vocabulary: string[],
  ): Promise<NoteSections> {
    return this.notes(type, buildSinglePassPrompt(type, chunk, vocabulary))
  }

  private async notes(type: NoteCaptureType, prompt: string): Promise<NoteSections> {
    const raw = await this.ask(prompt, noteSchemaFor(type))
    const validated = validateNoteSections(raw)
    if (!validated.ok) throw new GenerationError(validated.error, true)
    return validated.value
  }

  private async ask(prompt: string, schema: Record<string, unknown>): Promise<unknown> {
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

    const text = (response.content ?? [])
      .filter((block) => block.type === 'text')
      .map((block) => block.text ?? '')
      .join('')

    try {
      return JSON.parse(text)
    } catch {
      throw new GenerationError('reply was not valid JSON', true)
    }
  }
}

/**
 * Turn a job's stored model into a generator. The only place a model name is resolved.
 *
 * Fails loudly on a missing key rather than letting a job burn its three attempts discovering
 * that the deployment was never configured.
 */
export const createNoteGenerator: GeneratorFactory = (model) => {
  if (!process.env.ANTHROPIC_API_KEY) {
    throw new Error('ANTHROPIC_API_KEY is not set')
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
