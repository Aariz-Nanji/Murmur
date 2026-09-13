import { describe, it, expect, afterEach } from 'vitest'
import {
  AnthropicNoteGenerator, DEFAULT_MODEL, PREMIUM_MODEL, EFFORT,
} from '@/notes/anthropic'
import { GenerationError } from '@/notes/generator'

const chunk = { index: 0, startMs: 0, endMs: 1000, text: '[0] Cells make energy.' }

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

    const outputConfig = body.output_config as Record<string, unknown>
    expect(outputConfig.format).toMatchObject({ type: 'json_schema' })
    // Effort nests inside output_config; at the top level it is silently ignored.
    expect(outputConfig.effort).toBe(EFFORT)
    expect(EFFORT).toBe('medium')

    expect(body.betas).toContain('server-side-fallback-2026-07-01')
    expect(body.fallbacks).toBe('default')
  })

  it('uses the model it was given for every kind of call', async () => {
    const { client, bodies } = stubClient(textReply({ summary: 'A passage.', points: ['x'] }))
    const generator = new AnthropicNoteGenerator({ client, model: 'claude-opus-5' })

    await generator.summariseChunk(chunk, [])
    await generator.synthesise('lecture', [], [])

    expect(bodies.map((b) => b.model)).toEqual(['claude-opus-5', 'claude-opus-5'])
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

    const sections = await new AnthropicNoteGenerator({ client })
      .singlePass('lecture', chunk, [])
    expect(sections.summary).toBe('Cells make energy.')
    expect(sections.keyPoints).toEqual(['ATP'])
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
    const { client } = stubClient({
      stop_reason: 'max_tokens',
      content: [{ type: 'text', text: '{"summary": "Cells ma' }],
    })

    await expect(new AnthropicNoteGenerator({ client }).singlePass('lecture', chunk, []))
      .rejects.toMatchObject({ retryable: true })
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
    expect(String(bodies[0].messages ? JSON.stringify(bodies[0].messages) : '')).toContain('Krebs')
  })
})

describe('createNoteGenerator', () => {
  const original = { ...process.env }
  afterEach(() => { process.env = { ...original } })

  it('resolves null to the configured default and honours an explicit model', async () => {
    process.env.ANTHROPIC_API_KEY = 'test-key-not-a-real-one'
    const { createNoteGenerator } = await import('@/notes/anthropic')

    expect(createNoteGenerator(null).model).toBe('claude-sonnet-5')
    expect(createNoteGenerator('claude-opus-5').model).toBe('claude-opus-5')
  })

  it('refuses to run without an API key rather than failing later inside a job', async () => {
    delete process.env.ANTHROPIC_API_KEY
    const { createNoteGenerator } = await import('@/notes/anthropic')

    expect(() => createNoteGenerator(null)).toThrow(/ANTHROPIC_API_KEY/)
  })

  it('reads both model names from the environment', async () => {
    process.env.ANTHROPIC_API_KEY = 'test-key-not-a-real-one'
    process.env.MURMUR_NOTES_MODEL = 'claude-haiku-4-5'
    process.env.MURMUR_NOTES_MODEL_PREMIUM = 'claude-opus-5'
    const { createNoteGenerator, premiumModel } = await import('@/notes/anthropic')

    expect(createNoteGenerator(null).model).toBe('claude-haiku-4-5')
    expect(premiumModel()).toBe('claude-opus-5')
  })
})
