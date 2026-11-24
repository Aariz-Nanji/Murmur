/**
 * What each note section is called in an exported Doc, the order its fields are read in, and the
 * order sections appear.
 *
 * **Copied from the apps, not invented here.** The table below is
 * `Sources/MurmurKit/Capture/SectionCatalogue.swift`'s `known`, entry for entry and in the same
 * order, so a lecture reads under the same headings in Drive as it does on the phone and the Mac.
 * Copied rather than shared because the two live in different languages; the copy is pinned by
 * `tests/exportRender.test.ts`, which reads the Swift file as text and fails if the lists differ,
 * and which also walks every schema `notes/prompts.ts` can produce so a new subject section with
 * no heading here fails too.
 *
 * **The first four describe the recording, not its subject**, which is why they lead; "Practice
 * questions" comes last because questions are for after the material they test. Both reasons are
 * the Swift file's, restated only so this file can be read alone.
 */
export const SECTION_CATALOGUE = [
  { key: 'summary',         heading: 'Summary',            fields: [] },
  { key: 'keyPoints',       heading: 'Key points',         fields: [] },
  { key: 'outline',         heading: 'Outline',            fields: [] },
  { key: 'actionItems',     heading: 'Action items',       fields: [] },
  { key: 'results',         heading: 'Results',            fields: ['name', 'statement', 'conditions'] },
  { key: 'equations',       heading: 'Equations',          fields: ['name', 'equation', 'symbols', 'appliesWhen'] },
  { key: 'definitions',     heading: 'Definitions',        fields: ['term', 'definition'] },
  { key: 'workedExamples',  heading: 'Worked examples',    fields: ['problem', 'steps', 'answer'] },
  { key: 'algorithms',      heading: 'Algorithms',         fields: ['name', 'idea', 'steps'] },
  { key: 'codeSnippets',    heading: 'Code',               fields: ['language', 'code', 'purpose'] },
  { key: 'complexity',      heading: 'Complexity',         fields: ['of', 'time', 'space', 'why'] },
  { key: 'tradeOffs',       heading: 'Trade-offs',         fields: ['choice', 'useWhen', 'avoidWhen'] },
  { key: 'chronology',      heading: 'Chronology',         fields: ['date', 'event'] },
  { key: 'causeEffect',     heading: 'Cause and effect',   fields: ['cause', 'consequence', 'link'] },
  { key: 'interpretations', heading: 'Interpretations',    fields: ['question', 'positions'] },
  { key: 'figures',         heading: 'Figures',            fields: ['name', 'did'] },
  { key: 'quotations',      heading: 'Quotations',         fields: ['text', 'source', 'shows'] },
  { key: 'themes',          heading: 'Themes',             fields: [] },
  { key: 'techniques',      heading: 'Techniques',         fields: ['device', 'example', 'effect'] },
  { key: 'essayAngles',     heading: 'Essay angles',       fields: ['argument', 'evidence'] },
  { key: 'diagrams',        heading: 'Diagrams',           fields: ['title', 'axes', 'curves', 'shift'] },
  { key: 'reasoningChains', heading: 'Reasoning chains',   fields: ['premise', 'steps', 'conclusion'] },
  { key: 'realExamples',    heading: 'Real examples',      fields: ['example', 'relevance'] },
  { key: 'misconceptions',  heading: 'Misconceptions',     fields: ['claim', 'correction'] },
  { key: 'watchOut',        heading: 'Watch out for',      fields: [] },
  { key: 'examQuestions',   heading: 'Practice questions', fields: ['question', 'answer'] },
] as const satisfies readonly { key: string; heading: string; fields: readonly string[] }[]

const INDEX = new Map<string, { heading: string; fields: readonly string[]; position: number }>(
  SECTION_CATALOGUE.map((e, position) => [e.key, { heading: e.heading, fields: e.fields, position }]),
)

/**
 * `workedExamples` → `Worked examples`: Swift's `derivedHeading`, ported rule for rule. A space
 * goes only at a lower-to-upper boundary, so an acronym run such as `ODEs` stays one word. Used
 * for keys this table does not know and for field labels, as the Mac's record view does, so a
 * field reads "Applies when" in Drive exactly as it reads "APPLIES WHEN" on screen.
 */
export function derivedHeading(key: string): string {
  let words = ''
  let previous: string | null = null
  for (const ch of key) {
    const isUpper = ch !== ch.toLowerCase() && ch === ch.toUpperCase()
    const prevLower = previous !== null && previous !== previous.toUpperCase() && previous === previous.toLowerCase()
    if (isUpper && prevLower) words += ' '
    words += ch
    previous = ch
  }
  return words.slice(0, 1).toUpperCase() + words.slice(1).toLowerCase()
}

export function sectionHeading(key: string): string {
  return INDEX.get(key)?.heading ?? derivedHeading(key)
}

/** The catalogue's field order, or none: an unknown section's fields are ordered by the caller. */
export function sectionFieldOrder(key: string): readonly string[] {
  return INDEX.get(key)?.fields ?? []
}

/**
 * Known keys in catalogue order, then unknown keys alphabetically. An unknown key is placed last
 * rather than guessed at, and sorted so the output never depends on object key order — which is
 * what keeps the rendered bytes, and so the content hash, stable.
 */
export function orderedSectionKeys(keys: Iterable<string>): string[] {
  return [...keys].sort((a, b) => {
    const l = INDEX.get(a)?.position ?? Number.MAX_SAFE_INTEGER
    const r = INDEX.get(b)?.position ?? Number.MAX_SAFE_INTEGER
    return l === r ? (a < b ? -1 : a > b ? 1 : 0) : l - r
  })
}
