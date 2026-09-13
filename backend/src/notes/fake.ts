import type { GeneratedNote, NoteGenerator, GenerationError } from '@/notes/generator'
import type { Chunk } from '@/notes/chunking'
import type { NoteCaptureType } from '@/notes/prompts'
import type { NoteSections, ChunkSummary } from '@/db/types'

/**
 * A generator that produces predictable notes without a network call.
 *
 * Every test in this pipeline uses it. A test suite that reaches a real model is slow, costs
 * money per run, and — worst of the three — is non-deterministic, so a red run tells you
 * nothing about whether your code changed.
 */
export class FakeNoteGenerator implements NoteGenerator {
  readonly model: string
  /** One entry per call, in order, so a test can assert the number of model calls a job made. */
  readonly calls: string[] = []

  private failuresLeft: number
  private readonly failWith?: GenerationError
  private readonly sections?: NoteSections
  private readonly respondingModel?: string

  constructor(options: {
    model?: string
    failWith?: GenerationError
    failTimes?: number
    /**
     * Exact sections to return from `synthesise` and `singlePass`, instead of the derived
     * `{summary, keyPoints}` default. The derived default covers two of the six sections, so a
     * test that cares about `outline`, `actionItems`, `definitions` or `examQuestions` — the
     * ones the app renders as structured UI — supplies its own payload here.
     */
    sections?: NoteSections
    /**
     * The model to report as having *produced* the note, when it differs from the one requested.
     * Models the provider-side fallback: `anthropic.ts` can be asked for one model and answered
     * by another. Omitted means "the provider did not say", which is what a note falls back to
     * `model` for.
     */
    respondingModel?: string
  } = {}) {
    this.model = options.model ?? 'fake-model'
    this.failWith = options.failWith
    this.sections = options.sections
    this.respondingModel = options.respondingModel
    this.failuresLeft = options.failWith
      ? (options.failTimes ?? Number.POSITIVE_INFINITY)
      : 0
  }

  /** Wraps sections the way a real generator does: the caller-supplied payload wins if given. */
  private note(fallback: NoteSections): GeneratedNote {
    return {
      sections: this.sections ?? fallback,
      ...(this.respondingModel ? { model: this.respondingModel } : {}),
    }
  }

  private check(label: string): void {
    this.calls.push(label)
    if (this.failWith && this.failuresLeft > 0) {
      this.failuresLeft -= 1
      throw this.failWith
    }
  }

  async summariseChunk(
    chunk: Chunk, vocabulary: string[],
  ): Promise<{ summary: string; points: string[] }> {
    this.check(`summariseChunk:${chunk.index}`)
    return { summary: `Summary of part ${chunk.index + 1}.`, points: [chunk.text.slice(0, 40)] }
  }

  async synthesise(
    type: NoteCaptureType, summaries: ChunkSummary[], vocabulary: string[],
  ): Promise<GeneratedNote> {
    this.check(`synthesise:${type}`)
    return this.note({
      summary: `Synthesised ${summaries.length} parts of a ${type}.`,
      keyPoints: summaries.map((s) => s.summary),
    })
  }

  async singlePass(
    type: NoteCaptureType, chunk: Chunk, vocabulary: string[],
  ): Promise<GeneratedNote> {
    this.check(`singlePass:${type}`)
    return this.note({
      summary: `Notes on a ${type}: ${stripTimestamps(chunk.text)}`,
      keyPoints: [stripTimestamps(chunk.text)],
    })
  }
}

function stripTimestamps(text: string): string {
  return text.replace(/\[\d+\]\s*/g, '').trim()
}
