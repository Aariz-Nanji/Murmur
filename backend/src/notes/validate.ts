import type {
  NoteSections, OutlineItem, ActionItem, Definition, ExamQuestion,
} from '@/db/types'

export type Validated<T> = { ok: true; value: T } | { ok: false; error: string }

/**
 * Check what the model returned before it reaches the database.
 *
 * Structured outputs make the shape very likely correct, but "very likely" is not a guarantee
 * worth betting a rendered screen on: the schema is enforced by the provider, not by us, and a
 * provider change or a fallback model could hand back something else. Validating by hand — the
 * same choice `parseCapturePayload` makes for device input — keeps the dependency list short
 * and the failure messages specific.
 *
 * Malformed *entries* are dropped rather than failing the whole note: losing one bad definition
 * is better than losing an entire lecture's notes.
 */
export function validateNoteSections(input: unknown): Validated<NoteSections> {
  if (typeof input !== 'object' || input === null || Array.isArray(input)) {
    return { ok: false, error: 'model output was not a JSON object' }
  }
  const body = input as Record<string, unknown>

  const sections: NoteSections = {}

  const summary = text(body.summary)
  if (summary) sections.summary = summary

  const keyPoints = list(body.keyPoints, text)
  if (keyPoints.length) sections.keyPoints = keyPoints

  const outline = list(body.outline, (value): OutlineItem | undefined => {
    const item = object(value)
    const heading = item && text(item.heading)
    if (!item || !heading) return undefined
    const points = list(item.points, text)
    const startMs = offsetMs(item.startMs)
    return { heading, points, ...(startMs === undefined ? {} : { startMs }) }
  })
  if (outline.length) sections.outline = outline

  const actionItems = list(body.actionItems, (value): ActionItem | undefined => {
    const item = object(value)
    const itemText = item && text(item.text)
    if (!item || !itemText) return undefined
    const owner = text(item.owner)
    const dueDate = text(item.dueDate)
    return { text: itemText, ...(owner ? { owner } : {}), ...(dueDate ? { dueDate } : {}) }
  })
  if (actionItems.length) sections.actionItems = actionItems

  const definitions = list(body.definitions, (value): Definition | undefined => {
    const item = object(value)
    const term = item && text(item.term)
    const definition = item && text(item.definition)
    return term && definition ? { term, definition } : undefined
  })
  if (definitions.length) sections.definitions = definitions

  const examQuestions = list(body.examQuestions, (value): ExamQuestion | undefined => {
    const item = object(value)
    const question = item && text(item.question)
    const answer = item && text(item.answer)
    return question && answer ? { question, answer } : undefined
  })
  if (examQuestions.length) sections.examQuestions = examQuestions

  // --- subject sections ----------------------------------------------------
  //
  // Every one of these is dropped when empty, exactly as the sections above are, so a note
  // generated under one subject never carries another subject's empty headings — and a note
  // generated with no subject at all comes out of here byte-for-byte as it did before subjects
  // existed, because none of these keys will be present in the model's output.
  //
  // What is *required* within each record is the field without which the entry is not worth
  // storing, and it is a judgement per section rather than "all of them": the schema makes every
  // property required, so a speaker who named no conditions for a rule produces `conditions: ""`,
  // and dropping the whole rule over that would lose the rule. The exception is `techniques`,
  // where the design says a device with nothing said about its effect earns nothing — so a
  // technique missing its effect is dropped rather than stored as a bare device name.

  assign(sections, 'results', records(body.results, (get) => {
    const statement = get('statement')
    return statement
      ? { statement, ...pick(get, 'name', 'conditions') }
      : undefined
  }))

  assign(sections, 'workedExamples', records(body.workedExamples, (get, item) => {
    const problem = get('problem')
    return problem
      ? { problem, steps: list(item.steps, text), ...pick(get, 'answer') }
      : undefined
  }))

  assign(sections, 'watchOut', list(body.watchOut, text))

  assign(sections, 'equations', records(body.equations, (get) => {
    const equation = get('equation')
    return equation
      ? { equation, ...pick(get, 'name', 'symbols', 'appliesWhen') }
      : undefined
  }))

  assign(sections, 'misconceptions', records(body.misconceptions, (get) => {
    const claim = get('claim')
    const correction = get('correction')
    // Both, because either alone is actively misleading: a wrong belief with no correction is a
    // wrong belief in the user's notes.
    return claim && correction ? { claim, correction } : undefined
  }))

  assign(sections, 'chronology', records(body.chronology, (get) => {
    const event = get('event')
    return event ? { event, ...pick(get, 'date') } : undefined
  }))

  assign(sections, 'causeEffect', records(body.causeEffect, (get) => {
    const cause = get('cause')
    const consequence = get('consequence')
    return cause && consequence ? { cause, consequence, ...pick(get, 'link') } : undefined
  }))

  assign(sections, 'interpretations', records(body.interpretations, (get, item) => {
    const question = get('question')
    return question ? { question, positions: list(item.positions, text) } : undefined
  }))

  assign(sections, 'figures', records(body.figures, (get) => {
    const name = get('name')
    const did = get('did')
    return name && did ? { name, did } : undefined
  }))

  assign(sections, 'quotations', records(body.quotations, (get) => {
    const quoted = get('text')
    return quoted ? { text: quoted, ...pick(get, 'source', 'shows') } : undefined
  }))

  assign(sections, 'themes', list(body.themes, text))

  assign(sections, 'techniques', records(body.techniques, (get) => {
    const device = get('device')
    const effect = get('effect')
    return device && effect ? { device, effect, ...pick(get, 'example') } : undefined
  }))

  assign(sections, 'essayAngles', records(body.essayAngles, (get, item) => {
    const argument = get('argument')
    return argument ? { argument, evidence: list(item.evidence, text) } : undefined
  }))

  assign(sections, 'diagrams', records(body.diagrams, (get, item) => {
    const title = get('title')
    return title
      ? { title, curves: list(item.curves, text), ...pick(get, 'axes', 'shift') }
      : undefined
  }))

  assign(sections, 'reasoningChains', records(body.reasoningChains, (get, item) => {
    const conclusion = get('conclusion')
    return conclusion
      ? { conclusion, steps: list(item.steps, text), ...pick(get, 'premise') }
      : undefined
  }))

  assign(sections, 'realExamples', records(body.realExamples, (get) => {
    const example = get('example')
    return example ? { example, ...pick(get, 'relevance') } : undefined
  }))

  assign(sections, 'algorithms', records(body.algorithms, (get, item) => {
    const name = get('name')
    return name ? { name, steps: list(item.steps, text), ...pick(get, 'idea') } : undefined
  }))

  assign(sections, 'codeSnippets', records(body.codeSnippets, (get) => {
    const code = get('code')
    return code ? { code, ...pick(get, 'language', 'purpose') } : undefined
  }))

  assign(sections, 'complexity', records(body.complexity, (get) => {
    const of = get('of')
    return of ? { of, ...pick(get, 'time', 'space', 'why') } : undefined
  }))

  assign(sections, 'tradeOffs', records(body.tradeOffs, (get) => {
    const choice = get('choice')
    return choice ? { choice, ...pick(get, 'useWhen', 'avoidWhen') } : undefined
  }))

  if (Object.keys(sections).length === 0) {
    return { ok: false, error: 'model returned no usable sections' }
  }
  return { ok: true, value: sections }
}

export function validateChunkSummary(
  input: unknown,
): Validated<{ summary: string; points: string[] }> {
  const body = object(input)
  const summary = body && text(body.summary)
  if (!body || !summary) {
    return { ok: false, error: 'chunk summary was empty' }
  }
  return { ok: true, value: { summary, points: list(body.points, text) } }
}

// --- helpers ---------------------------------------------------------------

/**
 * Set a section, but only when there is something in it.
 *
 * The rule the sections above follow by hand, written once so nineteen more of them cannot each
 * forget it. An empty array stored here is not harmless: the client draws a section per key, so
 * `misconceptions: []` becomes a heading with nothing under it on a lecture that simply had no
 * misconceptions in it.
 *
 * Typed against `NoteSections` rather than `Record<string, unknown>`, so a key that is not a
 * section, or a value of the wrong element type, fails `pnpm typecheck` rather than being written
 * into a `jsonb` column that will accept anything.
 */
function assign<K extends keyof NoteSections>(
  sections: NoteSections, key: K, values: NonNullable<NoteSections[K]>,
): void {
  if (Array.isArray(values) ? values.length : values) sections[key] = values
}

/**
 * Map the entries of an untrusted array through a builder that reads trimmed string fields off
 * each one, dropping whatever it cannot build.
 *
 * `get` returns `undefined` for a blank or absent field, so a builder decides which of its fields
 * are load-bearing by testing them and which are optional by passing them to `pick`. The raw item
 * comes through as a second argument for the sections that also carry a nested list.
 *
 * Dropping a malformed entry rather than failing the note is the policy the whole of this module
 * follows: losing one bad quotation beats losing a lecture's notes.
 */
function records<T>(
  value: unknown,
  build: (get: (key: string) => string | undefined, item: Record<string, unknown>) => T | undefined,
): T[] {
  return list(value, (candidate) => {
    const item = object(candidate)
    return item ? build((key) => text(item[key]), item) : undefined
  })
}

/**
 * The optional string fields of a record, omitted when blank rather than stored as `''`.
 *
 * Omission matters on the way back out: the iOS client can render "no conditions were given" only
 * if the key is missing, whereas an empty string draws as a label with nothing after it. This is
 * the same shape `actionItems` uses for `owner` and `dueDate` above.
 */
function pick(
  get: (key: string) => string | undefined, ...keys: string[]
): Record<string, string> {
  const out: Record<string, string> = {}
  for (const key of keys) {
    const value = get(key)
    if (value) out[key] = value
  }
  return out
}

function object(value: unknown): Record<string, unknown> | undefined {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined
}

/** Trimmed string, or `undefined` for anything blank or not a string. */
function text(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined
  const trimmed = value.trim()
  return trimmed || undefined
}

/**
 * A millisecond offset into the recording, or `undefined` for anything a client cannot use.
 *
 * `Number.isInteger` alone is too permissive in both directions. `Number.isInteger(1e21)` is
 * true, so an out-of-range value would be stored in `notes.sections` and serialised back as
 * `1e+21`; the iOS client decodes `OutlineItem.startMs` as `Int?`, and a *present* number it
 * cannot represent makes `decodeIfPresent` **throw** rather than return nil — so the whole
 * capture fetch fails and the detail screen shows its error state with no notes and no
 * transcript at all. Dropping one timestamp is a far smaller loss. A negative offset is
 * meaningless as a position in a recording, so it is dropped too.
 */
function offsetMs(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
    ? value
    : undefined
}

function list<T>(value: unknown, map: (item: unknown) => T | undefined): T[] {
  if (!Array.isArray(value)) return []
  const out: T[] = []
  for (const item of value) {
    const mapped = map(item)
    if (mapped !== undefined) out.push(mapped)
  }
  return out
}
