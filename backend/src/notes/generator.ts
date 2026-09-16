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
 * being made, on which path* — see `EFFORT_BY_PROFILE` — and both of those are defined here rather
 * than in a provider. Both providers expose the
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
 * Derived so that `EFFORT_BY_PROFILE` cannot fall behind the seam: adding a fourth method to
 * `NoteGenerator` makes every path's record below incomplete and fails the type check, which is
 * the moment to decide what effort the new call runs at *on each path* — rather than silently
 * inheriting someone else's.
 */
export type GenerationCall = {
  [K in keyof NoteGenerator]-?: NoteGenerator[K] extends (...args: never[]) => unknown ? K : never
}[keyof NoteGenerator]

/**
 * Which of the pipeline's paths a job is on.
 *
 * A *path* is a reason for generating, not a model and not a provider: `automatic` is the pass
 * every recording gets without anyone asking, `premium` is the one a person asks for by tapping
 * regenerate. The two differ in what they are worth spending, which is why the distinction has to
 * exist somewhere above both providers.
 *
 * It is deliberately not derived from the model name. "Which model" and "how hard to think" are
 * two questions the domain answers separately — `MURMUR_NOTES_MODEL_PREMIUM` can legitimately be
 * set to the *same* model as `MURMUR_NOTES_MODEL` (a second opinion from the same model at higher
 * effort is a coherent product decision), and the automatic pass can legitimately be pointed at
 * what is today the premium model. Either of those collapses a name-based derivation, silently,
 * in the direction that bills more than was asked for. A path is therefore stated by the caller
 * that starts the job and carried on the job row next to the pinned model — see
 * `note_jobs.profile` in `db/schema.ts`, which takes its members from the tuple below so the
 * column and this type cannot drift apart.
 *
 * A list rather than a bare union type because `pgEnum` needs the values at runtime.
 */
export const GENERATION_PROFILES = ['automatic', 'premium'] as const

export type GenerationProfile = typeof GENERATION_PROFILES[number]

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
 * There is no `PREMIUM_EFFORT`, and the premium path was very nearly given one.
 *
 * The intent was `max` — the most thinking either provider sells — on the argument that a path
 * which runs only after a person has looked at a set of notes and rejected them is the one call
 * worth spending on, and is rare by construction (one tap, against one pass per recording
 * forever). The argument is still good. The measurement is what stopped it, and the constant is
 * not kept at `'medium'` under a name that says `max`, for the same reason
 * `SYNTHESIS_EFFORT_MEASURED_OVER_BUDGET` was deleted rather than demoted: a name that describes a
 * decision nobody took is worse than no name.
 *
 * What `pnpm smoke:notes` found on 2026-09-16, `gpt-5.6-luna`, 14,895-character chunk, against
 * `MAX_GENERATION_MS` of 90,000ms and the 25% floor (`MIN_HEADROOM`, `scripts/smoke-notes.ts`):
 *
 *   call            at 'medium'          at 'max'
 *   summariseChunk  5.4s  (94%)          20.1s (78%)          the only premium call `max` cleared
 *   synthesise      18.4s (80%)          not measured         connection dropped mid-call
 *   singlePass      22.4s (75%)          94.6s (−5%)          **over the budget outright**
 *
 * `singlePass` is the one that decides it: 94.6s against a 90,000ms ceiling is not a headroom
 * problem, it is a timeout. `in=4,002 out=8,225` of which **5,131 were reasoning tokens** — the
 * note itself is only ~3,100 of that, and the note's size is set by `noteSchemaFor`, not by this
 * dial. And it is not an edge case: `singlePass` is the call a recording of about twenty minutes
 * takes, because that is one chunk at `CHUNK_MAX_CHARS`.
 *
 * Two things make that measurement strong enough to decide the question on one model:
 *
 *   - **`gpt-5.6-luna` is a lower bound.** It is the model OpenAI names for cost-sensitive,
 *     high-volume work. A frontier model at the same effort emits at least as much reasoning and
 *     is not faster per token, so a level that blows the budget here blows it on anything the
 *     premium path would plausibly be pointed at. Note the asymmetry, which is the whole reason
 *     one model was enough: this argument rejects a level, and it cannot accept one.
 *   - **The premium model could not be measured at all.** `gpt-6-astra` answers
 *     `404 That model does not exist` on the development key — see `PREMIUM_MODEL` in
 *     `notes/openai.ts`. So there was no way to get a number on the model this path will actually
 *     run, and a second run would not have produced one.
 *
 * Corroborating but not load-bearing: three of run 2's `max` calls died with `Connection error`
 * after 122.7s, 61.1s and mid-`synthesise`, while none of its `medium` calls did. One run cannot
 * separate that from a bad network minute, and it is recorded rather than relied on.
 *
 * **What `xhigh` would need to be worth a run.** At the 87 tokens/second this call measured,
 * clearing the 25% floor means finishing in 67.5s, i.e. ~5,870 output tokens. Take off the
 * ~3,100-token note the schema mandates and `xhigh` gets a reasoning budget of **~2,770 tokens —
 * a 46% cut from `max`'s 5,131**. Merely getting under 90,000ms with no headroom to spare would
 * take only an 8% cut, so there is a wide band in which `xhigh` fits the budget and still fails to
 * ship. Do not spend a run on it until the premium model is reachable: by the asymmetry above, a
 * pass on a substitute model would not authorise shipping it, so such a run could only ever return
 * "no". Measure `xhigh` on the configured premium model, or not at all.
 *
 * Under no circumstances raise `MAX_GENERATION_MS` to make a level fit. See the chain on
 * `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`; past the platform ceiling the function is killed
 * mid-step and the job strands in `running` for five minutes, which is the failure the whole chain
 * exists to prevent. Full write-up:
 * `.superpowers/sdd/2026-09-12-notes-pipeline/premium-effort-report.md`.
 */

/**
 * The effort each call runs at on each path, in one table so no provider can answer the question
 * differently.
 *
 * Two dimensions, and both are load-bearing:
 *
 *   - **By call**, because the three calls have genuinely different latency profiles against one
 *     shared budget. A single per-provider constant is what this replaced, and it could not
 *     express that.
 *   - **By path**, because the same call is worth different amounts of thinking depending on why
 *     it is being made. The automatic pass runs on every recording forever; the premium pass runs
 *     when a person has already rejected the automatic one.
 *
 * Both providers read this same table, which is what stops "what synthesis runs at" from being a
 * thing that is true on Anthropic and false on OpenAI. A path is a `GenerationProfile`, carried on
 * the job row rather than inferred from the model name — see that type for why.
 *
 * The `Record<GenerationProfile, Record<GenerationCall, …>>` shape is the forcing function, now in
 * both directions: a fourth method on `NoteGenerator` leaves *every* path's row incomplete and
 * fails the type check until someone decides what it runs at on each, and a third path fails it
 * until someone decides all three of its calls. Neither can silently inherit the other's answer.
 *
 * **All three `automatic` entries are at `DEFAULT_EFFORT`, and the table is not therefore
 * pointless.** It was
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
 * **The `premium` row is currently identical to the `automatic` one, and that is a measurement
 * rather than an oversight.** It was built to hold `max`; `max` was measured over
 * `MAX_GENERATION_MS` on `singlePass` and could not be measured at all on `synthesise`. The
 * numbers, the reasoning and what `xhigh` would have to cost are written out above, where
 * `PREMIUM_EFFORT` would have been. Until the premium model is reachable and something above
 * `medium` has been measured on it, this row says what is true: the premium path differs from the
 * automatic one by its model, and not yet by its thinking.
 *
 * Do not "simplify" the second dimension away on the strength of the two rows being equal today.
 * It is what lets a path be measured and changed on its own, it forces a new path to decide all
 * three of its calls, and the row above it — three identical entries that once were not — is the
 * standing demonstration that a uniform table is not a pointless one.
 *
 * Re-measure with `pnpm smoke:notes` if a model, the chunk size, the ceiling or the note schema
 * changes; all four move these numbers, on both rows. History in
 * `.superpowers/sdd/2026-09-12-notes-pipeline/`: `retune-report.md`,
 * `synthesis-effort-report.md`, `pro-retune-report.md`, `premium-effort-report.md`.
 */
export const EFFORT_BY_PROFILE:
Record<GenerationProfile, Record<GenerationCall, GenerationEffort>> = {
  automatic: {
    summariseChunk: DEFAULT_EFFORT,
    synthesise: DEFAULT_EFFORT,
    singlePass: DEFAULT_EFFORT,
  },
  premium: {
    summariseChunk: DEFAULT_EFFORT,
    synthesise: DEFAULT_EFFORT,
    singlePass: DEFAULT_EFFORT,
  },
}
