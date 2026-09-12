/** One timed chunk of transcript, as produced by the on-device recogniser. */
export interface TranscriptSegment {
  text: string
  startMs: number
  endMs: number
}

/**
 * Generated note sections. Every field is optional because which sections exist depends on
 * the capture type — lectures get study aids, meetings do not (spec §5).
 */
export interface NoteSections {
  summary?: string
  keyPoints?: string[]
  outline?: OutlineItem[]
  actionItems?: ActionItem[]
  definitions?: Definition[]
  examQuestions?: ExamQuestion[]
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

/** One chunk's intermediate result, carried between steps of a note-generation job. */
export interface ChunkSummary {
  index: number
  startMs: number
  endMs: number
  summary: string
  points: string[]
}
