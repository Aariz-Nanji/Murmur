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

describe('validateNoteSections on subject sections', () => {
  /**
   * One payload carrying every section any subject can produce, as a provider would send it:
   * every property present, because the schema makes them all required.
   *
   * Written out in full rather than generated, and that is the point of it. The validator names
   * each field of each record by hand; a key spelled `conditons` there would silently drop the
   * field forever, and nothing else in the suite would notice, because the section would still be
   * present and still be non-empty.
   */
  const full = {
    summary: 'A lecture.',
    results: [{ name: 'Pythagoras', statement: 'a² + b² = c²', conditions: 'right-angled only' }],
    workedExamples: [{ problem: 'Solve x² = 9', steps: ['x = ±3'], answer: 'x = ±3' }],
    watchOut: ['The negative root is easy to lose.'],
    equations: [{ name: 'Ohm', equation: 'V = IR', symbols: 'V volts', appliesWhen: 'ohmic' }],
    misconceptions: [{ claim: 'Current is used up.', correction: 'It is conserved.' }],
    chronology: [{ date: '1914', event: 'War begins.' }],
    causeEffect: [{ cause: 'Alliances', consequence: 'Escalation', link: 'obligations' }],
    interpretations: [{ question: 'Who is to blame?', positions: ['Fischer: Germany'] }],
    figures: [{ name: 'Bismarck', did: 'Unified Germany.' }],
    quotations: [{ text: 'Out, damned spot', source: 'Macbeth V.i', shows: 'her guilt' }],
    themes: ['Guilt corrodes.'],
    techniques: [{ device: 'Sibilance', example: 'snakes', effect: 'menace' }],
    essayAngles: [{ argument: 'Guilt is the real punishment.', evidence: ['Out, damned spot'] }],
    diagrams: [{ title: 'Supply and demand', axes: 'P against Q', curves: ['S', 'D'], shift: 'S left' }],
    reasoningChains: [{ premise: 'Rates rise', steps: ['borrowing costs rise'], conclusion: 'investment falls' }],
    realExamples: [{ example: 'UK 2022', relevance: 'inflation shock' }],
    algorithms: [{ name: 'Mergesort', idea: 'divide and conquer', steps: ['split', 'merge'] }],
    codeSnippets: [{ language: 'python', code: 'def f(x):\n    return x', purpose: 'identity' }],
    complexity: [{ of: 'Mergesort', time: 'O(n log n)', space: 'O(n)', why: 'the merge buffer' }],
    tradeOffs: [{ choice: 'Mergesort', useWhen: 'stability matters', avoidWhen: 'memory is tight' }],
  }

  it('carries every field of every subject section through unchanged', () => {
    const result = validateNoteSections(full)
    expect(result.ok).toBe(true)
    if (!result.ok) return

    // Compared against the input wholesale, so a dropped or renamed field fails here rather than
    // being missed by a spot check on one property per section.
    expect(result.value).toEqual(full)
  })

  it('drops an empty subject section rather than storing an empty array', () => {
    // The schema makes every property required, so a lecture with no misconceptions in it arrives
    // as `misconceptions: []`. Stored, that draws on the phone as a heading with nothing under it
    // — which is exactly the "template became a quota" failure, rendered.
    const result = validateNoteSections({
      summary: 'A lecture.',
      results: [], workedExamples: [], watchOut: [], equations: [], misconceptions: [],
      chronology: [], causeEffect: [], interpretations: [], figures: [], quotations: [],
      themes: [], techniques: [], essayAngles: [], diagrams: [], reasoningChains: [],
      realExamples: [], algorithms: [], codeSnippets: [], complexity: [], tradeOffs: [],
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value).toEqual({ summary: 'A lecture.' })
  })

  it('omits an optional field the speaker never supplied, rather than storing ""', () => {
    // "No conditions were stated" has to be tellable from "the conditions are the empty string",
    // because the client can only render the first if the key is absent. Same shape `actionItems`
    // already uses for `owner`.
    const result = validateNoteSections({
      summary: 'A lecture.',
      results: [{ name: '', statement: 'x > 0', conditions: '   ' }],
      quotations: [{ text: 'Out, damned spot', source: '', shows: '' }],
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.results).toEqual([{ statement: 'x > 0' }])
    expect(result.value.quotations).toEqual([{ text: 'Out, damned spot' }])
  })

  it('drops an entry whose load-bearing field is missing, keeping the rest', () => {
    // Malformed *entries* are dropped rather than failing the note, as everywhere else here:
    // losing one bad quotation beats losing a lecture's notes.
    const result = validateNoteSections({
      summary: 'A lecture.',
      results: [{ name: 'Named but empty', statement: '', conditions: 'x > 0' }, { statement: 'y > 0' }],
      // The design's own rule: a device with nothing said about its effect earns nothing, so it
      // is not stored as a bare device name either.
      techniques: [
        { device: 'Sibilance', example: 'snakes', effect: '' },
        { device: 'Caesura', example: '—', effect: 'a pause that lands' },
      ],
    })

    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value.results).toEqual([{ statement: 'y > 0' }])
    expect(result.value.techniques).toEqual([
      { device: 'Caesura', example: '—', effect: 'a pause that lands' },
    ])
  })

  it('keeps a note written before subjects existed exactly as it was', () => {
    // Every row already in `notes` was written to the old shape, and `notes` is append-only, so
    // those rows are read back and rendered for as long as they live. Adding sections must not
    // have made any of them invalid or changed what comes out.
    const stored = {
      summary: 'A lecture about cells.',
      keyPoints: ['Mitochondria make ATP'],
      outline: [{ heading: 'Intro', points: ['What cells are'], startMs: 0 }],
      definitions: [{ term: 'ATP', definition: 'Adenosine triphosphate.' }],
    }
    const result = validateNoteSections(stored)
    expect(result.ok).toBe(true)
    if (!result.ok) return
    expect(result.value).toEqual(stored)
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
