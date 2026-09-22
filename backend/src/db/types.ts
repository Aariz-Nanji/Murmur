/** One timed chunk of transcript, as produced by the on-device recogniser. */
export interface TranscriptSegment {
  text: string
  startMs: number
  endMs: number
}

/**
 * Generated note sections. Every field is optional because which sections exist depends on the
 * capture type — lectures get study aids, meetings do not (spec §5) — and, since subjects, on
 * what is taught in the folder the recording was filed in.
 *
 * **Optional is load-bearing, not laziness.** Every note already in the database was written
 * before the subject fields below existed, and `notes` is append-only: those rows are read back
 * and rendered unchanged for as long as they live. Making any new field mandatory would make
 * every stored note fail to typecheck against its own table — so a field is added here only ever
 * as optional, and `validateNoteSections` drops the ones the model left empty rather than storing
 * an empty array that the client would then draw as an empty heading.
 *
 * The first three fields are the spine every note has, whatever the subject. What a subject
 * changes is the middle.
 */
export interface NoteSections {
  summary?: string
  keyPoints?: string[]
  outline?: OutlineItem[]
  actionItems?: ActionItem[]
  definitions?: Definition[]
  examQuestions?: ExamQuestion[]

  // --- maths -------------------------------------------------------------
  /** Rules, theorems and formulae, each with the conditions it needs to hold. */
  results?: MathResult[]
  /** Numbered steps, not a paragraph describing steps. Shared with science. */
  workedExamples?: WorkedExample[]
  /** Where it fails, and what the teacher stressed. */
  watchOut?: string[]

  // --- science -----------------------------------------------------------
  equations?: Equation[]
  misconceptions?: Misconception[]

  // --- history -----------------------------------------------------------
  chronology?: ChronologyEntry[]
  causeEffect?: CausalLink[]
  interpretations?: Interpretation[]
  figures?: HistoricalFigure[]

  // --- english -----------------------------------------------------------
  quotations?: Quotation[]
  themes?: string[]
  techniques?: Technique[]
  essayAngles?: EssayAngle[]

  // --- economics ---------------------------------------------------------
  diagrams?: Diagram[]
  reasoningChains?: ReasoningChain[]
  realExamples?: RealExample[]

  // --- computer science --------------------------------------------------
  algorithms?: Algorithm[]
  codeSnippets?: CodeSnippet[]
  complexity?: ComplexityNote[]
  tradeOffs?: TradeOff[]
}

export interface OutlineItem {
  heading: string
  points: string[]
  startMs?: number
}

export interface ActionItem {
  text: string
  owner?: string
  dueDate?: string
}

export interface Definition {
  term: string
  definition: string
}

export interface ExamQuestion {
  question: string
  answer: string
}

/**
 * A rule with the conditions it needs to hold.
 *
 * `conditions` is a separate field rather than a sentence inside `statement` because a result
 * quoted without its conditions is the single most common way a maths answer goes wrong — the
 * whole point of the maths template is that the "when does this apply" cannot be dropped while
 * the formula is copied.
 */
export interface MathResult {
  statement: string
  name?: string
  conditions?: string
}

/** A worked example as numbered steps. Prose describing steps is what this exists to prevent. */
export interface WorkedExample {
  problem: string
  steps: string[]
  answer?: string
}

/** An equation, what its symbols stand for, and when it applies. */
export interface Equation {
  equation: string
  name?: string
  symbols?: string
  appliesWhen?: string
}

/** Something the class was expected to get wrong, and what is actually true. */
export interface Misconception {
  claim: string
  correction: string
}

/** One dated event. Stored in order even when the lecture jumped about. */
export interface ChronologyEntry {
  event: string
  date?: string
}

/** A cause joined to its consequence explicitly, rather than left adjacent in a list. */
export interface CausalLink {
  cause: string
  consequence: string
  link?: string
}

/** A question historians answer differently, with the positions given. */
export interface Interpretation {
  question: string
  positions: string[]
}

export interface HistoricalFigure {
  name: string
  did: string
}

/** The words, where they are from, and what they show. A quotation with no third is worthless. */
export interface Quotation {
  text: string
  source?: string
  shows?: string
}

/** A device, an instance of it, and its effect. A device with no effect earns nothing. */
export interface Technique {
  device: string
  /** Required. A device named with nothing said about its effect is dropped, not stored. */
  effect: string
  example?: string
}

/** An argument an essay could run, with the evidence that would carry it. */
export interface EssayAngle {
  argument: string
  evidence: string[]
}

/** A diagram to draw from memory: axes, curves, and which one moves. */
export interface Diagram {
  title: string
  curves: string[]
  axes?: string
  shift?: string
}

/** If X then Y then Z, kept as an ordered chain rather than flattened into a bullet. */
export interface ReasoningChain {
  conclusion: string
  steps: string[]
  premise?: string
}

/** A country, firm or figure actually cited, and what it was cited for. */
export interface RealExample {
  example: string
  relevance?: string
}

export interface Algorithm {
  name: string
  steps: string[]
  idea?: string
}

/** Code kept as code, rather than paraphrased into a sentence that cannot be run. */
export interface CodeSnippet {
  code: string
  language?: string
  purpose?: string
}

export interface ComplexityNote {
  of: string
  time?: string
  space?: string
  why?: string
}

export interface TradeOff {
  choice: string
  useWhen?: string
  avoidWhen?: string
}

/** One chunk's intermediate result, carried between steps of a note-generation job. */
export interface ChunkSummary {
  index: number
  startMs: number
  endMs: number
  summary: string
  points: string[]
}
