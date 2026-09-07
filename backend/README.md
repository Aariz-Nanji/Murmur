# murmur-api

The backend for Murmur: an API the iPhone app syncs lecture and meeting transcripts into, and
the web front end reads them out of.

Next.js (App Router) · TypeScript · Drizzle ORM · Postgres · Vitest · pnpm

## What this is and isn't

**v1 is single-user.** There is no signup, no session, no password reset. A device authenticates
with a bearer key it was given once at registration. Adding real accounts later means a nullable
`user_id` column, not a rewrite.

**Audio never comes here.** The phone transcribes on-device and syncs the *transcript*. Audio
backup is opt-in and stored as a blob URL, not in this database.

## Local setup

```bash
pnpm install
vercel link            # once, to connect this directory to the Vercel project
vercel env pull        # writes .env.local with DATABASE_URL and BOOTSTRAP_SECRET
pnpm db:migrate        # applies everything in drizzle/
pnpm dev
```

`vercel env pull` is how real values arrive. **Never commit `.env.local`** — `.gitignore` blocks
every `.env*` except `.env.example`, which carries names and comments but no values.

Note that `db:migrate` runs through `dotenv -e .env.local`. Only Next.js auto-loads `.env.local`;
`tsx` and `drizzle-kit` do not, so a bare `tsx src/db/migrate.ts` would report `DATABASE_URL is
not set` even with the file sitting right there.

## Tests

```bash
pnpm test        # 38 tests, no database required
pnpm typecheck   # tsc --noEmit
```

Tests run against **PGlite** — a real Postgres compiled to WASM, in-process. No Docker, no
daemon, no network, no ports. Each test file gets a fresh database with the real generated
migrations applied, so enum constraints, foreign keys, unique indexes and cascading deletes
behave exactly as they will in production.

**Run both.** `pnpm test` does not type-check — Vitest transpiles without it — so a type error
passes the suite silently. `pnpm typecheck` is what catches those.

### Schema changes

```bash
# 1. edit src/db/schema.ts
pnpm db:generate    # writes new SQL into drizzle/
pnpm test           # the test harness applies drizzle/, so this proves the migration works
pnpm db:migrate     # apply to the real database
```

Generated migrations are committed. The test harness replays them rather than creating tables
from the schema directly, which is what makes a broken migration fail here instead of on deploy.

## Environment variables

| Name | Required | Purpose |
|---|---|---|
| `DATABASE_URL` | yes | Postgres connection string. Provisioned through the Vercel Marketplace. |
| `BOOTSTRAP_SECRET` | yes | Gates `POST /api/devices`. See below. |

### Generating `BOOTSTRAP_SECRET`

```bash
openssl rand -base64 32     # copy the output
vercel env add BOOTSTRAP_SECRET   # paste when prompted; scope to all environments
```

Do not pass the value as a command-line argument — it would land in shell history. Verify it
exists with `vercel env ls`, which prints names only.

**If `BOOTSTRAP_SECRET` is unset or empty, device registration is refused entirely.** The gate
fails closed on purpose: a misconfigured deploy should be unusable, not unguarded.

## Authentication

Every endpoint except `GET /api/health` requires a device key:

```
Authorization: Bearer mk_<43 base64url characters>
```

Keys are stored only as SHA-256 hashes. **The plaintext key is returned exactly once**, in the
registration response, and is not recoverable afterwards — losing it means registering a new
device. That is the correct trade for not keeping credentials in the database.

A failed auth returns `401` with a reason that never echoes any part of the supplied credential:

```json
{ "error": "unauthorized", "reason": "missing" }
```

`reason` is one of `missing`, `malformed`, `unknown`, `revoked`.

## Endpoints

### `GET /api/health`

No auth. Touches nothing — not the database, not auth — so it stays meaningful as an "is the
deployment up" signal even when a dependency is broken.

```json
{ "ok": true, "service": "murmur-api" }
```

### `POST /api/devices`

Registers a device and returns its key. **Requires the bootstrap secret**, because this endpoint
mints a credential — left open on a public URL, anyone who found it could enrol their own device
and read every capture.

```bash
curl -X POST "$BASE/api/devices" \
  -H 'content-type: application/json' \
  -H "x-bootstrap-secret: $BOOTSTRAP_SECRET" \
  -d '{"name":"Aariz iPhone"}'
```

`201`:
```json
{ "id": "…uuid…", "name": "Aariz iPhone", "key": "mk_…" }
```

`403 { "error": "forbidden" }` if the secret is wrong, missing, or unset on the server. The
response deliberately does not distinguish those cases.

### `POST /api/captures`

Sync a capture. **Idempotent on `clientId`** — the id the recording device generated. The retry
queue resends on flaky connections, and a resend updates rather than duplicating.

```bash
curl -X POST "$BASE/api/captures" \
  -H "authorization: Bearer $KEY" -H 'content-type: application/json' \
  -d '{
    "clientId": "…uuid the device generated…",
    "type": "lecture",
    "title": "Organic Chemistry — Week 3",
    "startedAt": "2026-08-18T09:00:00.000Z",
    "durationSeconds": 5400,
    "source": "ios",
    "transcript": {
      "fullText": "Today we cover stereochemistry.",
      "segments": [{ "text": "Today we cover stereochemistry.", "startMs": 0, "endMs": 3100 }],
      "engine": "parakeet-tdt-v3"
    },
    "bookmarks": [{ "atMs": 120000, "label": "exam hint" }]
  }'
```

- `201 { "id": "…", "created": true }` on first sync
- `200 { "id": "…", "created": false }` on a resend — **same `id`**
- `400 { "error": "invalid_payload", "detail": "…" }` on a malformed body
- `400 { "error": "invalid_json" }` if the body will not parse

`type` is `lecture | meeting | dictation`. `source` is `ios | macos | web`. Transcript and
bookmarks are **replaced** on resend, not appended — a resend carries the authoritative version.
The whole write runs in one transaction, so a capture can never exist without its transcript.

### `GET /api/captures`

Newest first.

```bash
curl "$BASE/api/captures?type=lecture&limit=50" -H "authorization: Bearer $KEY"
```

```json
{ "items": [ { "id": "…", "type": "lecture", "title": "…", "startedAt": "…",
               "durationSeconds": 5400, "status": "generating", "hasNotes": false } ] }
```

- `?type=` — optional, must be a valid capture type. `400 { "error": "invalid_type" }` otherwise.
- `?limit=` — optional, capped at 200, defaults to 100.

A capture appears **once** even when it has several note versions.

### `GET /api/captures/:id`

```json
{ "id": "…", "type": "lecture", "title": "…", "startedAt": "…", "durationSeconds": 5400,
  "status": "generating", "hasNotes": false,
  "transcript": { "fullText": "…", "segments": [...], "engine": "parakeet-tdt-v3" },
  "bookmarks": [{ "atMs": 120000, "label": "exam hint" }],
  "notes": [] }
```

`404 { "error": "not_found" }` for an unknown id — and also for a malformed one, since a value
that is not a uuid cannot name a capture.

## Capture lifecycle

`transcribing → syncing → generating → ready`, with two terminal alternatives: `transcript_only`
when note generation has exhausted its retries (the capture is still valuable, so this is
deliberately not `failed`) and `failed`.

`recording` exists only on the device — a capture reaches the server no earlier than its first
sync.

## Revoking a device

There is no endpoint for this yet. Set `revoked_at` directly:

```sql
UPDATE devices SET revoked_at = now() WHERE id = '…';
```

`authenticateRequest` rejects a revoked device with `401 … "reason": "revoked"` on its next call.

## Deploying

```bash
vercel deploy            # preview
vercel deploy --prod     # production
```

Set `DATABASE_URL` and `BOOTSTRAP_SECRET` in the project's environment **before** the first
deploy, so the device endpoint is never live without its gate.
