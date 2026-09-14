/**
 * Turning an abandoned note job into something the user can read.
 *
 * `note_jobs.last_error` is operator-facing: it is whatever the provider SDK, the factory or the
 * job machine said, truncated and stripped of key-shaped substrings by `describe()` in
 * `notes/job.ts`. That redaction is a backstop, not a licence — a string assembled from an
 * arbitrary SDK message is not something to hand to a client, and it is not a sentence a person
 * who recorded a lecture can act on either ("response failed (invalid_prompt)").
 *
 * So nothing here ever echoes `last_error`. It is *classified*, and the answer is one of a fixed
 * set of sentences written out below. That is the whole point: the output of this function is
 * drawn from a closed vocabulary this file controls, so no provider text, no header, no key
 * fragment and no model output can reach the device through it however badly something upstream
 * misbehaves. `noteFailureIsFromAClosedSet` in `tests/noteFailure.test.ts` is what keeps that
 * true.
 *
 * The classification is deliberately coarse. The user needs to know three things — that the
 * attempt failed, whether it is their recording or the deployment at fault, and whether trying
 * again is worth it. Anything finer belongs in the logs, where the operator is.
 */

/**
 * The complete set of sentences this module can return.
 *
 * Exported so a test can assert the returned string is a member, rather than re-deriving the
 * mapping and asserting nothing.
 */
export const NOTE_FAILURE_MESSAGES = {
  notConfigured:
    'This server is not set up to generate notes on that model yet. Nothing is wrong with '
    + 'your recording — the transcript is safe.',
  declined:
    'The model would not write notes for this recording. Regenerating on a different model '
    + 'may work.',
  emptyTranscript:
    'There was no speech in this recording to make notes from.',
  missingTranscript:
    'The transcript for this recording could not be found on the server, so notes could not '
    + 'be generated.',
  unknown:
    'Note generation did not succeed after several attempts. The transcript is still here, '
    + 'and you can ask for notes again.',
} as const

export type NoteFailureMessage =
  (typeof NOTE_FAILURE_MESSAGES)[keyof typeof NOTE_FAILURE_MESSAGES]

/**
 * What to tell the user about a job that was abandoned.
 *
 * Returns null for a job that has not failed, so a caller can pass a row through unconditionally.
 * `lastError` is *read* to choose a category and is never reproduced.
 */
export function describeNoteFailure(
  job: { status: string; lastError: string | null } | null | undefined,
): NoteFailureMessage | null {
  if (!job || job.status !== 'failed') return null

  const reason = (job.lastError ?? '').toLowerCase()

  // A deployment fault, not a recording fault, and the one case where "try again" is wrong
  // advice until somebody sets a variable.
  if (/ is not set\b/.test(reason) || reason.includes('no provider handles')) {
    return NOTE_FAILURE_MESSAGES.notConfigured
  }
  // A safety refusal. Non-retryable on the provider that produced it; a different model is a
  // real remedy, which is exactly what the regenerate button offers.
  if (reason.startsWith('declined')) {
    return NOTE_FAILURE_MESSAGES.declined
  }
  if (reason.includes('transcript is empty')) {
    return NOTE_FAILURE_MESSAGES.emptyTranscript
  }
  if (reason.includes('capture or transcript is missing')) {
    return NOTE_FAILURE_MESSAGES.missingTranscript
  }
  return NOTE_FAILURE_MESSAGES.unknown
}
