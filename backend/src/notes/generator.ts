import type { Chunk } from '@/notes/chunking'
import type { NoteCaptureType } from '@/notes/prompts'
import type { NoteSections, ChunkSummary } from '@/db/types'

/**
 * Whether retrying could plausibly succeed is the only thing the job machine needs from a
 * failure, and getting it wrong is expensive in both directions: retrying a refusal burns three
 * attempts to reach the same answer, and giving up on a 529 loses a lecture's notes to a
 * thirty-second capacity blip.
 */
export class GenerationError extends Error {
  constructor(message: string, readonly retryable: boolean) {
    super(message)
    this.name = 'GenerationError'
  }
}

/**
 * One finished set of note sections, plus who actually produced them.
 *
 * `model` is deliberately part of the *result* rather than read off the generator afterwards.
 * A provider can answer on a model other than the one it was asked for — `anthropic.ts` opts
 * into server-side fallback, which re-runs a declined request on a different model inside the
 * same call — and the generator is shared across concurrent calls, so recording the responding
 * model as mutable state on the generator would let a second call clobber the first's answer
 * before it was read. Returning it alongside the sections makes the attribution immutable and
 * belong to exactly the call that produced it.
 *
 * Omitted when the provider does not report which model answered; the caller then falls back to
 * `NoteGenerator.model`, the model that was *requested*.
 */
export interface GeneratedNote {
  sections: NoteSections
  /** The model named by the provider's own response, when it named one. */
  model?: string
}

/**
 * The seam the notes pipeline depends on.
 *
 * Spec §9 leaves the provider open deliberately. Everything above this interface — chunking,
 * the job machine, the endpoints — is provider-agnostic, and every test runs against
 * `FakeNoteGenerator`, so swapping the implementation cannot break the pipeline's tests.
 */
export interface NoteGenerator {
  /**
   * The model this generator was *asked* to use.
   *
   * Not necessarily what answered: see `GeneratedNote.model`, which the job machine prefers
   * when the provider reports one. This is the fallback for providers that do not.
   */
  readonly model: string

  summariseChunk(
    chunk: Chunk, vocabulary: string[],
  ): Promise<{ summary: string; points: string[] }>

  synthesise(
    type: NoteCaptureType, summaries: ChunkSummary[], vocabulary: string[],
  ): Promise<GeneratedNote>

  singlePass(
    type: NoteCaptureType, chunk: Chunk, vocabulary: string[],
  ): Promise<GeneratedNote>
}
