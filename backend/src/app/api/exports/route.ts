import { exportDeps } from '@/export/production'
import { handleCreateExport, handleListExports } from '@/export/http'

/** Start an export. Handlers and their reasoning live in `src/export/http.ts`. */
export async function POST(request: Request): Promise<Response> {
  const deps = exportDeps()
  if (deps instanceof Response) return deps
  return handleCreateExport(request, deps)
}

/** List this user's export runs, newest first; `?active=true` for the ones still going. */
export async function GET(request: Request): Promise<Response> {
  const deps = exportDeps()
  if (deps instanceof Response) return deps
  return handleListExports(request, deps)
}
