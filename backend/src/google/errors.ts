/**
 * The closed set of user-facing export errors, and the one sentence each is shown as.
 *
 * Copied verbatim from the spec's "Error taxonomy and copy" table, and mirrored for display in
 * MurmurKit's `DriveExportText`. It lives here, in `google/`, rather than in `export/`, so that
 * the OAuth callback (W1) can return codes without depending on the export runner (W2);
 * `export/failure.ts` re-exports it.
 *
 * **No Google text ever reaches a device.** A route answers with a code and the sentence from
 * this table. What Google actually said goes into a redacted `last_error` column for the
 * operator, and nowhere else. That is what lets the copy promise nothing it cannot keep.
 *
 * `{name}` and `{email}` are filled from our own database (a folder name as last seen, the
 * connected email), never from a Google error body. `exportErrorJson` takes them as arguments so
 * there is nowhere else for them to come from.
 */
export const EXPORT_ERROR_CODES = [
  'not_configured',
  'not_connected',
  'no_default_folder',
  'needs_reconnect',
  'account_mismatch',
  'session_expired',
  'export_in_progress',
  'destination_missing',
  'destination_no_access',
  'storage_full',
  'rate_limited',
  'drive_unavailable',
  'notes_not_ready',
  'no_notes',
  'capture_deleted',
  'folder_not_exported',
  'cancelled',
  'unknown',
] as const

export type ExportErrorCode = (typeof EXPORT_ERROR_CODES)[number]

export const EXPORT_ERROR_MESSAGES: Record<ExportErrorCode, string> = {
  not_configured: 'Google Drive export isn\'t set up on this server yet.',
  not_connected: 'Connect a Google account to export to Drive.',
  no_default_folder: 'Choose a default Drive folder first.',
  needs_reconnect: 'Murmur can\'t reach your Google Drive any more. Connect again to carry on. Docs already exported are still in your Drive.',
  account_mismatch: 'That\'s a different Google account. Pick a folder from {email}, or disconnect and connect the other account.',
  session_expired: 'That took too long. Try again.',
  export_in_progress: 'An export is already running.',
  destination_missing: 'The Drive folder “{name}” can\'t be found. It may have been deleted or moved to the bin. Choose another folder.',
  destination_no_access: 'Murmur doesn\'t have permission to add files to “{name}”. Pick the folder again to give access.',
  storage_full: 'Your Google Drive is full, so this lecture couldn\'t be added.',
  rate_limited: 'Google Drive asked Murmur to slow down. Try again in a few minutes.',
  drive_unavailable: 'Google Drive didn\'t respond. Try again.',
  notes_not_ready: 'Notes for this lecture aren\'t ready yet.',
  no_notes: 'This lecture has no notes to export.',
  capture_deleted: 'This lecture was deleted.',
  folder_not_exported: 'Its folder wasn\'t included in this export.',
  cancelled: 'Export was cancelled.',
  unknown: 'This lecture couldn\'t be exported. Try again.',
}

/**
 * What a placeholder becomes when the caller has nothing to fill it with. Callers should always
 * have a name (`drive_folders.name`, or "My Drive" for the root), so these are a guard against a
 * raw `{name}` reaching a screen, not a path anyone is expected to take.
 */
const PLACEHOLDER_FALLBACK = { name: 'that folder', email: 'the connected account' } as const

export function isExportErrorCode(value: unknown): value is ExportErrorCode {
  return typeof value === 'string' && (EXPORT_ERROR_CODES as readonly string[]).includes(value)
}

export function exportErrorJson(
  code: ExportErrorCode,
  fill: { name?: string; email?: string } = {},
): { code: ExportErrorCode; message: string } {
  const message = EXPORT_ERROR_MESSAGES[code]
    .replace('{name}', fill.name || PLACEHOLDER_FALLBACK.name)
    .replace('{email}', fill.email || PLACEHOLDER_FALLBACK.email)
  return { code, message }
}

function escapeRegExp(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
}

const MESSAGE_PATTERNS = Object.values(EXPORT_ERROR_MESSAGES).map((template) =>
  new RegExp('^' + escapeRegExp(template).replace(/\\\{(name|email)\\\}/g, '.+') + '$'))

/**
 * Whether a sentence is one of the table's, with its placeholders filled or not. For tests (spec
 * test 22: every `ExportError.message` any route returns is a member of the table).
 */
export function isExportErrorMessage(message: string): boolean {
  return MESSAGE_PATTERNS.some((p) => p.test(message))
}
