import { describe, it, expect } from 'vitest'
import { describeNoteFailure, NOTE_FAILURE_MESSAGES } from '@/notes/failure'

const MESSAGES = Object.values(NOTE_FAILURE_MESSAGES) as string[]

describe('describeNoteFailure', () => {
  it('says nothing about a job that has not failed', () => {
    for (const status of ['pending', 'running', 'done']) {
      // `last_error` outlives a retry that was later recovered from — `advanceJob` only clears
      // it on a *successful* step — so keying off its presence rather than off the status would
      // report a failure to a user whose notes are on their way.
      expect(describeNoteFailure({ status, lastError: 'a blip' })).toBeNull()
    }
  })

  it('says nothing when there is no job at all', () => {
    expect(describeNoteFailure(null)).toBeNull()
    expect(describeNoteFailure(undefined)).toBeNull()
  })

  it('tells a user whose deployment has no key that it is not their recording', () => {
    // The one category where "try again" is wrong advice until somebody sets a variable — and
    // the one where the user most needs to be told it is not their fault.
    for (const raw of [
      'ANTHROPIC_API_KEY is not set',
      'OPENAI_API_KEY is not set',
      'no provider handles the model "llama-3-70b"',
    ]) {
      expect(describeNoteFailure({ status: 'failed', lastError: raw }))
        .toBe(NOTE_FAILURE_MESSAGES.notConfigured)
    }
  })

  it('points a refusal at the remedy that actually exists', () => {
    // A refusal is non-retryable on the provider that produced it, and regeneration runs on a
    // different provider — so "try a different model" is a real suggestion here and nowhere else.
    expect(describeNoteFailure({ status: 'failed', lastError: 'declined (safety)' }))
      .toBe(NOTE_FAILURE_MESSAGES.declined)
  })

  it('distinguishes an empty recording from a missing one', () => {
    expect(describeNoteFailure({ status: 'failed', lastError: 'transcript is empty' }))
      .toBe(NOTE_FAILURE_MESSAGES.emptyTranscript)
    expect(describeNoteFailure({
      status: 'failed', lastError: 'capture or transcript is missing',
    })).toBe(NOTE_FAILURE_MESSAGES.missingTranscript)
  })

  it('falls back to something true rather than guessing', () => {
    for (const raw of [
      'response failed (server_error)',
      'reply was not valid JSON',
      '529 Overloaded',
      null,
      '',
    ]) {
      expect(describeNoteFailure({ status: 'failed', lastError: raw }))
        .toBe(NOTE_FAILURE_MESSAGES.unknown)
    }
  })

  it('never returns anything but one of its own sentences', () => {
    // The security property, and the reason this function classifies instead of forwarding.
    // `last_error` is assembled from provider SDK messages — `describe()` in notes/job.ts
    // truncates it and strips key-shaped substrings, but that is a backstop, not a licence, and
    // it only knows one key shape. Anything that reaches a device has to come from the closed
    // set above, whatever arrives here.
    const hostile = [
      'Incorrect API key provided: sk-abcd1234567890wxyz',
      'x-api-key: sk-ant-api03-THIS-IS-A-SECRET',
      'Bearer mk_live_0123456789abcdef',
      'postgres://user:hunter2@db.example.com:5432/murmur',
      '<script>alert(1)</script>',
      'a'.repeat(10_000),
    ]

    for (const lastError of hostile) {
      const message = describeNoteFailure({ status: 'failed', lastError })
      expect(MESSAGES, `for ${lastError.slice(0, 40)}`).toContain(message)
      // Belt as well as braces: no fragment of the input survives into the output.
      expect(message).not.toContain('sk-')
      expect(message).not.toContain('mk_')
      expect(message).not.toContain('hunter2')
      expect(message).not.toContain('<script>')
    }
  })

  it('never returns an empty string, so a caller can treat non-null as "there is something to say"', () => {
    for (const message of MESSAGES) expect(message.length).toBeGreaterThan(20)
  })
})
