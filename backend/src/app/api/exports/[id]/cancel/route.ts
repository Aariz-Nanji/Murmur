import { exportDeps } from '@/export/production'
import { handleCancelExport } from '@/export/http'

/** Cancel a run. Pending items are skipped as cancelled; nothing in Drive is deleted. */
export async function POST(request: Request, context: { params: Promise<{ id: string }> }): Promise<Response> {
  const deps = exportDeps()
  if (deps instanceof Response) return deps
  return handleCancelExport(request, deps, (await context.params).id)
}
