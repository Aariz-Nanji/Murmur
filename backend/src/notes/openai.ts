import OpenAI from 'openai'
import type { ResponseCreateParamsNonStreaming } from 'openai/resources/responses/responses'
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
 * The everyday model, and the one the automatic pass runs on for every recording.
 *
 * Chosen from `ChatModel` in `node_modules/openai/resources/shared.d.ts` — the SDK's own union
 * of valid chat model identifiers — rather than from memory. Of the four models the current
 * catalogue lists (`gpt-6-astra`, `gpt-5.6-sol`, `gpt-5.6-terra`, `gpt-5.6-luna`), Luna is the
 * one OpenAI names for "cost-sensitive, high-volume workloads", which is exactly this workload:
 * one or more calls per recording, every recording, forever. Note that the bare alias `gpt-5.6`
 * is *not* in the union — only the three suffixed members are — so the suffix is load-bearing.
 *
 * Whether a given account can call it is a question only that account's key can answer; smoke
 * test before trusting it, and override with `MURMUR_NOTES_MODEL` if not.
 */
export const DEFAULT_MODEL = 'gpt-5.6-luna'

/**
 * What a user-requested regeneration runs on, unless `MURMUR_NOTES_MODEL_PREMIUM` says otherwise.
 *
 * A pro-tier model rather than the frontier one, because the frontier one is not callable here —
 * see below. `DEFAULT_MODEL` stays on Luna because the automatic pass is high-volume and
 * extraction-shaped; this path runs only when a user looks at a set of notes and asks for better.
 *
 * **Entitlement is the constraint, not the SDK's union.** That union says what the API
 * recognises; it says nothing about what a given key may call, and the two differ. This was
 * `gpt-6-astra` until 2026-09-16, when the account's models endpoint returned 125 models running
 * up to `gpt-5.6-luna`/`-sol`/`-terra` and no gpt-6 family at all — so every regenerate would
 * have 404'd. That failure is not graceful: nothing in `missingGeneratorConfig` checks
 * entitlement, so the job enqueues, claims, 404s, and a 404 is a non-retryable `GenerationError`,
 * abandoning the capture on its first attempt. `gpt-5.5-pro` was confirmed present on that same
 * endpoint.
 *
 * **Its latency is still unmeasured, and the prediction on this line came true.** The warning here
 * used to read: `max` effort was already rejected for the premium path because `singlePass` ran
 * 94.6s against a 90s `MAX_GENERATION_MS`, a pro-tier model is unlikely to be quicker, and if this
 * one overruns a regenerate fails cleanly rather than breaking anything. On **2026-09-17** it
 * overran, on a real device: `ERROR: Request timed out.  attempts=1  job=running`. It did fail
 * cleanly, exactly as written — and a clean failure is still a user who tapped "regenerate on a
 * better model" and got nothing.
 *
 * What the fix was *not* is a cheaper model. `MAX_GENERATION_MS` is now one budget per path and the
 * premium one is 200,000ms — the largest wait the rest of the chain will fund, chosen rather than
 * measured; see `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`. That is 2.1× the slowest call ever
 * recorded on this pipeline (94.6s, at `max` effort) and 3.5× the slowest recorded below `max`
 * (56.9s), against a 90,000ms that was 1.58× the latter and failed — but every one of those
 * numbers is a measurement of a *different* model. **It is a wide margin, not a proof.** This
 * model's latency is still
 * unknown, and a budget chosen without it can only be made large, not made sufficient — so the
 * warning on this line has not been discharged, only made much less likely to be collected on.
 * `pnpm smoke:notes` against the deployment's own key remains the only way to know it, for
 * entitlement and for the clock. Check 1 of that script covers entitlement and costs nothing to
 * run; the timed checks cost money, which is why the budget was picked from the platform's limits
 * instead of waiting on them.
 *
 * This constant names the premium *model* and nothing else. What the premium path is worth
 * spending in thinking is the `premium` row of `EFFORT_BY_PROFILE` on the seam, decided
 * separately and from its own measurements.
 */
export const PREMIUM_MODEL = 'gpt-5.5-pro'

/**
 * Reasoning effort is no longer a constant of this file, and used to be one in two files at once.
 *
 * There was an `EFFORT = 'medium'` here and a matching one in `anthropic.ts`, each applying to all
 * three calls, kept in step by a comment asking the reader to keep them in step. Both are gone:
 * the level is a property of the call and of the path, not of the provider, and it lives on the
 * seam in `EFFORT_BY_PROFILE` (`notes/generator.ts`) with the measurements that set it. What stays
 * here is the spelling — this API nests the dial at `reasoning.effort`, and `Shared.ReasoningEffort`
 * (`resources/shared.d.ts`) admits `none | minimal | low | medium | high | xhigh | max`, two more
 * levels than Anthropic offers and therefore two more than `GenerationEffort` will name.
 */

/**
 * Generous on purpose, exactly as on the Anthropic side. `max_output_tokens` is documented as
 * "an upper bound for the number of tokens that can be generated for a response, **including**
 * visible output tokens and reasoning tokens" (`ResponseCreateParamsBase.max_output_tokens`), so
 * a budget sized to the JSON alone gets spent on reasoning and truncates the answer mid-object.
 *
 * Exported for the same reason as its Anthropic twin: the phrase "including reasoning tokens" is
 * what makes this a *timing* constant too. It caps everything a call on this provider can emit, and
 * this cap divided by the slowest emission rate ever measured here (85 t/s) is 376s of emission —
 * more than the whole platform allows for an invocation, which is why `MAX_GENERATION_MS.premium`
 * is **not** derived from it. The chain on `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts` says what
 * it is derived from and why that gap is the accepted trade. `tests/jobRoutes.test.ts` asserts the
 * two providers' caps agree — a pipeline that reasoned about "the largest call it can make" from
 * one provider's cap while the other quietly allowed more would be the same class of mismatch that
 * timed out a regeneration on 2026-09-17 — and asserts that the gap above is still a gap.
 */
export const MAX_OUTPUT_TOKENS = 32_000

/**
 * How long one model call may take before the SDK gives up — one answer per path, indexed below
 * by the generator's own profile.
 *
 * The SDK's own default is ten minutes (`ClientOptions.timeout`, `client.d.ts`), which is wrong
 * here by an order of magnitude. `MAX_GENERATION_MS` is the ceiling and is not a free parameter:
 * each of its entries is the last term of a chain that starts at Vercel Pro's three-hundred-second
 * function kill (sixty on Hobby until 2026-09-16) and is written out in full on
 * `REQUEST_TIMEOUT_MS` in `notes/anthropic.ts`. It is taken here rather than restated, because the
 * two providers must not be able to drift apart on it — the job machine reserves `MAX_STEP_MS` for
 * the job's path before starting a step, whichever provider is about to run, and a provider that
 * enforced a different number would either strand the row or give up early on a call the queue had
 * already made room for.
 *
 * Note that the chain's *measured* term comes from Anthropic runs: this provider had never been
 * timed at full chunk size when the ceiling moved. `pnpm smoke:notes` on 2026-09-16 was its first
 * full-size measurement; see `pro-retune-report.md`. The premium entry is not measured on either
 * provider and is deliberately not derived from a latency at all — it is the largest wait
 * `STRANDED_AFTER_MS` will admit, checked against every emission on record. See the chain.
 *
 * **This is the line that failed on 2026-09-17.** A regenerate pinned to `PREMIUM_MODEL` ran past
 * the single 90,000ms budget both paths then shared and came back `Request timed out.` — this
 * timeout, fired by this SDK, on this provider. It is now 200,000ms on that path.
 */
const REQUEST_TIMEOUT_MS = MAX_GENERATION_MS

/**
 * Retries are the job machine's job, not the SDK's.
 *
 * The SDK defaults to two (`ClientOptions.maxRetries`, `client.d.ts`), which *multiplies* with
 * `MAX_ATTEMPTS = 3` in `job.ts`: nine API calls for what the job machine believes is three
 * attempts, and nine chances to blow through the step budget. The job machine's backoff
 * (30s, 60s, 120s, …) is also what actually lets a rate limit clear, which an immediate SDK
 * retry does not. Zero leaves one call per attempt and one retry policy in the codebase.
 */
const MAX_RETRIES = 0

/** `text.format.name` must match /^[A-Za-z0-9_-]{1,64}$/ (`ResponseFormatTextJSONSchemaConfig`). */
const NOTE_SCHEMA_NAME = 'murmur_note_sections'
const CHUNK_SCHEMA_NAME = 'murmur_chunk_summary'

/**
 * The fields of a response this file reads, typed as loosely as the code treats them.
 *
 * Deliberately not the SDK's `Response`: the real `output` is a union of some thirty item types
 * (`ResponseOutputItem`), of which this code cares about exactly one — `message` — and the real
 * `content` is `Array<ResponseOutputText | ResponseOutputRefusal>`. `ask` filters on `type`
 * rather than indexing, so a shape that admits any item and any part is the honest description
 * of what it actually does with the value.
 */
interface OpenAIResponse {
  /** `ResponseStatus`: completed | failed | in_progress | cancelled | queued | incomplete. */
  status?: string
  /** Populated when `status` is `incomplete`; see `Response.IncompleteDetails`. */
  incomplete_details?: { reason?: string | null } | null
  /** Populated when the model failed to generate a response at all; see `ResponseError`. */
  error?: { code?: string | null; message?: string | null } | null
  output?: { type: string; content?: { type: string; text?: string; refusal?: string }[] }[]
  /** Which model actually produced this response — not necessarily the one requested. */
  model?: string
}

/**
 * The slice of the SDK this class uses. Narrow so a test can stub it in four lines.
 *
 * The return type is deliberately `unknown` rather than `OpenAIResponse`, for the same reason
 * `MessageCreator` in `anthropic.ts` is: a stub only needs to hand back whatever shape a test
 * wants to react to, and typing it as the real response would force every stub to satisfy a
 * shape it has no reason to know about. `ask` below casts once, at the one place that actually
 * reads the fields.
 *
 * The Responses API is used rather than Chat Completions because it is the surface the current
 * models are documented against, and because its `output` is a list of typed items — reasoning
 * items alongside the assistant message — which is the same shape `anthropic.ts` already handles
 * and which `NoteGenerator` therefore already accommodates without widening.
 */
export interface ResponseCreator {
  responses: { create(body: Record<string, unknown>): Promise<unknown> }
}

/**
 * The second of the two places in the codebase that talks to a model provider.
 *
 * Structurally a mirror of `AnthropicNoteGenerator`: same constructor shape, same three methods,
 * same private `ask`, same schemas out of `prompts.ts`. What differs is confined to the body of
 * `ask` — which is the claim `NoteGenerator` was designed to make, now actually tested.
 *
 * There is no equivalent of `anthropic.ts`'s `fallbacks: 'default'`, and its absence is a
 * decision rather than an oversight: that opt-in re-runs a request a safety classifier declined
 * on a different *Anthropic* model inside the same call. OpenAI has no counterpart — a refusal
 * here is final, and is surfaced as a non-retryable `GenerationError` below. The knock-on is
 * that `GeneratedNote.model` will, on this provider, in practice always equal the requested
 * model; it is still read off the response rather than echoed, because "which provider answered"
 * is the question the iOS detail screen's "Generated by X" is really asking, and only the
 * response can answer it.
 */
export class OpenAINoteGenerator implements NoteGenerator {
  readonly model: string
  /**
   * Which path this generator was built for, and so which row of `EFFORT_BY_PROFILE` its calls
   * read. Not part of `NoteGenerator`: nothing above the seam consults it, unlike `model`, which
   * the job machine writes onto the note row as its attribution.
   *
   * Defaulted to `automatic` here rather than required, because this constructor is also the one
   * every test and the smoke script reach for, and the automatic pass is what the pipeline does
   * unless asked otherwise. The production route through `createNoteGenerator` takes no default —
   * see the note there.
   */
  readonly profile: GenerationProfile
  private readonly client: ResponseCreator

  constructor(
    options: {
      client?: ResponseCreator; model?: string; profile?: GenerationProfile
    } = {},
  ) {
    this.model = options.model ?? DEFAULT_MODEL
    this.profile = options.profile ?? 'automatic'
    this.client = options.client ?? (new OpenAI({
      // Indexed by the path, exactly as on the Anthropic side, and read after `this.profile` is
      // assigned. This is the one line on this provider where the budget becomes a deadline, and
      // the one that fired on 2026-09-17 with the automatic path's 90,000ms against a premium
      // model.
      timeout: REQUEST_TIMEOUT_MS[this.profile],
      maxRetries: MAX_RETRIES,
    }) as unknown as ResponseCreator)
  }

  /** See the twin on `AnthropicNoteGenerator`; both read the same table the same way. */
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
      buildChunkPrompt(chunk, vocabulary), CHUNK_SCHEMA_NAME, chunkSummarySchema(),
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
    const { value, model } = await this.ask(
      prompt, NOTE_SCHEMA_NAME, noteSchemaFor(type, subject), effort,
    )
    const validated = validateNoteSections(value)
    if (!validated.ok) throw new GenerationError(validated.error, true)
    return { sections: validated.value, ...(model ? { model } : {}) }
  }

  private async ask(
    prompt: string, schemaName: string, schema: Record<string, unknown>,
    effort: GenerationEffort,
  ): Promise<{ value: unknown; model?: string }> {
    // Annotated with the SDK's own parameter type rather than built inline, which is the point
    // of the exercise: `ResponseCreator.create` takes `Record<string, unknown>` so a stub can be
    // four lines, and that looseness would otherwise let a field name drift out of date with the
    // API and only be found by a live call. Every field below is checked against
    // `ResponseCreateParamsNonStreaming` in `openai/resources/responses/responses.d.ts` at
    // compile time; none of it is from memory, and `pnpm typecheck` is what enforces that.
    const body: ResponseCreateParamsNonStreaming = {
      model: this.model,
      // The system prompt — the injection defence — goes in `instructions`, the Responses API's
      // name for a developer message, not into `input` where it would sit alongside (and be
      // indistinguishable from) the transcript it exists to fence off.
      instructions: SYSTEM_PROMPT,
      input: prompt,
      max_output_tokens: MAX_OUTPUT_TOKENS,
      // The dial, spelled this API's way. The assignment is also the compile-time check that every
      // level `GenerationEffort` admits is one `Shared.ReasoningEffort` accepts.
      reasoning: { effort },
      // Structured output. `strict: true` is what makes the schema binding rather than advisory,
      // and it is exactly the mode `prompts.ts` already builds for: every object carries
      // `additionalProperties: false` and lists every declared property in `required`, which is
      // strict mode's requirement verbatim. The schemas are shared with the Anthropic path
      // unchanged — `noteSchemaFor` and `chunkSummarySchema` are not forked or adapted here.
      text: { format: { type: 'json_schema', name: schemaName, schema, strict: true } },
      // Nothing here needs a server-side copy: every call is single-turn, so there is no
      // conversation to resume, and the input is a transcript of a real person speaking.
      // Defaults to true when omitted.
      store: false,
    }

    let response: OpenAIResponse
    try {
      // Cast twice, here and nowhere else: out of the SDK's param type because the injectable
      // client interface is deliberately looser than it, and into `OpenAIResponse` because
      // `create` returns `unknown` so a stub never has to match the real response shape.
      response = await this.client.responses.create(
        body as unknown as Record<string, unknown>,
      ) as OpenAIResponse
    } catch (error) {
      throw new GenerationError(message(error), isRetryableStatus(error))
    }

    // Check the outcome before touching the text: on a refusal there is no `output_text` part at
    // all — the assistant message carries a `refusal` part in its place — so a code path that
    // went looking for JSON would report "not valid JSON" and, because that is retryable, spend
    // three attempts re-earning the same refusal.
    const refusal = refusalIn(response)
    if (refusal !== null) {
      throw new GenerationError(`declined (${refusal || 'unspecified'})`, false)
    }

    // A safety stop is a refusal by another name, and just as final.
    if (response.incomplete_details?.reason === 'content_filter') {
      throw new GenerationError('declined (content_filter)', false)
    }

    // Truncation. Reported on the response rather than thrown, so it has to be looked for: a
    // reply cut off mid-object is usually unparseable, but not always, and a *complete* JSON
    // document that stopped early is still not a complete answer.
    if (response.incomplete_details?.reason === 'max_output_tokens') {
      throw new GenerationError('reply was cut off before the JSON was complete', true)
    }

    // No Anthropic counterpart: the Responses API can return 200 with `status: 'failed'` and an
    // error object instead of raising, so a failure that would have been an exception on the
    // other provider arrives here as an ordinary value. Untreated it would fall through to the
    // parse and be misreported as malformed JSON.
    if (response.status === 'failed' || response.error) {
      const code = response.error?.code ?? 'unspecified'
      // `invalid_prompt` means the request itself was rejected; resending it cannot help. Every
      // other documented code (`server_error`, `rate_limit_exceeded`, the image ones) is either
      // transient or unreachable from this call site, so the default is another go — the same
      // direction `isRetryableStatus` errs in, for the same reason.
      throw new GenerationError(`response failed (${code})`, code !== 'invalid_prompt')
    }

    // The backstop, and the only rule here that cannot go stale: anything that is not `completed`
    // has not finished, whatever the reason is called. The three branches above name the outcomes
    // worth distinguishing, but `ResponseStatus` also admits `cancelled`, `in_progress` and
    // `queued`, and `IncompleteDetails.reason` also admits `max_messages` and `steered` — none of
    // which is reachable from a single-turn, non-streaming, non-background call today, and all of
    // which would otherwise fall through to the parse. A partial body that happened to be valid
    // JSON would then be stored as a finished note, which is the one failure mode with no
    // symptom: a truncated lecture that looks complete. Enumerating outcomes is how that gets
    // missed the next time the union grows; this does not need updating when it does.
    //
    // Retryable, because every member of both unions that could plausibly arrive here describes
    // an interrupted attempt rather than a rejected request. `cancelled` is the one that is
    // terminal by nature, and it cannot be produced by a call that does not expose a cancel
    // handle — worst case it costs two wasted retries against a job that was going to fail.
    //
    // A missing `status` is tolerated rather than treated as failure: the field is absent only in
    // a hand-built stub, and a response with no status and no parsable text still fails below.
    if (response.status && response.status !== 'completed') {
      const reason = response.incomplete_details?.reason
      throw new GenerationError(
        `response did not complete (${response.status}${reason ? `: ${reason}` : ''})`,
        true,
      )
    }

    // Filter, never index — twice over, because this API nests. `output` is a list of *items*,
    // and on a reasoning model it routinely opens with a `reasoning` item whose `content` parts
    // are `{ type: 'reasoning_text', text }` — carrying a `text` field that is not the answer.
    // Only items of type `message` hold the reply, and only their `output_text` parts hold text;
    // a `refusal` part sits in the same array and carries no `text` at all. This is the same
    // walk the SDK's own `addOutputText` does (`lib/ResponsesParser.js`), reimplemented rather
    // than called because `Response.output_text` is computed client-side by that helper and so
    // is not a field a wire response — or a stub — has any business providing.
    const text = (response.output ?? [])
      .filter((item) => item.type === 'message')
      .flatMap((item) => item.content ?? [])
      .filter((part) => part.type === 'output_text')
      .map((part) => part.text ?? '')
      .join('')

    try {
      // The response's own `model` is the only field that knows which model — and, with two
      // providers in play, which *provider* — actually answered. Anything else the caller could
      // consult names the model that was asked.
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
 * The refusal text if the model declined, or null if it did not.
 *
 * OpenAI reports a refusal structurally rather than with a stop reason: `ResponseOutputMessage.
 * content` is `Array<ResponseOutputText | ResponseOutputRefusal>`, and a refusal is a part of
 * type `refusal` carrying the explanation in a `refusal` field. There is no `stop_reason` to
 * consult, which is the one place the two providers' response shapes genuinely disagree.
 *
 * Returns the string — possibly empty — rather than a boolean, so the caller can put the model's
 * own words in the operator-facing error the way `anthropic.ts` puts `stop_details.category`
 * there. Empty string is still a refusal, which is why the test is `!== null`.
 */
function refusalIn(response: OpenAIResponse): string | null {
  for (const item of response.output ?? []) {
    if (item.type !== 'message') continue
    for (const part of item.content ?? []) {
      if (part.type === 'refusal') return part.refusal ?? ''
    }
  }
  return null
}

/**
 * 429 and 5xx pass; a 4xx means the request itself is wrong and resending will not fix it.
 *
 * Identical to `anthropic.ts`'s rule, deliberately and with no divergence: `APIError.status` is
 * the HTTP status (`core/error.d.ts`), and the SDK's own network failures — `APIConnectionError`
 * and `APIConnectionTimeoutError` — are typed `APIError<undefined, …>`, i.e. they carry no
 * status at all, which is exactly the case the `typeof` guard already treats as worth retrying.
 */
function isRetryableStatus(error: unknown): boolean {
  const status = (error as { status?: number } | null)?.status
  if (typeof status !== 'number') return true   // network failure — worth another go
  return status === 429 || status >= 500
}

function message(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}
