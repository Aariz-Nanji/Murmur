import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { AnthropicNoteGenerator } from '@/notes/anthropic'
import { OpenAINoteGenerator } from '@/notes/openai'

const FAKE_KEY = 'test-key-not-a-real-one'

/**
 * The routing seam, tested on its own because it is the one thing in the pipeline that knows
 * both providers exist. Everything above it takes a `NoteGenerator`; everything below it is one.
 */
describe('createNoteGenerator', () => {
  const original = { ...process.env }

  beforeEach(() => {
    process.env = { ...original }
    delete process.env.MURMUR_NOTES_MODEL
    delete process.env.MURMUR_NOTES_MODEL_PREMIUM
    process.env.ANTHROPIC_API_KEY = FAKE_KEY
    process.env.OPENAI_API_KEY = FAKE_KEY
  })
  afterEach(() => { process.env = { ...original } })

  it('resolves null to the OpenAI default, which is what every recording runs on', async () => {
    const { createNoteGenerator } = await import('@/notes/factory')

    const generator = createNoteGenerator(null, 'automatic')
    expect(generator).toBeInstanceOf(OpenAINoteGenerator)
    expect(generator.model).toBe('gpt-5.6-luna')
  })

  it('routes a model to its own provider rather than to a default one', async () => {
    const { createNoteGenerator } = await import('@/notes/factory')

    // The whole point of the exercise: the same factory, the same call site in `drainNoteJobs`,
    // two different clients — chosen by the string the job row already stores.
    expect(createNoteGenerator('claude-opus-5', 'automatic')).toBeInstanceOf(AnthropicNoteGenerator)
    expect(createNoteGenerator('gpt-5.6-sol', 'automatic')).toBeInstanceOf(OpenAINoteGenerator)
    expect(createNoteGenerator('o4-mini', 'automatic')).toBeInstanceOf(OpenAINoteGenerator)
    expect(createNoteGenerator('chatgpt-4o-latest', 'automatic')).toBeInstanceOf(OpenAINoteGenerator)

    // …and carries the requested model through, rather than resetting it to the provider default.
    expect(createNoteGenerator('claude-opus-5', 'automatic').model).toBe('claude-opus-5')
    expect(createNoteGenerator('gpt-5.6-sol', 'automatic').model).toBe('gpt-5.6-sol')
  })

  it('routes a model that did not exist when the table was written', async () => {
    // Prefix matching, not an enumerated map. `gpt-6-astra` is in the installed SDK's `ChatModel`
    // union; the point is that the next one after it will route too, so adopting a new model is
    // an environment change rather than a deploy.
    const { createNoteGenerator } = await import('@/notes/factory')
    expect(createNoteGenerator('gpt-9-some-future-name', 'automatic')).toBeInstanceOf(OpenAINoteGenerator)
    expect(createNoteGenerator('claude-some-future-name', 'automatic')).toBeInstanceOf(AnthropicNoteGenerator)
  })

  it('refuses a model no provider claims instead of silently picking one', async () => {
    // Silently defaulting would bill the wrong account and attribute the note to a model nobody
    // asked for — invisible in exactly the string (`GeneratedNote.model`) meant to reveal it.
    const { createNoteGenerator } = await import('@/notes/factory')
    expect(() => createNoteGenerator('llama-3-70b', 'automatic')).toThrow(/no provider handles/)
  })

  it('refuses to run without the key for the provider it just routed to', async () => {
    const { createNoteGenerator } = await import('@/notes/factory')

    delete process.env.OPENAI_API_KEY
    expect(() => createNoteGenerator(null, 'automatic')).toThrow(/OPENAI_API_KEY/)
    // …and the other provider is unaffected: this is per-model, not a global readiness flag.
    expect(() => createNoteGenerator('claude-opus-5', 'automatic')).not.toThrow()

    process.env.OPENAI_API_KEY = FAKE_KEY
    delete process.env.ANTHROPIC_API_KEY
    expect(() => createNoteGenerator('claude-opus-5', 'automatic')).toThrow(/ANTHROPIC_API_KEY/)
    expect(() => createNoteGenerator(null, 'automatic')).not.toThrow()
  })

  it('reads both model names from the environment', async () => {
    process.env.MURMUR_NOTES_MODEL = 'gpt-5.6-terra'
    process.env.MURMUR_NOTES_MODEL_PREMIUM = 'claude-opus-5'
    const { createNoteGenerator, premiumModel } = await import('@/notes/factory')

    expect(createNoteGenerator(null, 'automatic').model).toBe('gpt-5.6-terra')
    expect(premiumModel()).toBe('claude-opus-5')
  })

  it('defaults the premium model to the frontier OpenAI model', async () => {
    // It was `claude-opus-5` until 2026-09-16. The second-opinion-from-another-vendor argument
    // that put it there is still available — see the override test below — but the default is now
    // the model the premium path was actually measured on.
    const { createNoteGenerator, premiumModel } = await import('@/notes/factory')

    expect(premiumModel()).toBe('gpt-6-astra')
    expect(createNoteGenerator(premiumModel(), 'premium')).toBeInstanceOf(OpenAINoteGenerator)
  })

  it('carries the path through to the generator, alongside but apart from the model', async () => {
    // The factory's job is to turn two independent facts off the job row into one client. It must
    // not derive either from the other — which is exactly what the two cases below would hide if
    // it did, since each pairs a path with a model the other path could equally be using.
    const { createNoteGenerator } = await import('@/notes/factory')

    const premium = createNoteGenerator('gpt-6-astra', 'premium')
    expect(premium).toBeInstanceOf(OpenAINoteGenerator)
    if (premium instanceof OpenAINoteGenerator) expect(premium.profile).toBe('premium')

    // The same model on the automatic path — legitimate, if an operator points
    // MURMUR_NOTES_MODEL at it — is still the automatic path.
    const automatic = createNoteGenerator('gpt-6-astra', 'automatic')
    if (automatic instanceof OpenAINoteGenerator) expect(automatic.profile).toBe('automatic')

    // …and a premium job that routed to the other provider is premium there too. Nothing about
    // the path is a property of the vendor.
    const claude = createNoteGenerator('claude-opus-5', 'premium')
    expect(claude).toBeInstanceOf(AnthropicNoteGenerator)
    if (claude instanceof AnthropicNoteGenerator) expect(claude.profile).toBe('premium')
  })

  it('lets an environment override move a path to the other provider entirely', async () => {
    // Neither the default nor the premium slot is welded to a provider: the model name decides.
    process.env.MURMUR_NOTES_MODEL = 'claude-haiku-4-5'
    process.env.MURMUR_NOTES_MODEL_PREMIUM = 'gpt-6-astra'
    const { createNoteGenerator, premiumModel } = await import('@/notes/factory')

    expect(createNoteGenerator(null, 'automatic')).toBeInstanceOf(AnthropicNoteGenerator)
    expect(createNoteGenerator(premiumModel(), 'premium')).toBeInstanceOf(OpenAINoteGenerator)
  })
})

describe('missingGeneratorConfig', () => {
  const original = { ...process.env }

  beforeEach(() => {
    process.env = { ...original }
    delete process.env.MURMUR_NOTES_MODEL
    delete process.env.MURMUR_NOTES_MODEL_PREMIUM
    delete process.env.ANTHROPIC_API_KEY
    delete process.env.OPENAI_API_KEY
  })
  afterEach(() => { process.env = { ...original } })

  it('names the default path\'s key, without claiming a job to find out', async () => {
    const { missingGeneratorConfig } = await import('@/notes/factory')

    // A whole sentence, because the two faults this reports need different ones — see the
    // unroutable-model tests below. The variable is named; a key's value never is. This string
    // is what the job endpoint puts in its 503 verbatim, so the route does not have to guess at
    // grammar that only fits one of the two cases.
    expect(missingGeneratorConfig()).toBe('OPENAI_API_KEY is not set')

    process.env.OPENAI_API_KEY = FAKE_KEY
    expect(missingGeneratorConfig()).toBeNull()
  })

  it('answers per provider when asked about a specific model', async () => {
    process.env.OPENAI_API_KEY = FAKE_KEY
    const { missingGeneratorConfig } = await import('@/notes/factory')

    expect(missingGeneratorConfig('gpt-5.6-luna')).toBeNull()
    expect(missingGeneratorConfig('claude-opus-5')).toBe('ANTHROPIC_API_KEY is not set')
  })

  it('never puts a key\'s value in what it returns', async () => {
    process.env.OPENAI_API_KEY = FAKE_KEY
    const { missingGeneratorConfig } = await import('@/notes/factory')

    // The whole point of this function talking in sentences is that the sentence gets stored in
    // `note_jobs.last_error` and returned to the device. It names variables; it quotes model
    // names, which are not secrets; it must never quote the thing in the variable.
    expect(missingGeneratorConfig('claude-opus-5')).not.toContain(FAKE_KEY)
    process.env.MURMUR_NOTES_MODEL_PREMIUM = 'llama-3-70b'
    expect(missingGeneratorConfig('llama-3-70b')).not.toContain(FAKE_KEY)
  })

  it('calls an OpenAI-only deployment ready, because the automatic pass genuinely works', async () => {
    // A legitimate way to run this: every recording gets notes, regenerate is unavailable.
    // Reporting "not configured" here would switch off the working path to protest about the
    // other one — and the drain endpoints would 503 with a queue full of work they could do.
    process.env.OPENAI_API_KEY = FAKE_KEY
    const { missingGeneratorConfig } = await import('@/notes/factory')

    expect(missingGeneratorConfig()).toBeNull()
  })

  it('names the *default* provider when both keys are missing', async () => {
    // Not "whichever is listed first": the automatic pass is what is blocked for every recording,
    // so that is the variable worth naming, and it follows MURMUR_NOTES_MODEL.
    const { missingGeneratorConfig } = await import('@/notes/factory')
    expect(missingGeneratorConfig()).toBe('OPENAI_API_KEY is not set')

    process.env.MURMUR_NOTES_MODEL = 'claude-sonnet-5'
    expect(missingGeneratorConfig()).toBe('ANTHROPIC_API_KEY is not set')
  })

  it('reports an unroutable model as a configuration fault in its own right', async () => {
    process.env.ANTHROPIC_API_KEY = FAKE_KEY
    process.env.OPENAI_API_KEY = FAKE_KEY
    process.env.MURMUR_NOTES_MODEL = 'llama-3-70b'
    const { missingGeneratorConfig } = await import('@/notes/factory')

    // Both keys are set, so "a key is missing" would be a lie that sends the operator to the
    // wrong dashboard. Name the variable that is actually wrong, and quote the value, which is a
    // model name rather than a secret and is the thing they have to find in the field.
    const missing = missingGeneratorConfig()
    expect(missing).toContain('MURMUR_NOTES_MODEL')
    expect(missing).toContain('llama-3-70b')
    // Not "is not set": the variable *is* set. Appending that at the call site is what used to
    // make this sentence say the opposite of the truth.
    expect(missing).not.toContain('is not set')
  })

  it('blames the variable that actually holds the unroutable model', async () => {
    // The bug this replaced hardcoded MURMUR_NOTES_MODEL regardless of provenance, so a broken
    // premium pin sent the operator to a field that was very probably correct and left the
    // broken one unmentioned.
    process.env.ANTHROPIC_API_KEY = FAKE_KEY
    process.env.OPENAI_API_KEY = FAKE_KEY
    process.env.MURMUR_NOTES_MODEL = 'gpt-5.6-luna'          // fine
    process.env.MURMUR_NOTES_MODEL_PREMIUM = 'llama-3-70b'   // broken
    const { missingGeneratorConfig, premiumModel } = await import('@/notes/factory')

    // The automatic path is genuinely ready, and must still say so.
    expect(missingGeneratorConfig()).toBeNull()

    const missing = missingGeneratorConfig(premiumModel())
    expect(missing).toContain('MURMUR_NOTES_MODEL_PREMIUM')
    expect(missing).toContain('llama-3-70b')
  })

  it('says so plainly when the unroutable model came from the job row, not a variable', async () => {
    // A regenerate queued under one configuration, run under another: the pinned model matches
    // neither variable, so there is no field to send anyone to. Guessing at one would be worse
    // than admitting it.
    process.env.ANTHROPIC_API_KEY = FAKE_KEY
    process.env.OPENAI_API_KEY = FAKE_KEY
    const { missingGeneratorConfig } = await import('@/notes/factory')

    const missing = missingGeneratorConfig('llama-3-70b')
    expect(missing).toContain('pinned on this job')
    expect(missing).toContain('llama-3-70b')
    expect(missing).not.toContain('MURMUR_NOTES_MODEL')
  })
})
