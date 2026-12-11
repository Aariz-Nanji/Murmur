import { exportDeps } from '@/export/production'
import { handleSweepExports } from '@/export/http'

/** As `POST /api/exports/run`: no model call, and the sweep itself stops at `EXPORT_DRAIN_BUDGET_MS`. */
export const maxDuration = 60

/**
 * The scheduled export sweep, for a Vercel Cron. Not scheduled anywhere yet, and it refuses
 * every caller until `CRON_SECRET` is set: see `handleSweepExports` in `src/export/http.ts`.
 */
export async function GET(request: Request): Promise<Response> {
  return handleSweepExports(request, exportDeps, Date.now())
}
