import { randomBytes } from 'node:crypto'
import { redactSecrets } from '@/google/crypto'

/**
 * The Drive v3 REST client, over `fetch`, with no SDK.
 *
 * Seven calls are all the export needs, and each is one request with a small JSON or multipart
 * body. `googleapis` would add a large dependency to get them, and its own retry and auth layers
 * would sit between the runner and the status codes the runner has to classify itself.
 *
 * **Every URL, parameter and response shape here is UNVERIFIED until the owner has run
 * `scripts/check-drive-export.ts` (plan task W1-0).** They are taken from Google's reference
 * pages, not from a real response. Where Google disagrees, Google is right: fix this file and the
 * plan, and say so in the commit. Each such shape is marked `UNVERIFIED until W1-0` below.
 */

export const FOLDER_MIME = 'application/vnd.google-apps.folder'
export const DOC_MIME = 'application/vnd.google-apps.document'

// UNVERIFIED until W1-0: base URLs for metadata and for media uploads.
const DRIVE_API = 'https://www.googleapis.com/drive/v3'
const UPLOAD_API = 'https://www.googleapis.com/upload/drive/v3'

/**
 * The fields every file-returning call asks for, so every call maps to the same `DriveFile`.
 * UNVERIFIED until W1-0: that `capabilities(canAddChildren)` is returned under `drive.file` for a
 * picked folder.
 */
const FILE_FIELDS = 'id,name,mimeType,parents,trashed,appProperties,createdTime,capabilities(canAddChildren)'

/** A list is at most this many pages. `appProperties` matches are one or two files, never pages. */
const MAX_LIST_PAGES = 10

export type DriveFile = {
  id: string
  name: string
  mimeType: string
  parents: string[]
  trashed: boolean
  canAddChildren: boolean
  appProperties: Record<string, string>
  createdTime: string
}

/**
 * What a Drive failure means for the caller, not what Google called it. W2's `classifyDriveError`
 * maps these onto the closed user-facing codes.
 */
export type DriveErrorKind =
  | 'not_found' | 'unauthorized' | 'rate_limited' | 'storage_full'
  | 'no_access' | 'unavailable' | 'bad_request'

/**
 * A failed Drive call. `status` is the HTTP status (0 for a network failure) and `reason` is
 * Google's `errors[0].reason` when it gave one. The message is operator-facing and redacted:
 * it never contains the access token, even if Google echoed it back.
 */
export class DriveError extends Error {
  kind: DriveErrorKind
  status: number
  reason: string | null

  constructor(kind: DriveErrorKind, status: number, message: string, reason: string | null = null) {
    super(redactSecrets(message))
    this.name = 'DriveError'
    this.kind = kind
    this.status = status
    this.reason = reason
  }
}

export interface DriveClient {
  about(accessToken: string): Promise<{ email: string; permissionId: string }>
  /** `supportsAllDrives=true`, so a picked shared-drive folder resolves too. Returns trashed files. */
  getFile(accessToken: string, fileId: string): Promise<DriveFile>
  /** Every property must match. Oldest first (`createdTime`, then `id`), never trashed. */
  findByAppProperties(
    accessToken: string,
    props: Record<string, string>,
    opts?: { mimeType?: string },
  ): Promise<DriveFile[]>
  createFolder(
    accessToken: string,
    a: { name: string; parentId: string; appProperties: Record<string, string> },
  ): Promise<DriveFile>
  renameFile(accessToken: string, fileId: string, name: string): Promise<DriveFile>
  /** Multipart upload of HTML, converted by Drive into a Google Doc. */
  createDoc(
    accessToken: string,
    a: { name: string; parentId: string; html: string; appProperties: Record<string, string> },
  ): Promise<DriveFile>
  /** Replaces a Doc's name and content in place; the id is unchanged, the parents untouched. */
  updateDoc(accessToken: string, fileId: string, a: { name: string; html: string }): Promise<DriveFile>
}

export function docUrl(fileId: string): string {
  return `https://docs.google.com/document/d/${encodeURIComponent(fileId)}/edit`
}

export function folderUrl(folderId: string): string {
  return `https://drive.google.com/drive/folders/${encodeURIComponent(folderId)}`
}

/** Drive query string literal: backslash first, then the single quote (Drive's `q` syntax). */
function quote(value: string): string {
  return `'${value.replace(/\\/g, '\\\\').replace(/'/g, "\\'")}'`
}

/**
 * The `q` for an `appProperties` lookup.
 * UNVERIFIED until W1-0: the `appProperties has { key=… and value=… }` syntax, and that it can be
 * combined with `and` for several properties.
 */
export function appPropertiesQuery(props: Record<string, string>, mimeType?: string): string {
  const clauses = Object.entries(props).map(([k, v]) => `appProperties has { key=${quote(k)} and value=${quote(v)} }`)
  if (mimeType) clauses.push(`mimeType = ${quote(mimeType)}`)
  clauses.push('trashed = false')
  return clauses.join(' and ')
}

type ApiFile = {
  id: string; name: string; mimeType: string; parents?: string[]; trashed?: boolean
  appProperties?: Record<string, string>; createdTime?: string
  capabilities?: { canAddChildren?: boolean }
}

function toDriveFile(f: ApiFile): DriveFile {
  return {
    id: f.id,
    name: f.name,
    mimeType: f.mimeType,
    parents: f.parents ?? [],
    trashed: f.trashed ?? false,
    canAddChildren: f.capabilities?.canAddChildren ?? false,
    appProperties: f.appProperties ?? {},
    createdTime: f.createdTime ?? '',
  }
}

export function oldestFirst(a: DriveFile, b: DriveFile): number {
  if (a.createdTime !== b.createdTime) return a.createdTime < b.createdTime ? -1 : 1
  return a.id < b.id ? -1 : a.id > b.id ? 1 : 0
}

/**
 * Status and reason → kind. UNVERIFIED until W1-0: the reason strings, taken from Drive's
 * "Resolve errors" page (`userRateLimitExceeded`, `rateLimitExceeded`, `storageQuotaExceeded`,
 * `insufficientFilePermissions`, `forbidden`).
 */
function kindFor(status: number, reason: string | null): DriveErrorKind {
  if (status === 404) return 'not_found'
  if (status === 401) return 'unauthorized'
  if (status === 429) return 'rate_limited'
  if (status === 403) {
    if (reason === 'userRateLimitExceeded' || reason === 'rateLimitExceeded') return 'rate_limited'
    if (reason === 'storageQuotaExceeded') return 'storage_full'
    // `insufficientFilePermissions`, `forbidden`, and any 403 we have not met: the app may not
    // write here. Not transient, so the runner will not retry it into the ground.
    return 'no_access'
  }
  if (status >= 500) return 'unavailable'
  return 'bad_request'
}

/** A boundary guaranteed not to occur in the HTML, so the media part cannot end early. */
function boundaryFor(html: string): string {
  for (;;) {
    const candidate = `murmur-${randomBytes(18).toString('base64url')}`
    if (!html.includes(candidate)) return candidate
  }
}

/**
 * UNVERIFIED until W1-0: that a `multipart/related` upload with this metadata part converts
 * `text/html` into a Google Doc (Q4), and that the same shape on PATCH rewrites it in place (Q5).
 */
function multipartBody(metadata: object, html: string): { body: string; contentType: string } {
  const boundary = boundaryFor(html)
  const body = [
    `--${boundary}`,
    'Content-Type: application/json; charset=UTF-8',
    '',
    JSON.stringify(metadata),
    `--${boundary}`,
    'Content-Type: text/html; charset=UTF-8',
    '',
    html,
    `--${boundary}--`,
    '',
  ].join('\r\n')
  return { body, contentType: `multipart/related; boundary=${boundary}` }
}

export class GoogleDriveClient implements DriveClient {
  private readonly fetchImpl: typeof fetch

  /** Tests pass a stub; production passes nothing and gets the global `fetch`. */
  constructor(fetchImpl?: typeof fetch) {
    this.fetchImpl = fetchImpl ?? ((...args) => fetch(...args))
  }

  private async call<T>(
    label: string,
    accessToken: string,
    url: string,
    init: { method?: string; headers?: Record<string, string>; body?: string } = {},
  ): Promise<T> {
    let res: Response
    try {
      res = await this.fetchImpl(url, {
        method: init.method ?? 'GET',
        headers: { authorization: `Bearer ${accessToken}`, ...init.headers },
        body: init.body,
      })
    } catch (e) {
      const detail = e instanceof Error ? e.message : String(e)
      throw new DriveError('unavailable', 0, scrub(`Drive ${label}: network error: ${detail}`, accessToken))
    }
    if (res.ok) return await res.json() as T

    const text = await res.text().catch(() => '')
    let reason: string | null = null
    let message = text.slice(0, 500)
    try {
      const parsed = JSON.parse(text) as { error?: { message?: string; errors?: { reason?: string }[]; status?: string } }
      reason = parsed.error?.errors?.[0]?.reason ?? null
      message = parsed.error?.message ?? message
    } catch {
      // Not JSON (a proxy's HTML page, say): keep the truncated text.
    }
    const kind = kindFor(res.status, reason)
    throw new DriveError(kind, res.status, scrub(`Drive ${label}: ${res.status} ${reason ?? ''} ${message}`.trim(), accessToken), reason)
  }

  async about(accessToken: string) {
    // UNVERIFIED until W1-0 (Q2): that about.get accepts `drive.file` alone.
    const url = `${DRIVE_API}/about?fields=${encodeURIComponent('user(emailAddress,permissionId)')}`
    const body = await this.call<{ user?: { emailAddress?: string; permissionId?: string } }>('about', accessToken, url)
    if (!body.user?.emailAddress || !body.user.permissionId) {
      throw new DriveError('bad_request', 200, 'Drive about: response had no user')
    }
    return { email: body.user.emailAddress, permissionId: body.user.permissionId }
  }

  async getFile(accessToken: string, fileId: string) {
    // UNVERIFIED until W1-0 (Q3): that a picked folder is readable under `drive.file`.
    const url = `${DRIVE_API}/files/${encodeURIComponent(fileId)}?supportsAllDrives=true&fields=${encodeURIComponent(FILE_FIELDS)}`
    return toDriveFile(await this.call<ApiFile>('files.get', accessToken, url))
  }

  async findByAppProperties(accessToken: string, props: Record<string, string>, opts: { mimeType?: string } = {}) {
    // UNVERIFIED until W1-0 (Q6): how soon a just-created file appears in this search.
    const files: DriveFile[] = []
    let pageToken: string | undefined
    for (let page = 0; page < MAX_LIST_PAGES; page++) {
      const params = new URLSearchParams({
        q: appPropertiesQuery(props, opts.mimeType),
        supportsAllDrives: 'true',
        includeItemsFromAllDrives: 'true',
        spaces: 'drive',
        orderBy: 'createdTime',
        pageSize: '100',
        fields: `nextPageToken,files(${FILE_FIELDS})`,
      })
      if (pageToken) params.set('pageToken', pageToken)
      const body = await this.call<{ files?: ApiFile[]; nextPageToken?: string }>(
        'files.list', accessToken, `${DRIVE_API}/files?${params}`,
      )
      files.push(...(body.files ?? []).map(toDriveFile))
      if (!body.nextPageToken) break
      pageToken = body.nextPageToken
    }
    // Sorted here too: "keep the oldest" must not depend on Google honouring `orderBy`.
    return files.filter((f) => !f.trashed).sort(oldestFirst)
  }

  async createFolder(accessToken: string, a: { name: string; parentId: string; appProperties: Record<string, string> }) {
    // UNVERIFIED until W1-0 (Q3): that the app may create a child in a folder the person picked.
    const url = `${DRIVE_API}/files?supportsAllDrives=true&fields=${encodeURIComponent(FILE_FIELDS)}`
    return toDriveFile(await this.call<ApiFile>('files.create(folder)', accessToken, url, {
      method: 'POST',
      headers: { 'content-type': 'application/json; charset=UTF-8' },
      body: JSON.stringify({ name: a.name, mimeType: FOLDER_MIME, parents: [a.parentId], appProperties: a.appProperties }),
    }))
  }

  async renameFile(accessToken: string, fileId: string, name: string) {
    const url = `${DRIVE_API}/files/${encodeURIComponent(fileId)}?supportsAllDrives=true&fields=${encodeURIComponent(FILE_FIELDS)}`
    return toDriveFile(await this.call<ApiFile>('files.update(name)', accessToken, url, {
      method: 'PATCH',
      headers: { 'content-type': 'application/json; charset=UTF-8' },
      body: JSON.stringify({ name }),
    }))
  }

  async createDoc(accessToken: string, a: { name: string; parentId: string; html: string; appProperties: Record<string, string> }) {
    // UNVERIFIED until W1-0 (Q4): the HTML → Doc conversion.
    const { body, contentType } = multipartBody(
      { name: a.name, mimeType: DOC_MIME, parents: [a.parentId], appProperties: a.appProperties }, a.html,
    )
    const url = `${UPLOAD_API}/files?uploadType=multipart&supportsAllDrives=true&fields=${encodeURIComponent(FILE_FIELDS)}`
    return toDriveFile(await this.call<ApiFile>('files.create(doc)', accessToken, url, {
      method: 'POST', headers: { 'content-type': contentType }, body,
    }))
  }

  async updateDoc(accessToken: string, fileId: string, a: { name: string; html: string }) {
    // UNVERIFIED until W1-0 (Q5): that this rewrites a native Doc in place and keeps its id.
    // Metadata carries only the name: no `parents` (a Doc the person moved stays where it is) and
    // no `mimeType` (the file is already a Doc).
    const { body, contentType } = multipartBody({ name: a.name }, a.html)
    const url = `${UPLOAD_API}/files/${encodeURIComponent(fileId)}?uploadType=multipart&supportsAllDrives=true&fields=${encodeURIComponent(FILE_FIELDS)}`
    return toDriveFile(await this.call<ApiFile>('files.update(doc)', accessToken, url, {
      method: 'PATCH', headers: { 'content-type': contentType }, body,
    }))
  }
}

/** Removes this call's own token by value as well as by shape, in case it has an unusual shape. */
function scrub(text: string, accessToken: string): string {
  const byValue = accessToken.length >= 8 ? text.split(accessToken).join('[redacted]') : text
  return redactSecrets(byValue)
}
