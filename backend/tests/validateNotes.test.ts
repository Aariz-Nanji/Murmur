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
