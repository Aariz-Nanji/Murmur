/**
 * Postgres `uuid` columns reject a malformed literal with an *error* rather than simply not
 * matching, so any id that arrives from a URL path or a query string has to be shape-checked
 * before it reaches a query — otherwise `/api/captures/banana` is a 500 instead of a 404.
 *
 * One copy, imported by every route and api module that takes an id, because three copies of the
 * same regex is three chances for one of them to be subtly laxer than the others.
 */
const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

export function isUuid(value: unknown): value is string {
  return typeof value === 'string' && UUID_PATTERN.test(value)
}
