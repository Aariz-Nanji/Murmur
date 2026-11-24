import { createHash } from 'node:crypto'
import type { NoteSections } from '@/db/types'
import { derivedHeading, orderedSectionKeys, sectionFieldOrder, sectionHeading } from '@/export/sections'

/**
 * Everything one exported Doc is made from, gathered by the caller.
 *
 * **The caller chooses the note**, the latest by `generated_at` then `id`, and passes it in. The
 * renderer takes no database and makes no choice, so it is a pure function of this value: that is
 * what lets `contentHash` say "nothing changed" and skip a Drive write.
 */
export type RenderInput = {
  capture: {
    id: string
    title: string
    type: string
    startedAt: Date
    durationSeconds: number
    status: string
  }
  folder: { name: string; subject: string | null } | null
  note: { id: string; sections: NoteSections; model: string; generatedAt: Date } | null
  transcript: string | null
  includeTranscript: boolean
  /** IANA zone from the export request. Dates in the Doc are the user's, not the server's. */
  timeZone: string
}

const MONTHS = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
]

type Parts = { year: number; month: number; day: number; hour: number; minute: number }

/**
 * The wall-clock fields of `at` in `timeZone`.
 *
 * Numeric parts only, with month names from the table above, so the output does not depend on
 * which locale data the Node build carries. An unknown zone falls back to UTC rather than
 * throwing: the request validator rejects bad zones before a run exists, and a renderer that
 * threw half-way through a run would fail an item for something no retry can fix.
 */
function partsIn(at: Date, timeZone: string): Parts {
  let fmt: Intl.DateTimeFormat
  try {
    fmt = new Intl.DateTimeFormat('en-US', {
      timeZone, year: 'numeric', month: 'numeric', day: 'numeric',
      hour: 'numeric', minute: 'numeric', hourCycle: 'h23',
    })
  } catch {
    fmt = new Intl.DateTimeFormat('en-US', {
      timeZone: 'UTC', year: 'numeric', month: 'numeric', day: 'numeric',
      hour: 'numeric', minute: 'numeric', hourCycle: 'h23',
    })
  }
  const get = (type: string) => Number(fmt.formatToParts(at).find((p) => p.type === type)?.value ?? 0)
  return { year: get('year'), month: get('month'), day: get('day'), hour: get('hour') % 24, minute: get('minute') }
}

const pad = (n: number) => String(n).padStart(2, '0')
const isoDate = (p: Parts) => `${p.year}-${pad(p.month)}-${pad(p.day)}`
const longDate = (p: Parts) => `${p.day} ${MONTHS[p.month - 1]} ${p.year}`

/** "52 min", "1 h 5 min", "45 s". Words a reader expects, not a clock face. */
function formatDuration(seconds: number): string {
  if (seconds < 60) return `${Math.max(0, Math.round(seconds))} s`
  const minutes = Math.round(seconds / 60)
  const h = Math.floor(minutes / 60)
  const m = minutes % 60
  if (h === 0) return `${m} min`
  return m === 0 ? `${h} h` : `${h} h ${m} min`
}

/** `computer_science` → `Computer science`. The subject enum is snake_case on the wire. */
function subjectLabel(subject: string): string {
  const words = subject.replace(/_/g, ' ')
  return words.slice(0, 1).toUpperCase() + words.slice(1)
}

function escapeHtml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;')
}

function displayTitle(i: RenderInput): string {
  const t = i.capture.title.trim()
  if (t) return t
  return i.capture.type === 'meeting' ? 'Untitled meeting' : 'Untitled lecture'
}

/**
 * `2026-09-18 — Rates of reaction`. The date leads so a NotebookLM citation names the lecture, and
 * it is the start in the user's zone because a lecture at 23:30 in New York is on the 18th to the
 * person who sat in it, whatever UTC says.
 */
export function docName(i: RenderInput): string {
  return `${isoDate(partsIn(i.capture.startedAt, i.timeZone))} — ${displayTitle(i)}`
}

const isNonEmptyString = (v: unknown): v is string => typeof v === 'string' && v.trim() !== ''
const isStringArray = (v: unknown): v is string[] =>
  Array.isArray(v) && v.every((x) => typeof x === 'string')

const listOf = (items: string[], ordered = false): string[] => {
  const kept = items.filter(isNonEmptyString)
  if (kept.length === 0) return []
  const tag = ordered ? 'ol' : 'ul'
  return [`<${tag}>`, ...kept.map((x) => `<li>${escapeHtml(x)}</li>`), `</${tag}>`]
}

const paragraphs = (text: string): string[] =>
  text.split(/\n+/).filter(isNonEmptyString).map((p) => `<p>${escapeHtml(p)}</p>`)

/**
 * One record of a subject section: its leading field as a sub-heading and every other field
 * labelled, the shape the Mac's record card draws.
 *
 * The leading field is the one that identifies the record — a name, a term, a problem — so it
 * loses its label, as on screen. `code` never leads, because a heading is the wrong place for a
 * program. Absent and empty fields are omitted rather than drawn as an empty label. Fields the
 * catalogue does not order follow in alphabetical order, so the bytes never depend on JSON key
 * order.
 */
function renderRecord(sectionKey: string, item: Record<string, unknown>): string[] {
  const ordered = sectionFieldOrder(sectionKey)
  const extra = Object.keys(item).filter((k) => !ordered.includes(k)).sort()
  const fields = [...ordered, ...extra].filter((k) => {
    const v = item[k]
    return isNonEmptyString(v) || (isStringArray(v) && v.some(isNonEmptyString))
      || typeof v === 'number'
  })
  if (fields.length === 0) return []

  const out: string[] = []
  let rest = fields
  const lead = fields[0]
  if (lead !== 'code' && isNonEmptyString(item[lead])) {
    out.push(`<h3>${escapeHtml(item[lead] as string)}</h3>`)
    rest = fields.slice(1)
  }
  for (const k of rest) {
    const v = item[k]
    const label = `<b>${escapeHtml(derivedHeading(k))}:</b>`
    if (k === 'code' && typeof v === 'string') {
      out.push(`<p>${label}</p>`, `<pre>${escapeHtml(v)}</pre>`)
    } else if (isStringArray(v)) {
      // Steps are a sequence; positions, curves and evidence are a set.
      out.push(`<p>${label}</p>`, ...listOf(v, k === 'steps'))
    } else {
      out.push(`<p>${label} ${escapeHtml(String(v))}</p>`)
    }
  }
  return out
}

function renderSectionBody(key: string, value: unknown): string[] {
  if (key === 'outline' && Array.isArray(value)) {
    return value.flatMap((item) => {
      if (!item || typeof item !== 'object') return []
      const o = item as { heading?: unknown; points?: unknown }
      const head = isNonEmptyString(o.heading) ? [`<h3>${escapeHtml(o.heading)}</h3>`] : []
      const points = isStringArray(o.points) ? listOf(o.points) : []
      return head.length + points.length > 0 ? [...head, ...points] : []
    })
  }
  if (key === 'actionItems' && Array.isArray(value)) {
    const lis = value.flatMap((item) => {
      if (!item || typeof item !== 'object') return []
      const a = item as { text?: unknown; owner?: unknown; dueDate?: unknown }
      if (!isNonEmptyString(a.text)) return []
      const bits = [escapeHtml(a.text)]
      if (isNonEmptyString(a.owner)) bits.push(`<b>Owner:</b> ${escapeHtml(a.owner)}`)
      if (isNonEmptyString(a.dueDate)) bits.push(`<b>Due date:</b> ${escapeHtml(a.dueDate)}`)
      return [`<li>${bits.join(' · ')}</li>`]
    })
    return lis.length ? ['<ul>', ...lis, '</ul>'] : []
  }
  if (typeof value === 'string') return paragraphs(value)
  if (isStringArray(value)) return listOf(value)
  if (Array.isArray(value)) {
    return value.flatMap((item) =>
      item && typeof item === 'object' && !Array.isArray(item)
        ? renderRecord(key, item as Record<string, unknown>)
        : [])
  }
  // A shape this build does not know how to draw is left out rather than dumped as JSON.
  return []
}

/**
 * The Doc's HTML. Deterministic: the same input gives the same bytes, with no clock read, because
 * the "exported on" date is the note's `generated_at` and not the time of the export.
 *
 * Every value is escaped. Titles, folder names and note text are the user's and the model's, and
 * none of them is markup.
 */
export function renderCaptureHtml(i: RenderInput): string {
  const name = docName(i)
  const started = partsIn(i.capture.startedAt, i.timeZone)
  const lines: string[] = [
    '<!DOCTYPE html>',
    '<html>',
    `<head><meta charset="utf-8"><title>${escapeHtml(name)}</title></head>`,
    '<body>',
    `<h1>${escapeHtml(name)}</h1>`,
    i.note
      ? `<p>Exported from Murmur on ${longDate(partsIn(i.note.generatedAt, i.timeZone))}.</p>`
      : '<p>Exported from Murmur.</p>',
  ]
  if (i.folder) {
    lines.push(`<p><b>Folder:</b> ${escapeHtml(i.folder.name)}</p>`)
    if (i.folder.subject) lines.push(`<p><b>Subject:</b> ${escapeHtml(subjectLabel(i.folder.subject))}</p>`)
  }
  lines.push(
    `<p><b>Recorded:</b> ${longDate(started)} at ${pad(started.hour)}:${pad(started.minute)}</p>`,
    `<p><b>Duration:</b> ${formatDuration(i.capture.durationSeconds)}</p>`,
    // Said in the Doc because a re-export overwrites hand edits, and the Doc is where they are made.
    '<p><i>Exporting again from Murmur replaces the contents of this document.</i></p>',
  )

  if (i.note) {
    const sections = i.note.sections as Record<string, unknown>
    for (const key of orderedSectionKeys(Object.keys(sections))) {
      const body = renderSectionBody(key, sections[key])
      if (body.length === 0) continue
      lines.push(`<h2>${escapeHtml(sectionHeading(key))}</h2>`, ...body)
    }
  } else {
    lines.push('<p>No notes yet.</p>')
  }

  if (i.includeTranscript && i.transcript && i.transcript.trim() !== '') {
    lines.push('<h2>Transcript</h2>', ...paragraphs(i.transcript))
  }

  lines.push('</body>', '</html>')
  return lines.join('\n')
}

/**
 * sha256 of the name and the HTML, separated by a NUL so `('ab', 'c')` and `('a', 'bc')` differ.
 * The name is included because a rename alone is a change worth writing to Drive.
 */
export function contentHash(name: string, html: string): string {
  return createHash('sha256').update(name).update('\u0000').update(html).digest('hex')
}
