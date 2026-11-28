import { exportDeps } from '@/export/production'
import { handleCaptureExports } from '@/export/http'

/** Where this lecture is in Drive: one entry per destination it was exported to. */
export async function GET(request: Request, context: { params: Promise<{ id: string }> }): Promise<Response> {
  const deps = exportDeps()
  if (deps instanceof Response) return deps
  return handleCaptureExports(request, deps, (await context.params).id)
}
