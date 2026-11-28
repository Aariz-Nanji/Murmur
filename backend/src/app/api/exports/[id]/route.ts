import { exportDeps } from '@/export/production'
import { handleGetExport } from '@/export/http'

/** One run's progress and its failed (or skipped, or all) items. */
export async function GET(request: Request, context: { params: Promise<{ id: string }> }): Promise<Response> {
  const deps = exportDeps()
  if (deps instanceof Response) return deps
  return handleGetExport(request, deps, (await context.params).id)
}
