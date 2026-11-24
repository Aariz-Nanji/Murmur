import { exportDeps } from '@/export/production'
import { handleRunExports } from '@/export/http'

/**
 * Sixty seconds, not the note runner's 300: no model call is involved, the drain itself stops at
 * `EXPORT_DRAIN_BUDGET_MS`, and a Drive step that cannot finish in a minute is a fault to report.
 */
export const maxDuration = 60

/** The app calls this in a loop while a run is active. No cron drives exports (decision 16). */
export async function POST(request: Request): Promise<Response> {
  const startedAt = Date.now()
  const deps = exportDeps()
  if (deps instanceof Response) return deps
  return handleRunExports(request, deps, startedAt)
}
