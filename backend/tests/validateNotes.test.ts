import { describe, it, expect } from 'vitest'
import { validateNoteSections, validateChunkSummary } from '@/notes/validate'

describe('validateNoteSections', () => {
  it('accepts a full lecture payload', () => {
    const result = validateNoteSections({
      summary: 'A lecture about cells.',
      keyPoints: ['Mitochondria make ATP'],
      outline: [{ heading: 'Intro', points: ['What cells are'], startMs: 0 }],
      actionItems: [{ text: 'Read chapter 4', owner: '', dueDate: 'Friday' }],
      definitions: [{ term: 'ATP', definition: 'Adenosine triphosphate.' }],
      examQuestions: [{ question: 'What makes ATP?', answer: 'Mitochondria.' }],
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.summary).toBe('A lecture about cells.')
    expect(result.value.outline?.[0].startMs).toBe(0)
    // An empty owner means "not stated", so it is dropped rather than stored as "".
    expect(result.value.actionItems?.[0].owner).toBeUndefined()
    expect(result.value.actionItems?.[0].dueDate).toBe('Friday')
  })

  it('drops empty sections instead of storing empty arrays', () => {
    const result = validateNoteSections({
      summary: 'Short.', keyPoints: [], outline: [],
      actionItems: [], definitions: [], examQuestions: [],
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.keyPoints).toBeUndefined()
    expect(result.value.outline).toBeUndefined()
    expect(result.value.examQuestions).toBeUndefined()
  })

  it('rejects a payload with nothing usable in it', () => {
    const result = validateNoteSections({ summary: '   ', keyPoints: [] })
    expect(result.ok).toBe(false)
  })

  it('rejects a non-object', () => {
    expect(validateNoteSections('notes!').ok).toBe(false)
    expect(validateNoteSections(null).ok).toBe(false)
    expect(validateNoteSections([]).ok).toBe(false)
  })

  it('discards malformed entries but keeps the good ones', () => {
    const result = validateNoteSections({
      summary: 'Fine.',
      keyPoints: ['good', 42, null, 'also good'],
      definitions: [{ term: 'A', definition: 'ok' }, { term: 'B' }, 'nope'],
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.keyPoints).toEqual(['good', 'also good'])
    expect(result.value.definitions).toEqual([{ term: 'A', definition: 'ok' }])
  })

  it('drops a startMs the client cannot decode, keeping the rest of the item', () => {
    // `Number.isInteger(1e21)` is true, so a naive integer check stores it and serialises it
    // back as `1e+21`. iOS decodes `OutlineItem.startMs` as `Int?`, and a *present* number it
    // cannot represent makes `decodeIfPresent` throw — failing the whole capture fetch, so the
    // detail screen shows its error state with no notes and no transcript. Losing one timestamp
    // is far cheaper. Negative offsets are meaningless as a position in a recording.
    const unusable = [1e21, -1, -0.5, Number.MAX_VALUE, Number.MAX_SAFE_INTEGER + 2, 1.5, Infinity, NaN]

    for (const startMs of unusable) {
      const result = validateNoteSections({
        summary: 'Fine.',
        outline: [{ heading: 'H', points: ['p'], startMs }],
      })

      expect(result.ok).toBe(true)
      if (!result.ok) return
      expect(result.value.outline?.[0].startMs, `startMs ${startMs}`).toBeUndefined()
      expect(result.value.outline?.[0].heading).toBe('H')
    }
  })

  it('keeps a startMs at the edge of what a client can represent', () => {
    for (const startMs of [0, 1, 5_400_000, Number.MAX_SAFE_INTEGER]) {
      const result = validateNoteSections({
        summary: 'Fine.',
        outline: [{ heading: 'H', points: ['p'], startMs }],
      })

      expect(result.ok).toBe(true)
      if (!result.ok) return
      expect(result.value.outline?.[0].startMs).toBe(startMs)
    }
  })

  it('coerces a non-integer startMs to undefined rather than storing NaN', () => {
    const result = validateNoteSections({
      summary: 'Fine.',
      outline: [{ heading: 'H', points: ['p'], startMs: 'soon' }],
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.outline?.[0].startMs).toBeUndefined()
    expect(result.value.outline?.[0].heading).toBe('H')
  })
})

describe('validateChunkSummary', () => {
  it('accepts a well-formed summary', () => {
    const result = validateChunkSummary({ summary: 'Said things.', points: ['a', 'b'] })
    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.points).toEqual(['a', 'b'])
  })

  it('rejects a summary with no prose', () => {
    expect(validateChunkSummary({ summary: '', points: ['a'] }).ok).toBe(false)
  })
})
