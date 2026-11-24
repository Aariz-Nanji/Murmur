import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { describe, it, expect, vi, afterEach } from 'vitest'
import { docName, renderCaptureHtml, contentHash, type RenderInput } from '@/export/render'
import { SECTION_CATALOGUE, sectionHeading } from '@/export/sections'
import { noteSchemaFor, type NoteCaptureType } from '@/notes/prompts'
import { FOLDER_SUBJECTS } from '@/db/schema'

const base = (over: Partial<RenderInput> = {}): RenderInput => ({
  capture: {
    id: '11111111-1111-4111-8111-111111111111',
    title: 'Rates of reaction',
    type: 'lecture',
    startedAt: new Date('2026-09-18T13:05:00Z'),
    durationSeconds: 3125,
    status: 'ready',
  },
  folder: { name: 'Chemistry', subject: 'science' },
  note: {
    id: '22222222-2222-4222-8222-222222222222',
    model: 'claude-test',
    generatedAt: new Date('2026-09-18T15:00:00Z'),
    sections: {
      summary: 'Collision theory and what speeds reactions up.',
      keyPoints: ['Temperature raises collision energy', 'Catalysts lower activation energy'],
      equations: [
        { name: 'Rate', equation: 'rate = Δ[C] / Δt', symbols: '[C] concentration, t time' },
      ],
      workedExamples: [
        { problem: 'Find the rate', steps: ['Δ[C] = 0.4', 'Δt = 20 s'], answer: '0.02 mol/dm³/s' },
      ],
    },
  },
  transcript: 'The lecturer spoke about collisions.',
  includeTranscript: false,
  timeZone: 'UTC',
  ...over,
})

afterEach(() => { vi.useRealTimers() })

describe('docName', () => {
  it('is the start date and the title', () => {
    expect(docName(base())).toBe('2026-09-18 — Rates of reaction')
  })

  it("uses the request's time zone for the date", () => {
    // 23:30 UTC on the 18th is still the 18th in New York and already the 19th in Tokyo.
    const late = base({ capture: { ...base().capture, startedAt: new Date('2026-09-18T23:30:00Z') } })
    expect(docName({ ...late, timeZone: 'America/New_York' })).toBe('2026-09-18 — Rates of reaction')
    expect(docName({ ...late, timeZone: 'Asia/Tokyo' })).toBe('2026-09-19 — Rates of reaction')
  })

  it('falls back to a placeholder for an untitled lecture rather than a dangling dash', () => {
    const untitled = base({ capture: { ...base().capture, title: '   ' } })
    expect(docName(untitled)).toBe('2026-09-18 — Untitled lecture')
  })
})

describe('renderCaptureHtml', () => {
  it('is byte-identical when the clock moves', () => {
    vi.useFakeTimers()
    vi.setSystemTime(new Date('2027-01-01T00:00:00Z'))
    const first = renderCaptureHtml(base())
    vi.setSystemTime(new Date('2031-06-30T12:34:56Z'))
    const second = renderCaptureHtml(base())
    expect(second).toBe(first)
  })

  it('opens with the name, the export line from generated_at, the labelled facts, and the replace notice', () => {
    const html = renderCaptureHtml(base({ timeZone: 'Europe/London' }))
    expect(html).toContain('<h1>2026-09-18 — Rates of reaction</h1>')
    expect(html).toContain('Exported from Murmur on 18 September 2026.')
    expect(html).toContain('<b>Folder:</b> Chemistry')
    expect(html).toContain('<b>Subject:</b> Science')
    // 13:05 UTC is 14:05 in London in September (BST).
    expect(html).toContain('<b>Recorded:</b> 18 September 2026 at 14:05')
    expect(html).toContain('<b>Duration:</b> 52 min')
    expect(html).toContain('Exporting again from Murmur replaces the contents of this document.')
    // The notice precedes the first section, so it is in the "first lines".
    expect(html.indexOf('Exporting again')).toBeLessThan(html.indexOf('<h2>'))
  })

  it('omits folder and subject lines when absent', () => {
    const html = renderCaptureHtml(base({ folder: null }))
    expect(html).not.toContain('Folder:')
    expect(html).not.toContain('Subject:')
    const noSubject = renderCaptureHtml(base({ folder: { name: 'Misc', subject: null } }))
    expect(noSubject).toContain('<b>Folder:</b> Misc')
    expect(noSubject).not.toContain('Subject:')
  })

  it('renders sections in catalogue order with their headings', () => {
    const html = renderCaptureHtml(base())
    const order = ['Summary', 'Key points', 'Equations', 'Worked examples']
      .map((h) => html.indexOf(`<h2>${h}</h2>`))
    expect(order.every((i) => i >= 0)).toBe(true)
    expect([...order].sort((a, b) => a - b)).toEqual(order)
  })

  it('labels fields and omits absent optional ones', () => {
    const html = renderCaptureHtml(base())
    // The leading field names the record; the rest are labelled.
    expect(html).toContain('<h3>Rate</h3>')
    expect(html).toContain('<b>Equation:</b> rate = Δ[C] / Δt')
    expect(html).toContain('<b>Symbols:</b> [C] concentration, t time')
    // `appliesWhen` was not given, so there is no empty "Applies when" line.
    expect(html).not.toContain('Applies when')
    expect(html).toContain('<b>Answer:</b> 0.02 mol/dm³/s')
    expect(html).toMatch(/<b>Steps:<\/b><\/p>\s*<ol>\s*<li>Δ\[C\] = 0\.4<\/li>/)
  })

  it('renders the action items and the outline with their own shapes', () => {
    const html = renderCaptureHtml(base({
      note: {
        ...base().note!,
        sections: {
          outline: [{ heading: 'Collisions', points: ['Energy', 'Orientation'], startMs: 0 }],
          actionItems: [{ text: 'Read chapter 4', owner: '', dueDate: 'Friday' }],
        },
      },
    }))
    expect(html).toContain('<h3>Collisions</h3>')
    expect(html).toContain('<li>Orientation</li>')
    expect(html).toContain('Read chapter 4')
    expect(html).toContain('<b>Due date:</b> Friday')
    expect(html).not.toContain('Owner')
  })

  it('renders only the note it is given (the caller picks the latest)', () => {
    const older = renderCaptureHtml(base({
      note: { ...base().note!, id: 'old', sections: { summary: 'Old summary' } },
    }))
    const newer = renderCaptureHtml(base({
      note: { ...base().note!, id: 'new', sections: { summary: 'New summary' } },
    }))
    expect(older).toContain('Old summary')
    expect(older).not.toContain('New summary')
    expect(newer).toContain('New summary')
  })

  it('includes the transcript only when asked', () => {
    expect(renderCaptureHtml(base())).not.toContain('The lecturer spoke about collisions.')
    expect(renderCaptureHtml(base())).not.toContain('<h2>Transcript</h2>')
    const withT = renderCaptureHtml(base({ includeTranscript: true }))
    expect(withT).toContain('<h2>Transcript</h2>')
    expect(withT).toContain('The lecturer spoke about collisions.')
    // Asked for, but there is none: no empty heading.
    expect(renderCaptureHtml(base({ includeTranscript: true, transcript: null })))
      .not.toContain('Transcript')
  })

  it('says there are no notes yet when given a transcript-only lecture', () => {
    const html = renderCaptureHtml(base({ note: null, includeTranscript: true }))
    expect(html).toContain('No notes yet.')
    expect(html).toContain('The lecturer spoke about collisions.')
    expect(html).not.toContain('Exported from Murmur on')
    expect(html).toContain('Exported from Murmur.')
  })

  it('escapes every value', () => {
    const html = renderCaptureHtml(base({
      capture: { ...base().capture, title: '<script>alert("x")</script> & co' },
      folder: { name: 'A <b>bold</b> folder', subject: null },
      note: { ...base().note!, sections: { summary: "It's <i>fine</i>" } },
    }))
    expect(html).not.toContain('<script>')
    expect(html).toContain('&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &amp; co')
    expect(html).toContain('A &lt;b&gt;bold&lt;/b&gt; folder')
    expect(html).toContain('It&#39;s &lt;i&gt;fine&lt;/i&gt;')
  })

  it('renders an unknown section key under a derived heading instead of dropping it', () => {
    const html = renderCaptureHtml(base({
      note: { ...base().note!, sections: { proofSketches: ['By induction'] } as never },
    }))
    expect(html).toContain('<h2>Proof sketches</h2>')
    expect(html).toContain('<li>By induction</li>')
  })

  it('keeps code as code', () => {
    const html = renderCaptureHtml(base({
      note: {
        ...base().note!,
        sections: { codeSnippets: [{ language: 'python', code: 'if a < b:\n    swap()', purpose: 'Swap' }] },
      },
    }))
    expect(html).toContain('<pre>if a &lt; b:\n    swap()</pre>')
  })
})

describe('contentHash', () => {
  it('changes with the name or the HTML, and is stable otherwise', () => {
    const html = renderCaptureHtml(base())
    const h = contentHash('a', html)
    expect(h).toMatch(/^[0-9a-f]{64}$/)
    expect(contentHash('a', html)).toBe(h)
    expect(contentHash('b', html)).not.toBe(h)
    expect(contentHash('a', html + ' ')).not.toBe(h)
    // The boundary between name and HTML is unambiguous.
    expect(contentHash('ab', 'c')).not.toBe(contentHash('a', 'bc'))
  })
})

describe('section catalogue', () => {
  it('has a heading for every section key any prompt schema can emit', () => {
    // Walks the real schemas, so a new subject section with no heading here fails this test.
    const types: NoteCaptureType[] = ['lecture', 'meeting', 'dictation']
    const subjects = [null, ...FOLDER_SUBJECTS]
    const keys = new Set<string>()
    for (const t of types) {
      for (const s of subjects) {
        const schema = noteSchemaFor(t, s) as { properties: Record<string, unknown> }
        for (const k of Object.keys(schema.properties)) keys.add(k)
      }
    }
    const known = new Set(SECTION_CATALOGUE.map((e) => e.key))
    for (const k of keys) expect(known, `no heading for ${k}`).toContain(k)
  })

  it('matches the apps\' SectionCatalogue.swift entry for entry', () => {
    const swift = readFileSync(
      fileURLToPath(new URL('../../Sources/MurmurKit/Capture/SectionCatalogue.swift', import.meta.url)),
      'utf8',
    )
    const entries = [...swift.matchAll(/^\s*\("(\w+)",\s*"([^"]+)",\s*\[([^\]]*)\]\)/gm)].map((m) => ({
      key: m[1],
      heading: m[2],
      fields: [...m[3].matchAll(/"(\w+)"/g)].map((f) => f[1]),
    }))
    expect(entries.length).toBeGreaterThan(0)
    expect(SECTION_CATALOGUE.length).toBe(entries.length)
    expect(SECTION_CATALOGUE.map((e) => ({ key: e.key, heading: e.heading, fields: [...e.fields] })))
      .toEqual(entries)
  })

  it('derives a heading for an unknown key the way the apps do', () => {
    expect(sectionHeading('proofSketches')).toBe('Proof sketches')
    // An acronym run stays one word, as in Swift's `derivedHeading`.
    expect(sectionHeading('ODEs')).toBe('Odes')
    expect(sectionHeading('examQuestions')).toBe('Practice questions')
  })
})
