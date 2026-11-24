# Drive Export — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Each Murmur user connects a Google account, picks a default Drive folder, and exports lecture notes as Google Docs. Bulk exports either mirror Murmur's folders or pair each Murmur folder with a Drive folder, and a single lecture can be exported with its own destination. Exports show progress and per-lecture failures, and retries never duplicate a Doc.

**Spec:** `docs/superpowers/specs/2026-11-20-drive-export-design.md`. It is the authority for every JSON shape, table, state, error code and sentence. If this plan and the spec disagree, the spec wins; fix the plan in the same commit.

**Architecture:** The server owns OAuth (Web client, PKCE, offline) and keeps each user's refresh token AES-256-GCM-encrypted in `google_connections`. A `users` table and `devices.user_id` give "a user" a row, and every new table and query is scoped by it. Folders the app may write to (picked through Google's OAuth one-pick Picker, or created by the app) live in `drive_folders`, and pairings live in `folder_mappings`. An export is an `export_runs` row with one `export_items` row per capture, worked by a new runner (`src/export/run.ts`) that reuses the note runner's lease, fence and budget shape. `capture_exports` and Drive `appProperties` make every upload idempotent. Clients drive the runner by calling `POST /api/exports/run` and polling `GET /api/exports/:id`, as they already do for notes.

**Tech Stack:** TypeScript, Next.js 16 App Router on Vercel, Drizzle and Postgres, Vitest and PGlite. Google is reached with `fetch` against the Drive v3 REST API and the OAuth endpoints, so there are no new npm dependencies. Swift 6: MurmurKit (shared), SwiftUI on iOS 17 and macOS 14, and `AuthenticationServices` for the web auth session.

## Global Constraints

- **Agents never run `pnpm db:migrate`** (it writes production) **or `pnpm smoke:notes`** (it makes paid calls). An agent runs `pnpm db:generate`, hand-edits the SQL as task W1-1 says, commits, and **stops for the owner** to apply it. `tests/helpers/db.ts` replays `backend/drizzle/`, so tests need no applied migration.
- **No agent calls a real Google API.** Every test uses `FakeDriveClient` and `FakeGoogleOAuth`. A test that constructs `GoogleDriveClient` or `GoogleOAuthClient` with a real `fetch` is a defect even if it passes. The W1-0 script is written by an agent and **run only by the owner**.
- **Secrets:** `GOOGLE_CLIENT_SECRET`, `GOOGLE_TOKEN_KEY`, refresh tokens and access tokens must never appear in a commit, log line, fixture, response body or `last_error`. Tests use obvious fakes (`"test-client-secret"`, a fixed 32-byte test key). Copy the pattern in `missingGeneratorConfig` (`src/notes/factory.ts`): name the variable, never quote it.
- **Every Google REST shape here is UNVERIFIED** until W1-0 has been run. If Google disagrees with this plan, Google is right: fix the code and the plan, and say so in the commit.
- **User scoping is not optional.** Every function in `src/google/` and `src/export/` that reads or writes a user-owned row takes `userId: string` as an explicit parameter and filters on it. Other users' ids answer `404 not_found`.
- **An export may never touch the note pipeline:** no changes to `src/notes/job.ts` beyond importing its exports, no change to `/api/jobs/run`, and nothing written to `note_jobs` or `captures.status`.
- `pnpm test` and `pnpm typecheck` both pass in `backend/`. `swift test` passes at the repo root. Record the baseline counts first, and never finish below them.
- TDD: write the failing test, run it, see it fail for the right reason (report the message), then implement.
- Comments state *why*. Follow the house style in `schema.ts` and `notes/job.ts`.
- **Stage exact paths. Never `git add -A`.** One workstream equals one branch off `feature/drive-export` (`feature/drive-export-w1` and so on), merged back in dependency order.
- **File ownership is exclusive.** A workstream edits only the files in its row of the ownership table. If it needs a change in another workstream's file, it asks that owner (or the coordinator) and does not edit it.
- Constants, verbatim: `OAUTH_SESSION_TTL_MS = 600_000`, `EXPORT_DRAIN_BUDGET_MS = 25_000`, route `maxDuration = 60`, `ITEM_RESERVE_MS = 15_000`, `MAX_ITEM_ATTEMPTS = 5`, `driveBackoffMs(n) = min(1000 * 2 ** n + jitter(0..1000), 64_000)`, `ACCESS_TOKEN_EARLY_EXPIRY_MS = 60_000`, poll `nextPollMs = 2_000` while active. Import `STRANDED_AFTER_MS` from `src/notes/job.ts`; do not restate it.

## Human prerequisites (not tasks, and not an agent's to do)

- **A. Google Cloud setup:** the spec's "Google OAuth configuration checklist", items 1–7. W1 to W5 can all be written and tested without it.
- **B. Run the W1-0 verification script** once, with your own Google account, and paste its output into W1-0's "Answers" block. W1-4 (Drive client) and W1-6 (picker start) must read those answers before they are finalised.
- **C. Apply the migration** after W1-1 hands over: `cd backend && pnpm db:migrate`.
- **D. Answer the spec's "Decisions the user must make".** The plan is written to the recommendations. A different answer to 1, 3, 4, 6 or 7 changes W2. A different answer to 14 changes W1-6 only. **Done 2026-11-24: the user approved every recommendation**, so nothing in W1–W5 changes. Decision 14 still hangs on W1-0 Q1.

**Status, 2026-11-24 (W6):** W1–W6 are merged into `feature/drive-export`. What is left is the owner's: A (Google Cloud setup), B (run W1-0 and paste the answers below), C (apply the migration), then the "Manual verification" list at the end. The step-by-step version of A–C is in `backend/README.md`, "Google Drive export → Owner setup, in order".

## Workstreams, ownership and dependencies

| WS | Scope | Owns (creates or edits; nobody else touches these) |
|---|---|---|
| **W1** backend schema, OAuth, Drive client | users, scoping in auth, tables, token crypto, OAuth flows, Drive REST client and fake, folders and pairings, connection and picker routes | `backend/src/db/schema.ts`; `backend/drizzle/0007_*.sql`, `backend/drizzle/meta/*`; `backend/src/auth/deviceKey.ts`; `backend/src/app/api/devices/route.ts`; `backend/src/google/**` (new); `backend/src/app/api/google/**` (new); `backend/src/app/api/drive/**` (new); `backend/src/app/google/picker/route.ts` (new, fallback only); `backend/scripts/check-drive-export.ts` (new); tests `backend/tests/users.test.ts`, `auth.test.ts`, `googleCrypto.test.ts`, `googleOAuth.test.ts`, `googleDrive.test.ts`, `googleRoutes.test.ts`, `driveFolders.test.ts`, `backend/tests/helpers/google.ts` (new; shared fixtures) |
| **W2** backend export jobs and API | renderer, runner, idempotency, error table, export routes | `backend/src/export/**` (new); `backend/src/app/api/exports/**` (new); `backend/src/app/api/captures/[id]/exports/route.ts` (new); tests `backend/tests/exportRender.test.ts`, `exportRun.test.ts`, `exportIdempotency.test.ts`, `exportRoutes.test.ts`, `exportIsolation.test.ts`, `exportScenarios.test.ts` |
| **W3** MurmurKit client | models, copy, callback parsing, API methods, progress driver | `Sources/MurmurKit/Drive/**` (new); `Sources/MurmurKit/Sync/MurmurAPIClient.swift`; `Tests/MurmurTests/DriveModelsTests.swift`, `DriveAPIClientTests.swift`, `DriveExportTextTests.swift`, `GoogleCallbackTests.swift`, `ExportProgressDriverTests.swift` (all new) |
| **W4** iOS UI | web auth session, Settings group, export and progress sheets, single-lecture export, folder pairing | `ios/MurmurNotes/Sync/GoogleAuthSession.swift` (new); `ios/MurmurNotes/Views/Drive/**` (new); `ios/MurmurNotes/Views/SettingsView.swift`; `ios/MurmurNotes/Views/CaptureDetailView.swift`; `ios/MurmurNotes/Views/FoldersView.swift`; `ios/MurmurNotes/MurmurNotesApp.swift` (resume on foreground); `ios/MurmurNotes.xcodeproj/project.pbxproj` |
| **W5** Mac UI | web auth session, Drive settings tab, Library export, sidebar pairing | `Sources/MurmurCore/Drive/**` (new); `Sources/MurmurCore/UI/Drive/**` (new); `Sources/MurmurCore/UI/SettingsView.swift`; `Sources/MurmurCore/UI/Library/LibraryWindow.swift`; `Sources/MurmurCore/UI/Library/FolderSidebar.swift`; `Sources/MurmurCore/UI/Library/LibraryModel.swift`; `Sources/MurmurCore/MurmurApp.swift` (menu command); `Tests/MurmurTests/DriveSettingsModelTests.swift` (new) |
| **W6** verification and docs | cross-workstream review, isolation audit, docs, manual checklist | `backend/README.md`; `backend/.env.example`; `docs/WORKLOG.md` (one log entry); this plan's checkboxes and "Answers" blocks |

```
W1-0 (script; owner runs it) ─┐
W1-1 schema+migration ─▶ W1-2 auth scoping ─▶ W1-3 crypto ─▶ W1-4 Drive client+fake ─▶ W1-5 OAuth+connection ─▶ W1-6 picker+callback ─▶ W1-7 folders/mappings routes
         │                                                     │
         └──── W2 can start at W2-1 (render, pure) at once; W2-2 onward needs W1-1, W1-2 and W1-4 merged.
W3 can start at once against the spec's JSON (no backend needed: URLProtocol stubs).
W4 and W5 need W3-1..W3-3 merged (models, text, client); they never need the backend running.
W6 starts when W1 and W2 are merged; the final pass is after W4 and W5.
```

**The contract freeze, so W2 to W5 can run in parallel:** the spec's JSON shapes and the
TypeScript interfaces in W1-1, W1-4 and W1-5 below are frozen once those tasks merge. A change
after that needs a spec edit and notice to every affected workstream.

---

## W1: backend schema, OAuth and Drive client

All commands run from `backend/`.

### Task W1-0: The verification script (agent writes it, owner runs it)

**Files:** Create `backend/scripts/check-drive-export.ts`.

It answers the six facts the design rests on but could not verify. It uses real credentials from
`.env.local`, runs a local loopback redirect (`http://localhost:53682/callback`, which must be
added to the OAuth client for the run), and writes only inside a new folder named
`Murmur export check <timestamp>`.

- [x] Step 1: Write the script. It must:
  1. Build a **one-pick** authorize URL (`trigger_onepick=true`, `allow_folder_selection=true`, `mimetypes=application/vnd.google-apps.folder`, `prompt=consent`, `access_type=offline`, scope `drive.file` only, PKCE) for the **Web** client, print it, and wait for the redirect. Report whether `picked_file_ids` arrived. (Q1: does one-pick work with a Web client?)
  2. Exchange the code. Call `GET /drive/v3/about?fields=user(emailAddress,permissionId)`. (Q2: does `about.get` accept `drive.file` alone?)
  3. `POST /upload/drive/v3/files?uploadType=multipart` creating a Doc **inside the picked folder** from a small HTML body with `h1`, `h2`, `ul` and `b`, with `appProperties`. (Q3: can the app create a child in a picked folder? Q4: does HTML convert, and with which heading styles?)
  4. `PATCH /upload/drive/v3/files/<id>?uploadType=multipart` with new HTML. Check that the id is unchanged and the content replaced. (Q5: does an update rewrite a native Doc in place? This is the same question the 2026-10-02 spec raised.)
  5. `GET /drive/v3/files?q=appProperties has { key='murmurCaptureId' and value='check' } and trashed=false`, immediately after the create and again after 5 seconds. (Q6: is the `appProperties` search immediately consistent?)
  6. Print a JSON report. Never print a token.
- [x] Step 2: `pnpm typecheck`. Commit the script. **Stop and hand over.** Do not run it.

**Answers (owner pastes the output here):**
```
Q1 one-pick with Web client:
Q2 about.get under drive.file:
Q3 create in picked folder:
Q4 HTML → Doc conversion notes:
Q5 update in place keeps id:
Q6 appProperties search consistency:
```
If Q1 is "no", W1-6 uses the fallback (the hosted Picker). If Q2 is "no", W1-5 adds `openid email`
to the connect scope and reads the `id_token`. If Q5 is "no", W2-5 uses Drive `files.create` plus
record replacement, and the spec's "update in place" becomes "replace". Bring that to the user,
because it changes decision 4.

### Task W1-1: Tables and a migration with a backfill

**Files:** Modify `backend/src/db/schema.ts`. Generate `backend/drizzle/0007_*.sql` and `meta/`. Test `backend/tests/users.test.ts`; extend `backend/tests/schema.test.ts` only if its existing assertions enumerate tables (W1 owns it for this task).

- [x] Step 1: Write the failing tests. A fresh DB has a `users` table. After replaying 0000–0006, inserting a device, then replaying 0007, the device has the `is_default` user's id. Exactly one default user exists, and a second `is_default = true` insert violates the partial unique index. Every new table rejects a row without `user_id`. `capture_exports` rejects a duplicate `(user_id, google_account_id, capture_id, parent_drive_folder_id)`. A second active bulk `export_runs` row for one user is rejected, and a `finished` one is allowed.
  - Replaying in two halves needs a helper. Add `createTestDbUpTo(migrationPrefix)` and `applyRemainingMigrations(client, fromPrefix)` to `backend/tests/helpers/google.ts` (W1-owned). Do not edit `tests/helpers/db.ts`; it is shared by every test.
- [x] Step 2: Add every table, enum and index exactly as in the spec's "Data model": `users`, `devices.userId`, `google_connections`, `drive_folders`, `folder_mappings`, `oauth_sessions`, `export_runs`, `export_items`, `capture_exports`, and the enums. Each gets a doc comment in the house style explaining *why* (for example, why the default folder lives on the connection, and why `capture_exports` keys on `google_account_id` and not `connection_id`).
- [x] Step 3: `pnpm db:generate`. Hand-edit the generated SQL so that `devices.user_id` is added nullable, backfilled from the inserted default user, then `SET NOT NULL` (the spec's SQL block). Add a comment at the top of the file saying it was hand-edited and why.
- [x] Step 4: `pnpm test && pnpm typecheck`. Commit `src/db/schema.ts`, `drizzle/0007_*.sql`, `drizzle/meta/_journal.json`, `drizzle/meta/0007_snapshot.json`, `tests/users.test.ts`, `tests/helpers/google.ts`. **Hand over for prerequisite C.**

**Interfaces (frozen):** the Drizzle table objects and inferred row types: `type GoogleConnectionRow = typeof googleConnections.$inferSelect`, and likewise for `DriveFolderRow`, `FolderMappingRow`, `OAuthSessionRow`, `ExportRunRow`, `ExportItemRow` and `CaptureExportRow`.

### Task W1-2: `userId` in authentication, and registering a device to a user

**Files:** Modify `backend/src/auth/deviceKey.ts` and `backend/src/app/api/devices/route.ts`. Test `backend/tests/auth.test.ts`.

- [x] Step 1: Failing tests. `authenticateRequest` resolves to `{ ok: true, deviceId, userId }` (update the existing `toEqual` at line 59). `POST /api/devices` with no user fields joins the default user. With `{ userId }` naming an existing user it joins that user. An unknown `userId` gets `400 invalid_payload`. `{ newUser: { name } }` creates a user. Supplying both is a `400`. All of this stays behind the bootstrap secret (a `403` with it missing, as today).
- [x] Step 2: Implement. `AuthResult`'s ok branch gains `userId: string`; it comes from the same row select, so there is no extra query. Existing routes ignore it, so nothing else changes.
- [x] Step 3: `pnpm test && pnpm typecheck`. Commit.

### Task W1-3: Token encryption

**Files:** Create `backend/src/google/crypto.ts`, `backend/src/google/config.ts` and `backend/src/google/errors.ts`. Test `backend/tests/googleCrypto.test.ts`.

**Interfaces (frozen):**
```ts
// config.ts
export type GoogleConfig = { clientId: string; clientSecret: string; redirectUri: string;
  tokenKey: Buffer; previousTokenKey: Buffer | null;
  picker: { apiKey: string; projectNumber: string } | null }
export function missingGoogleConfig(): string | null   // names the first missing variable; never a value
export function googleConfig(): GoogleConfig          // throws if missingGoogleConfig() is non-null
// crypto.ts
export function encryptRefreshToken(token: string, userId: string, key: Buffer): string   // 'v1.<iv>.<tag>.<ct>'
export function decryptRefreshToken(blob: string, userId: string, keys: { current: Buffer; previous: Buffer | null }): string
export class TokenDecryptError extends Error {}
export function redactSecrets(text: string): string   // strips ya29.*, 1//*, Bearer *, mk_*, client secrets
// errors.ts (the closed user-facing table; W2 re-exports it)
export const EXPORT_ERROR_CODES = [/* exactly the spec's "Error taxonomy" codes */] as const
export type ExportErrorCode = (typeof EXPORT_ERROR_CODES)[number]
export const EXPORT_ERROR_MESSAGES: Record<ExportErrorCode, string>   // the spec's copy verbatim, {name}/{email} placeholders
export function exportErrorJson(code: ExportErrorCode, fill?: { name?: string; email?: string }): { code: ExportErrorCode; message: string }
```
- [x] Step 1: Failing tests, matching spec tests 22 (every message is in the table; placeholders filled only from the arguments) and 28: round-trip; a wrong `userId` fails; a tampered iv, tag or ciphertext fails; the previous key decrypts; the key length must be exactly 32 bytes; `missingGoogleConfig` names `GOOGLE_TOKEN_KEY` when it is unset and never echoes a value; `redactSecrets` removes each token shape.
- [x] Step 2: Implement with `node:crypto` `aes-256-gcm`, a 12-byte random iv, and `setAAD(Buffer.from(userId))`.
- [x] Step 3: Test, typecheck, commit.

### Task W1-4: The Drive client and its fake

**Files:** Create `backend/src/google/drive.ts` and `backend/src/google/fakeDrive.ts`. Test `backend/tests/googleDrive.test.ts`.

**Interfaces (frozen; W2 codes against these):**
```ts
export type DriveFile = { id: string; name: string; mimeType: string; parents: string[];
  trashed: boolean; canAddChildren: boolean; appProperties: Record<string, string>; createdTime: string }
export type DriveErrorKind = 'not_found' | 'unauthorized' | 'rate_limited' | 'storage_full'
  | 'no_access' | 'unavailable' | 'bad_request'
export class DriveError extends Error { kind: DriveErrorKind; status: number }  // message is redacted
export interface DriveClient {
  about(accessToken: string): Promise<{ email: string; permissionId: string }>
  getFile(accessToken: string, fileId: string): Promise<DriveFile>          // supportsAllDrives=true
  findByAppProperties(accessToken: string, props: Record<string, string>,
    opts?: { mimeType?: string }): Promise<DriveFile[]>                   // oldest first, trashed=false
  createFolder(accessToken: string, a: { name: string; parentId: string;
    appProperties: Record<string, string> }): Promise<DriveFile>
  renameFile(accessToken: string, fileId: string, name: string): Promise<DriveFile>
  createDoc(accessToken: string, a: { name: string; parentId: string; html: string;
    appProperties: Record<string, string> }): Promise<DriveFile>          // multipart, converts to a Google Doc
  updateDoc(accessToken: string, fileId: string, a: { name: string; html: string }): Promise<DriveFile>
}
export class GoogleDriveClient implements DriveClient { constructor(fetchImpl?: typeof fetch) }
export function docUrl(fileId: string): string
export function folderUrl(folderId: string): string
// fakeDrive.ts
export class FakeDriveClient implements DriveClient {
  files: Map<string, DriveFile & { html?: string }>
  calls: { method: keyof DriveClient; accessToken: string; args: unknown }[]
  failNext(method: keyof DriveClient, error: DriveError, times?: number): void
  seedFolder(id: string, name: string, opts?: { canAddChildren?: boolean; trashed?: boolean; ownerToken?: string }): void
  searchLag: boolean   // when true, findByAppProperties omits files created in the last call (Q6)
}
```
- [x] Step 1: Failing tests against `GoogleDriveClient` with an **injected stub `fetch`** (no network). These assert the request method, URL, query (`fields`, `supportsAllDrives=true`, `includeItemsFromAllDrives=true` on list, `uploadType=multipart`), the multipart body (a metadata part with `mimeType: application/vnd.google-apps.document`, `parents`, `appProperties`; a media part with `text/html`), the `appProperties has {…}` query escaping (single quotes in values are escaped), and the mapping of status and reason to a `DriveErrorKind`: 404 → `not_found`; 401 → `unauthorized`; 429, and 403 with `userRateLimitExceeded` or `rateLimitExceeded` → `rate_limited`; 403 `storageQuotaExceeded` → `storage_full`; 403 `insufficientFilePermissions` or `forbidden` → `no_access`; 5xx or a network throw → `unavailable`. A `DriveError` message never contains the access token. Separate tests cover `FakeDriveClient` behaving the same for the cases W2 relies on.
- [ ] Step 2: Implement over `fetch`. Mark each URL with `// UNVERIFIED until W1-0` until the answers are in, then remove the markers in a follow-up commit that quotes the answers. *(Implemented. The `UNVERIFIED until W1-0` markers stay until the owner has run the script and pasted the answers; removing them is the follow-up commit.)*
- [x] Step 3: Test, typecheck, commit.

### Task W1-5: OAuth, the connection and the access token

**Files:** Create `backend/src/google/oauth.ts`, `backend/src/google/fakeOAuth.ts`, `backend/src/google/connection.ts` and `backend/src/google/sessions.ts`. Test `backend/tests/googleOAuth.test.ts`.

**Interfaces (frozen):**
```ts
// oauth.ts
export interface GoogleOAuth {
  authorizeUrl(a: { state: string; codeChallenge: string; pick?: { multiple: boolean };
    loginHint?: string }): string
  exchangeCode(code: string, codeVerifier: string): Promise<{ refreshToken: string;
    accessToken: string; expiresInS: number; scope: string }>
  refresh(refreshToken: string): Promise<{ accessToken: string; expiresInS: number; refreshToken?: string }>
  revoke(token: string): Promise<boolean>
}
export class GoogleOAuthError extends Error { kind: 'invalid_grant' | 'unavailable' | 'bad_request' }
export const DRIVE_FILE_SCOPE = 'https://www.googleapis.com/auth/drive.file'
// connection.ts
export type GoogleDeps = { db: Database; oauth: GoogleOAuth; drive: DriveClient; config: GoogleConfig }
export async function getConnection(db: DbClient, userId: string): Promise<GoogleConnectionRow | null>
export async function accessTokenFor(deps: GoogleDeps, userId: string): Promise<
  { ok: true; token: string; connection: GoogleConnectionRow }
  | { ok: false; code: 'not_connected' | 'needs_reconnect' }>
  // cached per connection id until expiry - ACCESS_TOKEN_EARLY_EXPIRY_MS; on invalid_grant sets
  // status needs_reconnect AND sets the user's active runs to paused_reconnect (one UPDATE on export_runs)
export function invalidateAccessToken(connectionId: string): void   // W2 calls this on a Drive 401
export async function withDriveRetryOn401<T>(deps: GoogleDeps, userId: string,
  call: (token: string) => Promise<T>): Promise<T>                  // refresh once and retry once
export async function disconnect(deps: GoogleDeps, userId: string): Promise<
  { disconnected: boolean; revoked: boolean; cancelledRuns: number }>
export function connectionJson(row: GoogleConnectionRow, defaultFolder: DriveFolderRow | null): ConnectionJson
// sessions.ts
export async function startSession(deps: GoogleDeps, a: { userId: string; deviceId: string;
  purpose: 'connect' | 'pick'; target: PickTarget; multiple?: boolean }): Promise<{ sessionId: string; authorizeUrl: string }>
export async function completeCallback(deps: GoogleDeps, query: URLSearchParams): Promise<
  { sessionId: string | null; result: 'ok' | 'cancelled' | 'error'; code?: ExportErrorCode }>
```
- [x] Step 1: Failing tests (spec tests 4, 5, 17 for the token part, 25, 26). The authorize URL has only the `drive.file` scope, `S256`, `access_type=offline`, `prompt=consent`, and the picker parameters only when `pick` is set. `startSession` stores `sha256(state)`, never `state`. The callback claims the session once (a replay gives `session_expired`), an expired session gives `session_expired`, `error=access_denied` gives `cancelled`, and a B-session callback writes only B's rows. Connect upserts the connection and replaces it for a different account. Reconnecting the same account resumes `paused_reconnect` runs (insert an `export_runs` row directly). Picking from a different account gives `account_mismatch` and nothing is stored. `accessTokenFor` caches, refreshes after expiry, and on `invalid_grant` marks `needs_reconnect` and pauses runs. `disconnect` cancels runs, calls `revoke`, deletes the connection (cascading to folders and mappings), keeps `capture_exports`, and reports `revoked: false` without failing when revoke throws.
- [x] Step 2: Implement. `GoogleOAuthClient` posts `application/x-www-form-urlencoded` to `https://oauth2.googleapis.com/token` and `https://oauth2.googleapis.com/revoke` (UNVERIFIED until W1-0). Errors are redacted.
- [x] Step 3: Test, typecheck, commit.

### Task W1-6: Picker start, callback and session routes

**Files:** Create `backend/src/app/api/google/connection/route.ts` (GET, DELETE), `connection/start/route.ts`, `connection/default-folder/route.ts`, `oauth/callback/route.ts`, `sessions/[id]/route.ts` and `picker/start/route.ts`, plus `backend/src/google/deps.ts` (the production `GoogleDeps` factory). Create `backend/src/app/google/picker/route.ts` **only if W1-0 Q1 is "no"**. Test `backend/tests/googleRoutes.test.ts`.

- [x] Step 1: Failing route tests (handlers imported and called with `Request` objects, as `captureRoutes.test.ts` does). Check the shapes, statuses and `503 not_configured` exactly as the spec says. The callback always answers `302` to `murmur://google/done?session=…&result=…` and never reflects Google's query values. `/sessions/:id` for another user's session gives `404`. `picker/start` with no connection gives `409 not_connected`.
- [x] Step 2: Implement. Routes get their deps through `googleDeps()` in `deps.ts`. Tests inject fakes by calling the exported `handle…(request, deps)` functions that each `route.ts` wraps. That is the seam, and it keeps `route.ts` files thin.
- [ ] Step 3 (fallback only): `GET /google/picker?session=<id>&t=<pageToken>` returns HTML that loads `https://apis.google.com/js/api.js`, builds a `DocsView` with `setIncludeFolders(true)`, `setSelectFolderEnabled(true)` and `setMimeTypes('application/vnd.google-apps.folder')`, plus `setDeveloperKey`, `setAppId(projectNumber)` and `setOAuthToken(<short-lived access token>)`. On pick it POSTs the ids to `/api/google/sessions/:id/picks` (page-token authenticated, single use), then navigates to `murmur://google/done`. `picker/start` returns this page's URL as `authorizeUrl`. The client contract is unchanged. *(Not built: needed only if W1-0 Q1 is "no".)*
- [x] Step 4: Test, typecheck, commit.

### Task W1-7: Drive folders and pairings

**Files:** Create `backend/src/google/folders.ts`, `backend/src/app/api/drive/folders/route.ts`, `backend/src/app/api/drive/mappings/route.ts` and `backend/src/app/api/drive/mappings/[folderId]/route.ts`. Test `backend/tests/driveFolders.test.ts`.

**Interfaces (frozen; W2 uses `ensureChildFolder` and `resolveFolder`):**
```ts
export async function listDriveFolders(db: DbClient, userId: string): Promise<DriveFolderRow[]>
export async function recordPickedFolder(deps: GoogleDeps, userId: string, file: DriveFile): Promise<DriveFolderRow>
export async function resolveFolder(deps: GoogleDeps, userId: string, ref: string /* drive_folders.id or 'root' */):
  Promise<{ ok: true; row: DriveFolderRow | null; driveFolderId: string; name: string }
        | { ok: false; code: 'not_found' | 'destination_missing' | 'destination_no_access' }>
  // files.get; refreshes the stored name; 404/trashed → destination_missing; !canAddChildren → destination_no_access
export async function ensureChildFolder(deps: GoogleDeps, userId: string, a: { parentDriveFolderId: string;
  name: string; murmurFolderId?: string; requestId?: string }): Promise<DriveFolderRow>
  // drive_folders lookup → appProperties search → create; renames if murmurFolderId's name changed
export async function setMapping(db: DbClient, userId: string, folderId: string, driveFolderRef: string): Promise<...>
export async function removeMapping(db: DbClient, userId: string, folderId: string): Promise<boolean>
export async function listMappings(db: DbClient, userId: string): Promise<{ folderId: string; folderName: string; driveFolder: DriveFolderRow }[]>
export function driveFolderJson(row: DriveFolderRow): DriveFolderRefJson
```
- [x] Step 1: Failing tests (spec tests 3 for folders and mappings, 9 for folder rename, 11, 27). Include a repeated `requestId` giving one create; a crash after create recovered through `appProperties`; `mapFolderId` saving the pairing; B's ref giving `404` for A; and `parent: "root"` creating in My Drive.
- [x] Step 2: Implement. Step 3: test, typecheck, commit. **W1 is done:** merge `feature/drive-export-w1` into `feature/drive-export`.

---

## W2: export jobs and API

All commands run from `backend/`. W2-1 needs nothing. W2-2 onward need W1-1, W1-2, W1-4 and W1-5 merged (rebase onto `feature/drive-export`).

### Task W2-1: The renderer (pure)

**Files:** Create `backend/src/export/sections.ts` and `backend/src/export/render.ts`. Test `backend/tests/exportRender.test.ts`.

```ts
export type RenderInput = { capture: { id: string; title: string; type: string; startedAt: Date;
  durationSeconds: number; status: string }; folder: { name: string; subject: string | null } | null;
  note: { id: string; sections: NoteSections; model: string; generatedAt: Date } | null;
  transcript: string | null; includeTranscript: boolean; timeZone: string }
export function docName(i: RenderInput): string            // '2026-09-18 — Rates of reaction'
export function renderCaptureHtml(i: RenderInput): string  // deterministic; HTML-escapes every value
export function contentHash(name: string, html: string): string
```
- [x] Step 1: Failing tests (spec test 29). Check byte-identity with the clock moved; that every section key in `prompts.ts` has a heading (iterate the schema's section keys so a new subject section fails the test); labelled fields; absent optional fields omitted; the latest note only (the caller chooses it, and the test pins the function's contract); transcript gating; the "Exporting again from Murmur replaces the contents of this document." line; escaping of `<script>` in a title; and the date in `timeZone` (a 23:30 UTC lecture in `America/New_York` versus `Asia/Tokyo`).
- [x] Step 2: Implement. Take the headings from the same label table the apps use (`Sources/MurmurKit/Capture/SectionCatalogue.swift` is the client's). Copy the strings into `sections.ts` with a comment naming the Swift file, and add a test that fails if the two lists differ in count (read the Swift file as text). Step 3: test, typecheck, commit.

### Task W2-2: Classifying Drive errors, and backoff

**Files:** Create `backend/src/export/failure.ts`. Test it in `exportRun.test.ts`.

```ts
export { EXPORT_ERROR_CODES, EXPORT_ERROR_MESSAGES, exportErrorJson, type ExportErrorCode } from '@/google/errors'
export function classifyDriveError(e: unknown): { code: ExportErrorCode; transient: boolean; stopRun: boolean }
export function driveBackoffMs(attempts: number, random?: () => number): number
```
- [x] Steps: test-first (the classification table in the spec's "Rate limits" section, and the backoff curve with an injected `random`), implement, commit. The closed message table itself is W1's (W1-3, `src/google/errors.ts`), so that W1's callback can return codes without depending on W2.

### Task W2-3: Creating a run and preparing it

**Files:** Create `backend/src/export/runs.ts` and `backend/src/export/plan.ts`. Test `backend/tests/exportRun.test.ts`.

```ts
export type ExportRequest = { kind: 'bulk'; mode: 'mirror' | 'map'; destination?: string;
  unmapped?: 'default' | 'create' | 'skip'; includeTranscript?: boolean; timeZone?: string }
  | { kind: 'single'; captureId: string; destination?: string; includeTranscript?: boolean; timeZone?: string }
export function parseExportRequest(body: unknown): { ok: true; value: ExportRequest } | { ok: false; error: string }
export async function createRun(deps: GoogleDeps, userId: string, deviceId: string, req: ExportRequest):
  Promise<{ ok: true; run: ExportRunRow } | { ok: false; status: 404 | 409; error: string; runId?: string }>
export async function prepareRun(deps: GoogleDeps, run: ExportRunRow): Promise<'running' | 'failed' | 'paused_reconnect'>
export async function userCaptureIds(db: DbClient, userId: string): Promise<string[]>  // via devices.user_id; lecture+meeting; started_at, id
```
- [x] Steps: test-first (spec tests 6, 9, 10, 19, plus the second-bulk `409`), implement (prepare follows the spec's "Prepare" list exactly; folder work goes through W1's `ensureChildFolder` and `resolveFolder`), commit.

### Task W2-4: The runner

**Files:** Create `backend/src/export/run.ts`. Test `backend/tests/exportRun.test.ts`.

```ts
export async function claimNextItem(db: Database, userId: string): Promise<ExportItemRow | null> // version CAS; pending & due, or running & stranded; only active runs
export async function advanceItem(deps: GoogleDeps, item: ExportItemRow): Promise<'done' | 'skipped' | 'failed' | 'retry' | 'paused'>
export async function drainExports(deps: GoogleDeps, userId: string, opts?: { budgetMs?: number; itemReserveMs?: number }):
  Promise<{ steps: number; active: number }>   // prepares pending runs first, then items; finishes runs with no open items
export async function runSummary(db: DbClient, userId: string, runId: string): Promise<ExportRunSummaryJson | null>
export async function retryRun(db: DbClient, userId: string, runId: string, itemIds?: string[]): Promise<...>
export async function cancelRun(db: DbClient, userId: string, runId: string): Promise<...>
```
- [x] Steps: test-first (spec tests 15–18, 20, 21, 24), implement (the item algorithm in the spec's "Advance one item", with W2-5 supplying the idempotent upload), commit.

### Task W2-5: Idempotent upload

**Files:** Create `backend/src/export/records.ts`. Test `backend/tests/exportIdempotency.test.ts`.

```ts
export async function exportOne(deps: GoogleDeps, a: { userId: string; googleAccountId: string; captureId: string;
  parentDriveFolderId: string; name: string; html: string; hash: string; noteId: string | null; exportItemId: string }):
  Promise<{ fileId: string; outcome: 'created' | 'updated' | 'unchanged' | 'recreated' | 'adopted' }>
export async function exportsForCapture(db: DbClient, userId: string, captureId: string): Promise<CaptureExportRow[]>
```
- [x] Steps: test-first (spec tests 12–14, with `FakeDriveClient.failNext` and a db wrapper that throws once on the upsert, and `searchLag` for the documented residual window, asserting the duplicate is logged and the oldest kept), implement, commit.

### Task W2-6: Export routes

**Files:** Create `backend/src/app/api/exports/route.ts` (POST, GET), `exports/[id]/route.ts`, `exports/[id]/retry/route.ts`, `exports/[id]/cancel/route.ts`, `exports/run/route.ts` (`maxDuration = 60`) and `backend/src/app/api/captures/[id]/exports/route.ts`. Test `backend/tests/exportRoutes.test.ts`.

- [x] Step 1: Failing tests for every row of the spec's Exports table: statuses, shapes, `nextPollMs`, `?items=` filtering, `404` for others' ids, and `503 not_configured`. `POST /api/exports` calls `after()` with a drain. Mock `next/server`'s `after` as the existing capture route tests do.
- [x] Step 2: Implement with the same `handle…(request, deps)` seam as W1-6. Step 3: commit.

### Task W2-7: Scenario and isolation suites

**Files:** Create `backend/tests/exportScenarios.test.ts` and `backend/tests/exportIsolation.test.ts`.

- [x] Step 1: `exportScenarios.test.ts`: spec test 7 (**the Math pairing**, written exactly as the spec says, including "no folder created" and the second run with zero creates) and test 8 (**the per-lecture override**), end to end through the route handlers with fakes.
- [x] Step 2: `exportIsolation.test.ts`: spec test 3 in full (**user A cannot see or use user B's connection and pairings**). It uses two users, two devices, two fake access tokens, and asserts on rows as well as responses.
- [x] Step 3: Both pass. `pnpm test && pnpm typecheck`. Commit. **W2 is done.**

---

## W3: MurmurKit client

Runs from the repo root. `swift test`. It needs only the spec's JSON, never a running backend.

### Task W3-1: Models

**Files:** Create `Sources/MurmurKit/Drive/DriveModels.swift`. Test `Tests/MurmurTests/DriveModelsTests.swift`.

`public struct GoogleConnection`, `DriveFolderRef`, `FolderMapping`, `ExportRunSummary` (with `Counts`), `ExportItemSummary`, `ExportError`, `CaptureExportLocation`, and `public enum ExportErrorCode: String` with `case unknownValue` as a decoding fallback (decoding an unrecognised raw value maps there), plus `ExportRunStatus`, `ExportItemStatus` and `ExportOutcome` with the same fallback. All are `Codable, Equatable, Sendable`, with dates decoded the way `Folder` decodes them.

- [x] Steps: test-first from JSON literals copied from the spec (spec test 30), implement, commit.

### Task W3-2: Copy, callback parsing and the request types

**Files:** Create `Sources/MurmurKit/Drive/DriveExportText.swift`, `Sources/MurmurKit/Drive/GoogleCallback.swift` and `Sources/MurmurKit/Drive/ExportRequest.swift`. Test `DriveExportTextTests.swift` and `GoogleCallbackTests.swift`.

- `DriveExportText`: every user-visible string in the spec's "Client UX" and error table, as static functions. Examples: `countsLine(_ counts:) -> "Done 30 · Unchanged 5 · Skipped 2 · Failed 0"`, `progressTitle(done:total:) -> "37 of 214"`, `intoLine(_:)`, `privacyFootnote`, `disconnectConfirmation`, `shortLabel(for code:)` (the chip text), and `exportButton(count:)` ("Export 214 lectures", or "Export 1 lecture"). Messages from the server are displayed as sent. `DriveExportText.fallbackMessage(for:)` covers `unknownValue`.
- `GoogleCallback.parse(_ url: URL) -> (sessionId: String, result: Result)?`. It accepts only the scheme `murmur`, host `google`, path `/done`.
- `ExportRequest`: a Swift mirror of the POST body. `timeZone` defaults to `TimeZone.current.identifier`.
- [x] Steps: test-first (spec tests 32 and 34), implement, commit.

### Task W3-3: API client methods

**Files:** Modify `Sources/MurmurKit/Sync/MurmurAPIClient.swift`. Create `Sources/MurmurKit/Drive/DriveAPI.swift` (a protocol for test seams). Test `DriveAPIClientTests.swift`.

`public protocol DriveExporting: Sendable` with one method per route, and `MurmurAPIClient: DriveExporting` implementing them in an `extension` at the end of `MurmurAPIClient.swift`: `googleConnection()`, `startGoogleConnect()`, `googleSession(id:)`, `disconnectGoogle()`, `setDefaultFolder(ref:)`, `startPicker(target:multiple:)`, `driveFolders()`, `createDriveFolder(name:parent:requestId:mapFolderId:)`, `mappings()`, `setMapping(folderId:ref:)`, `removeMapping(folderId:)`, `startExport(_:)`, `activeExports()`, `export(id:items:)`, `runExports()`, `retryExport(id:itemIds:)`, `cancelExport(id:)` and `captureExports(captureId:)`. `throwIfFailure` gains `409` handling: add `APIError.conflict(code: String, runId: String?)`. That is a new case, so update `isRetryable` (false) and `errorDescription` (using `DriveExportText`).

- [x] Steps: test-first with the existing `StubProtocol` pattern (spec test 31), implement, commit. **Merge W3-1..3 now** so W4 and W5 can start.

### Task W3-4: The progress driver

**Files:** Create `Sources/MurmurKit/Drive/ExportProgressDriver.swift`. Test `ExportProgressDriverTests.swift`.

`public actor ExportProgressDriver` with `init(api: DriveExporting, sleep: @Sendable (Duration) async throws -> Void = Task.sleep)`, `func follow(runId:) -> AsyncStream<ExportRunSummary>`, `func resumeActive() async` and `func stop(runId:)`. It is modelled on `NoteJobDriver`: one loop per run; it calls `runExports()` until `active == 0` and polls `export(id:)` every `nextPollMs`; it stops at `nil`; and it backs off with `BackoffPolicy` on retryable `APIError`s.

- [x] Steps: test-first (spec test 33), implement, commit. **W3 is done.**

---

## W4: iOS UI

Needs W3-1..3 merged, plus W3-4 before task W4-4. Build with Xcode for the simulator. Each new
file is added to `ios/MurmurNotes.xcodeproj/project.pbxproj` (the project has no synchronized
groups; add a `PBXFileReference`, a `PBXBuildFile` and the group child entry for each, by hand or
with a script that is not committed). All colours and type go through `\.murmurTheme` and the
existing components (`GroupLabel`, `GroupSurface`, `GroupFootnote`, `WideAccentButton`,
`OutlinedDestructiveButton`). There are no colour literals, as in `SettingsView.swift`.

### Task W4-1: The web auth session
**Files:** Create `ios/MurmurNotes/Sync/GoogleAuthSession.swift`.
`@MainActor final class GoogleAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding` with `func run(authorizeUrl: URL) async -> URL?` (nil if the person cancelled), `callbackURLScheme "murmur"` and `prefersEphemeralWebBrowserSession = false`. The caller always follows with `googleSession(id:)`.
- [ ] Implement, check on a simulator that cancelling returns nil, and commit. *(Implemented and merged. The simulator check that cancelling returns nil is in the owner's manual checklist below, item 1.)*

### Task W4-2: The Settings group
**Files:** Create `ios/MurmurNotes/Views/Drive/DriveSettingsGroup.swift` and `ios/MurmurNotes/Views/Drive/DriveDefaultFolderSheet.swift`. Modify `ios/MurmurNotes/Views/SettingsView.swift` (insert `DriveSettingsGroup()` between `speechModelGroup` and `phoneGroup`, and nothing else).
- [x] Implement the not-connected, connected and needs-reconnect states and the default-folder sheet, exactly as in the spec's iPhone section, with every string from `DriveExportText`. VoiceOver labels on each row. Dynamic Type through `murmurText`. Commit.

### Task W4-3: Folder pairing
**Files:** Create `ios/MurmurNotes/Views/Drive/DriveFolderMappingView.swift`. Modify `ios/MurmurNotes/Views/FoldersView.swift` (add "Drive folder…" to `actions(folder)` only).
- [x] Implement the per-folder choices (Choose…, Create “X” in <default>, Put in <default>, Don't export) and commit.

### Task W4-4: Bulk export and progress
**Files:** Create `ios/MurmurNotes/Views/Drive/DriveExportSheet.swift` and `ios/MurmurNotes/Views/Drive/DriveExportProgressView.swift`. Modify `ios/MurmurNotes/MurmurNotesApp.swift` (call `ExportProgressDriver.resumeActive()` on `scenePhase == .active`).
- [x] Implement mirror and map, the destination row, the transcript toggle, the start button, progress with the counts line, the failed and skipped lists, "Try these again", "Open in Drive" and the paused state. A `409 export_in_progress` opens the existing run. Commit.

### Task W4-5: Single-lecture export
**Files:** Create `ios/MurmurNotes/Views/Drive/SingleExportSheet.swift`. Modify `ios/MurmurNotes/Views/CaptureDetailView.swift` (an `editMenu` item "Export to Google Drive…", the sheet presentation, and the "In Drive: …" line under the title).
- [x] Implement the override destination and show the result line, then commit. **W4 is done.**

## W5: Mac UI

Needs W3-1..3 merged (W3-4 before W5-3). `swift test`, then `Scripts/bundle.sh debug`.

### Task W5-1: The web auth session and a settings model
**Files:** Create `Sources/MurmurCore/Drive/GoogleAuthSession.swift` (anchored to the key window) and `Sources/MurmurCore/Drive/DriveSettingsModel.swift` (an `@Observable` holding the connection, folders, mappings and active run, driven by `DriveExporting`; it does not use SwiftUI). Test `Tests/MurmurTests/DriveSettingsModelTests.swift` with a fake `DriveExporting`.
- [x] Test-first on the model's state transitions (connect → choose default, needs reconnect, disconnect), implement, commit.

### Task W5-2: The Drive settings tab
**Files:** Create `Sources/MurmurCore/UI/Drive/DriveSettingsTab.swift` and `Sources/MurmurCore/UI/Drive/FolderMappingTable.swift`. Modify `Sources/MurmurCore/UI/SettingsView.swift` (one `.tabItem { Label("Drive", systemImage: "externaldrive") }` after Account).
- [x] Implement in the existing `Form`/`Section` style, with strings from `DriveExportText`, and commit.

### Task W5-3: Library export
**Files:** Create `Sources/MurmurCore/UI/Drive/DriveExportSheet.swift`, `Sources/MurmurCore/UI/Drive/SingleExportPopover.swift` and `Sources/MurmurCore/UI/Drive/ExportProgressSheet.swift`. Modify `LibraryWindow.swift` (toolbar "Export" when a lecture is selected; the progress sheet), `FolderSidebar.swift` (context-menu "Drive folder…"; footer "Exporting to Drive · 37 of 214"), `LibraryModel.swift` (expose the selected capture's export locations and the active run), and `MurmurApp.swift` (the "Export All to Google Drive…" command).
- [x] Implement the same flows as iOS, and commit. **W5 is done.**

## W6: verification and docs

### Task W6-1: Docs
**Files:** Modify `backend/README.md` and `backend/.env.example`.
- [x] README: add the variables to the environment table; a "Google Drive export" section (the routes, linking the spec for shapes); "Users" (the default user, `userId`/`newUser` on registration); the Testing-versus-Production 7-day trap; and the stable preview alias. `.env.example`: names and comments only, never values. Commit.

### Task W6-2: Cross-workstream review
- [x] On `feature/drive-export` with W1 and W2 merged: `pnpm test && pnpm typecheck`; all counts at or above baseline.
- [x] Isolation audit: `grep -n "from(googleConnections\|from(driveFolders\|from(folderMappings\|from(exportRuns\|from(exportItems\|from(captureExports" -r src`. Every hit must be in a function taking `userId` with `eq(<table>.userId, userId)` in its `where` (or be a join from a row already so filtered). List each hit and its verdict in the commit message.
- [x] Scope audit: `grep -rn "googleapis.com/auth" src` shows only `drive.file` (and `openid email` only if W1-0 Q2 required it).
- [x] Secret audit: `grep -rn "console\.\(log\|error\)" src/google src/export`, and check that every logged value went through `redactSecrets`.
- [x] `swift test` with W3, W4 and W5 merged; the iOS build succeeds; `Scripts/bundle.sh debug` succeeds.
- [x] Add one WORKLOG entry: what was built, test counts, and that the migration and W1-0 are owner steps.

## Manual verification (owner, real Google, after A–C)

**Before you start:**
- [ ] The migration is applied (`pnpm db:migrate`), and the deployment you test against has all four `GOOGLE_*` variables. A preview deployment needs the stable alias from the README, because any other preview answers "Google Drive export isn't set up on this server yet."
- [ ] The consent screen is **published to Production**. In Testing, step 8 below passes by accident: the 7-day token expiry looks exactly like a revoked key.
- [ ] W1-0 has been run and its answers pasted above. If Q1 was "no", stop: the Picker steps below need the fallback built first.
- [ ] The iPhone and the Mac are registered as devices of the same user. Existing installs are, because the migration assigned every device to "Owner".
- [ ] Your library has at least one folder called "Math" holding two or more lectures with notes, one unfiled lecture with notes, and one lecture whose notes are still generating (or a dictation), so you can see a "Skipped" row.

**On the iPhone:**
- [ ] 1. Settings → GOOGLE DRIVE → **Connect Google Drive**. The system sheet opens Google, already signed in. Consent lists only "See, edit, create and delete only the specific Google Drive files you use with this app". Afterwards the row reads "Account: <your email>". Also check once that closing the sheet with **Cancel** returns to Settings with no message and no change (W4-1's "cancelling returns nil").
- [ ] 2. With no default folder, the app goes straight to "Choose a default folder". Choose one with **Choose a Drive folder…** (Google's picker shows folders only). Then disconnect, connect again, and try **Make a “Murmur” folder in My Drive** instead: a "Murmur" folder appears at the top of My Drive.

**On the Mac:**
- [ ] 3. Settings → **Drive** shows the same account and default folder. Two devices share one connection.

**Exports** (either device; do 4 on the phone and 5 on the Mac, so both UIs get a full run):
- [ ] 4. Folders in Drive → "Math" → **Choose a Drive folder…**, and pick an existing Drive folder named "Math". Export all lectures → **Choose a folder for each** → Export. Progress reads "Exporting to Google Drive", "N of M", and "Done · Unchanged · Skipped · Failed", with no percentage. In Drive, Math's lectures are directly inside your "Math" folder, the unfiled one is in the default folder, and **no new folder was made**. The generating or dictation lecture appears under "Skipped (n)" with its reason.
- [ ] 5. Export all lectures → **Match my folders** → into a new, empty Drive folder. There is one Drive folder per Murmur folder that has lectures, and unfiled lectures sit directly in the destination, not in an "Unfiled" subfolder. Run it again: the counts line shows them all as "Unchanged", and no folders or Docs are added.
- [ ] 6. Open one Math lecture → **Export to Google Drive…** → Change… → pick another folder → Export. The Doc appears there; the copy in "Math" is untouched. The lecture shows "In Drive: Math, <other>". Export it to the same place again: the same Doc is updated, and its URL is unchanged. Open the Doc: its first lines say that exporting again replaces its contents.
- [ ] 7. **Resume and retry.** Start a bulk export, then kill the app mid-way (swipe it away on iPhone; ⌘Q on the Mac). Reopen it. The export carries on from where it stopped **without opening any Drive screen**: on the Mac, the Library sidebar footer reads "Exporting to Drive · N of M" soon after launch. Then start another run and switch on airplane mode (or turn off Wi-Fi on the Mac) mid-export. Failed rows say "Google Drive didn't respond. Try again." Reconnect the network and press **Try these again**: they finish, and the Drive folder holds exactly one Doc per lecture.
- [ ] 8. **Reconnect.** With an export running, remove Murmur at myaccount.google.com → Security → Third-party apps & services. The progress screen and Settings say "Murmur can't reach your Google Drive any more…" with **Connect again**, and the run shows as paused. Connect again with the **same** account. The paused run carries on by itself, with no need to press Export again, and finishes with no duplicates. Then try connecting again with a **different** account while a run is paused: it is refused with "That's a different Google account…", and the run stays paused.
- [ ] 9. **Disconnect** (confirm the dialog: "Docs already in your Drive stay there. Murmur stops adding to them."). The Docs are still in Drive, and within a minute Google's third-party-access page no longer lists Murmur. Connect the same account again and export a lecture you exported before: the same Doc is updated, not duplicated.
- [ ] 10. Add one exported Doc to NotebookLM as a source. Its headings, bullet lists and labelled fields read correctly.

**Afterwards:**
- [ ] Remove `http://localhost:53682/callback` from the OAuth client, if it is still there.
- [ ] Note any failure in `docs/WORKLOG.md`, with the step number.
