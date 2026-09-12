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
    const startMs = Number.isInteger(item.startMs) ? (item.startMs as number) : undefined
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

function list<T>(value: unknown, map: (item: unknown) => T | undefined): T[] {
  if (!Array.isArray(value)) return []
  const out: T[] = []
  for (const item of value) {
    const mapped = map(item)
    if (mapped !== undefined) out.push(mapped)
  }
  return out
}
