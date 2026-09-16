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
 * The value is derived from the deployment's function ceiling; the whole chain of arithmetic is
 * written out on `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`. Raising it in isolation is a bug:
 * it is one of four numbers that only make sense together.
 */
export const MAX_GENERATION_MS = 35_000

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
 * Synthesis, and synthesis alone, runs lower — because it was measured over budget, not because
 * anyone preferred it cheaper.
 *
 * The measurement, from `pnpm smoke:notes` against `claude-sonnet-5` and `claude-opus-5` on
 * 2026-09-14 and 2026-09-16, at `DEFAULT_EFFORT`, over the 14 chunk summaries a 90-minute lecture
 * produces at the current `CHUNK_MAX_CHARS` (`notes/chunking.ts`):
 *
 *   model             synthesise at 'medium'      against MAX_GENERATION_MS of 35,000 ms
 *   claude-sonnet-5   38.3s (12 summaries), 40.8s and 42.8s (14)      over budget every run
 *   claude-opus-5     46.9s (12), 48.6s (14)                          over budget every run
 *
 * Over budget means the SDK aborts the call at `MAX_GENERATION_MS`, the job machine classifies the
 * abort as retryable, and all three attempts fail identically — so **every lecture-length
 * recording failed at its final step**, after paying for all of its chunk summaries.
 *
 * Three things are already known not to fix it, which is why this dial is the one that moved:
 *
 *   - `MAX_GENERATION_MS` cannot be raised. It is the last term of the Vercel Hobby 60s chain
 *     written out on `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`; past the ceiling the platform
 *     kills the function mid-step and strands the job in `running` for five minutes.
 *   - `CHUNK_MAX_CHARS` cannot reach it, and moves it the wrong way. This call reads chunk
 *     *summaries*, so a smaller chunk means more summaries to fold: 38.3s at 6,000 chars/12
 *     summaries became 42.8s at 5,000/14. It is over budget at every size tried.
 *   - Latency here is output-bound — every call measured on both models came in near 100 output
 *     tokens per second — and effort is what governs how much the model writes before it answers.
 *     That is the mechanism that makes this lever the one with any leverage.
 *
 * The other two calls stayed at `DEFAULT_EFFORT` because they do not need help: at
 * `CHUNK_MAX_CHARS = 5,000`, `summariseChunk` measured 10.8s worst (69% headroom) and `singlePass`
 * 26.2s worst (25%). Lowering those would spend note quality to buy headroom already in hand.
 *
 * **And here is what `low` actually bought, which is the part not to skim.** Re-measured on
 * 2026-09-16 on the same fixture, same 14 summaries, with only this constant changed:
 *
 *   model             'medium'          'low'     change    headroom at 'low'
 *   claude-sonnet-5   42.8s             39.2s     −8%       −12%   still over budget
 *   claude-opus-5     48.6s             42.8s     −12%      −22%   still over budget
 *
 * It helped, it did not fix it, and the small size of the improvement is itself the finding: at
 * `medium` this call reported 0 thinking tokens on sonnet and 58 on opus, so there was never much
 * thinking here to take away. What synthesis spends its time on is *writing the note* — a summary,
 * key points, an outline, definitions and exam questions, all mandatory under the schema — and
 * that floor is set by `noteSchemaFor` in `notes/prompts.ts`, not by the effort dial.
 *
 * So this constant stays at `low` because it is strictly better and costs nothing measurable in
 * quality (the notes were read, not just timed; see the report), and the remaining gap is left
 * open and honest rather than chased. The levers that have not been tried are a shorter note
 * schema, a hierarchical synthesis that folds summaries in batches so no single call sees all 14,
 * and a platform with a function ceiling larger than Vercel Hobby's 60s — which is what the
 * `REQUEST_TIMEOUT_MS` chain has always said the real answer is. **Until one of those lands,
 * every lecture-length recording still fails at its final step.**
 *
 * Re-measure with `pnpm smoke:notes` if the model, the chunk size or the note schema changes; all
 * three move this number. The full history is in
 * `.superpowers/sdd/2026-09-12-notes-pipeline/retune-report.md` and
 * `.superpowers/sdd/2026-09-12-notes-pipeline/synthesis-effort-report.md`.
 */
export const SYNTHESIS_EFFORT_MEASURED_OVER_BUDGET: GenerationEffort = 'low'

/**
 * The effort each call runs at, in one table so no provider can answer the question differently.
 *
 * A single per-provider constant is what this replaced, and it could not express the finding
 * above: the three calls have genuinely different latency profiles against one shared budget, so
 * the level has to belong to the call. Both providers read this same table, which is what stops
 * "what synthesis runs at" from being a thing that is true on Anthropic and false on OpenAI.
 */
export const EFFORT_BY_CALL: Record<GenerationCall, GenerationEffort> = {
  summariseChunk: DEFAULT_EFFORT,
  synthesise: SYNTHESIS_EFFORT_MEASURED_OVER_BUDGET,
  singlePass: DEFAULT_EFFORT,
}
