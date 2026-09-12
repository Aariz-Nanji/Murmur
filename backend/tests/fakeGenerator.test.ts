import { describe, it, expect } from 'vitest'
import { FakeNoteGenerator } from '@/notes/fake'
import { GenerationError } from '@/notes/generator'

const chunk = { index: 0, startMs: 0, endMs: 1000, text: '[0] Some words.' }

describe('FakeNoteGenerator', () => {
  it('produces deterministic output derived from its input', async () => {
    const gen = new FakeNoteGenerator()
    const a = await gen.singlePass('lecture', chunk, [])
    const b = await gen.singlePass('lecture', chunk, [])
    expect(a).toEqual(b)
    expect(a.summary).toContain('Some words.')
  })

  it('records every call so tests can assert how many model calls a job made', async () => {
    const gen = new FakeNoteGenerator()
    await gen.summariseChunk(chunk, [])
    await gen.synthesise('lecture', [], [])
    expect(gen.calls).toEqual(['summariseChunk:0', 'synthesise:lecture'])
  })

  it('fails the configured number of times, then succeeds', async () => {
    const gen = new FakeNoteGenerator({
      failWith: new GenerationError('overloaded', true),
      failTimes: 2,
    })

    await expect(gen.singlePass('lecture', chunk, [])).rejects.toThrow('overloaded')
    await expect(gen.singlePass('lecture', chunk, [])).rejects.toThrow('overloaded')
    await expect(gen.singlePass('lecture', chunk, [])).resolves.toBeDefined()
  })

  it('fails forever when failTimes is omitted', async () => {
    const gen = new FakeNoteGenerator({ failWith: new GenerationError('refused', false) })
    await expect(gen.singlePass('lecture', chunk, [])).rejects.toThrow('refused')
    await expect(gen.singlePass('lecture', chunk, [])).rejects.toThrow('refused')
  })
})

describe('GenerationError', () => {
  it('carries whether retrying could plausibly help', () => {
    expect(new GenerationError('503', true).retryable).toBe(true)
    expect(new GenerationError('refusal', false).retryable).toBe(false)
  })
})
