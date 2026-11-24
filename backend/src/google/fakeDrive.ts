import {
  DriveError, DOC_MIME, FOLDER_MIME, oldestFirst, type DriveClient, type DriveFile,
} from '@/google/drive'

type FakeFile = DriveFile & { html?: string; ownerToken?: string }
type Method = keyof DriveClient

/**
 * An in-memory Drive for tests. Every test in `src/google/` and `src/export/` uses this, never
 * `GoogleDriveClient` (plan, Global Constraints).
 *
 * It behaves like the real API where the export's correctness depends on it: a missing id is
 * `not_found`, `getFile` returns trashed files as trashed while search skips them, an update keeps
 * the id and the parents, a create needs a parent that exists and is writable, and search is
 * oldest first. Where real Drive's behaviour is unverified (W1-0), the fake does what the spec
 * assumes, and `searchLag` reproduces the one documented exception.
 *
 * `root` is My Drive: it always exists and is always writable, as it is for every account.
 *
 * Visibility: a folder seeded with `ownerToken` is visible only to calls carrying that token, so
 * an isolation test can prove user A's export never reads user B's folder. Files created through
 * the fake are visible to every token, because a token refresh changes the token but not the
 * account, and a fake that tied files to the token would break every 401-and-retry test.
 */
export class FakeDriveClient implements DriveClient {
  files = new Map<string, FakeFile>()
  calls: { method: Method; accessToken: string; args: unknown }[] = []
  /** When true, `findByAppProperties` omits the file the most recent create made (Q6). */
  searchLag = false
  /** What `about` answers, per access token. A token with no entry is `unauthorized`. */
  accounts = new Map<string, { email: string; permissionId: string }>()

  private failures = new Map<Method, DriveError[]>()
  private nextId = 0
  private clock = Date.parse('2026-11-20T09:00:00.000Z')
  private lastCreatedId: string | null = null

  /** The next `times` calls of `method` throw `error` (recorded in `calls` all the same). */
  failNext(method: Method, error: DriveError, times = 1): void {
    const queue = this.failures.get(method) ?? []
    for (let i = 0; i < times; i++) queue.push(error)
    this.failures.set(method, queue)
  }

  seedFolder(
    id: string,
    name: string,
    opts: { canAddChildren?: boolean; trashed?: boolean; ownerToken?: string; parents?: string[] } = {},
  ): void {
    this.files.set(id, {
      id, name, mimeType: FOLDER_MIME, parents: opts.parents ?? ['root'],
      trashed: opts.trashed ?? false, canAddChildren: opts.canAddChildren ?? true,
      appProperties: {}, createdTime: this.tick(), ownerToken: opts.ownerToken,
    })
  }

  /** Simulates the person moving a file to the bin in Drive. */
  trash(id: string): void {
    const f = this.files.get(id)
    if (f) f.trashed = true
  }

  /** Simulates the person deleting a file for good. */
  remove(id: string): void {
    this.files.delete(id)
  }

  /** How many calls of `method` were made, failed ones included. */
  count(method: Method): number {
    return this.calls.filter((c) => c.method === method).length
  }

  /** Live (untrashed) files directly in `parentId`. */
  childrenOf(parentId: string): FakeFile[] {
    return [...this.files.values()].filter((f) => !f.trashed && f.parents.includes(parentId))
  }

  async about(accessToken: string) {
    this.record('about', accessToken, {})
    const account = this.accounts.get(accessToken)
    if (!account) throw new DriveError('unauthorized', 401, 'fake: no account for this token')
    return { ...account }
  }

  async getFile(accessToken: string, fileId: string) {
    this.record('getFile', accessToken, { fileId })
    return this.publicView(this.visible(accessToken, fileId))
  }

  async findByAppProperties(accessToken: string, props: Record<string, string>, opts: { mimeType?: string } = {}) {
    this.record('findByAppProperties', accessToken, { props, opts })
    return [...this.files.values()]
      .filter((f) => !f.trashed)
      .filter((f) => !f.ownerToken || f.ownerToken === accessToken)
      .filter((f) => !opts.mimeType || f.mimeType === opts.mimeType)
      .filter((f) => Object.entries(props).every(([k, v]) => f.appProperties[k] === v))
      .filter((f) => !(this.searchLag && f.id === this.lastCreatedId))
      .map((f) => this.publicView(f))
      .sort(oldestFirst)
  }

  async createFolder(accessToken: string, a: { name: string; parentId: string; appProperties: Record<string, string> }) {
    this.record('createFolder', accessToken, a)
    this.writableParent(accessToken, a.parentId)
    return this.publicView(this.insert({
      name: a.name, mimeType: FOLDER_MIME, parents: [a.parentId], canAddChildren: true, appProperties: { ...a.appProperties },
    }))
  }

  async renameFile(accessToken: string, fileId: string, name: string) {
    this.record('renameFile', accessToken, { fileId, name })
    const f = this.visible(accessToken, fileId)
    f.name = name
    return this.publicView(f)
  }

  async createDoc(accessToken: string, a: { name: string; parentId: string; html: string; appProperties: Record<string, string> }) {
    this.record('createDoc', accessToken, a)
    this.writableParent(accessToken, a.parentId)
    return this.publicView(this.insert({
      name: a.name, mimeType: DOC_MIME, parents: [a.parentId], canAddChildren: false,
      appProperties: { ...a.appProperties }, html: a.html,
    }))
  }

  async updateDoc(accessToken: string, fileId: string, a: { name: string; html: string }) {
    this.record('updateDoc', accessToken, { fileId, ...a })
    const f = this.visible(accessToken, fileId)
    f.name = a.name
    f.html = a.html
    return this.publicView(f)
  }

  // --- internals ------------------------------------------------------------------------------

  /** Records the call, then throws a queued failure for this method if there is one. */
  private record(method: Method, accessToken: string, args: unknown): void {
    this.calls.push({ method, accessToken, args: structuredClone(args) })
    const queue = this.failures.get(method)
    const failure = queue?.shift()
    if (failure) throw failure
  }

  private tick(): string {
    this.clock += 1000
    return new Date(this.clock).toISOString()
  }

  private insert(f: Omit<FakeFile, 'id' | 'trashed' | 'createdTime'>): FakeFile {
    this.nextId += 1
    const file: FakeFile = { ...f, id: `fake-file-${this.nextId}`, trashed: false, createdTime: this.tick() }
    this.files.set(file.id, file)
    this.lastCreatedId = file.id
    return file
  }

  private visible(accessToken: string, fileId: string): FakeFile {
    if (fileId === 'root') return this.root()
    const f = this.files.get(fileId)
    if (!f || (f.ownerToken && f.ownerToken !== accessToken)) {
      throw new DriveError('not_found', 404, `fake: file not found: ${fileId}`, 'notFound')
    }
    return f
  }

  private writableParent(accessToken: string, parentId: string): void {
    const parent = this.visible(accessToken, parentId)
    if (parent.mimeType !== FOLDER_MIME || !parent.canAddChildren) {
      throw new DriveError('no_access', 403, `fake: cannot add children to ${parentId}`, 'insufficientFilePermissions')
    }
  }

  private root(): FakeFile {
    return {
      id: 'root', name: 'My Drive', mimeType: FOLDER_MIME, parents: [], trashed: false,
      canAddChildren: true, appProperties: {}, createdTime: '2026-01-01T00:00:00.000Z',
    }
  }

  /** A copy without the fake-only fields, so a caller cannot mutate the store through a result. */
  private publicView(f: FakeFile): DriveFile {
    return {
      id: f.id, name: f.name, mimeType: f.mimeType, parents: [...f.parents], trashed: f.trashed,
      canAddChildren: f.canAddChildren, appProperties: { ...f.appProperties }, createdTime: f.createdTime,
    }
  }
}
