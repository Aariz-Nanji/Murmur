# Exporting notes to Google Drive

Written 2026-11-20. Status: designed, not built. Plan:
`docs/superpowers/plans/2026-11-20-drive-export.md`.

## What this is

A Murmur user connects the Google account they choose, picks a default Drive folder, and exports
their lecture notes into Drive as Google Docs. They can export everything at once or one lecture at
a time, and for a bulk export they choose how Murmur folders land in Drive:

- **Match my folders** (mirror): under the chosen Drive folder, Murmur makes one Drive folder per
  Murmur folder and puts each lecture's Doc in it.
- **Choose a Drive folder for each** (map): each Murmur folder is paired with a Drive folder that
  already exists, or with one created from the export screen. Lectures in the Murmur folder
  "Math" go **directly** into the Drive folder paired with Math, with no extra subfolder.

In both modes, lectures with no Murmur folder go straight into the default Drive folder. A single
lecture can be sent somewhere other than where its folder points (a per-lecture override).

The export shows progress, lists each lecture that failed and why, and retrying never makes a second
copy of a Doc.

The UI says "lecture". The code and API say "capture". This document uses "lecture" for what the
user sees and "capture" for code.

## How this relates to the folder-Doc design of 2026-10-02

`docs/superpowers/specs/2026-10-02-notes-to-google-docs-design.md` (unbuilt) designs **one Google
Doc per Murmur folder**, rewritten in full on every change, so it can be added to NotebookLM once.
It authenticates with **one refresh token in a Vercel environment variable** (`GOOGLE_REFRESH_TOKEN`)
obtained by hand in the OAuth Playground.

**Decision: this spec supersedes that one's credential model and Drive client, and keeps its
folder-Doc projection as a later, separate export mode that would be built on this spec's
connection.**

Why:

1. **The credential model cannot satisfy this feature.** "Each Murmur user connects their chosen
   Google account" rules out a single deployment-wide token. Once this spec is built there is a
   per-user, encrypted, revocable connection, and a second, global token would be a second way to
   reach Drive with different revocation rules. So `GOOGLE_REFRESH_TOKEN` is never introduced.
2. **The two produce different things for different reasons, and both are worth having.** A Drive
   folder cannot be a NotebookLM source, and files added to a folder later are not picked up (the
   old spec's research, unchanged). So one Doc per lecture, which this spec makes, is the right
   shape for keeping notes in Drive. It is the wrong shape for a NotebookLM notebook that should
   keep itself current, because each new lecture's Doc has to be added to NotebookLM by hand. The
   folder Doc remains the right answer for that.
3. **Most of the old design carries over unchanged.** Its rendering rules (heading carries date and
   title, labelled fields, the latest note only, no lecture numbers, deterministic output), its
   "a Drive failure never touches the note pipeline" rule, its `files.update`-in-place question,
   and its failure table all apply here and are reused. Its `folder_exports` table, marking paths,
   and automatic push are not built by this plan.

**Follow-up for the owner (not done here):** mark the 2026-10-02 spec and plan "superseded in
part by 2026-11-20 drive export: credentials and Drive client", and if the folder Doc is still
wanted, re-plan it as a third export mode ("one combined Doc per folder") on top of
`google_connections`. `PRODUCT.md`'s "Into NotebookLM" paragraph and the WORKLOG's
"NotebookLM export coming soon" should then be updated too.

## What exists today, and what it means for "a Murmur user"

Evidence from `backend/src/db/schema.ts`, `backend/src/auth/deviceKey.ts` and `backend/src/api/*`:

- There is **no users table**. `devices` says "v1 is single-user, so a device row IS the
  identity". `folders` says the same and has no owner column.
- `captures.device_id` records which device synced a capture. Nothing reads it for access control.
- `listCaptures`, `listFolders`, `getCapture` and every route read **every row**, regardless of
  which device asks. Any non-revoked device sees the whole library.
- `POST /api/devices` mints a key behind `BOOTSTRAP_SECRET`. There is no way to say which person a
  device belongs to.
- The platform spec says "the data model already carries an owner concept". The schema does not;
  the comments in it say a `user_id` column would be added later. This spec adds it.

So **today a Murmur user is the deployment**: every device enrolled on it is the same person.

### The scoping this spec adds (minimal, and on the path to accounts)

1. A **`users`** table: `id`, `name`, `created_at`. Nothing else: no email, no password, no
   session. It is the owner that accounts will later hang off.
2. **`devices.user_id`**, `not null`, referencing `users`. The migration creates one user and
   assigns every existing device to it, so nothing changes for the current owner.
3. `authenticateRequest` returns `{ ok: true, deviceId, userId }`. Every new route takes `userId`
   from there and nowhere else. No request body or query string can name a user.
4. **Every table this feature adds has `user_id not null`**, and every query in the new modules
   filters on it. A row belonging to another user is answered `404 not_found`, never `403`, so the
   response does not confirm that the id exists.
5. Bulk export reads only captures that belong to the user: `captures.device_id` joins `devices`
   on `devices.user_id = :userId`. A capture with a null `device_id` (none should exist, but the
   column is nullable) belongs to the user that the migration created first, which the migration
   records as `users.is_default = true`.
6. `POST /api/devices` accepts an optional `userId` (an existing user) or `newUser: { name }`.
   Neither is given, so the device joins the default user, and that is today's behaviour. Both
   sit behind the bootstrap secret that already gates the route, so no new credential is created.

**Two devices of one person share one connection.** Both devices have the same `user_id`, and
`google_connections` is unique on `user_id`. Connecting on the iPhone shows as connected on the
Mac. The default folder, the folder pairings and the export history are the same on both.
Disconnecting on either disconnects both.

**Two people are isolated for everything this feature adds**: connection, tokens, picked folders,
pairings, export runs and export records. That isolation is enforced in three ways. Every query
filters on `user_id`. The OAuth state that a Google callback carries is bound to a user when it is
created. The stored refresh token is encrypted with the `user_id` as authenticated data, so a
ciphertext copied onto another user's row fails to decrypt. The test plan below checks each of
these.

**What this does not isolate, stated plainly:** the existing library routes (`/api/captures`,
`/api/folders`) are still unscoped. Until they are scoped, two people enrolled on one deployment
can read each other's lectures through those routes, whatever this feature does. Murmur folders
are also unscoped, so a mapping refers to a folder both people can see. Scoping the library is a
separate change. It is listed under "Decisions the user must make", and **a second real person
should not be enrolled until it is made.**

## Decisions, with reasons

### Scope: `drive.file` only

`https://www.googleapis.com/auth/drive.file` is **non-sensitive** (Google's "Choose Google Drive
API scopes" page). It lets the app "create new Drive files, or modify existing files, that you open
with an app or that the user shares with an app while using the Google Picker API or the app's file
picker". Google's page also says that using `drive.file` with the Picker "optimizes both user
experience and safety for your app".

`drive`, `drive.readonly` and `drive.metadata.readonly` are **restricted**. They would bring the
annual security assessment, and none of them is needed:

| Need | How `drive.file` covers it |
|---|---|
| Create a Doc in a folder the user picked | The picked folder is shared with the app through the Picker. (Unverified: that a picked folder lets the app create children in it. Verified by hand in plan task W1-0.) |
| Create folders (mirror mode, "create folder" in map mode) | The app made them. |
| Update a Doc it exported earlier | The app made it. |
| Find its own files after a crash (`appProperties` search) | `files.list` under `drive.file` returns only files the app can see. |
| Show which Google account is connected | `about.get?fields=user(emailAddress,permissionId)`. Whether `about.get` accepts `drive.file` alone is unverified (task W1-0). The fallback is adding `openid email` to the connect request only; both are non-sensitive. |

**Not requested:** `documents` (sensitive; the Docs API is not used), full `drive`, `drive.readonly`
and `drive.metadata.readonly`.

Since mapping to an **existing** folder must work under `drive.file`, the app cannot list the
user's Drive. The user must pick the folder in a Google Picker. That decision is next.

### The Picker: Google's OAuth-integrated picker, with a hosted fallback

Google documents two Pickers:

1. **The Picker for desktop and mobile apps** (`developers.google.com/workspace/drive/picker/
   guides/overview-desktop`). The app opens a Google OAuth authorize URL with extra parameters:
   `trigger_onepick=true`, `prompt=consent`, `allow_folder_selection=true`, `mimetypes=…` and
   `allow_multiple=…`. Google shows consent and then the Picker in the browser, then redirects to
   `redirect_uri` with `code` and `picked_file_ids`. The page says only `drive.file` is allowed,
   and it cannot be combined with another scope. It says nothing of an API key or app ID, but it
   does require the **Google Picker API** to be enabled. It says the Picker "can no longer be
   displayed within an embedded webview". `ASWebAuthenticationSession` is not an embedded webview.
2. **The Picker for web apps**: a JavaScript widget on a page we host. It needs an API key
   (`setDeveloperKey`), the Cloud **project number** as `setAppId` (the same project as the OAuth
   client), and an access token (`setOAuthToken`).

**Recommendation: the first one, opened by the server's web OAuth client and redirecting to the
server's callback.** It needs no web page, no API key and no JavaScript. It returns the picked IDs
on the same redirect that the connect flow already handles, so the native apps make the same
web-auth-session call for both connecting and picking.

**What is unverified:** the desktop/mobile page describes the flow for desktop and mobile clients.
It does not say whether a **Web application** OAuth client with a server-side code exchange may use
`trigger_onepick`. Task W1-0 checks this by hand before anything depends on it. **If it is
refused, the fallback is the web Picker on one backend-hosted HTML route** (`GET /google/picker`,
described under "Picker flow"). The fallback sits behind the same
`POST /api/google/picker/start` contract and the same `murmur://` return, so the clients, the
database and every other workstream are unchanged. Only one function in W1 changes, and two
environment variables are added (`GOOGLE_PICKER_API_KEY`, `GOOGLE_CLOUD_PROJECT_NUMBER`).

### OAuth and uploads run on the server

The notes live in Postgres, so the server reads them, and the server is what can upload them. An
on-device design would download every note to the phone in order to upload it again, would need a
separate Google grant on each device, and would stop whenever the phone slept. So:

- **The server's Web application OAuth client**, authorization-code flow with PKCE (S256),
  `access_type=offline`, `prompt=consent` (so a refresh token is always returned).
- **The refresh token is stored encrypted at rest:** AES-256-GCM, with the key in
  `GOOGLE_TOKEN_KEY` (32 random bytes, base64) and the connection's `user_id` as authenticated
  data. The stored form is `v1.<iv>.<tag>.<ciphertext>` in base64url. `v1` names the key, and
  `GOOGLE_TOKEN_KEY_PREVIOUS` is accepted for decryption during a rotation. Node's `crypto` does
  this, so there is no new dependency.
- **Access tokens are never stored.** They are cached in module memory per connection until
  60 seconds before `expires_in`, the same per-instance caching the old spec chose.
- **The token never reaches a device.** The native apps only ever hold their own `mk_` key. The
  one exception is the fallback web Picker, which must hand a short-lived access token to the
  user's own browser, because that is how the web Picker works.

**Disconnect** (`DELETE /api/google/connection`):

1. Cancel the user's active export runs (`status = cancelled`).
2. `POST https://oauth2.googleapis.com/revoke` with the refresh token. This tells Google to cancel
   Murmur's access for that account. A failed revoke is recorded in the response
   (`revoked: false`) and **does not stop the disconnect**. The person asked for Murmur to forget
   the account, and it does. The copy tells them they can also remove access from their Google
   account page.
3. Delete the `google_connections` row. The user's picked folders and pairings cascade with it.
   **Export records (`capture_exports`) are kept.** They are keyed by the Google account's
   `permissionId`, not by the connection, so reconnecting the **same** account updates the same
   Docs instead of making new ones. Connecting a different account starts afresh.
4. **No Drive file is deleted.** What was exported belongs to the person now.

**Revocation from Google's side** (the person removes Murmur in their Google account, the token
goes unused for six months, or the client exceeds Google's 100 refresh tokens per account per
client): the next refresh answers `invalid_grant`. The connection is set to `needs_reconnect`,
active runs are paused (`paused_reconnect`), and the app shows "Connect again". A reconnect checks
that the account is the same (`permissionId`) before resuming the paused runs.

### File format: one Google Doc per lecture, converted from HTML

| Option | For | Against |
|---|---|---|
| **Google Doc** (upload `text/html`, target `application/vnd.google-apps.document`) | NotebookLM reads Google Docs directly. Readable and editable in Drive on every device. Headings become a real document outline. | Conversion details are Google's (unverified, task W1-0). |
| `.md` file | Exact bytes we control. Good for Obsidian. | Drive shows it as plain text. NotebookLM handles it less well than a Doc. |
| `.pdf` | Fixed layout. | Needs a renderer (a new dependency). It cannot be updated, so a re-export makes a new file id every time. |

**Recommendation: a Google Doc, uploaded as HTML.** HTML conversion into Docs is long-standing and
maps headings and lists well. Markdown import is newer. If task W1-0 finds HTML lacking, Markdown
is the fallback, with the same code path and a different media type. The renderer is a pure
function in `backend/src/export/render.ts` that reuses the 2026-10-02 rules:

- Title: `2026-09-18 — Rates of reaction` (date and title together, so a NotebookLM citation names
  the lecture).
- First lines: "Exported from Murmur on <date>." (the date is the note's `generated_at`, not
  the export time, so the content does not vary between runs), then folder, subject, recorded
  date and time, and duration, then "Exporting again from Murmur replaces the contents of this
  document."
- One section per note section, using the same headings the app shows, with labelled fields.
  An absent optional field is omitted. Only the latest note version is used (by `generated_at`,
  then `id`).
- The transcript is included only when the export asks for it (`includeTranscript`, off by
  default).
- **Deterministic:** the same rows produce the same bytes, so `content_hash` can detect "nothing
  changed".

**Doc name:** `<YYYY-MM-DD> — <title>`, the date being `captures.started_at` in the request's
`timeZone` (default UTC; see "Decisions the user must make", item 11).

**Name collisions:** Drive allows several files with one name, and identity is by file ID, so
Murmur never renames to avoid a clash and never adds "(1)". Two lectures with the same title on the
same date get two Docs with the same name. Their first lines differ (time of day).

**Re-export:** the same lecture exported to the **same** destination **updates the existing Doc in
place** (`files.update` with a new media body, keeping the id, so a NotebookLM source keeps
working). If the content hash is unchanged, nothing is uploaded and the item reports "unchanged".
A Doc the person moved to another Drive folder is updated where it now is and is not moved back.
A Doc that was deleted or trashed is recreated, and the item says so. A **different** destination
(a per-lecture override) creates a separate Doc there and leaves the first one alone.

### Idempotency

Three layers, each covering a different crash window:

1. **`capture_exports`**: the durable record, unique on
   `(user_id, google_account_id, capture_id, parent_drive_folder_id)`, holding `drive_file_id`.
   That is the idempotency key "user, capture, destination". If a record exists, Murmur updates
   the Doc. It does not create one.
2. **Drive `appProperties`** on every file and folder Murmur creates:
   `murmurUserId`, `murmurCaptureId` (or `murmurFolderId` on a folder) and `murmurParentId`.
   `appProperties` are private to the app. **Before any create**, Murmur searches:
   `files.list` with
   `q = "appProperties has { key='murmurUserId' and value='<u>' } and appProperties has { key='murmurCaptureId' and value='<c>' } and appProperties has { key='murmurParentId' and value='<p>' } and trashed = false"`.
   A match means an earlier attempt created the file and crashed before writing the record. The
   oldest match is adopted (its content updated, the record written), and nothing new is created.
   This covers the crash between upload and database write.
3. **The item's lease and version fence**: the same pattern `note_jobs` uses (`version`
   compare-and-set, with `updated_at` older than `STRANDED_AFTER_MS` meaning stranded). This stops
   two workers from working the same item at once.

**Folder creation is deduplicated the same way.** Mirror folders and folders made by "Create folder"
are recorded in `drive_folders` with `(connection_id, murmur_folder_id, parent_drive_folder_id)`
unique for `origin = created`, and carry `appProperties`
`{ murmurUserId, murmurFolderId | murmurRequestId, murmurParentId }`. Murmur searches by those
before creating. `POST /api/drive/folders` takes a client-generated `requestId`, so a retried "Create
folder" tap returns the same folder.

**Residual risk, stated plainly:** Drive's search may lag a just-created file by a short time. A
duplicate is possible only when a worker uploads, then stalls for more than five minutes before its
record write, and a second worker reclaims the item before the first file appears in search. Every
create is followed at once by the record write, so that window is milliseconds in normal running.
If duplicates are found (search returns more than one), Murmur keeps the oldest, records the
others' IDs in the item's operator log, and never deletes anything.

### Jobs: a new export runner that reuses the note runner's parts

The note runner (`backend/src/notes/job.ts`) is built around one job per capture, generation
profiles and a model factory. Export work has a different unit (one item per capture per run) and
a different retry policy (Drive's), so **a new runner in `backend/src/export/run.ts`** reuses these
from `notes/job.ts` by import, and restates none of them:

- `STRANDED_AFTER_MS` (the lease window), and the `version` compare-and-set fence pattern.
- The drain shape: claim, advance one step, and stop when the budget cannot fit another step.
- The `describe()`-style redaction of anything that might carry a token, plus a closed-set
  user-facing error table like `NOTE_FAILURE_MESSAGES` in `notes/failure.ts`.
- `missingGeneratorConfig()`'s pattern: `missingGoogleConfig()` names the missing variable and
  never quotes a value. Routes answer `503 not_configured` before claiming anything.

**Kept apart from the note pipeline:** no export code runs inside `advanceJob` or `drainNoteJobs`,
`/api/jobs/run` is not changed, and an export failure cannot touch `note_jobs`, `captures.status`
or `outstanding`.

**Who drives it: the app, like notes.** On Vercel nothing runs unless a request does
(`backend/README.md`, "What actually drains the note queue"). So:

- `POST /api/exports` creates the run and calls `after()` to work on it straight away, the same
  shape as the post-sync drain.
- While a run is active, the app calls `POST /api/exports/run` in a loop. Each call works on that
  user's runs for up to `EXPORT_DRAIN_BUDGET_MS = 25_000`, then returns the progress. It is
  `maxDuration = 60`: no model call is involved, and a step that cannot finish in a minute is a
  fault to report, not a budget to extend. Each item reserves `ITEM_RESERVE_MS = 15_000`.
- The progress screen polls `GET /api/exports/:id` every `nextPollMs` (2,000 ms while active, and
  null when finished).
- If the app is closed, the run waits and resumes the next time the app opens and sees an active
  run (`GET /api/exports?active=true`). No cron is added. Adding one is the same decision the README
  already records for notes (a `CRON_SECRET` path), and it is listed for the user.

**Batching and pacing:** each run works items one at a time, oldest capture first. This keeps the
write rate around one or two per second, well under Google's limits (see "Rate limits").
At most one bulk run per user is active (a partial unique index), so two devices cannot both start
"export everything". Single-lecture runs can run alongside a bulk run.

### Rate limits, quotas, partial failure, token expiry

Google's Drive limits page (current): **1,000,000 quota units per minute per project** and
**325,000 per minute per user per project**. Reads cost 5 units, lists 100, edits 50. Exceeding them
returns **403 "User rate limit exceeded"** or **429 "Rate limit exceeded"**. The recommended backoff
is `min(2^n s + random ≤ 1 s, 32–64 s)`. The upload cap is 750 GB per user per day.

An item costs at most one list (100), one get (5) and one create or update (50), about 155 units.
At one item at a time this is far below the per-user limit. So the design paces itself instead of
building a quota system:

- **403 rate-limit and 429:** transient. The item goes back to `pending` with
  `next_attempt_at = now + driveBackoffMs(attempts)`, where
  `driveBackoffMs(n) = min(1000·2^n + jitter(0–1000), 64_000)`. The run continues with other
  items. `MAX_ITEM_ATTEMPTS = 5`. After that the item fails with `rate_limited`.
- **5xx and network errors:** the same handling, ending in failure with `drive_unavailable`.
- **An access token expiring mid-run:** a Drive 401 refreshes the token once and retries the call
  once. The token cache also expires 60 seconds early, so this is rare.
- **`invalid_grant` on refresh:** not an item failure. The connection becomes `needs_reconnect`,
  every active run becomes `paused_reconnect` with its items left as they are, and no attempts are
  counted. Reconnecting the same account resumes them.
- **403 `storageQuotaExceeded`:** the item fails with `storage_full`, and the **run stops** claiming
  new items (`failed`, error `storage_full`), because every other upload would fail the same way.
- **The destination folder is gone (404, or trashed) or not writable (403
  `insufficientFilePermissions`, or `canAddChildren = false`):** found in the preparing step, so
  the run fails before any upload with `destination_missing` or `destination_no_access`. If found
  for one item mid-run (the person deleted the Math folder during the export), only the items for
  that destination fail with the same code, and the rest continue.
- **Partial failure is normal output:** the run finishes as `finished`, the counts say how many
  failed, and each failed item carries a code and a sentence. "Try failed again" resets only failed
  items to `pending` with `attempts = 0`. Idempotency makes this safe.

## Data model

All tables live in `backend/src/db/schema.ts` and come with one generated migration
(`backend/drizzle/0007_*.sql`), hand-edited for the backfill described below. **The owner runs
`pnpm db:migrate`. No agent does.**

```ts
// The owner the "room for accounts later" comments promised. No email, no password.
users = pgTable('users', {
  id: uuid().primaryKey().defaultRandom(),
  name: text().notNull(),
  // Exactly one row is the default: the user every pre-existing device and every device
  // registered without a userId joins. Partial unique index on (is_default) where is_default.
  isDefault: boolean('is_default').notNull().default(false),
  createdAt: timestamptz.notNull().defaultNow(),
})

devices.userId = uuid('user_id').notNull().references(() => users.id)   // index devices_user_id_idx

googleConnectionStatus = pgEnum(['active', 'needs_reconnect'])

google_connections = {
  id: uuid pk,
  userId: uuid not null references users on delete cascade, UNIQUE,   // one per user in v1
  googleAccountId: text not null,        // Drive about.user.permissionId: stable id of the account
  googleEmail: text not null,            // for display only
  refreshTokenEnc: text not null,        // 'v1.<iv>.<tag>.<ct>', AAD = user_id
  scopes: text not null,                 // as granted, space-separated
  status: googleConnectionStatus not null default 'active',
  defaultDriveFolderId: text,            // null until chosen; must exist in drive_folders
  lastError: text,                       // operator-facing, redacted
  connectedAt, updatedAt: timestamptz not null default now(),
}

driveFolderOrigin = pgEnum(['picked', 'created'])

drive_folders = {                        // every Drive folder this user's connection may use
  id: uuid pk,
  userId: uuid not null references users on delete cascade,
  connectionId: uuid not null references google_connections on delete cascade,
  driveFolderId: text not null,
  name: text not null,                   // refreshed on each successful files.get
  origin: driveFolderOrigin not null,
  murmurFolderId: uuid references folders on delete set null,   // set for mirror-created folders
  parentDriveFolderId: text,             // set for created folders
  requestId: uuid,                       // client idempotency key for "Create folder"
  createdAt, updatedAt,
  // unique (connection_id, drive_folder_id)
  // unique (connection_id, murmur_folder_id, parent_drive_folder_id) where origin = 'created' and murmur_folder_id is not null
  // unique (connection_id, request_id) where request_id is not null
}

folder_mappings = {                      // map mode: Murmur folder -> existing Drive folder
  userId: uuid not null references users on delete cascade,
  connectionId: uuid not null references google_connections on delete cascade,
  folderId: uuid not null references folders on delete cascade,
  driveFolderRef: uuid not null references drive_folders on delete cascade,
  updatedAt,
  // primary key (connection_id, folder_id)
}

oauthPurpose = pgEnum(['connect', 'pick'])

oauth_sessions = {                       // one Google browser trip; also "the picker session"
  id: uuid pk,
  userId: uuid not null references users on delete cascade,
  deviceId: uuid not null references devices on delete cascade,
  stateHash: text not null unique,       // sha256 of the 32-byte random state; the state is never stored
  codeVerifier: text not null,           // PKCE; lives at most OAUTH_SESSION_TTL_MS
  purpose: oauthPurpose not null,
  target: jsonb not null,                // see PickTarget below; {} for connect
  expiresAt: timestamptz not null,       // now + 10 min
  consumedAt: timestamptz,               // set by one conditional UPDATE at callback
  result: jsonb,                         // { status, folders?, errorCode? } once finished
  createdAt,
}
// PickTarget = { kind: 'default' } | { kind: 'mapping', folderId } | { kind: 'destination' }
//   'destination' just records the picks (a mirror root or a single-lecture override).

exportKind   = pgEnum(['bulk', 'single'])
exportMode   = pgEnum(['mirror', 'map', 'single'])
exportRunStatus = pgEnum(['pending', 'preparing', 'running', 'finished',
                          'paused_reconnect', 'failed', 'cancelled'])
exportItemStatus = pgEnum(['pending', 'running', 'done', 'skipped', 'failed'])

export_runs = {
  id: uuid pk,
  userId: uuid not null references users on delete cascade,
  connectionId: uuid references google_connections on delete set null,  // history survives disconnect
  googleAccountId: text not null,        // snapshot: the account this run writes to
  kind: exportKind not null,
  mode: exportMode not null,
  status: exportRunStatus not null default 'pending',
  request: jsonb not null,               // the validated POST body, for "Export again"
  plan: jsonb,                           // { rootDriveFolderId, folders: { [folderId]: driveFolderId | 'skip' }, unfiled: driveFolderId }
  errorCode: text,                       // closed set, run-level
  lastError: text,                       // operator-facing, redacted
  version: integer not null default 0,
  createdByDeviceId: uuid references devices on delete set null,
  createdAt, updatedAt, finishedAt,
  // unique (user_id) where kind = 'bulk' and status in ('pending','preparing','running','paused_reconnect')
}

export_items = {
  id: uuid pk,
  runId: uuid not null references export_runs on delete cascade,
  userId: uuid not null references users on delete cascade,   // denormalised so every query filters on it
  captureId: uuid not null references captures on delete cascade,
  parentDriveFolderId: text,             // resolved at plan time; null when skipped by plan
  status: exportItemStatus not null default 'pending',
  outcome: text,                         // 'created' | 'updated' | 'unchanged' | 'recreated' | 'adopted'
  attempts: integer not null default 0,
  nextAttemptAt: timestamptz not null default now(),
  errorCode: text,                       // closed set, see Error taxonomy
  lastError: text,                       // operator-facing, redacted
  driveFileId: text,
  version: integer not null default 0,
  createdAt, updatedAt,
  // unique (run_id, capture_id); index (status, next_attempt_at); index (run_id, status)
}

capture_exports = {                      // the durable idempotency record
  id: uuid pk,
  userId: uuid not null references users on delete cascade,
  googleAccountId: text not null,
  captureId: uuid not null references captures on delete cascade,
  parentDriveFolderId: text not null,
  driveFileId: text not null,
  noteId: uuid references notes on delete set null,   // which note version was exported
  contentHash: text not null,            // sha256 of the rendered HTML and name
  exportedAt, updatedAt,
  // unique (user_id, google_account_id, capture_id, parent_drive_folder_id)
  // index (user_id, capture_id)  — "where is this lecture in Drive?"
}
```

**The migration's backfill**, written by hand into the generated SQL (the generator emits
`ADD COLUMN … NOT NULL`, which fails on a non-empty table):

```sql
CREATE TABLE "users" (...);
INSERT INTO "users" ("name", "is_default") VALUES ('Owner', true);
ALTER TABLE "devices" ADD COLUMN "user_id" uuid;
UPDATE "devices" SET "user_id" = (SELECT "id" FROM "users" WHERE "is_default");
ALTER TABLE "devices" ALTER COLUMN "user_id" SET NOT NULL;
-- then the FK, the index, and the new tables as generated
```

The test harness replays `backend/drizzle/` into PGlite, so the backfill is tested on an empty
database and, in a test that inserts a device between replaying 0006 and 0007, on a non-empty one.

**Why the connection holds the default folder:** a Drive folder ID only means something inside one
Google account. Keeping the default on the connection means connecting a different account cannot
leave a default that points into the old one.

## API

All routes are device-authenticated (`Authorization: Bearer mk_…`) unless marked. Every route takes
`userId` from authentication only. Unknown, malformed or other-user ids answer
`404 { "error": "not_found" }`. A deployment missing Google configuration answers
`503 { "error": "not_configured", "detail": "<VARIABLE_NAME>" }` and touches nothing. Validation
failures answer `400 { "error": "invalid_payload", "detail": "<sentence>" }`, as `api/folders.ts`
does.

Shared shapes:

```ts
type DriveFolderRef = { id: string /* drive_folders.id */, driveFolderId: string, name: string,
                        url: string /* https://drive.google.com/drive/folders/<id> */,
                        origin: 'picked' | 'created' }
type ExportError = { code: ExportErrorCode, message: string }   // message from the closed table
type Connection = {
  status: 'active' | 'needs_reconnect',
  email: string,
  connectedAt: string,
  defaultFolder: DriveFolderRef | null,
}
type ExportRunSummary = {
  id: string, kind: 'bulk' | 'single', mode: 'mirror' | 'map' | 'single',
  status: 'pending' | 'preparing' | 'running' | 'finished' | 'paused_reconnect' | 'failed' | 'cancelled',
  createdAt: string, finishedAt: string | null,
  destination: DriveFolderRef | null,
  counts: { total: number, pending: number, running: number, done: number,
            unchanged: number /* subset of done */, skipped: number, failed: number },
  error: ExportError | null,             // run-level only
  nextPollMs: number | null,             // null when the run is no longer active (finished, failed,
                                         // cancelled); a paused_reconnect run is still active
}
type ExportItemSummary = {
  id: string, captureId: string, title: string, folderName: string | null,
  status: 'pending' | 'running' | 'done' | 'skipped' | 'failed',
  outcome: 'created' | 'updated' | 'unchanged' | 'recreated' | 'adopted' | null,
  error: ExportError | null,             // for failed and skipped items
  docUrl: string | null,                 // https://docs.google.com/document/d/<id>/edit
}
```

### Connection

| Method and path | Request | Response |
|---|---|---|
| `GET /api/google/connection` | none | `200 { connection: Connection \| null }` |
| `POST /api/google/connection/start` | `{}` | `200 { sessionId, authorizeUrl, callbackScheme: "murmur" }`. Creates an `oauth_sessions` row, `purpose = connect`. |
| `GET /api/google/oauth/callback` | **No bearer.** Query `state`, `code`, optional `picked_file_ids`, `error` from Google. The state is the credential. | Always `302` to `murmur://google/done?session=<id>&result=ok\|cancelled\|error[&code=<ExportErrorCode>]`. Never echoes Google's parameters. |
| `GET /api/google/sessions/:id` | none | `200 { status: 'pending' \| 'ok' \| 'cancelled' \| 'error', error: ExportError \| null, folders: DriveFolderRef[] }`. The app reads the outcome here, authenticated, instead of trusting the `murmur://` URL. |
| `DELETE /api/google/connection` | none | `200 { disconnected: true, revoked: boolean, cancelledRuns: number }`. `404` if not connected. |
| `PUT /api/google/connection/default-folder` | `{ driveFolderRef: string }` (a `drive_folders.id` of this user's) | `200 { connection: Connection }` |

**The callback's work, in order:** hash `state` and look up an unexpired, unconsumed session. Claim
it with one conditional `UPDATE … SET consumed_at = now() WHERE consumed_at IS NULL`; zero rows
means a replay, answered `error&code=session_expired`. If Google returned `error`, the result is
`cancelled`. Otherwise exchange `code` with the PKCE verifier, then call `about.get` for
`permissionId` and email.

- For **connect**: upsert `google_connections` for the session's user. If an existing connection
  has a different `googleAccountId`, it is replaced, and the old account's pairings and picked
  folders go with it. Its `capture_exports` stay. If it was `needs_reconnect` with the same
  account, set `active` and move `paused_reconnect` runs back to `running`.
- For **pick**: require an active connection with the same `googleAccountId`; otherwise the result
  is `error&code=account_mismatch` and nothing is stored. Replace `refresh_token_enc` with the new
  token (Google issues one per consent). For each picked ID, `files.get` it, require a folder that
  is not trashed and has `canAddChildren`, and upsert `drive_folders (origin = picked)`. Then apply
  `target`: `default` sets the default folder, and `mapping` upserts `folder_mappings` for
  `folderId` (which must exist).

### Picker and Drive folders

| Method and path | Request | Response |
|---|---|---|
| `POST /api/google/picker/start` | `{ target: { kind: 'default' } \| { kind: 'mapping', folderId } \| { kind: 'destination' }, multiple?: boolean }` | `200 { sessionId, authorizeUrl, callbackScheme: "murmur" }`. `409 { error: 'not_connected' }` if there is no active connection. |
| `GET /api/drive/folders` | none | `200 { items: DriveFolderRef[] }`. Only this user's. Names as last seen. |
| `POST /api/drive/folders` | `{ name: string (1–200 chars), parent: string /* drive_folders.id, or "root" for My Drive */, requestId: uuid, mapFolderId?: uuid }` | `201 { folder: DriveFolderRef }`, or `200` with the same folder on a repeated `requestId`. With `mapFolderId`, the new folder is also saved as that Murmur folder's pairing. This is "Create folder" from the export screen. |
| `GET /api/drive/mappings` | none | `200 { items: [{ folderId, folderName, driveFolder: DriveFolderRef }] }` |
| `PUT /api/drive/mappings/:folderId` | `{ driveFolderRef: string }` | `200 { folderId, driveFolder }` |
| `DELETE /api/drive/mappings/:folderId` | none | `200 { folderId, removed: boolean }` |

**The authorize URL for picking** (primary path; UNVERIFIED for a Web client, task W1-0):
`https://accounts.google.com/o/oauth2/v2/auth?client_id=…&redirect_uri=<GOOGLE_OAUTH_REDIRECT_URI>&response_type=code&scope=https://www.googleapis.com/auth/drive.file&access_type=offline&prompt=consent&trigger_onepick=true&allow_folder_selection=true&mimetypes=application/vnd.google-apps.folder&allow_multiple=<multiple>&login_hint=<connected email>&state=<state>&code_challenge=<S256>&code_challenge_method=S256`.

**The authorize URL for connecting:** the same without the four picker parameters and without
`login_hint`.

### Exports

| Method and path | Request | Response |
|---|---|---|
| `POST /api/exports` | Bulk: `{ kind: 'bulk', mode: 'mirror' \| 'map', destination?: string /* drive_folders.id; defaults to the default folder */, unmapped?: 'default' \| 'create' \| 'skip' /* map mode, default 'default' */, includeTranscript?: boolean, timeZone?: string /* IANA, e.g. Europe/London; default UTC */ }`. Single: `{ kind: 'single', captureId, destination?: string, includeTranscript?: boolean, timeZone?: string }` | `202 { run: ExportRunSummary }`. `409 { error: 'export_in_progress', runId }` for a second active bulk run. `409 { error: 'not_connected' \| 'needs_reconnect' \| 'no_default_folder' }`. `404` for a capture or destination that is not this user's. |
| `GET /api/exports?active=true&limit=20` | none | `200 { items: ExportRunSummary[] }`, newest first. |
| `GET /api/exports/:id?items=failed\|skipped\|all&limit=500` | none | `200 { run: ExportRunSummary, items: ExportItemSummary[] }`. The default is `failed`. |
| `POST /api/exports/run` | `{}` | `200 { steps, active: number, runs: ExportRunSummary[] }`. Works only this user's runs, within `EXPORT_DRAIN_BUDGET_MS`. `active: 0` means stop calling. |
| `POST /api/exports/:id/retry` | `{ itemIds?: string[] }` | `202 { run }`. Resets failed (or the named failed) items. A run that is `failed` because its destination was missing returns to `pending` and prepares again. |
| `POST /api/exports/:id/cancel` | none | `200 { run }`. Pending items become `skipped` with `cancelled`. A running item finishes its current Drive call. |
| `GET /api/captures/:id/exports` | none | `200 { items: [{ destination: DriveFolderRef \| { driveFolderId, name: null }, docUrl, exportedAt }] }`. For the lecture screen's "In Drive" line. |

**Destination for a single lecture:** `destination` if given, otherwise the pairing for its
folder, otherwise the default folder. The response's `destination` says which one was used, so the
app can show it before and after.

## The export state machine

```
run:   pending ─prepare─▶ preparing ─plan written─▶ running ─no pending/running items─▶ finished
          │                  │                         │
          │                  └─destination missing / no access / storage full─▶ failed
          └──────── invalid_grant at any point ──▶ paused_reconnect ─reconnect same account─▶ (previous state)
       any active state ─cancel / disconnect─▶ cancelled
       failed ─retry─▶ pending

item:  pending ─claim (version CAS)─▶ running ─▶ done (created | updated | unchanged | recreated | adopted)
                                          ├─ transient (429, 403 rate, 5xx, network) ─▶ pending (+backoff), attempts+1
                                          ├─ attempts ≥ MAX_ITEM_ATTEMPTS ─▶ failed
                                          ├─ permanent (destination gone, storage full, …) ─▶ failed
                                          └─ capture gone / notes not ready / folder skipped ─▶ skipped
       failed ─retry─▶ pending (attempts = 0)
       running ─updated_at older than STRANDED_AFTER_MS─▶ reclaimable
```

**Prepare** (one fenced step, idempotent, re-runnable):

1. Load the connection. `invalid_grant` leads to `paused_reconnect`.
2. Resolve the root (`destination` or the default folder) with `files.get`. 404 or trashed gives
   `destination_missing`, and not writable gives `destination_no_access`.
3. Compute the set of captures: the user's captures (through `devices.user_id`) of types `lecture`
   and `meeting`, oldest `started_at` first, tie-broken on `id`. Dictation captures are not exported.
4. Compute `plan.folders` for each Murmur folder that holds at least one of those captures:
   - **mirror:** find or create the child folder `<folder name>` under the root (deduplicated
     through `drive_folders` and then `appProperties`), and rename it to match the Murmur folder's
     current name if they differ.
   - **map:** the folder's pairing if it has one and its Drive folder still resolves. Otherwise
     apply `unmapped`: `default` uses the root, `create` creates `<folder name>` under the root
     (deduplicated, and saved as a pairing so the next export reuses it), and `skip` uses `'skip'`.
     A pairing whose Drive folder no longer resolves is treated as unmapped, and that is recorded as
     a run warning. It is not a failure.
   - `plan.unfiled = root`. **Lectures with no Murmur folder always go to the root, in both modes.**
5. Insert one `export_items` row per capture with `parentDriveFolderId` from the plan
   (`on conflict (run_id, capture_id) do nothing`, so a re-run prepare adds nothing twice). Rows
   whose folder is `'skip'` are inserted as `skipped` with `folder_not_exported`.
6. Set the run to `running`.

**Advance one item:**

1. Load the capture (filtered by user) and its latest note. If the capture is missing, the item is
   `skipped/capture_deleted`. If there is no note: `transcribing`, `syncing` and `generating` give
   `skipped/notes_not_ready`; anything else gives `skipped/no_notes`, unless `includeTranscript`
   and a transcript exist, in which case the Doc carries the transcript and a "No notes yet" line.
2. Render the HTML and name, and compute `contentHash`.
3. Look up `capture_exports` for (user, account, capture, parent).
   - **Found:** `files.get(fileId, fields=id,trashed)`. If it is live and the hash is unchanged,
     the outcome is `unchanged` (no write). If it is live and changed, `files.update` (metadata
     `name`, media HTML) and the outcome is `updated`. If it is 404 or trashed, continue below and
     report `recreated`.
   - **Not found:** search `appProperties`. A match is adopted with `files.update`, and the outcome
     is `adopted`. Otherwise `files.create` (multipart: metadata
     `{ name, mimeType: 'application/vnd.google-apps.document', parents: [parent], appProperties }`,
     media `text/html`), and the outcome is `created`.
4. Upsert `capture_exports` **immediately after** the Drive call, then mark the item `done` with
   `driveFileId`. Both writes are fenced on the item's version.

## Error taxonomy and copy

The user-facing message is drawn from one closed table, `EXPORT_ERROR_MESSAGES` in
`backend/src/google/errors.ts` (re-exported by `backend/src/export/failure.ts`), and mirrored for display in MurmurKit's `DriveExportText`. No
Google response text ever reaches a device; `last_error` columns are operator-facing and redacted.
The copy describes what happens and promises nothing it cannot keep.

| Code | Level | Retry? | Message |
|---|---|---|---|
| `not_configured` | request | no | "Google Drive export isn't set up on this server yet." |
| `not_connected` | request | no | "Connect a Google account to export to Drive." |
| `no_default_folder` | request | no | "Choose a default Drive folder first." |
| `needs_reconnect` | connection, run | after reconnect | "Murmur can't reach your Google Drive any more. Connect again to carry on. Docs already exported are still in your Drive." |
| `account_mismatch` | pick, reconnect | no | "That's a different Google account. Pick a folder from {email}, or disconnect and connect the other account." |
| `session_expired` | connect or pick | yes | "That took too long. Try again." |
| `export_in_progress` | request | no | "An export is already running." (the app opens it) |
| `destination_missing` | run, item | after choosing again | "The Drive folder “{name}” can't be found. It may have been deleted or moved to the bin. Choose another folder." |
| `destination_no_access` | run, item | after picking again | "Murmur doesn't have permission to add files to “{name}”. Pick the folder again to give access." |
| `storage_full` | run, item | after freeing space | "Your Google Drive is full, so this lecture couldn't be added." |
| `rate_limited` | item | yes | "Google Drive asked Murmur to slow down. Try again in a few minutes." |
| `drive_unavailable` | item | yes | "Google Drive didn't respond. Try again." |
| `notes_not_ready` | item (skipped) | later | "Notes for this lecture aren't ready yet." |
| `no_notes` | item (skipped) | no | "This lecture has no notes to export." |
| `capture_deleted` | item (skipped) | no | "This lecture was deleted." |
| `folder_not_exported` | item (skipped) | no | "Its folder wasn't included in this export." |
| `cancelled` | item (skipped) | no | "Export was cancelled." |
| `unknown` | item | yes | "This lecture couldn't be exported. Try again." |

`{name}` and `{email}` are filled from our own database (a folder name as last seen, the connected
email), never from a Google error body.

**Privacy copy** (connect screen and Settings footnote). Following the WORKLOG's 2026-11-14
rulings, it describes current behaviour and makes no "never leaves" promise:

> "To export, Murmur's server keeps a key from Google that lets it add files to your Drive. It can
> see only the folders you pick and the files it creates. When you export, the server reads your
> notes and writes them to Drive as Google Docs. Disconnect at any time here; Murmur then asks
> Google to cancel the key. You can also remove Murmur from your Google account's settings."

The privacy policy (not yet written) must disclose the stored token and the Drive writes. This
needs legal review, as the WORKLOG already notes for the transcript data flow.

## Client UX

Platform-neutral logic, every sentence and the polling driver live in `Sources/MurmurKit/Drive/`.
The views are written natively on each platform (`PRODUCT.md`, principle 5). New views use the
D · Pastel Cards language from `DESIGN.md` (on `origin/design/pastel-cards-d-only`, not yet on
`main`), drawn through each app's current theme types so they fit today's screens and move with the
redesign: settings groups on raised `#2F2F2F` (radius 14 on iOS, 12 on Mac), group labels in
capitals, primary button white with ink label, secondary `#3B3B3B`, state chips `#1C1C1C` with
white text, and folder rows with the folder's pastel swatch. **No new hue.** Failure is said in
words and a dark chip, as for notes.

### The web auth session

`POST …/start` returns `authorizeUrl`. The app opens it in `ASWebAuthenticationSession` with
`callbackURLScheme: "murmur"` and `prefersEphemeralWebBrowserSession = false`, so the person's
existing Google sign-in is used. When the session ends (a `murmur://google/done?session=…` URL, or
the person cancels), the app **always** calls `GET /api/google/sessions/:id` and acts on that
answer, not on the URL's query. No `Info.plist` URL-scheme registration is needed, because the
session intercepts the scheme itself. On iOS the anchor is the key window. On the Mac it is the
Settings or Library window that started it.

### iPhone

**Settings → a new "GOOGLE DRIVE" group** in `SettingsView`, between the speech-model group and the
phone group.

- *Not connected:* `WideAccentButton` "Connect Google Drive", then a footnote with the privacy copy.
- *Connected:* rows "Account: name@gmail.com", "Default folder: Murmur Notes ›" (opens the Picker),
  "Folders in Drive ›" (pairings), and "Export all lectures ›". Then an
  `OutlinedDestructiveButton` "Disconnect", which asks for confirmation: "Disconnect Google Drive?
  Docs already in your Drive stay there. Murmur stops adding to them."
- *Needs reconnect:* a dark chip "Can't reach Drive", the `needs_reconnect` sentence, and
  "Connect again".
- Right after connecting with no default folder, the app goes straight to "Choose a default
  folder", with two buttons: "Choose a Drive folder…" (Picker) and "Make a “Murmur” folder in
  My Drive" (`POST /api/drive/folders`, `parent: "root"`).

**Export all lectures** (sheet, `DriveExportSheet`):

1. A segmented control: "Match my folders" or "Choose a folder for each".
2. A destination row: "Into: Murmur Notes ›". In mirror mode this is the parent of the mirrored
   folders. In map mode it is where unfiled lectures and the "default" choice go.
3. *Map mode only:* a list of Murmur folders (swatch, name and lecture count), each showing its
   pairing ("→ Maths (Drive)") or, when unpaired, the unmapped default: "→ Murmur Notes". Tapping
   a row offers "Choose a Drive folder…" (Picker with `mapping` target), "Create “Math” in Murmur
   Notes" (`POST /api/drive/folders` with `mapFolderId`), "Put in Murmur Notes", and "Don't
   export". A final row reads "Lectures with no folder → Murmur Notes".
4. A toggle "Include transcripts" (off).
5. The primary button "Export 214 lectures". The count comes from the library.

**Progress** (`DriveExportProgressView`; the sheet changes into it, and it can be reopened from
Settings or a banner while a run is active): "Exporting to Google Drive", then "37 of 214", and a
four-part count line "Done 30 · Unchanged 5 · Skipped 2 · Failed 0". Words carry the state, and no
percentage is shown (matching the WORKLOG's "named stages, no percentage" ruling for notes). The
footnote reads: "Exporting continues while Murmur is open. If you close it, it carries on from
where it stopped next time you open Murmur." When the run is finished, it shows "Finished",
"Open in Drive" (the destination URL), and, if anything failed, a "Couldn't export" list (title, a
dark chip with the code's short label, the sentence) and a primary "Try these again". Skipped
items are in a collapsed "Skipped (2)" list with their reasons. A paused run shows the
`needs_reconnect` copy and "Connect again".

**A single lecture** (`CaptureDetailView` edit menu, "Export to Google Drive…"): a small sheet with
"Into: Maths (Drive) ›". The default comes from the folder's pairing, then the default folder.
"Change…" offers Picker with the `destination` target, or any known folder. It also has the
transcript toggle and "Export". It closes on completion with an "In Drive: Maths · Open" line
under the lecture's title. That line comes from `GET /api/captures/:id/exports` and lists each
destination where there is more than one. A failure shows the sentence and "Try again".

**FoldersView:** each folder's menu gains "Drive folder…", which goes to the same pairing choices.

### Mac

**Settings → a new "Drive" tab** in `Sources/MurmurCore/UI/SettingsView.swift`, after "Account".
It uses the existing `Form` and `Section` style today: a section "Google account" (connect,
account, status, disconnect), a section "Default folder", a section "Folders in Drive" (a table of
Murmur folder → Drive folder, with a "Choose…" and a "Create…" button per row), and a section
"Export" with "Export all lectures…". The redesign's six-tab bar becomes seven, or Drive folds
into the redesign's "This Mac"/Account tab (a design decision listed below).

**Library window:**
- The toolbar gains "Export" when a lecture is selected (the single-lecture flow, as a popover
  anchored to the button).
- The folder sidebar's context menu gains "Drive folder…".
- The app's menu gains "Export All to Google Drive…", which opens the same sheet as Settings.
- Progress shows as a sheet on the Library window, with the same text as the iPhone. While a run
  is active, the sidebar footer shows "Exporting to Drive · 37 of 214", and clicking it opens the
  sheet.

Both platforms drive the run with `ExportProgressDriver` (MurmurKit, an actor like
`NoteJobDriver`): while the run is active, it loops `POST /api/exports/run`, polls
`GET /api/exports/:id` every `nextPollMs`, backs off with `BackoffPolicy` on transport errors, and
stops on `nextPollMs == null`. On launch and foreground, the apps call
`GET /api/exports?active=true` and resume the driver if there is an active run.

## Test plan

**Backend** (Vitest and PGlite, no network: every Google call goes through `FakeDriveClient` and
`FakeGoogleOAuth`; a test that constructs the real client and calls it is a defect):

Identity and isolation:
1. The migration backfills: after replaying with a device inserted before 0007, that device has the
   default user's id, and exactly one user is `is_default`.
2. `authenticateRequest` returns `userId`. A device registered with `newUser` gets a new user, one
   registered with nothing joins the default user, and an unknown `userId` is a `400`.
3. **User A cannot see or use user B's connection and pairings.** Two users, each with a device and
   a connection, folders and pairings. With A's key: `GET /api/google/connection` shows only A's
   email. `GET /api/drive/folders` and `GET /api/drive/mappings` show none of B's.
   `PUT /api/drive/mappings/:folderId` with B's `drive_folders.id` answers `404`.
   `PUT /api/google/connection/default-folder` with B's ref answers `404`.
   `GET /api/exports/:bRunId`, `POST /api/exports/:bRunId/retry` and `/cancel` answer `404`.
   `GET /api/google/sessions/:bSessionId` answers `404`. `POST /api/exports` with
   `destination = <B's ref>` answers `404`. `POST /api/exports/run` with A's key never claims B's
   items (B's items are still `pending` afterwards, asserted on rows). `DELETE
   /api/google/connection` with A's key leaves B's connection row and token untouched. Every Drive
   call made during A's export carries A's access token (the fake records the token per call).
4. A callback whose state was created for B writes only B's rows, whichever device's browser
   completes it.
5. B's `refresh_token_enc` copied onto A's row fails to decrypt (AAD), and the error is reported as
   `needs_reconnect`, not a crash.
6. A's bulk export includes only captures synced by A's devices.

Scenarios required by the brief:
7. **The Math pairing.** Folder "Math" is paired with Drive folder `drv-math`. Two lectures are in
   Math, and one is unfiled. Default folder `drv-default`. A map-mode bulk export results in two
   Docs whose `parents` are exactly `['drv-math']` and one with `['drv-default']`. **No folder was
   created** (the fake's folder-create count is 0). Running the same export again makes zero
   creates, and either zero updates (unchanged) or updates with the same IDs.
8. **A per-lecture override.** A lecture in Math is exported single with
   `destination = drv-revision`. Its Doc is created in `drv-revision`, with a new `capture_exports`
   row. The Math record and Doc are untouched. A second single export to `drv-revision` updates
   the same file ID. A single export without `destination` goes to `drv-math`.

Modes and plan:
9. Mirror: folders "Math" and "History" under root `drv-root` give two created Drive folders (with
   `appProperties`). Each lecture goes into its folder's Drive folder, and unfiled ones into
   `drv-root`. A second mirror export creates no folders. Renaming "History" in Murmur renames the
   Drive folder with the same id.
10. Map with `unmapped: 'create'` creates one folder per unpaired Murmur folder and saves the
    pairing. `unmapped: 'skip'` gives `skipped/folder_not_exported`. `unmapped: 'default'` uses
    the root.
11. `POST /api/drive/folders` repeated with one `requestId` creates one folder. A lost database
    write after the create is recovered through `appProperties`.

Idempotency and crashes:
12. **Upload then crash.** The fake create succeeds, and the `capture_exports` upsert is made to
    throw once. On retry the file is found through `appProperties`, its outcome is `adopted`, and
    the fake holds exactly one file for that capture.
13. A Doc deleted in Drive (the fake returns 404, or `trashed`) is recreated, and the outcome is
    `recreated`. A 403 or 5xx never recreates.
14. Unchanged content makes no Drive write. Changed notes (a new note version) update in place
    with the same ID.
15. Two concurrent drains: each item is claimed once, and the Drive create count equals the item
    count. A lease older than `STRANDED_AFTER_MS` can be reclaimed.

Failures:
16. 429 and 403 `userRateLimitExceeded` put the item back to `pending` with
    `next_attempt_at` ≈ `driveBackoffMs(n)`. After `MAX_ITEM_ATTEMPTS` the item is
    `failed/rate_limited`, and other items still finish.
17. A Drive 401 refreshes once and the call succeeds. `invalid_grant` on refresh gives a
    `needs_reconnect` connection and a `paused_reconnect` run, with attempts unchanged. Reconnecting
    the same account resumes the run. A different account leaves it paused, with an
    `account_mismatch` result.
18. `storageQuotaExceeded` fails the item and stops the run with `storage_full`.
19. A missing root fails in prepare with no uploads.
20. Retry resets only failed items, and the second pass creates no duplicates.
21. Cancel turns pending items into `skipped/cancelled`. Disconnect cancels active runs and keeps
    `capture_exports`. Reconnecting the same account and exporting again updates the old Docs.
22. Every `ExportError.message` returned by any route is a member of `EXPORT_ERROR_MESSAGES`. A
    Google error body containing a token-shaped string never appears in a response or in
    `last_error`.
23. An unconfigured deployment answers `503 not_configured` naming the variable on every Google
    route, and claims nothing.
24. The note pipeline is untouched: an export failure leaves `note_jobs` and `captures.status`
    unchanged, and `/api/jobs/run`'s response shape is unchanged.

OAuth:
25. `start` produces an authorize URL with exactly `scope=…drive.file`, PKCE S256, `state`, and
    (for picking) `trigger_onepick=true`, `allow_folder_selection=true` and the folder
    mimetype. No other scope appears anywhere in `src/google`.
26. The callback rejects an unknown, expired or replayed state (`session_expired`). It turns
    Google's `error=access_denied` into `cancelled`, never reflects query values into the redirect,
    and always redirects to `murmur://google/done`.
27. A picked non-folder, trashed folder or folder with `canAddChildren = false` is refused with
    `destination_no_access`.
28. Encryption round-trips. Tampering with the iv, tag or ciphertext fails. `GOOGLE_TOKEN_KEY_PREVIOUS`
    decrypts during a rotation.

Rendering:
29. Rendering is deterministic: byte-identical output with the clock moved. Labelled fields are
    kept, absent optional fields omitted, and the latest note chosen. The transcript appears only
    with `includeTranscript`. The first lines carry the "Exporting again replaces" sentence.

**Swift** (`swift test`, `URLProtocol` stub as in `MurmurAPIClientTests`):
30. Every new model decodes the documented JSON, including nulls and unknown future enum values,
    which decode to an `.unknown` case instead of failing the whole response.
31. Each client method sends the right method, path, body and bearer header.
32. `GoogleCallback` parses `murmur://google/done?...` and ignores anything else.
33. `ExportProgressDriver` stops at `nextPollMs == null`, backs off on transport errors, resumes an
    active run found at launch, and never runs two loops for one run.
34. `DriveExportText`: every code has a sentence, and the counts line and the "Into" line produce
    the documented strings.

**Manual** (owner, real Google, after the migration): see the plan's "Manual verification".

## Not building

- Exporting to any provider other than Google Drive.
- The one-Doc-per-folder NotebookLM projection (kept for later, on this connection).
- Automatic export when notes land. Every export is started by a person. An "auto-export new
  lectures" switch would be a later addition on the same runner.
- Deleting or moving Drive files when a lecture is deleted, refiled or renamed in Murmur.
- Reading Drive edits back into Murmur.
- Sharing or permission management on exported files.
- More than one Google account per Murmur user.
- A web front end. The only HTML the server serves is the fallback Picker page, and only if the
  OAuth one-pick flow is refused.
- A cron backstop (listed as a decision).

## Decisions the user must make

Each has a recommendation; the plan is written to the recommendation.

**All decided on 2026-11-24: the user approved every recommendation below.** Each item is marked, and the build (W1–W6 on `feature/drive-export`) follows them.

1. **Identity scope.** Recommend: add `users` and `devices.user_id`, and scope only the new export
   tables and the captures an export reads. Scoping `/api/captures` and `/api/folders` is a
   separate change, needed before a second real person is enrolled.
   **Decided 2026-11-24: as recommended.**
2. **The 2026-10-02 folder-Doc spec.** Recommend: this spec supersedes its credentials and Drive
   client, and the folder Doc is re-planned later as a third mode on this connection. Do not build
   the old plan as written.
   **Decided 2026-11-24: as recommended.**
3. **File format.** Recommend: one Google Doc per lecture, uploaded as HTML (Markdown as the
   fallback). Not `.md` or `.pdf`.
   **Decided 2026-11-24: as recommended.**
4. **Re-export behaviour.** Recommend: update the same Doc in place, which replaces any hand edits
   and is stated in the Doc. The alternatives are a new copy each time, or skipping lectures
   already exported.
   **Decided 2026-11-24: as recommended.**
5. **Include transcripts.** Recommend: an "Include transcripts" toggle, off by default.
   **Decided 2026-11-24: as recommended.**
6. **Which lectures.** Recommend: lectures and meetings with notes; skip dictation; skip lectures
   whose notes are not ready, and list them as skipped.
   **Decided 2026-11-24: as recommended.**
7. **Unpaired folders in map mode.** Recommend: put them in the default folder; "create a folder"
   and "don't export" are per-folder choices on the export screen.
   **Decided 2026-11-24: as recommended.**
8. **Unfiled lectures in mirror mode.** Recommend: directly in the destination, not an "Unfiled"
   subfolder (as the brief says).
   **Decided 2026-11-24: as recommended.**
9. **Docs moved or deleted in Drive.** Recommend: update a moved Doc where it is, and recreate a
   deleted one and say so.
   **Decided 2026-11-24: as recommended.**
10. **Deleting in Murmur.** Recommend: never delete or move Drive files automatically.
   **Decided 2026-11-24: as recommended.**
11. **Doc date.** Recommend: the date in the name uses the lecture's start in the user's time zone,
    sent by the app on the export request (`timeZone`). The alternative is UTC, which is simpler
    and is wrong late at night.
   **Decided 2026-11-24: as recommended.**
12. **Consent screen status.** Recommend: publish to **Production** before real use, because Testing
    issues refresh tokens that expire in 7 days. Use Testing (with your account as a test user)
    only during development.
   **Decided 2026-11-24: as recommended.**
13. **Brand verification.** Recommend: not now. Verification is not mandatory for non-sensitive
    scopes. Showing the app name and logo on the consent screen needs a homepage, a privacy policy
    and a verified domain, which the unbuilt website would provide.
   **Decided 2026-11-24: as recommended.**
14. **The Picker path.** Recommend: Google's OAuth one-pick, if task W1-0 confirms it works with a
    Web client; otherwise the hosted JS Picker page (adds an API key and the project number).
   **Decided 2026-11-24: as recommended.** The one-pick path is built; whether it holds waits on W1-0 Q1, which the owner runs. A "no" there means building the fallback page.
15. **Mac Settings placement.** Recommend: a new "Drive" tab. The redesign's tab bar then has seven
    tabs, which is a design call; the alternative is to fold it into the redesign's account tab.
   **Decided 2026-11-24: as recommended.**
16. **Background progress.** Recommend: exports advance only while an app is open, with no cron.
    A `CRON_SECRET` cron is the alternative, and it changes the export route's auth model.
   **Decided 2026-11-24: as recommended.**
17. **Privacy policy.** Must disclose the stored Google token and the Drive writes. Needs legal
    review.
   **Accepted 2026-11-24.** The policy is not written yet; the legal review is still outstanding and blocks a public launch, not the owner's own use.

## Google OAuth configuration checklist

Done by the owner in a browser; no agent does any of it. Names match `backend/.env.example` after
W6.

1. **Google Cloud project.** Create it, or reuse one. Note the **project number** (needed only for
   the fallback Picker).
2. **Enable APIs:** Google Drive API, and **Google Picker API** (required by both Picker flows).
   The Docs API is not needed.
3. **OAuth consent screen** (Google Auth Platform → Branding / Audience / Data access):
   - User type **External**.
   - App name "Murmur", support email, developer contact email. Homepage and privacy policy URLs
     only when they exist (item 13 above).
   - **Data access → add exactly one scope: `…/auth/drive.file`.** If task W1-0 shows `about.get`
     refuses `drive.file`, also add `openid` and `…/auth/userinfo.email` (both non-sensitive). The
     scopes in the code must match this list, or Google shows the "unverified app" screen.
   - **Audience:** while developing, keep **Testing** and add your Google account under **Test
     users** (up to 100). Refresh tokens issued in Testing **expire after 7 days**. **Before real
     use, publish to Production, then reconnect**, because tokens issued before publishing keep the
     7-day expiry.
   - Verification: not required for `drive.file` alone (Google: "if your app utilizes only
     non-sensitive scopes, it is not mandatory").
4. **OAuth client** (Credentials → Create OAuth client ID → **Web application**), named
   "Murmur server". Authorized redirect URIs, exact strings:
   - `https://<production domain>/api/google/oauth/callback`
   - `https://<stable preview alias>/api/google/oauth/callback`. Vercel's per-deployment preview
     URLs cannot all be registered, so pick one stable branch alias (for example
     `murmur-api-git-feature-drive-export-<team>.vercel.app`) and set
     `GOOGLE_OAUTH_REDIRECT_URI` to it in the Preview environment. Other preview deployments
     answer `503 not_configured`.
   - `http://localhost:3000/api/google/oauth/callback` for `pnpm dev`.
   - Authorized JavaScript origins: only for the fallback Picker page, the same three origins.
5. **Fallback Picker only:** create an **API key**, restrict it to the Google Picker API and the
   Google Drive API, and restrict its HTTP referrers to the three origins (Google notes the key
   fails with "API developer key is invalid" if `https://docs.google.com/*` is not allowed when the
   key is referrer-restricted).
6. **Generate the token key:** `openssl rand -base64 32`.
7. **Vercel environment variables** (Production, Preview and Development as appropriate; mark them
   Sensitive):
   - `GOOGLE_CLIENT_ID`
   - `GOOGLE_CLIENT_SECRET`
   - `GOOGLE_OAUTH_REDIRECT_URI` (per environment, matching item 4 exactly)
   - `GOOGLE_TOKEN_KEY` (32 bytes, base64)
   - `GOOGLE_TOKEN_KEY_PREVIOUS` (only during a rotation)
   - `GOOGLE_PICKER_API_KEY` and `GOOGLE_CLOUD_PROJECT_NUMBER` (fallback Picker only)
   - **Not** `GOOGLE_REFRESH_TOKEN`: the 2026-10-02 plan's single token is never introduced.
8. **Apply the migration:** `pnpm db:migrate` from `backend/`, by the owner.
9. **Run the verification script** from plan task W1-0 once, with your own account, and record the
   answers in the plan before W1's dependent tasks rely on them.
