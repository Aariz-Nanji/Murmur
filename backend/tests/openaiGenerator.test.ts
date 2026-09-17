import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { eq } from 'drizzle-orm'
import { createTestDb } from './helpers/db'
import { devices, captures, transcripts, notes } from '@/db/schema'
import { OpenAINoteGenerator, DEFAULT_MODEL } from '@/notes/openai'
import {
  noteSchemaFor, chunkSummarySchema, PROMPT_VERSION, type NoteCaptureType,
} from '@/notes/prompts'
import {
  GenerationError, DEFAULT_EFFORT, EFFORT_BY_PROFILE,
} from '@/notes/generator'
import { enqueueNoteJob, claimNextJob, advanceJob } from '@/notes/job'
import type { Database } from '@/db/client'
import type { NoteSections } from '@/db/types'

const chunk = { index: 0, startMs: 0, endMs: 1000, text: '[0] Cells make energy.' }

/** The `text.format` the generator actually sent. */
function sentFormat(body: Record<string, unknown>) {
  const text = body.text as Record<string, unknown>
  return text.format as {
    type?: string; name?: string; strict?: boolean; schema?: Record<string, unknown>
  }
}

/** The effort level the generator actually sent, read from where this provider nests it. */
function sentEffort(body: Record<string, unknown>) {
  return (body.reasoning as Record<string, unknown>).effort
}

/** A stub standing in for `client.responses`. Records the request body it was given. */
function stubClient(reply: unknown) {
  const bodies: Record<string, unknown>[] = []
  const client = {
    responses: {
      create: async (body: Record<string, unknown>) => {
        bodies.push(body)
        if (reply instanceof Error) throw reply
        return reply
      },
    },
  }
  return { client, bodies }
}

/** A well-formed, completed response carrying one assistant message with one text part. */
function textReply(json: unknown) {
  return {
    status: 'completed',
    output: [{
      type: 'message',
      role: 'assistant',
      content: [{ type: 'output_text', text: JSON.stringify(json), annotations: [] }],
    }],
  }
}

describe('OpenAINoteGenerator', () => {
  it('defaults to the model OpenAI names for cost-sensitive, high-volume work', () => {
    // Taken from the installed SDK's `ChatModel` union, not from memory. The bare `gpt-5.6`
    // alias is *not* in that union, so the suffix is load-bearing.
    expect(DEFAULT_MODEL).toBe('gpt-5.6-luna')

    const { client } = stubClient(textReply({}))
    expect(new OpenAINoteGenerator({ client }).model).toBe('gpt-5.6-luna')
    expect(new OpenAINoteGenerator({ client, model: 'gpt-6-astra' }).model).toBe('gpt-6-astra')
  })

  it('sends the schema, the system prompt, strict mode and the reasoning effort', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'Cells.', keyPoints: ['ATP'] }))
    await new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, [])

    const body = bodies[0]
    expect(body.model).toBe('gpt-5.6-luna')
    // The injection defence goes in `instructions` — the Responses API's developer message — not
    // into `input` alongside the transcript it exists to fence off.
    expect(String(body.instructions)).toContain('UNTRUSTED')
    expect(String(body.input)).toContain('Cells make energy')

    // A schema must actually be *present*: asserting only `{ type: 'json_schema' }` passes with
    // `schema` missing entirely, which is exactly the state in which structured output silently
    // stops being enforced and the model free-forms its JSON.
    const format = sentFormat(body)
    expect(format.type).toBe('json_schema')
    expect(format.schema).toEqual(noteSchemaFor('lecture'))
    // And without `strict`, the schema is advisory rather than binding — the same failure in a
    // different disguise.
    expect(format.strict).toBe(true)
    // `name` is required by the API and constrained to [A-Za-z0-9_-]{1,64}.
    expect(format.name).toMatch(/^[A-Za-z0-9_-]{1,64}$/)

    // Effort nests inside `reasoning`. Which level belongs to which call is asserted on its own,
    // below.
    expect(sentEffort(body)).toBe(DEFAULT_EFFORT)

    // Single-turn, and the input is a recording of a real person speaking. `store` defaults to
    // true when omitted, so leaving it out is a decision to keep a server-side copy.
    expect(body.store).toBe(false)
  })

  it('sends the note schema for the capture type it was asked about', async () => {
    // The three capture types have genuinely different schemas — a lecture earns study aids, a
    // meeting earns owners and commitments — so a generator that hard-coded one type, or sent
    // the chunk schema, fails here rather than quietly producing notes shaped for the wrong one.
    for (const type of ['lecture', 'meeting', 'dictation'] satisfies NoteCaptureType[]) {
      const { client, bodies } = stubClient(textReply({ summary: 'Cells.' }))
      await new OpenAINoteGenerator({ client }).singlePass(type, chunk, [])
      expect(sentFormat(bodies[0]).schema).toEqual(noteSchemaFor(type))
      expect(sentFormat(bodies[0]).strict).toBe(true)
    }
  })

  it('sends the shared schemas unforked, additionalProperties and required intact', async () => {
    // Strict mode requires `additionalProperties: false` at every object level and every declared
    // property listed in `required` — which is what `prompts.ts` already builds, for Anthropic.
    // If that ever stopped holding, OpenAI would reject the request at runtime rather than here,
    // so the property is asserted directly on the object that gets sent.
    const { client, bodies } = stubClient(textReply({ summary: 'Cells.' }))
    await new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, [])

    let objectNodes = 0
    const walk = (node: unknown): void => {
      if (Array.isArray(node)) return node.forEach(walk)
      if (typeof node !== 'object' || node === null) return
      const object = node as Record<string, unknown>
      if (object.type === 'object') {
        objectNodes += 1
        expect(object.additionalProperties).toBe(false)
        expect(object.required).toEqual(Object.keys(object.properties as object))
      }
      Object.values(object).forEach(walk)
    }
    walk(sentFormat(bodies[0]).schema)

    // A walk that visits nothing asserts nothing and passes, which would make this test vacuous
    // in exactly the situation it exists to catch — a schema that stopped being sent, or stopped
    // having object nodes. The lecture schema has the root plus outline, actionItems,
    // definitions and examQuestions items; the floor is deliberately below that rather than
    // equal to it, so adding a section does not fail a test about `additionalProperties`.
    expect(objectNodes).toBeGreaterThanOrEqual(5)
  })

  it('uses the model it was given for every kind of call', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
    const generator = new OpenAINoteGenerator({ client, model: 'gpt-6-astra' })

    await generator.summariseChunk(chunk, [])
    await generator.synthesise('lecture', [], [])

    expect(bodies.map((b) => b.model)).toEqual(['gpt-6-astra', 'gpt-6-astra'])
    // …and each path keeps its own schema: the chunk pass is summarising a passage, the
    // synthesis pass is producing the note.
    expect(sentFormat(bodies[0]).schema).toEqual(chunkSummarySchema())
    expect(sentFormat(bodies[1]).schema).toEqual(noteSchemaFor('lecture'))
    // Distinct names too, or the two calls are indistinguishable in OpenAI's own logs.
    expect(sentFormat(bodies[0]).name).not.toBe(sentFormat(bodies[1]).name)
  })

  it('sends the level `EFFORT_BY_PROFILE` holds for the call and the path', async () => {
    // The mirror of the assertion in `anthropicGenerator.test.ts`, and it has to exist twice:
    // `EFFORT_BY_PROFILE` (`notes/generator.ts`) is the seam's table, but a table nothing reads is
    // a suggestion. The measurement that set the automatic row was taken on the Anthropic models —
    // this asserts that the *other* provider honours the same table rather than quietly keeping
    // one level of its own, which is the state both providers were in before it.
    const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
    const generator = new OpenAINoteGenerator({ client })

    await generator.summariseChunk(chunk, [])
    await generator.synthesise('lecture', [], [])
    await generator.singlePass('lecture', chunk, [])

    const automatic = EFFORT_BY_PROFILE.automatic
    expect(bodies.map(sentEffort)).toEqual([
      automatic.summariseChunk, automatic.synthesise, automatic.singlePass,
    ])
    expect(DEFAULT_EFFORT).toBe('medium')
    expect(new Set(Object.values(automatic))).toEqual(new Set([DEFAULT_EFFORT]))
  })

  it('sends each path the level its own row holds, stated as literals', async () => {
    // The twin of the assertion in `anthropicGenerator.test.ts`, and it exists twice for the
    // reason that one does: the premium path is not a property of a provider, and a deployment is
    // free to point `MURMUR_NOTES_MODEL_PREMIUM` at either vendor, so "both providers read the
    // same table" is false the moment only one of them is checked.
    //
    // *Literals*, not `EFFORT_BY_PROFILE.premium.summariseChunk`. An assertion that reads the
    // table follows it wherever it goes and would pass just as happily with the two rows swapped
    // or with the premium row raised on a hunch — which is precisely what must not happen without
    // a measurement. Changing either row has to come here and say so, in a diff a reviewer can
    // see. While the rows are equal this is the *only* guard against them being conflated; the
    // structural one is the six-level test below.
    const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
    const premiumGenerator = new OpenAINoteGenerator({ client, profile: 'premium' })

    await premiumGenerator.summariseChunk(chunk, [])
    await premiumGenerator.synthesise('lecture', [], [])
    await premiumGenerator.singlePass('lecture', chunk, [])
    expect(bodies.map(sentEffort)).toEqual(['medium', 'medium', 'medium'])

    const auto = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
    const automaticGenerator = new OpenAINoteGenerator({ client: auto.client })
    await automaticGenerator.summariseChunk(chunk, [])
    await automaticGenerator.synthesise('lecture', [], [])
    await automaticGenerator.singlePass('lecture', chunk, [])
    // The automatic path is what must not have moved. Same three levels as before the premium
    // path existed.
    expect(auto.bodies.map(sentEffort)).toEqual(['medium', 'medium', 'medium'])

    expect(DEFAULT_EFFORT).toBe('medium')
  })

  it('defaults to the automatic path when nobody says otherwise', () => {
    const { client } = stubClient(textReply({}))
    expect(new OpenAINoteGenerator({ client }).profile).toBe('automatic')
    expect(new OpenAINoteGenerator({ client, profile: 'premium' }).profile).toBe('premium')
  })

  it('reads its own entry per call and per path, not one level for the whole provider', async () => {
    // See the twin in `anthropicGenerator.test.ts`. Both rows are uniform today, so the
    // assertions above cannot tell a per-call, per-path read from a constant; this gives the
    // table six distinct levels and checks the wiring against them.
    vi.resetModules()
    vi.doMock('@/notes/generator', async (importOriginal) => ({
      ...await importOriginal<typeof import('@/notes/generator')>(),
      EFFORT_BY_PROFILE: {
        automatic: { summariseChunk: 'low', synthesise: 'high', singlePass: 'xhigh' },
        premium: { summariseChunk: 'medium', synthesise: 'max', singlePass: 'low' },
      },
    }))
    try {
      const { OpenAINoteGenerator: Rewired } = await import('@/notes/openai')
      const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
      const generator = new Rewired({ client })

      await generator.summariseChunk(chunk, [])
      await generator.synthesise('lecture', [], [])
      await generator.singlePass('lecture', chunk, [])

      expect(bodies.map(sentEffort)).toEqual(['low', 'high', 'xhigh'])

      const other = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
      const premium = new Rewired({ client: other.client, profile: 'premium' })
      await premium.summariseChunk(chunk, [])
      await premium.synthesise('lecture', [], [])
      await premium.singlePass('lecture', chunk, [])

      expect(other.bodies.map(sentEffort)).toEqual(['medium', 'max', 'low'])
    } finally {
      vi.doUnmock('@/notes/generator')
      vi.resetModules()
    }
  })

  it("hands the SDK its own path's generation budget as the request timeout", async () => {
    // **This is the provider and this is the line that failed on 2026-09-17.** A regenerate pinned
    // to `PREMIUM_MODEL` was given the automatic path's 90,000ms because `MAX_GENERATION_MS` was
    // one number for both paths, and came back `Request timed out.` — this SDK's own timeout,
    // fired from this constructor.
    //
    // Asserted against the real SDK constructor rather than a field on the generator, because a
    // field is not a deadline: nothing but `new OpenAI({ timeout })` makes the SDK give up. The
    // module is mocked so the argument is observable, which also means no key is read — this
    // passes with the environment stripped. Mirrors the twin in `anthropicGenerator.test.ts`;
    // both providers must answer this identically or a regeneration's clock depends on which
    // vendor `MURMUR_NOTES_MODEL_PREMIUM` happens to name.
    const constructed: Record<string, unknown>[] = []
    vi.resetModules()
    vi.doMock('openai', () => ({
      default: class {
        constructor(options: Record<string, unknown>) { constructed.push(options) }
      },
    }))
    try {
      const { OpenAINoteGenerator: Real } = await import('@/notes/openai')
      const { MAX_GENERATION_MS } = await import('@/notes/generator')

      // No injected client, which is the whole point: this is the production path.
      expect(new Real().profile).toBe('automatic')
      expect(new Real({ profile: 'premium' }).profile).toBe('premium')

      expect(constructed.map((options) => options.timeout)).toEqual([
        MAX_GENERATION_MS.automatic,
        MAX_GENERATION_MS.premium,
      ])
      // And the two are not the same number, or the assertion above is satisfied by a provider
      // that ignores the path entirely.
      expect(MAX_GENERATION_MS.premium).toBeGreaterThan(MAX_GENERATION_MS.automatic)
    } finally {
      vi.doUnmock('openai')
      vi.resetModules()
    }
  })

  it('never sends parameters that would fight the job machine or the schema', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'Cells.' }))
    await new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, [])

    // `response_format` is the Chat Completions spelling and is silently ignored by Responses —
    // sending it *instead of* `text.format` is the exact mistake that turns strict output off.
    for (const banned of ['temperature', 'top_p', 'response_format', 'stream', 'tools']) {
      expect(bodies[0]).not.toHaveProperty(banned)
    }
    // Effort nests inside `reasoning`; at the top level it is not a parameter at all.
    expect(bodies[0]).not.toHaveProperty('effort')
  })

  it('leaves room for reasoning plus output in max_output_tokens', async () => {
    // The bound covers reasoning tokens as well as visible ones, so a budget sized to the JSON
    // alone gets spent thinking and truncates the answer mid-object.
    const { client, bodies } = stubClient(textReply({ summary: 'Cells.' }))
    await new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, [])
    expect(Number(bodies[0].max_output_tokens)).toBeGreaterThanOrEqual(16_000)
  })

  it('parses the JSON reply into sections', async () => {
    const { client } = stubClient(textReply({
      summary: 'Cells make energy.',
      keyPoints: ['ATP'],
      outline: [], actionItems: [], definitions: [], examQuestions: [],
    }))

    const { sections } = await new OpenAINoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
    expect(sections.keyPoints).toEqual(['ATP'])
  })

  it('reads past a leading reasoning item rather than indexing output[0]', async () => {
    // `output` is a list of *items*, and on a reasoning model it routinely opens with a
    // `reasoning` item. Naive indexing yields an item with no assistant text in it at all.
    const { client } = stubClient({
      status: 'completed',
      output: [
        { type: 'reasoning', id: 'rs_1', summary: [], encrypted_content: 'blob' },
        { type: 'some_item_type_from_a_later_api_version', id: 'x_1' },
        {
          type: 'message',
          role: 'assistant',
          content: [{
            type: 'output_text',
            text: '{"summary": "Cells make energy.", "keyPoints": ["ATP"]}',
            annotations: [],
          }],
        },
      ],
    })

    const { sections } = await new OpenAINoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
    expect(sections.keyPoints).toEqual(['ATP'])
  })

  it('drops a reasoning item whose content parts carry their own `text`', async () => {
    // This is not hypothetical padding. A `reasoning` item's `content` parts are
    // `{ type: 'reasoning_text', text }` — a real `text` field holding the model's private
    // working, which is *not* the answer, and a `summary` part is the same shape again. A walk
    // that flattened every item's content and read `.text` would splice that working into the
    // JSON and produce garbage, while passing the test above (whose reasoning item happens to
    // carry no content at all). So this fixture gives one a `text` value and asserts it never
    // reaches the parsed sections.
    //
    // Either of the two filters exercised below catches *this* fixture on its own — which is
    // why running both is defence in depth, and also why this test alone proves neither of
    // them. The two that follow isolate one filter each.
    const { client } = stubClient({
      status: 'completed',
      output: [
        {
          type: 'reasoning',
          id: 'rs_1',
          summary: [{ type: 'summary_text', text: 'noise that must not appear' }],
          content: [{ type: 'reasoning_text', text: '{"summary": "a draft I discarded"}' }],
        },
        {
          type: 'message',
          role: 'assistant',
          content: [{
            type: 'output_text',
            text: '{"summary": "Cells make energy.", "keyPoints": ["ATP"]}',
            annotations: [],
          }],
        },
      ],
    })

    const { sections } = await new OpenAINoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
    expect(sections.keyPoints).toEqual(['ATP'])
    expect(JSON.stringify(sections)).not.toContain('a draft I discarded')
    expect(JSON.stringify(sections)).not.toContain('noise that must not appear')
  })

  it('reads text only out of `message` items, whatever else is carrying an output_text', async () => {
    // The *outer* of the two filters, and the one that needs a deliberately forward-looking
    // fixture to be worth anything: in the installed SDK no output item other than `message`
    // declares `output_text` content parts, so `.filter(part => part.type === 'output_text')`
    // alone happens to cover every item type that exists today, and a reasoning-item fixture
    // therefore proves nothing about the item-level filter. This asserts the property the code
    // actually relies on and that the SDK's own `addOutputText` also enforces (`skip unless
    // output.type === 'message'`): text that is not in an assistant message is not the answer,
    // no matter how it is labelled. Without it, the first output item type to carry assistant-
    // shaped text — a tool call's echoed output, a compaction summary — silently corrupts a note.
    const { client } = stubClient({
      status: 'completed',
      output: [
        {
          type: 'some_item_type_from_a_later_api_version',
          id: 'x_1',
          content: [{ type: 'output_text', text: 'noise that must not appear', annotations: [] }],
        },
        {
          type: 'message',
          role: 'assistant',
          content: [{
            type: 'output_text',
            text: '{"summary": "Cells make energy.", "keyPoints": ["ATP"]}',
            annotations: [],
          }],
        },
      ],
    })

    const { sections } = await new OpenAINoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
    expect(JSON.stringify(sections)).not.toContain('noise that must not appear')
  })

  it('drops a non-text content part inside the message it does read', async () => {
    // The *inner* filter. `ResponseOutputMessage.content` is a union of `output_text` and
    // `refusal` parts, and a future part type could carry `text` too — `ResponseContent`, the
    // SDK's wider union for the same position, already has three members that do.
    const { client } = stubClient({
      status: 'completed',
      output: [{
        type: 'message',
        role: 'assistant',
        content: [
          { type: 'some_part_type_from_a_later_api_version', text: 'noise that must not appear' },
          {
            type: 'output_text',
            text: '{"summary": "Cells make energy.", "keyPoints": ["ATP"]}',
            annotations: [],
          },
        ],
      }],
    })

    const { sections } = await new OpenAINoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
    expect(JSON.stringify(sections)).not.toContain('noise that must not appear')
  })

  it('joins text split across parts and messages, ignoring what sits between them', async () => {
    const { client } = stubClient({
      status: 'completed',
      output: [
        { type: 'reasoning', id: 'rs_1', summary: [] },
        {
          type: 'message',
          role: 'assistant',
          content: [{ type: 'output_text', text: '{"summary": "Cells make ', annotations: [] }],
        },
        { type: 'reasoning', id: 'rs_2', summary: [] },
        {
          type: 'message',
          role: 'assistant',
          content: [{ type: 'output_text', text: 'energy."}', annotations: [] }],
        },
      ],
    })

    const { sections } = await new OpenAINoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
  })

  it('treats a refusal as non-retryable and reports the model\'s own words', async () => {
    // OpenAI reports a refusal structurally, not with a stop reason: the assistant message
    // carries a `refusal` part *in place of* the `output_text` one. Code that went looking for
    // JSON would report "not valid JSON" — which is retryable — and spend three attempts
    // re-earning the same refusal.
    const { client } = stubClient({
      status: 'completed',
      output: [{
        type: 'message',
        role: 'assistant',
        content: [{ type: 'refusal', refusal: 'I cannot help with that.' }],
      }],
    })

    await expect(new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: false, message: /declined \(I cannot help with that\.\)/ })
  })

  it('treats a content-filter stop as a refusal rather than as truncation', async () => {
    // `incomplete_details.reason` carries both `content_filter` and `max_output_tokens`, and the
    // two must not share a branch: one is final and one is worth retrying. Asserting only
    // `retryable` would let either branch be deleted with the other covering for it.
    const { client } = stubClient({
      status: 'incomplete',
      incomplete_details: { reason: 'content_filter' },
      output: [],
    })

    await expect(new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: false, message: /declined \(content_filter\)/ })
  })

  it('treats a truncated reply as retryable rather than parsing half a JSON document', async () => {
    // `retryable: true` alone does not protect this branch: the truncated fixture also fails
    // `JSON.parse`, which is retryable too, so deleting the branch entirely would leave that
    // green. The message is what distinguishes the two, hence asserting it.
    const { client } = stubClient({
      status: 'incomplete',
      incomplete_details: { reason: 'max_output_tokens' },
      output: [{
        type: 'message',
        role: 'assistant',
        content: [{ type: 'output_text', text: '{"summary": "Cells ma', annotations: [] }],
      }],
    })

    await expect(new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: true, message: /cut off/ })

    // And the branch has to fire on `incomplete_details`, not on the parse: a reply that happens
    // to be complete JSON is still not a complete *answer* when the model was cut off.
    const { client: clean } = stubClient({
      status: 'incomplete',
      incomplete_details: { reason: 'max_output_tokens' },
      output: [{
        type: 'message',
        role: 'assistant',
        content: [{
          type: 'output_text', text: '{"summary": "Cells make energy."}', annotations: [],
        }],
      }],
    })

    await expect(new OpenAINoteGenerator({ client: clean }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: true, message: /cut off/ })
  })

  it('reports a 200 response that failed, instead of calling it malformed JSON', async () => {
    // No Anthropic counterpart: the Responses API can return a *successful HTTP call* whose body
    // says `status: 'failed'`, so a failure that would have been an exception on the other
    // provider arrives as an ordinary value. Untreated it falls through to the parse and is
    // misreported — with a message that sends an operator looking at the wrong thing entirely.
    const { client } = stubClient({
      status: 'failed',
      error: { code: 'server_error', message: 'the model failed to generate a response' },
      output: [],
    })

    await expect(new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: true, message: /response failed \(server_error\)/ })

    // …and a rejected prompt is not worth resending, which is the one code that flips the bit.
    const { client: rejected } = stubClient({
      status: 'failed',
      error: { code: 'invalid_prompt', message: 'the prompt was rejected' },
      output: [],
    })

    await expect(new OpenAINoteGenerator({ client: rejected }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: false, message: /response failed \(invalid_prompt\)/ })
  })

  it('refuses any status other than completed, even carrying parsable JSON', async () => {
    // The branches above name the outcomes worth distinguishing; this is the backstop for the
    // ones they do not. `IncompleteDetails.reason` also admits `max_messages` and `steered`, and
    // `ResponseStatus` also admits `cancelled`, `in_progress` and `queued` — none reachable from
    // a single-turn non-streaming call today, which is exactly why enumerating outcomes is how
    // this gets missed when the union next grows.
    //
    // Each fixture carries a *complete, valid* JSON body on purpose. That is the dangerous shape:
    // an interrupted response whose partial text happens to parse would be stored as a finished
    // note, and a truncated lecture that looks complete is the one failure mode with no symptom.
    const body = {
      type: 'message',
      role: 'assistant',
      content: [{
        type: 'output_text', text: '{"summary": "Cells make energy."}', annotations: [],
      }],
    }

    for (const [status, reason] of [
      ['incomplete', 'steered'],
      ['incomplete', 'max_messages'],
      ['cancelled', undefined],
      ['in_progress', undefined],
    ] as const) {
      const { client } = stubClient({
        status,
        ...(reason ? { incomplete_details: { reason } } : {}),
        output: [body],
      })

      await expect(new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, []))
        .rejects.toMatchObject({
          retryable: true,
          message: new RegExp(`did not complete \\(${status}`),
        })
    }

    // And the backstop must not swallow the branches above it: an incomplete whose reason *is*
    // named keeps its own, more specific message rather than the generic one.
    const { client: truncated } = stubClient({
      status: 'incomplete',
      incomplete_details: { reason: 'max_output_tokens' },
      output: [body],
    })
    await expect(new OpenAINoteGenerator({ client: truncated }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ message: /cut off/ })
  })

  it('maps HTTP status to retryable the same way the Anthropic path does', async () => {
    // Each branch gets its own message as well as its own boolean, so no two of them can be
    // collapsed into one with the tests still green.
    const rateLimited = Object.assign(new Error('rate limit reached'), { status: 429 })
    await expect(
      new OpenAINoteGenerator({ client: stubClient(rateLimited).client })
        .singlePass('lecture', chunk, []),
    ).rejects.toMatchObject({ retryable: true, message: 'rate limit reached' })

    const serverError = Object.assign(new Error('internal server error'), { status: 500 })
    await expect(
      new OpenAINoteGenerator({ client: stubClient(serverError).client })
        .singlePass('lecture', chunk, []),
    ).rejects.toMatchObject({ retryable: true, message: 'internal server error' })

    const badRequest = Object.assign(new Error('unknown parameter: reasoning'), { status: 400 })
    await expect(
      new OpenAINoteGenerator({ client: stubClient(badRequest).client })
        .singlePass('lecture', chunk, []),
    ).rejects.toMatchObject({ retryable: false, message: 'unknown parameter: reasoning' })

    // A 401 is a deployment fault, not a blip; resending the same bad key three times is waste.
    const unauthorised = Object.assign(new Error('incorrect api key provided'), { status: 401 })
    await expect(
      new OpenAINoteGenerator({ client: stubClient(unauthorised).client })
        .singlePass('lecture', chunk, []),
    ).rejects.toMatchObject({ retryable: false })
  })

  it('retries a network failure, which carries no status at all', async () => {
    // `APIConnectionError` and `APIConnectionTimeoutError` are typed `APIError<undefined, …>` in
    // the SDK — no status — which is exactly the case worth another go. A rule that read a
    // missing status as "not a 429 or a 5xx, therefore terminal" would abandon a lecture's notes
    // over one dropped connection.
    const offline = new Error('Connection error.')
    await expect(
      new OpenAINoteGenerator({ client: stubClient(offline).client })
        .singlePass('lecture', chunk, []),
    ).rejects.toMatchObject({ retryable: true, message: 'Connection error.' })
  })

  it('reports unparseable output as a GenerationError, not a SyntaxError', async () => {
    const { client } = stubClient({
      status: 'completed',
      output: [{
        type: 'message',
        role: 'assistant',
        content: [{ type: 'output_text', text: 'Here are your notes!', annotations: [] }],
      }],
    })

    const error = await new OpenAINoteGenerator({ client })
      .singlePass('lecture', chunk, []).catch((e) => e)
    expect(error).toBeInstanceOf(GenerationError)
    expect(error).toMatchObject({ retryable: true, message: 'reply was not valid JSON' })
  })

  it('summarises a chunk against the chunk schema', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
    const result = await new OpenAINoteGenerator({ client }).summariseChunk(chunk, ['Krebs'])

    expect(result).toEqual({ summary: 'A passage.', points: ['x'] })
    // The chunk pass must send the chunk-summary schema, not a note schema: asking for a note
    // here would constrain a mid-transcript passage to a shape it cannot honestly fill.
    expect(sentFormat(bodies[0]).schema).toEqual(chunkSummarySchema())
    expect(String(bodies[0].input)).toContain('Krebs')
  })

  it('reports the model that answered, read off the response', async () => {
    // With two providers live, this string is the only thing that says which one produced a
    // note — the iOS detail screen renders it verbatim as "Generated by X". Echoing the
    // requested model back would make it a tautology that can never be wrong and never be right.
    //
    // `gpt-5.6-luna-2026-02-01` is deliberately synthetic and deliberately *not* in `ChatModel`:
    // it appears only as a response value, and the property being proved is precisely that the
    // responding model need not be one this code could have asked for. A real id from the union
    // would let a `model: this.model` echo pass by coincidence on a dated-snapshot deployment.
    // Nothing sends this string anywhere — the no-invented-model-ids rule is about requests.
    const { client } = stubClient({
      status: 'completed',
      model: 'gpt-5.6-luna-2026-02-01',
      output: [{
        type: 'message',
        role: 'assistant',
        content: [{
          type: 'output_text', text: '{"summary": "Cells make energy."}', annotations: [],
        }],
      }],
    })

    const generator = new OpenAINoteGenerator({ client, model: 'gpt-5.6-luna' })
    const produced = await generator.singlePass('lecture', chunk, [])

    expect(generator.model).toBe('gpt-5.6-luna')                 // what was asked for
    expect(produced.model).toBe('gpt-5.6-luna-2026-02-01')       // what actually answered
  })

  it('reports no model when the provider does not name one', async () => {
    const { client } = stubClient(textReply({ summary: 'Cells make energy.' }))
    const produced = await new OpenAINoteGenerator({ client }).singlePass('lecture', chunk, [])

    // Not a guess at `this.model`: "the provider said nothing" is a distinct fact, and the job
    // machine is the one place that decides what to record in its absence.
    expect(produced.model).toBeUndefined()
  })
})

/**
 * The seam, end to end. Everything above only ever sees a stub client; this drives the real
 * `OpenAINoteGenerator` — schemas, filtering, parsing, validation and attribution — through the
 * real job machine and a real Postgres, and reads the result back out of `jsonb`.
 */
describe('advanceJob on the OpenAI provider', () => {
  let db: Database
  let close: () => Promise<void>

  beforeEach(async () => { ({ db, close } = await createTestDb()) })
  afterEach(async () => { await close() })

  async function seedCapture(): Promise<string> {
    const [device] = await db.insert(devices)
      .values({ name: 'phone', keyHash: 'hash-openai-job' }).returning()
    const [capture] = await db.insert(captures).values({
      clientId: '00000000-0000-4000-8000-0000000000aa',
      type: 'lecture',
      title: 'Cells',
      startedAt: new Date(),
      durationSeconds: 600,
      source: 'ios',
      deviceId: device.id,
      status: 'generating',
    }).returning()
    await db.insert(transcripts).values({
      captureId: capture.id,
      fullText: 'Cells make energy.',
      segments: [{ text: 'Cells make energy.', startMs: 0, endMs: 5000 }],
      engine: 'parakeet',
    })
    await enqueueNoteJob(db, capture.id, { reason: 'transcript-changed' })
    return capture.id
  }

  it('round-trips all six sections through the jsonb column intact', async () => {
    // Four of the six sections are structures rather than strings, and they are what the app
    // renders as structured UI. A serialisation regression on them — on a provider whose reply
    // is assembled by a two-level filter before it is ever parsed — would otherwise only show
    // up on a real device.
    const sections: NoteSections = {
      summary: 'A lecture on cellular respiration.',
      keyPoints: ['Glycolysis', 'The Krebs cycle'],
      outline: [
        { heading: 'Glycolysis', points: ['Glucose to pyruvate'], startMs: 0 },
        { heading: 'The Krebs cycle', points: ['In the mitochondria'], startMs: 425_000 },
      ],
      actionItems: [
        { text: 'Read chapter 4', owner: 'the class', dueDate: 'next Friday' },
        { text: 'Draw the cycle' },
      ],
      definitions: [{ term: 'ATP', definition: 'The cell’s energy currency.' }],
      examQuestions: [{ question: 'Where does the Krebs cycle occur?', answer: 'Mitochondria.' }],
    }

    // What the model actually emits under strict mode, which is not quite what gets stored:
    // every declared property must be present, so "not applicable" is an empty string, and
    // `validateNoteSections` is what drops those on the way to the column. Writing the reply out
    // by hand rather than `JSON.stringify(sections)` keeps that asymmetry visible — and means
    // this test would catch a validator that started *keeping* the empty fields.
    const modelJson = JSON.stringify({
      ...sections,
      actionItems: [
        { text: 'Read chapter 4', owner: 'the class', dueDate: 'next Friday' },
        { text: 'Draw the cycle', owner: '', dueDate: '' },
      ],
    })

    // A realistic reply: a reasoning item first, then the answer split across two text parts.
    // The responding model is the same deliberately-synthetic dated id as above, for the same
    // reason — it only ever appears as a response value.
    const { client } = stubClient({
      status: 'completed',
      model: 'gpt-5.6-luna-2026-02-01',
      output: [
        {
          type: 'reasoning',
          id: 'rs_1',
          summary: [],
          content: [{ type: 'reasoning_text', text: 'working that must not reach the note' }],
        },
        {
          type: 'message',
          role: 'assistant',
          content: [
            { type: 'output_text', text: modelJson.slice(0, 40), annotations: [] },
            { type: 'output_text', text: modelJson.slice(40), annotations: [] },
          ],
        },
      ],
    })

    const captureId = await seedCapture()
    const generator = new OpenAINoteGenerator({ client, model: 'gpt-5.6-luna' })

    expect(await advanceJob(db, (await claimNextJob(db))!, generator)).toBe('progressed')  // chunking
    expect(await advanceJob(db, (await claimNextJob(db))!, generator)).toBe('done')

    const [note] = await db.select().from(notes).where(eq(notes.captureId, captureId))
    expect(note.sections).toEqual(sections)
    // Called out individually because they are the two fields the iOS client decodes into
    // non-string types or optional values, and so the two most likely to be silently dropped.
    expect(note.sections.outline?.[1].startMs).toBe(425_000)
    expect(note.sections.actionItems?.[0].dueDate).toBe('next Friday')
    // Attribution survives the whole trip: what answered, not what was asked.
    expect(note.model).toBe('gpt-5.6-luna-2026-02-01')
    // The constant rather than a literal — see the note in `tests/noteJob.test.ts`. The version
    // string itself is pinned in `tests/prompts.test.ts`, against a hash of the prompt text.
    expect(note.promptVersion).toBe(PROMPT_VERSION)

    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('ready')
  })

  it('lets a refusal fail the job terminally rather than burning three attempts', async () => {
    // The whole reason `GenerationError.retryable` exists, proven through the machine that
    // consumes it: one attempt, then `transcript_only`, with the transcript still in place.
    const { client } = stubClient({
      status: 'completed',
      output: [{
        type: 'message',
        role: 'assistant',
        content: [{ type: 'refusal', refusal: 'I cannot help with that.' }],
      }],
    })

    const captureId = await seedCapture()
    const generator = new OpenAINoteGenerator({ client, model: 'gpt-5.6-luna' })

    await advanceJob(db, (await claimNextJob(db))!, generator)   // chunking
    expect(await advanceJob(db, (await claimNextJob(db))!, generator)).toBe('failed')

    const [capture] = await db.select().from(captures).where(eq(captures.id, captureId))
    expect(capture.status).toBe('transcript_only')
  })
})
