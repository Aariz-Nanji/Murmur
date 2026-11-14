/**
 * Liveness check. Deliberately touches nothing — not the database, not auth — so it stays
 * meaningful as a "is the deployment up" signal even when a dependency is broken.
 */
export async function GET(): Promise<Response> {
  return Response.json({ ok: true, service: 'murmur-api' })
}
