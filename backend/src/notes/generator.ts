import type { Chunk } from '@/notes/chunking'
import type { NoteCaptureType } from '@/notes/prompts'
import type { NoteSections, ChunkSummary } from '@/db/types'

/**
 * Whether retrying could plausibly succeed is the only thing the job machine needs from a
 * failure, and getting it wrong is expensive in both directions: retrying a refusal burns three
 * attempts to reach the same answer, and giving up on a 529 loses a lecture's notes to a
 * thirty-second capacity blip.
 */
export class GenerationError extends Error {
  constructor(message: string, readonly retryable: boolean) {
    super(message)
    this.name = 'GenerationError'
  }
}

/**
 * One finished set of note sections, plus who actually produced them.
 *
 * `model` is deliberately part of the *result* rather than read off the generator afterwards.
 * A provider can answer on a model other than the one it was asked for — `anthropic.ts` opts
 * into server-side fallback, which re-runs a declined request on a different model inside the
 * same call — and the generator is shared across concurrent calls, so recording the responding
 * model as mutable state on the generator would let a second call clobber the first's answer
 * before it was read. Returning it alongside the sections makes the attribution immutable and
 * belong to exactly the call that produced it.
 *
 * Omitted when the provider does not report which model answered; the caller then falls back to
 * `NoteGenerator.model`, the model that was *requested*.
 */
export interface GeneratedNote {
  sections: NoteSections
  /** The model named by the provider's own response, when it named one. */
  model?: string
}

/**
 * The longest a single call to a `NoteGenerator` may take before it gives up.
 *
 * Part of the seam rather than of any one implementation: the job machine has to reserve this
 * much time before it dares start a step (see `MAX_STEP_MS` in `notes/job.ts`), and it must be
 * able to do that without importing a provider. An implementation that talks to a network is
 * required to enforce it — `anthropic.ts` passes it to the SDK as the per-request timeout — and
 * one that does not (`FakeNoteGenerator`) trivially satisfies it.
 *
 * The value is derived from the deployment's function ceiling and from the slowest call ever
 * measured against it; the whole chain of arithmetic is written out on `REQUEST_TIMEOUT_MS` in
 * `notes/anthropic.ts`. Raising it in isolation is a bug: it is one of four numbers that only
 * make sense together, and raising it also *shrinks* how many steps one invocation can fit,
 * because `MAX_STEP_MS` is what the drain reserves per step.
 *
 * 90,000ms = the slowest single call this pipeline has recorded (56.9s — `singlePass` on a
 * 14,895-character chunk, `claude-sonnet-5`, effort `high`, `pnpm smoke:notes` 2026-09-14) times
 * the widest spread measured on identical input (1.55×: 36.0s → 55.6s over four calls that same
 * day), rounded up. It was 35,000 while the deployment was on Vercel Hobby's 60s ceiling; the
 * move to Pro on 2026-09-16 is what raised it, and nothing else can.
 */
export const MAX_GENERATION_MS = 90_000

/**
 * The seam the notes pipeline depends on.
 *
 * Spec §9 leaves the provider open deliberately. Everything above this interface — chunking,
 * the job machine, the endpoints — is provider-agnostic, and every test runs against
 * `FakeNoteGenerator`, so swapping the implementation cannot break the pipeline's tests.
 */
export interface NoteGenerator {
  /**
   * The model this generator was *asked* to use.
   *
   * Not necessarily what answered: see `GeneratedNote.model`, which the job machine prefers
   * when the provider reports one. This is the fallback for providers that do not.
   */
  readonly model: string

  summariseChunk(
    chunk: Chunk, vocabulary: string[],
  ): Promise<{ summary: string; points: string[] }>

  synthesise(
    type: NoteCaptureType, summaries: ChunkSummary[], vocabulary: string[],
  ): Promise<GeneratedNote>

  singlePass(
    type: NoteCaptureType, chunk: Chunk, vocabulary: string[],
  ): Promise<GeneratedNote>
}

/**
 * How much thinking one model call is given.
 *
 * Part of the seam rather than of either provider, because it is a property of *which call is
 * being made* — see `EFFORT_BY_CALL` — and the calls are defined here. Both providers expose the
 * dial and each spells it differently: Anthropic nests it at `output_config.effort`, OpenAI at
 * `reasoning.effort`. Neither spelling appears above this line, and neither should; a caller
 * asking for "the synthesis call's effort" must not have to know which provider is wired up.
 *
 * The members are the levels *both* providers accept, which is what makes the type safe to hand
 * to either one. Anthropic's union is `low | medium | high | xhigh | max`
 * (`BetaOutputConfig.effort`); OpenAI's is that plus `none` and `minimal` (`Shared.ReasoningEffort`).
 * The two OpenAI-only levels are deliberately not expressible here: a level one provider cannot
 * honour is not a level this seam can offer. Assignability is checked at compile time rather than
 * asserted — each provider builds its request body annotated with its own SDK's parameter type,
 * so a level Anthropic stopped accepting would fail `pnpm typecheck` at the assignment.
 */
export type GenerationEffort = 'low' | 'medium' | 'high' | 'xhigh' | 'max'

/**
 * The names of the calls a `NoteGenerator` makes, derived from the interface rather than listed.
 *
 * Derived so that `EFFORT_BY_CALL` cannot fall behind the seam: adding a fourth method to
 * `NoteGenerator` makes the record below incomplete and fails the type check, which is the moment
 * to decide what effort the new call runs at — rather than silently inheriting someone else's.
 */
export type GenerationCall = {
  [K in keyof NoteGenerator]-?: NoteGenerator[K] extends (...args: never[]) => unknown ? K : never
}[keyof NoteGenerator]

/**
 * What a call runs at unless a measurement forced it somewhere else.
 *
 * `medium` rather than the providers' `high` default because this workload is not
 * intelligence-limited — organising a transcript is extraction, not reasoning — and effort drives
 * thinking, which bills and times as output. It is stated explicitly rather than left to the
 * provider's default so that a change to that default cannot silently move the bill.
 */
export const DEFAULT_EFFORT: GenerationEffort = 'medium'

/**
 * The effort each call runs at, in one table so no provider can answer the question differently.
 *
 * A single per-provider constant is what this replaced, and it could not express the finding that
 * created it: the three calls have genuinely different latency profiles against one shared
 * budget, so the level has to be able to belong to the call. Both providers read this same table,
 * which is what stops "what synthesis runs at" from being a thing that is true on Anthropic and
 * false on OpenAI.
 *
 * **All three are at `DEFAULT_EFFORT` today, and the table is not therefore pointless.** It was
 * not always: between 2026-09-16 and the move to Vercel Pro, `synthesise` ran at `low` behind a
 * constant named `SYNTHESIS_EFFORT_MEASURED_OVER_BUDGET`. That name described a fact — the call
 * had been measured over `MAX_GENERATION_MS` — and the fact has expired, so the constant is gone
 * rather than kept as a lie with a value of `'medium'`.
 *
 * The measurement that put it there, and what undid it:
 *
 *   `synthesise` at `medium`, over the chunk summaries a 90-minute lecture produced at the
 *   then-current `CHUNK_MAX_CHARS = 5,000` (`pnpm smoke:notes`, 2026-09-14 and 2026-09-16):
 *
 *     model             at 'medium'                        at 'low'    budget was 35,000 ms
 *     claude-sonnet-5   38.3s (12 summaries), 40.8s/42.8s (14)   39.2s   over budget at both
 *     claude-opus-5     46.9s (12), 48.6s (14)                   42.8s   over budget at both
 *
 *   `low` bought 8% on sonnet and 12% on opus and closed nothing. The small size of that gain is
 *   the finding worth keeping: at `medium` the call reported **0 thinking tokens on sonnet and 58
 *   on opus**, so there was almost no thinking to remove. What synthesis spends its ~3,900 output
 *   tokens on is *writing the note* — summary, key points, outline, definitions, exam questions,
 *   every one mandatory under `noteSchemaFor` (`notes/prompts.ts`). The schema sets that floor,
 *   not this dial. **Do not expect the effort level to move a latency problem on this call.**
 *
 *   What did move it was the thing the chain comment had named as the real answer from the
 *   beginning: a larger function ceiling. Vercel Pro's 300s took `MAX_GENERATION_MS` from 35,000
 *   to 90,000 on 2026-09-16, and `CHUNK_MAX_CHARS` back to 15,000 with it — which cuts a
 *   90-minute lecture from 14 chunk summaries to 5 and so makes this call *smaller*, not just
 *   better funded. Both effects are measured, same day, same fixture: `synthesise` at `medium`
 *   came back at **42.9s on `claude-opus-5` (52% headroom)** over 5 summaries, against 48.6s over
 *   14, and at **17.4s on `gpt-5.6-luna` (81%)**, which is the model the automatic pass runs on
 *   and had never been timed at full size before.
 *
 * The other two calls never left `DEFAULT_EFFORT`: at 5,000 chars `summariseChunk` measured 10.8s
 * worst (69% headroom) and `singlePass` 26.2s worst (25%), so lowering them would have spent note
 * quality to buy headroom already in hand.
 *
 * Re-measure with `pnpm smoke:notes` if the model, the chunk size, the ceiling or the note schema
 * changes; all four move these numbers. History in
 * `.superpowers/sdd/2026-09-12-notes-pipeline/`: `retune-report.md`,
 * `synthesis-effort-report.md`, `pro-retune-report.md`.
 */
export const EFFORT_BY_CALL: Record<GenerationCall, GenerationEffort> = {
  summariseChunk: DEFAULT_EFFORT,
  synthesise: DEFAULT_EFFORT,
  singlePass: DEFAULT_EFFORT,
}
