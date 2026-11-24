import { exportDeps } from '@/export/production'
import { handleRetryExport } from '@/export/http'

/** "Try these again": reset failed items to pending. */
export async function POST(request: Request, context: { params: Promise<{ id: string }> }): Promise<Response> {
  const deps = exportDeps()
  if (deps instanceof Response) return deps
  return handleRetryExport(request, deps, (await context.params).id)
}
