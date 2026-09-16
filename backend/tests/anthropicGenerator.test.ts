import { describe, it, expect, vi } from 'vitest'
import { AnthropicNoteGenerator, DEFAULT_MODEL, PREMIUM_MODEL } from '@/notes/anthropic'
import { noteSchemaFor, chunkSummarySchema, type NoteCaptureType } from '@/notes/prompts'
import {
  GenerationError, DEFAULT_EFFORT, EFFORT_BY_CALL,
} from '@/notes/generator'

const chunk = { index: 0, startMs: 0, endMs: 1000, text: '[0] Cells make energy.' }

/** The `output_config.format` the generator actually sent. */
function sentFormat(body: Record<string, unknown>) {
  const outputConfig = body.output_config as Record<string, unknown>
  return outputConfig.format as { type?: string; schema?: Record<string, unknown> }
}

/** The effort level the generator actually sent, read from where this provider nests it. */
function sentEffort(body: Record<string, unknown>) {
  return (body.output_config as Record<string, unknown>).effort
}

/** A stub standing in for `client.beta.messages`. Records the request body it was given. */
function stubClient(reply: unknown) {
  const bodies: Record<string, unknown>[] = []
  const client = {
    beta: {
      messages: {
        create: async (body: Record<string, unknown>) => {
          bodies.push(body)
          if (reply instanceof Error) throw reply
          return reply
        },
      },
    },
  }
  return { client, bodies }
}

function textReply(json: unknown) {
  return { stop_reason: 'end_turn', content: [{ type: 'text', text: JSON.stringify(json) }] }
}

describe('AnthropicNoteGenerator', () => {
  it('defaults to Sonnet for everyday work and reserves Opus for regeneration', () => {
    expect(DEFAULT_MODEL).toBe('claude-sonnet-5')
    expect(PREMIUM_MODEL).toBe('claude-opus-5')

    const { client } = stubClient(textReply({}))
    expect(new AnthropicNoteGenerator({ client }).model).toBe('claude-sonnet-5')
    expect(new AnthropicNoteGenerator({ client, model: PREMIUM_MODEL }).model)
      .toBe('claude-opus-5')
  })

  it('sends the schema, the system prompt, the effort level and the fallback opt-in', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'Cells.', keyPoints: ['ATP'] }))
    await new AnthropicNoteGenerator({ client }).singlePass('lecture', chunk, [])

    const body = bodies[0]
    expect(body.model).toBe('claude-sonnet-5')
    expect(String(body.system)).toContain('UNTRUSTED')

    // A schema must actually be *present*: `toMatchObject({ type: 'json_schema' })` alone passes
    // with `schema` missing entirely, which is exactly the state in which structured output
    // silently stops being enforced and the model free-forms its JSON.
    const format = sentFormat(body)
    expect(format.type).toBe('json_schema')
    expect(format.schema).toEqual(noteSchemaFor('lecture'))

    const outputConfig = body.output_config as Record<string, unknown>
    // Effort nests inside output_config; at the top level it is silently ignored. Which level
    // belongs to which call is asserted on its own, below.
    expect(outputConfig.effort).toBe(DEFAULT_EFFORT)

    expect(body.betas).toContain('server-side-fallback-2026-07-01')
    expect(body.fallbacks).toBe('default')
  })

  it('sends the note schema for the capture type it was asked about', async () => {
    // The three capture types have genuinely different schemas — a lecture earns study aids, a
    // meeting earns owners and commitments — so a generator that hard-coded one type, or sent
    // the chunk schema, fails here rather than quietly producing notes shaped for the wrong one.
    for (const type of ['lecture', 'meeting', 'dictation'] satisfies NoteCaptureType[]) {
      const { client, bodies } = stubClient(textReply({ summary: 'Cells.' }))
      await new AnthropicNoteGenerator({ client }).singlePass(type, chunk, [])
      expect(sentFormat(bodies[0]).schema).toEqual(noteSchemaFor(type))
    }
  })

  it('uses the model it was given for every kind of call', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
    const generator = new AnthropicNoteGenerator({ client, model: 'claude-opus-5' })

    await generator.summariseChunk(chunk, [])
    await generator.synthesise('lecture', [], [])

    expect(bodies.map((b) => b.model)).toEqual(['claude-opus-5', 'claude-opus-5'])
    // …and each path keeps its own schema: the chunk pass is summarising a passage, the
    // synthesis pass is producing the note.
    expect(sentFormat(bodies[0]).schema).toEqual(chunkSummarySchema())
    expect(sentFormat(bodies[1]).schema).toEqual(noteSchemaFor('lecture'))
  })

  it('sends the level `EFFORT_BY_CALL` holds for the call being made', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
    const generator = new AnthropicNoteGenerator({ client })

    await generator.summariseChunk(chunk, [])
    await generator.synthesise('lecture', [], [])
    await generator.singlePass('lecture', chunk, [])

    expect(bodies.map(sentEffort)).toEqual([
      EFFORT_BY_CALL.summariseChunk, EFFORT_BY_CALL.synthesise, EFFORT_BY_CALL.singlePass,
    ])
    // Pinned, so that a silent drift of the default — which bills and times as output — fails
    // here rather than on a bill.
    expect(DEFAULT_EFFORT).toBe('medium')
    expect(new Set(Object.values(EFFORT_BY_CALL))).toEqual(new Set([DEFAULT_EFFORT]))
  })

  it('reads its own entry per call, not one level for the whole provider', async () => {
    // All three entries are equal today — the Vercel Pro ceiling put `synthesise` back at
    // `DEFAULT_EFFORT` on 2026-09-16 — which makes the assertion above blind to exactly the two
    // failures worth fearing: a call reading another call's entry, or the provider collapsing
    // back to one provider-wide constant (which is what `EFFORT_BY_CALL` replaced, and which
    // could not express the per-call finding that created it).
    //
    // So the table is replaced with three distinct levels and the wiring re-checked against it.
    // This stays meaningful whatever the real values are, and it is the test that would have to
    // be rewritten — rather than quietly passing — if the seam were removed.
    vi.resetModules()
    vi.doMock('@/notes/generator', async (importOriginal) => ({
      ...await importOriginal<typeof import('@/notes/generator')>(),
      EFFORT_BY_CALL: { summariseChunk: 'low', synthesise: 'high', singlePass: 'xhigh' },
    }))
    try {
      const { AnthropicNoteGenerator: Rewired } = await import('@/notes/anthropic')
      const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
      const generator = new Rewired({ client })

      await generator.summariseChunk(chunk, [])
      await generator.synthesise('lecture', [], [])
      await generator.singlePass('lecture', chunk, [])

      expect(bodies.map(sentEffort)).toEqual(['low', 'high', 'xhigh'])
    } finally {
      vi.doUnmock('@/notes/generator')
      vi.resetModules()
    }
  })

  it('never sends parameters these models reject', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'Cells.' }))
    await new AnthropicNoteGenerator({ client }).singlePass('lecture', chunk, [])

    for (const banned of ['temperature', 'top_p', 'top_k', 'thinking', 'output_format']) {
      expect(bodies[0]).not.toHaveProperty(banned)
    }
    // Effort belongs inside output_config, so it must not also appear at the top level.
    expect(bodies[0]).not.toHaveProperty('effort')
  })

  it('leaves room for thinking plus output in max_tokens', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'Cells.' }))
    await new AnthropicNoteGenerator({ client }).singlePass('lecture', chunk, [])
    expect(Number(bodies[0].max_tokens)).toBeGreaterThanOrEqual(16_000)
  })

  it('parses the JSON reply into sections', async () => {
    const { client } = stubClient(textReply({
      summary: 'Cells make energy.',
      keyPoints: ['ATP'],
      outline: [], actionItems: [], definitions: [], examQuestions: [],
    }))

    const { sections } = await new AnthropicNoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
    expect(sections.keyPoints).toEqual(['ATP'])
  })

  it('reads the text past a leading thinking block rather than indexing content[0]', async () => {
    // Thinking is on by default on these models, and `fallbacks: 'default'` can insert a
    // `fallback` block, so in production the first block is very often not the text one. None of
    // these block types carries `text`, so naive indexing yields `undefined` and fails to parse.
    const { client } = stubClient({
      stop_reason: 'end_turn',
      content: [
        { type: 'thinking', thinking: '{"summary": "a draft I discarded"}', signature: 'sig' },
        { type: 'redacted_thinking', data: 'encrypted-blob' },
        { type: 'fallback', from: { model: 'claude-sonnet-5' }, to: { model: 'claude-opus-5' } },
        { type: 'some_block_type_from_a_later_api_version' },
        { type: 'text', text: '{"summary": "Cells make energy.", "keyPoints": ["ATP"]}' },
      ],
    })

    const { sections } = await new AnthropicNoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
    expect(sections.keyPoints).toEqual(['ATP'])
  })

  it('drops a non-text block even when it carries its own `text` field', async () => {
    // Every non-text fixture in the test above happens to lack a `text` key, so `.map(b =>
    // b.text ?? '')` alone — with no `.filter(type === 'text')` at all — would join those blocks
    // to `''` and pass that test too. That would prove nothing about the actual filtering logic.
    // A `thinking` block *can* carry a `text`-shaped field in principle (or a future block type
    // might), so this fixture gives one a `text` value and asserts it never reaches the parsed
    // JSON — which only holds if the code filters on `type`, not merely on the presence of `text`.
    const { client } = stubClient({
      stop_reason: 'end_turn',
      content: [
        { type: 'thinking', text: 'noise that must not appear', signature: 'sig' },
        { type: 'text', text: '{"summary": "Cells make energy.", "keyPoints": ["ATP"]}' },
      ],
    })

    const { sections } = await new AnthropicNoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
    expect(sections.keyPoints).toEqual(['ATP'])
    expect(JSON.stringify(sections)).not.toContain('noise that must not appear')
  })

  it('joins text split across blocks, ignoring the non-text ones between them', async () => {
    const { client } = stubClient({
      stop_reason: 'end_turn',
      content: [
        { type: 'thinking', thinking: 'considering', signature: 'sig' },
        { type: 'text', text: '{"summary": "Cells make ' },
        { type: 'text', text: 'energy."}' },
      ],
    })

    const { sections } = await new AnthropicNoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
  })

  it('treats a refusal as non-retryable', async () => {
    const { client } = stubClient({
      stop_reason: 'refusal',
      stop_details: { category: 'cyber' },
      content: [],
    })

    await expect(new AnthropicNoteGenerator({ client }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: false })
  })

  it('treats a truncated reply as retryable rather than parsing half a JSON document', async () => {
    // `retryable: true` alone does not protect the `max_tokens` branch: the truncated fixture
    // also fails `JSON.parse`, which is retryable too, so deleting the branch entirely would
    // leave this green. The message is what distinguishes the two, hence asserting it.
    const { client } = stubClient({
      stop_reason: 'max_tokens',
      content: [{ type: 'text', text: '{"summary": "Cells ma' }],
    })

    await expect(new AnthropicNoteGenerator({ client }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: true, message: /cut off/ })

    // And the branch has to fire on the stop reason, not on the parse: a reply that happens to
    // be complete JSON is still not a complete *answer* when the model was cut off mid-flight.
    const { client: clean } = stubClient({
      stop_reason: 'max_tokens',
      content: [{ type: 'text', text: '{"summary": "Cells make energy."}' }],
    })

    await expect(new AnthropicNoteGenerator({ client: clean }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: true, message: /cut off/ })
  })

  it('treats a 529 as retryable and a 400 as not', async () => {
    const overloaded = Object.assign(new Error('overloaded'), { status: 529 })
    await expect(
      new AnthropicNoteGenerator({ client: stubClient(overloaded).client })
        .singlePass('lecture', chunk, []),
    ).rejects.toMatchObject({ retryable: true })

    const badRequest = Object.assign(new Error('bad request'), { status: 400 })
    await expect(
      new AnthropicNoteGenerator({ client: stubClient(badRequest).client })
        .singlePass('lecture', chunk, []),
    ).rejects.toMatchObject({ retryable: false })
  })

  it('reports unparseable JSON as a GenerationError, not a SyntaxError', async () => {
    const { client } = stubClient({
      stop_reason: 'end_turn',
      content: [{ type: 'text', text: 'Here are your notes!' }],
    })

    const error = await new AnthropicNoteGenerator({ client })
      .singlePass('lecture', chunk, []).catch((e) => e)
    expect(error).toBeInstanceOf(GenerationError)
  })

  it('summarises a chunk against the chunk schema', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
    const result = await new AnthropicNoteGenerator({ client }).summariseChunk(chunk, ['Krebs'])

    expect(result).toEqual({ summary: 'A passage.', points: ['x'] })
    // The chunk pass must send the chunk-summary schema, not a note schema: asking for a note
    // here would constrain a mid-transcript passage to a shape it cannot honestly fill.
    expect(sentFormat(bodies[0]).schema).toEqual(chunkSummarySchema())
    expect(String(bodies[0].messages ? JSON.stringify(bodies[0].messages) : '')).toContain('Krebs')
  })

  it('reports the model that answered, which need not be the one requested', async () => {
    // `fallbacks: 'default'` means the API can re-run a declined request on a different model
    // inside the same call. The response's own `model` is the only field that knows.
    const { client } = stubClient({
      stop_reason: 'end_turn',
      model: 'claude-opus-5',
      content: [{ type: 'text', text: '{"summary": "Cells make energy."}' }],
    })

    const generator = new AnthropicNoteGenerator({ client, model: 'claude-sonnet-5' })
    const produced = await generator.singlePass('lecture', chunk, [])

    expect(generator.model).toBe('claude-sonnet-5')   // what was asked for
    expect(produced.model).toBe('claude-opus-5')      // what actually answered
  })

  it('reports no model when the provider does not name one', async () => {
    const { client } = stubClient(textReply({ summary: 'Cells make energy.' }))
    const produced = await new AnthropicNoteGenerator({ client }).singlePass('lecture', chunk, [])

    // Not a guess at `this.model`: "the provider said nothing" is a distinct fact, and the job
    // machine is the one place that decides what to record in its absence.
    expect(produced.model).toBeUndefined()
  })
})
