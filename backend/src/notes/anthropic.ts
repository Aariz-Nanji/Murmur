import Anthropic from '@anthropic-ai/sdk'
import type {
  MessageCreateParamsNonStreaming,
} from '@anthropic-ai/sdk/resources/beta/messages/messages'
import {
  SYSTEM_PROMPT, noteSchemaFor, chunkSummarySchema,
  buildChunkPrompt, buildSynthesisPrompt, buildSinglePassPrompt,
  type NoteCaptureType, type NoteSubject,
} from '@/notes/prompts'
import { validateNoteSections, validateChunkSummary } from '@/notes/validate'
import {
  GenerationError, MAX_GENERATION_MS, EFFORT_BY_PROFILE,
  type GeneratedNote, type NoteGenerator, type GenerationEffort,
  type GenerationProfile, type GenerationCall,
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

/**
 * There is no `PREMIUM_MODEL` here any more, and there was one — `claude-opus-5`, exported for
 * `notes/factory.ts` to use as the default for `MURMUR_NOTES_MODEL_PREMIUM`.
 *
 * It moved to `notes/openai.ts` on 2026-09-16 along with the default itself (`gpt-6-astra`). Two
 * things follow, and only one of them is about Anthropic. The premium path did not stop being
 * available on this provider: pointing `MURMUR_NOTES_MODEL_PREMIUM` at any `claude-` model routes
 * here, on the premium path, with nothing else to change. What it stopped being is *this file's*
 * fact — a constant naming "what regeneration runs on" that lives in one of the two providers is
 * a claim the other provider cannot see, and it was wrong the moment the answer was a model this
 * file does not serve.
 *
 * `DEFAULT_MODEL` above is a different kind of constant and stays: it answers "which Claude model
 * does a `claude-` job with no more specific pin get", which is a question only this file can
 * answer.
 */

/**
 * Effort is no longer a constant of this file.
 *
 * It used to be one — a single `EFFORT = 'medium'` applied to all three calls, with an OpenAI
 * counterpart that had to be kept in step by hand. Measurement killed that: under the Hobby
 * chain's 35s budget `synthesise` was over it at `medium` on both models while the other two
 * calls were comfortably inside, so the level had to belong to the call rather than to the
 * provider. The 300s ceiling has since put all three back at `DEFAULT_EFFORT`, but the shape
 * stays: a per-provider constant could not express a per-call finding, and the next such finding
 * would have to invent it again. The table has since gained a second dimension — the *path*, so a
 * user's regeneration can be worth a different level from the automatic pass — which a
 * per-provider constant could not have expressed either. It lives on the seam, in
 * `EFFORT_BY_PROFILE` (`notes/generator.ts`), which is also where the measurements are recorded.
 * This file's job is only to spell it the way this API spells it: `output_config.effort`.
 */

/**
 * Generous on purpose. On these models `max_tokens` caps thinking *and* the reply together, so
 * a budget sized to the JSON alone truncates the answer mid-object and wastes the whole call.
 *
 * Exported because that second sentence makes it a timing constant as well as a token one, though
 * not in the direction this comment used to claim. At the slowest rate ever measured here (85
 * tokens/second) a call that actually emitted 32,000 tokens would run 386,471ms, which is past
 * every limit on this platform — so `MAX_GENERATION_MS.premium` is **not** sized from this cap and
 * cannot be. See the chain on `REQUEST_TIMEOUT_MS` below for what it is sized from, and for why
 * halving this constant to close the gap was rejected. `tests/jobRoutes.test.ts` reads it to assert
 * two things: that the two providers' caps still agree, and that the gap between the premium budget
 * and this cap's cost is still a gap — lower this far enough and that test says so, deliberately.
 */
export const MAX_TOKENS = 32_000

/**
 * How long one model call may take before the SDK gives up — **one answer per path**, which is
 * why this is a record and not a number.
 *
 * The SDK's own default is ten minutes, which is wrong here in every direction it can be wrong.
 * Neither value below is chosen for what a model needs on its own; each is the last term of a
 * chain that starts at the function ceiling, and the chain is what makes it safe.
 *
 * **The ceiling.** Subtraction, and shared by both paths — the platform does not care which one a
 * job is on:
 *
 *   300_000  Vercel Pro's hard kill for a function invocation (`maxDuration = 300`). It was
 *            60_000 on Hobby until 2026-09-16; every number below moved with it.
 *    -5_000  cold start: module init and pool construction, before the handler's clock starts
 *    -5_000  margin: flushing the response, platform overhead, clock skew, a GC pause
 *  =290_000  DRAIN_BUDGET_MS — the wall clock a request may spend, measured from the top of the
 *            handler. Everything the handler itself does — the auth query, a sync's transaction
 *            — comes out of this rather than out of the reserve above, because each caller
 *            subtracts its own elapsed time from the budget it passes       (notes/job.ts)
 *
 * **Where the chain stops subtracting, and why.** Under Hobby it did not stop: `MAX_STEP_MS` was
 * `DRAIN_BUDGET_MS − 10_000` and `MAX_GENERATION_MS` was that minus the step's database round
 * trips, because at 50,000ms of budget one step was all that could ever fit and "what is left
 * over" and "what a step needs" were the same question. At 290,000ms they are not, and carrying
 * the subtraction forward would be wrong twice over — quietly, in both cases:
 *
 *   - **`MAX_STEP_MS` is the drain's granularity, not its slack.** `drainNoteJobs` starts a step
 *     only while that path's reserve still fits before its deadline, so a step reserve of 280,000
 *     would fit exactly one step per invocation: Hobby's throughput out of five times Hobby's
 *     ceiling, with the drain loop and its `maxSteps` reduced to decoration. The leftover ceiling
 *     is worth far more as *steps per invocation* than as slack inside one step.
 *   - **A step must stay well inside `claimNextJob`'s stranded window** (`STRANDED_AFTER_MS`,
 *     300_000), or a worker that is merely slow is declared dead and its row reclaimed while it
 *     is still working. At 280,000 the margin would be twenty seconds. On Hobby this constraint
 *     was never close to binding and the comment here said so; at a 300s ceiling it binds *before*
 *     the ceiling does, which is the single most surprising consequence of the plan change.
 *
 * **Why there are two budgets.** Both bullets above price a step in *throughput*: a longer reserve
 * means fewer steps per invocation and a smaller margin against the stranded window. That trade is
 * worth taking on the automatic pass, which runs on every recording forever, and it is the wrong
 * trade on the premium pass, which runs when one person has looked at one set of notes and asked
 * for better. A single number cannot express that, and holding both paths to the automatic one's
 * answer is what broke on 2026-09-17: a live regenerate pinned to `gpt-5.5-pro` came back
 * `ERROR: Request timed out.  attempts=1  job=running` — this very constant firing, because that
 * model needs longer than 90,000ms on a full chunk. **90,000 was never a platform limit.** It was a
 * measurement of a different model on a different path, and the premium path had inherited it.
 *
 * **The `automatic` branch is sized from the measurement upward**, unchanged since 2026-09-16, and
 * the ceiling's leftover is spent on steps per invocation instead:
 *
 *    56_900  the slowest single model call this pipeline has ever recorded — `singlePass` on a
 *            14,895-character chunk, `claude-sonnet-5`, effort `high`, `pnpm smoke:notes`
 *            2026-09-14 (`in=6602 out=5492`). The slowest at a production effort was 55.6s.
 *     ×1.55  the widest spread measured on *identical* input: 36.0s, 37.4s, 46.8s and 55.6s over
 *            four calls, same fixture, same day, same model, same effort. Corroborated by
 *            `claude-opus-5` `singlePass` drifting 28.8s → 33.8s on the same input two days apart
 *            (2026-09-14, 2026-09-16). Provider latency is not stable, so the margin is sized on
 *            the spread rather than on the median.
 *   =88_195  → 90_000  MAX_GENERATION_MS.automatic                         (notes/generator.ts)
 *    +5_000  STEP_DB_OVERHEAD_MS: the round trips a step makes around its model call
 *   =95_000  MAX_STEP_MS.automatic — the worst case for one whole step     (notes/job.ts)
 *
 * **The `premium` branch cannot be sized that way, and is not sized from a measurement at all.**
 * There is no measurement to start from: nobody has ever timed `gpt-5.5-pro`, and `pnpm
 * smoke:notes` costs the owner real money per run — see `PREMIUM_MODEL` in `notes/openai.ts`,
 * where a warning to measure this model before trusting its clock has stood unactioned since
 * 2026-09-16. Guessing a latency for an unmeasured model is what produced the outage. So this
 * branch is *chosen* rather than derived: take the largest wait the rest of the chain will fund,
 * and then justify it downward against every emission on record.
 *
 * **Where the number comes from — subtraction, from the tightest of the three limits:**
 *
 *   300_000  STRANDED_AFTER_MS — `claimNextJob`'s window                          (notes/job.ts)
 *   -95_000  MAX_STEP_MS.automatic — the margin a healthy-but-merely-slow worker needs before its
 *            row may be reclaimed; the stranded-margin bullet below is why it is one whole
 *            automatic step and not some smaller allowance
 *  =205_000  the largest MAX_STEP_MS any path may have
 *    -5_000  STEP_DB_OVERHEAD_MS, the round trips a step makes around its model call
 *  =200_000  MAX_GENERATION_MS.premium                                     (notes/generator.ts)
 *
 * The other two limits bind later and so do not set this number: `DRAIN_BUDGET_MS` (290_000) less
 * the 10_000 floor of caller room less the same 5_000 of overhead would allow 275_000, and
 * `maxDuration` allows more still. **`STRANDED_AFTER_MS` is the binding constraint**, this entry
 * sits exactly on it, and raising it therefore means raising that window — or shrinking the
 * automatic budget — first. Neither is free; see the stranded-margin bullet.
 *
 * **What 200,000ms covers.** Take off the 10_000 for connection setup, prompt prefill and time to
 * first token (the largest overhead the record shows is ~2.5s — opus's small probe, 14.7s for
 * 1,047 tokens of which 12.2s is emission — so ten seconds is four times the worst seen), and
 * divide the remaining 190s by 85 tokens/second, the slowest emission rate on record, rounded down
 * from `claude-opus-5` writing 1,646 output tokens in 19.2s (85.7 t/s; `summariseChunk` on a full
 * chunk, `pnpm smoke:notes` 2026-09-16). Every other observation is faster: `gpt-5.6-luna` 115 and
 * 121 t/s (2026-09-16), the same model at `max` effort 87 t/s (8,225 tokens in 94.6s),
 * `claude-sonnet-5` 97 t/s (5,492 in 56.9s, 2026-09-14). That these cluster at all — latency here
 * is output-bound at roughly 100 t/s, across three models and two providers — is the oldest
 * finding in this file, and it is what makes the division legal. The result:
 *
 *   ~16,150  output tokens, at the worst rate anyone has ever seen here
 *     8,225  the largest emission ever recorded on this pipeline (`gpt-5.6-luna` `singlePass` at
 *            effort `max`, 2026-09-16 — a level this pipeline does not ship)        → 1.96× cover
 *     5,492  the largest recorded below `max` (`claude-sonnet-5` `singlePass` at effort `high`,
 *            2026-09-14)                                                            → 2.94× cover
 *
 * In wall clock the same margin reads 2.1× the slowest call on record (94.6s, that `max` run) and
 * 3.5× the slowest below `max` (56.9s, that `high` run), where the 90,000ms that failed on
 * 2026-09-17 was 1.58× the latter. **None of these were measured on the model this path runs on**,
 * which is exactly why the budget is chosen rather than derived: they bound what this pipeline has
 * been seen to need, not what `gpt-5.5-pro` needs.
 *
 * **What it does not cover, and what no value here could.** A call that emitted the full token cap
 * — 32_000, `MAX_TOKENS` below and `MAX_OUTPUT_TOKENS` in `notes/openai.ts`, which on both
 * providers counts reasoning as well as the JSON — would need 32_000 ÷ 85 × 1_000 + 10_000 =
 * **386,471ms**. That is unfundable on this platform at any value of this constant: past the
 * 205_000 of step the stranded window admits, past the 275_000 `DRAIN_BUDGET_MS` admits, past the
 * 300_000 the platform kills at. **This chain used to claim the opposite** — that the premium
 * budget was sized so no call the pipeline could structurally make would exceed it — on a first
 * term written as `16_000`, which was never what `MAX_TOKENS` said. The claim was wrong by 2×, and
 * it is retired rather than repaired, because no number here can make it true.
 *
 * Cutting `MAX_TOKENS` to 16,000 so that the claim *became* true was considered and rejected. The
 * cap is generous on purpose (see it below): it covers reasoning, so halving it trades a rare
 * timeout — which this SDK converts into a clean retryable `GenerationError` and the job machine
 * retries — for mid-object JSON truncation on the most reasoning-heavy path in the pipeline. That
 * is a worse failure and a harder one to diagnose. The gap between the 200,000 funded and the
 * 386,471 a maximal call would want is therefore deliberate, and `tests/jobRoutes.test.ts` asserts
 * that it is *still a gap*, so the day someone raises the platform ceiling or lowers the token cap
 * they are told the gap exists rather than left to rediscover it.
 *
 * **No ×1.55 spread term here, deliberately.** The automatic branch starts from one measured
 * latency and has to cover the variance around it. This one starts from a platform limit and is
 * checked against the slowest rate ever observed rather than a median, so the spread is already
 * inside the rate floor. What none of this bounds is the provider queueing a request before it
 * begins work, or a socket that stalls; neither of those is "the model is slow", and both are for
 * `MAX_ATTEMPTS` and the job machine's backoff to absorb.
 *
 * The consequence worth stating plainly, and stating honestly: **a premium call timing out here is
 * now unlikely rather than impossible.** 200,000ms is twice the slowest call ever recorded and
 * three and a half times the slowest recorded below `max` effort, but an unmeasured model on a
 * maximal chunk could still exceed it, and if it does the SDK gives up cleanly and the job retries.
 * That is the designed failure, not a hole in the chain.
 *
 * **What the numbers then have to satisfy, and do:**
 *
 *                                                  automatic   premium
 *     MAX_GENERATION_MS                               90_000   200_000
 *     MAX_STEP_MS                                     95_000   205_000
 *     DRAIN_BUDGET_MS − MAX_STEP_MS                  195_000    85_000   floor 10_000
 *     ⌊DRAIN_BUDGET_MS / MAX_STEP_MS⌋                      3         1   steps per invocation
 *     STRANDED_AFTER_MS − MAX_STEP_MS                205_000    95_000   floor 95_000
 *     5_000 + DRAIN_BUDGET_MS = 295_000                                  end to end, either path
 *
 *   - **Caller room.** The gap to `DRAIN_BUDGET_MS` is how long a caller may spend before the
 *     drain can no longer fit a step of that kind. The floor is 10_000 — exactly what it was on
 *     Hobby, which a 90-minute lecture's sync transaction against a cold pool could genuinely eat.
 *     85_000 is not marginal, and it is the *premium* figure; a sync's own budget is still the
 *     195_000 an automatic step leaves, because its eager drain can always fall back to claiming
 *     an automatic job when only that still fits.
 *   - **Steps per invocation.** One is the floor rather than a regression: it is what the premium
 *     reserve *guarantees*, and a drain that has finished a premium step at its measured cost
 *     (19.2s–42.9s on opus) can start another for as long as 205_000 still fits. The automatic
 *     path keeps its three, which is the entire purchase of the Pro plan and must not be spent on
 *     a path that runs once per tap.
 *   - **The stranded margin, and what caps the premium budget.** A healthy worker leaves its row
 *     untouched for at most one step, so `STRANDED_AFTER_MS` must exceed `MAX_STEP_MS` by enough
 *     that a worker which is merely slow is not declared dead and its row handed to a second
 *     worker generating the same note. The floor is one whole *automatic* step — the largest
 *     uninterrupted stretch the common path can put between two touches of a row, and so a
 *     generous allowance for a worker that is paused, throttled or clock-skewed. That makes
 *     300_000 − 95_000 = **205_000 the largest `MAX_STEP_MS` any path may have**, i.e. 200_000 of
 *     generation — which is where the premium entry comes from and why it is not rounded up any
 *     further. There is no headroom above it: the premium budget is *at* this cap, not merely
 *     under it. A premium budget that wanted more would have to raise `STRANDED_AFTER_MS` first,
 *     and that number has its own constraint — it is what bounds how long a genuinely dead
 *     worker's row stays unclaimable — or shrink `MAX_GENERATION_MS.automatic`, which is sized
 *     from a measurement and cannot be shrunk by wanting to.
 *   - **End to end.** Nothing is counted twice: the 5_000 reserve covers only what happens outside
 *     the handler's own clock.
 *
 * **What two budgets cost the drain, and how it is paid.** `drainNoteJobs` must reserve time for a
 * step *before* it claims one, and which reserve applies depends on the job's profile, which it
 * learns only *from* the claim. Reserving the larger number for every job would drag the automatic
 * path to one step per invocation and undo the Pro retune; reserving the smaller would start
 * premium steps there is no room to finish, which is the stranding this whole chain exists to
 * prevent. So the claim itself carries the reservation: `claimNextJob` takes the set of profiles
 * the caller can still afford and will not so much as look at a row outside it. See the loop in
 * `notes/job.ts`.
 *
 * The drain reserves a step *before* starting it, so a step that runs its full length still lands
 * inside the budget instead of being killed halfway through and leaving the job stranded in
 * `running` for five minutes — the exact outcome these numbers exist to prevent.
 *
 * ---
 *
 * **The history, because a future reader will otherwise re-derive the wrong lesson.**
 *
 * `pnpm smoke:notes` on 2026-09-14 timed this model at `DEFAULT_EFFORT` on a chunk packed to
 * `CHUNK_MAX_CHARS = 15,000` (14,895 characters in practice): 36.0s, 37.4s, 46.8s and 55.6s. All
 * four were over the Hobby chain's 35,000ms, so `CHUNK_MAX_CHARS` was cut to 5,000 and the
 * synthesis call's effort dropped to `low`. **Both of those were treatments for a 35s budget that
 * no longer exists**, and both have been undone: the chunk is back at 15,000 (36–38% headroom
 * under 90,000ms) and every call is back at `DEFAULT_EFFORT`. The measurements that forced them
 * are still true; only the budget they were measured against changed.
 *
 * Two findings from that era outlive the retune and must not be re-learned the expensive way:
 *
 *   - **Latency is output-bound.** Every call measured on 2026-09-14 and 2026-09-16 came in near
 *     100 output tokens per second, on both models. Input matters only because it drives output.
 *   - **Shrinking the chunk makes `synthesise` slower, not faster.** That call folds chunk
 *     *summaries*, so fewer characters per chunk means more summaries: 38.3s at 6,000 chars/12
 *     summaries, 42.8s at 5,000/14. Anyone reaching for `CHUNK_MAX_CHARS` to fix a synthesis
 *     timeout is turning the knob the wrong way. Going back *up* to 15,000 cuts a 90-minute
 *     lecture to 5 chunks and so gives `synthesise` five summaries instead of fourteen.
 *
 * And the rule that produced this whole thread of work, now stated precisely enough to survive a
 * second budget: **a larger value here never buys time on its own.** It only moves the SDK's
 * deadline, and a deadline past what the chain above allows means the platform's kill or
 * `claimNextJob`'s reclaim lands mid-call instead of the timeout firing — a job stranded in
 * `running` for five minutes instead of a clean retry.
 *
 * The rule used to read "this number may only rise when the ceiling above it does", and on
 * 2026-09-17 the premium entry rose while the ceiling stood still, so that wording is retired
 * rather than quietly broken. What was actually true is the version above: an entry may rise up to
 * whatever the relationships still admit — here 205_000 of step, set by `STRANDED_AFTER_MS` and
 * not by `maxDuration` — and no further. Raising the ceiling is what moves *that* limit. Every
 * relationship in this comment is asserted in `tests/jobRoutes.test.ts`, per path, so an entry
 * raised past what the chain allows fails there and names which link it broke.
 *
 * Re-measure with `pnpm smoke:notes` whenever a model, the chunk size, an effort level or the
 * note schema changes. Reports in `.superpowers/sdd/2026-09-12-notes-pipeline/`:
 * `retune-report.md`, `synthesis-effort-report.md`, `pro-retune-report.md`,
 * `premium-budget-report.md`.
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
  /** See the twin field on `OpenAINoteGenerator`; the reasoning is identical and not repeated. */
  readonly profile: GenerationProfile
  private readonly client: MessageCreator

  constructor(
    options: {
      client?: MessageCreator; model?: string; profile?: GenerationProfile
    } = {},
  ) {
    this.model = options.model ?? DEFAULT_MODEL
    this.profile = options.profile ?? 'automatic'
    this.client = options.client ?? (new Anthropic({
      // Indexed by the path, not fixed per provider. A premium regeneration is allowed to take
      // longer than an automatic pass — that asymmetry is the whole point of the record — and
      // this is the one line on this provider where the budget becomes an actual deadline. It
      // has to be read *after* `this.profile` is assigned, which is why it is not a field
      // initialiser.
      timeout: REQUEST_TIMEOUT_MS[this.profile],
      maxRetries: MAX_RETRIES,
    }) as unknown as MessageCreator)
  }

  /**
   * The level this generator's path runs one call at.
   *
   * A lookup rather than a stored value, because it is two facts — the path and the call — and
   * only one of them is a property of this object. `GenerationCall` keeps the argument honest: it
   * is derived from `NoteGenerator`'s own methods, so a name that is not a call this seam makes
   * does not compile, and a fourth method makes the table incomplete before it makes this wrong.
   */
  private effortFor(call: GenerationCall): GenerationEffort {
    return EFFORT_BY_PROFILE[this.profile][call]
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
      buildChunkPrompt(chunk, vocabulary), chunkSummarySchema(),
      this.effortFor('summariseChunk'),
    )
    const validated = validateChunkSummary(value)
    if (!validated.ok) throw new GenerationError(validated.error, true)
    return validated.value
  }

  async synthesise(
    type: NoteCaptureType, summaries: ChunkSummary[], vocabulary: string[],
    subject: NoteSubject | null = null,
  ): Promise<GeneratedNote> {
    return this.notes(
      type, buildSynthesisPrompt(type, summaries, vocabulary, subject),
      this.effortFor('synthesise'), subject,
    )
  }

  async singlePass(
    type: NoteCaptureType, chunk: Chunk, vocabulary: string[],
    subject: NoteSubject | null = null,
  ): Promise<GeneratedNote> {
    return this.notes(
      type, buildSinglePassPrompt(type, chunk, vocabulary, subject),
      this.effortFor('singlePass'), subject,
    )
  }

  /**
   * `effort` is passed down rather than looked up here, because `notes` serves two different
   * calls — `synthesise` and `singlePass` — which no longer run at the same level.
   */
  private async notes(
    type: NoteCaptureType, prompt: string, effort: GenerationEffort,
    // Passed alongside the prompt rather than re-derived, so the schema the model must match and
    // the prose explaining that schema can never describe two different shapes.
    subject: NoteSubject | null,
  ): Promise<GeneratedNote> {
    const { value, model } = await this.ask(prompt, noteSchemaFor(type, subject), effort)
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
