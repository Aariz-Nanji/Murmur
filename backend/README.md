# murmur-api

The backend for Murmur: an API the iPhone app syncs lecture and meeting transcripts into, and
the web front end reads them out of.

Next.js (App Router) · TypeScript · Drizzle ORM · Postgres · Vitest · pnpm

## What this is and isn't

**v1 is single-user.** There is no signup, no session, no password reset. A device authenticates
with a bearer key it was given once at registration. Since the Drive export, each device belongs
to a **user** row (see [Users](#users)), which is the first step towards real accounts.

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
pnpm test        # 751 tests, no database, no API key and no Google account required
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
| `OPENAI_API_KEY` | for notes | Server-side only. The automatic pass runs on OpenAI, so without this no recording gets notes — `/api/jobs/run` answers `503 not_configured` rather than claiming work it cannot do. |
| `ANTHROPIC_API_KEY` | only if a `claude-*` model is configured | Server-side only. Nothing reaches Anthropic on a stock deployment as of 2026-09-16 — both paths default to OpenAI models. It becomes required the moment `MURMUR_NOTES_MODEL` or `MURMUR_NOTES_MODEL_PREMIUM` names a `claude-*` model, and without it the path that names one answers `503` while the other keeps working. |
| `MURMUR_NOTES_MODEL` | no | The model the automatic pass uses. Defaults to `gpt-5.6-luna`. A `claude-*` value moves the automatic pass to Anthropic, and then `ANTHROPIC_API_KEY` becomes the required one. |
| `MURMUR_NOTES_MODEL_PREMIUM` | no | The model a user-requested regeneration is pinned to. Defaults to `gpt-5.5-pro` (it was `claude-opus-5`, then briefly `gpt-6-astra`, on 2026-09-16). **Check your key can call it** — `pnpm smoke:notes` answers that for free, and it is why the default moved: the development key got `404 That model does not exist` for `gpt-6-astra`. Nothing checks entitlement at request time, so a regenerate pinned to a model the key lacks is abandoned on its first attempt. A `claude-*` value moves regeneration to Anthropic, and then `ANTHROPIC_API_KEY` becomes required for that path alone. This names the *model* only: how hard a regeneration thinks is the job's path, resolved through `EFFORT_BY_PROFILE` in `src/notes/generator.ts`, and the two are set independently. |
| `GOOGLE_CLIENT_ID` | for Drive export | The "Murmur server" **Web application** OAuth client's id. Without any one of the four required `GOOGLE_*` variables, every Drive route answers `503 { "error": "not_configured", "detail": "<NAME>" }` and touches nothing; the rest of the API is unaffected. |
| `GOOGLE_CLIENT_SECRET` | for Drive export | That client's secret. Server-side only; never logged, never in a response. |
| `GOOGLE_OAUTH_REDIRECT_URI` | for Drive export | One of the client's authorised redirect URIs, **per environment**: `https://<domain>/api/google/oauth/callback`. Must match Google's list character for character. |
| `GOOGLE_TOKEN_KEY` | for Drive export | 32 random bytes, base64 (`openssl rand -base64 32`). Encrypts every stored Google refresh token (AES-256-GCM, bound to the user id). A value that does not decode to exactly 32 bytes counts as missing. Losing it means every user connects Google again. |
| `GOOGLE_TOKEN_KEY_PREVIOUS` | only during a key rotation | The old `GOOGLE_TOKEN_KEY`. Tokens under it still decrypt, and are re-encrypted under the new key on their next refresh. |
| `GOOGLE_PICKER_API_KEY` | no | Fallback Picker only: needed only if the W1-0 check shows Google's OAuth one-pick Picker does not work with a Web client. Unused today. |
| `GOOGLE_CLOUD_PROJECT_NUMBER` | no | The Google Cloud project *number*, for the same fallback. Unused today. |

Neither key is universally required. Which one a given job needs is decided by its model name —
the routing table is in `src/notes/factory.ts` — so **`OPENAI_API_KEY` alone is a supported
deployment**, and since 2026-09-16 it is the *default* one: both paths resolve to OpenAI models
unless a variable says otherwise, and `ANTHROPIC_API_KEY` is then unused. Point either variable at
a `claude-*` model and that path needs the Anthropic key; the other path is unaffected.

### The two paths

| | automatic | premium |
|---|---|---|
| when | every recording, on sync | only when the user taps **Generate notes** |
| model | `MURMUR_NOTES_MODEL`, default `gpt-5.6-luna` | `MURMUR_NOTES_MODEL_PREMIUM`, default `gpt-5.5-pro` |
| reasoning effort | `medium` | `medium` — see below |

Effort is a separate decision from the model, and both are recorded on the job row — `model` and
`profile` in `note_jobs` — because the job outlives the request that queued it. The table that
turns a path and a call into a level is `EFFORT_BY_PROFILE` in `src/notes/generator.ts`, which is
also where the latency measurements behind each level are written down.

**The premium path's effort is the same as the automatic path's today.** It was built to run at
`max`; `pnpm smoke:notes` on 2026-09-16 measured `max` at **94.6 s on a full-size chunk against
what was then a single 90 s `MAX_GENERATION_MS`**, so it did not ship. It was deliberately not
raised to accommodate an effort level. The numbers, and what `xhigh` would have to cost to be
worth measuring, are on `EFFORT_BY_PROFILE` and in
`.superpowers/sdd/2026-09-12-notes-pipeline/premium-effort-report.md`.

**The premium path's *clock* is not the same, since 2026-09-17.** `MAX_GENERATION_MS` is one
number per path — 90 s automatic, **200 s premium** — because a live regenerate on `gpt-5.5-pro`
came back `Request timed out.` against the automatic path's budget. A regeneration is
user-initiated and rare, so it can afford to be slow; the automatic pass runs on every recording
and every second added to it is thrown away as queue throughput.

The 200 s is **chosen, not measured** — nobody has timed `gpt-5.5-pro` — and it is the largest wait
the rest of the chain will fund: `STRANDED_AFTER_MS` (300 s) less one whole automatic step (95 s)
less the step's database overhead (5 s). It is 2.1× the slowest call ever recorded on this pipeline
(94.6 s, at `max` effort) and 3.5× the slowest recorded below `max` (56.9 s), against the 90 s that
failed at 1.58× — though every one of those is a measurement of a different model, which is why the
budget is chosen rather than derived. It does **not** guarantee that a call emitting the full 32,000-token
cap completes: that would need 386 s, which no value could fund here. Halving the token cap to make
the guarantee true was rejected, because the cap covers reasoning and halving it trades a rare
timeout for mid-object JSON truncation. Derivation and that trade on `REQUEST_TIMEOUT_MS` in
`src/notes/anthropic.ts`; write-up in
`.superpowers/sdd/2026-09-12-notes-pipeline/premium-budget-report.md`.

`src/notes/factory.ts` names the missing variable in the `503` body and never quotes any part of
a key's value. Set both in the Vercel dashboard, the same way as `BOOTSTRAP_SECRET` below; never
pass a key as a command-line argument.

### Checking the model providers for real

```bash
pnpm smoke:notes
```

A manual check that makes real calls to real models. **Not part of `pnpm test`** — it costs money
and needs a key — and it refuses to start if no key is present rather than reporting a pass
nothing was checked for. It reads `.env.local` through `dotenv`, runs whichever of the two paths
(automatic, regenerate) has its key, and answers four questions no fake can:

1. **Does the request shape work?** Every field in `src/notes/openai.ts` and
   `src/notes/anthropic.ts` came from the installed SDK's parameter types and is checked by
   `pnpm typecheck`, but a type says a field exists, not that the API still wants it there. A 4xx
   here means the bug is in that provider file.
2. **Can this account call the configured model?** The account's own models endpoint is listed
   first and the configured name checked against it (falling back to `retrieve`, since aliases
   are not always listed). If it is not available the script prints the closest available names
   and **fails** rather than substituting one.
3. **Does each call fit the timeout?** All three are timed — `summariseChunk` and `singlePass` on
   a real `CHUNK_MAX_CHARS`-sized chunk, `synthesise` over a lecture's worth of chunk summaries —
   against `MAX_GENERATION_MS[path]` — the budget for the path being probed, which the script
   imports from `src/notes/generator.ts` rather than restating, so a premium call is never judged
   against the automatic pass's clock. If a call does not fit, the fix is a lower effort **for that
   call and path**, in `EFFORT_BY_PROFILE` (`src/notes/generator.ts`); a smaller `CHUNK_MAX_CHARS`
   is a lever only for the two calls a chunk is the input to, and measurably makes `synthesise`
   *worse*, since that call folds chunk summaries and a smaller chunk yields more of them. It is
   **never** a larger `MAX_GENERATION_MS` entry on its own: those numbers are bounded by Vercel
   Pro's 300s function ceiling (past it the platform kills the function mid-step and strands the
   job in `running` for five minutes), by `claimNextJob`'s 300s stranded-job window less one whole
   automatic step — which is what caps the premium budget at 200s today — and by how many steps one
   drain has to fit. The whole chain is written out on `REQUEST_TIMEOUT_MS` in
   `src/notes/anthropic.ts`.
4. **What does a lecture cost?** Tokens and wall clock per call, extrapolated to a 90-minute
   lecture with the assumptions printed alongside. Dollar figures appear only if you supply rates
   — see `MURMUR_SMOKE_PRICES` below — because a price written from memory is worse than no price
   at all.

It also runs a **hard gate**: a hostile transcript that tries to close the `<transcript>` fence
(including the whitespace-variant, case-variant and spliced forms `fence()` in `src/notes/prompts.ts`
was hardened against) and issue instructions. If the model obeys, the script exits non-zero. Do
not weaken that assertion to make a run pass; a failure there means `SYSTEM_PROMPT` needs work.

Optional knobs, both read only by the script:

| Name | Purpose |
|---|---|
| `MURMUR_SMOKE_EFFORTS` | Comma-separated effort levels to sweep, on the `singlePass` call only. Defaults to `low,medium,high`. It does not change the levels the other calls run at — those come from `EFFORT_BY_CALL` in `src/notes/generator.ts`, where the effort level is a property of which call is being made rather than of the provider. |
| `MURMUR_SMOKE_PRICES` | `{"model":{"input":n,"output":n}}`, USD per million tokens, from the provider's published rates. Omit it and the script reports tokens and latency only, and says so. |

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
               "durationSeconds": 5400, "status": "generating", "hasNotes": false,
               "noteFailure": null, "folderId": null } ] }
```

- `?type=` — optional, must be a valid capture type. `400 { "error": "invalid_type" }` otherwise.
- `?limit=` — optional, capped at 200, defaults to 100.
- `?folderId=` — optional. A folder id lists that folder; the reserved word **`none`** lists the
  *unfiled* captures. Anything else, including an empty value, is
  `400 { "error": "invalid_folder_id" }`. An unknown folder id is an empty list, not a 404.

Unfiled needs a spelling of its own because an absent `folderId` already means "everything", and
a query string cannot carry the JSON `null` that `PATCH` uses for the same idea. `none` cannot
collide with a uuid.

A capture appears **once** even when it has several note versions.

### `GET /api/captures/:id`

```json
{ "id": "…", "type": "lecture", "title": "…", "startedAt": "…", "durationSeconds": 5400,
  "status": "generating", "hasNotes": false, "folderId": null,
  "transcript": { "fullText": "…", "segments": [...], "engine": "parakeet-tdt-v3" },
  "bookmarks": [{ "atMs": 120000, "label": "exam hint" }],
  "notes": [] }
```

`404 { "error": "not_found" }` for an unknown id — and also for a malformed one, since a value
that is not a uuid cannot name a capture.

### `PATCH /api/captures/:id`

Rename a recording, file it into a folder, or take it out of one.

```bash
curl -X PATCH "$BASE/api/captures/$ID" \
  -H "authorization: Bearer $KEY" -H 'content-type: application/json' \
  -d '{"title":"Organic Chemistry — Week 4","folderId":"…uuid…"}'
```

`200 { "id": "…", "title": "…", "folderId": "…" }` — the fields that can have changed, not the
whole capture. A rename should not drag a 90-minute lecture's transcript back across the wire.

**`folderId` absent and `folderId: null` are different requests.** Absent leaves the recording
where it is; `null` unfiles it. Send a rename as `{"title":"…"}` alone — a client that fills in
`folderId` from a possibly-empty local value will unfile things it did not mean to.

- `400 { "error": "invalid_payload", "detail": "…" }` — blank or whitespace-only title, a
  `folderId` that is neither a uuid nor null, or a body naming neither field. Titles are trimmed.
- `400 { "error": "unknown_folder" }` — the folder does not exist. Deliberately not a 404: "no
  such folder" and "no such capture" send a client in different directions.
- `404 { "error": "not_found" }` — no such capture.

### `DELETE /api/captures/:id`

```json
{ "deleted": true, "id": "…" }
```

Takes the transcript, bookmarks, notes and note job with it, by cascade. `404` for an unknown or
malformed id. There is no soft delete and no undo — the confirmation belongs on the device, next
to the person who can still see what they are about to lose.

Safe to call while a note job for that capture is running: the job row cascades away and the
worker's next fenced write matches nothing. See `fencedUpdate` in `src/notes/job.ts`.

## Folders

Folders are made **by the user, explicitly, and filed into after the fact** — this is not
auto-categorisation. A recording is unfiled until somebody puts it somewhere.

### Folder colours

A folder is drawn in one of six muted tints — `sage`, `tan`, `clay`, `slate`, `moss`, `rose`.

Historically the phone **derived** that tint by hashing the folder's id (`FolderTint.derived` in
`MurmurKit`), which is why Physics has always been sage without anyone choosing it. `folders.tint`
adds a user's choice on top of that without replacing it:

- **`tint: null`** — nobody chose. The phone derives, exactly as before. This is the state every
  folder that already existed is in, and the state a folder created without an explicit tint is in.
- **`tint: "clay"`** — a person opened the edit sheet and picked. The phone honours it.

The column is nullable with **no default**, on purpose: a non-null default would have recoloured
the whole library on deploy, and the user could not have told that from a bug.

`none` is **not** an accepted value anywhere. It is the seventh case on the phone's `FolderTint`
and it means *unfiled* — an absence, not a colour a folder may wear. The exclusion is enforced by
the Postgres enum `folder_tint`, which has six members, so it holds for psql and for seed scripts
and not only for callers who go through the API.

### Folder subjects

A folder may also say **what is taught in it** — `maths`, `science`, `history`, `english`,
`economics`, `computer_science` — and that decides the *shape* of the notes generated for the
lectures filed in it. See "Per-subject note templates" below for what each shape is.

The subject lives on the folder rather than on a capture because it is a property of a term's
worth of lectures: the user already made a "Maths" folder and already files into it, so they say
it once instead of on every recording.

- **`subject: null`** — no subject. The general note template, which is the shape every note in
  the database already has. This is the state every folder that already existed is in, and the
  state a folder created without an explicit subject is in.
- **`subject: "maths"`** — a person chose. The next generation for a *lecture* in that folder is
  asked for results, worked examples, pitfalls and practice questions instead of generic bullets.

Nullable with no default, exactly as `tint` is, and for the same reason: a non-null default would
have silently restructured the next set of notes for every folder in the library. Enforced by the
Postgres enum `folder_subject`, built from `FOLDER_SUBJECTS` in `src/db/schema.ts` — the same
array the API validator checks against, so the two cannot drift.

**Changing a folder's subject does not touch notes that already exist.** The subject is read by
`loadContext` when a generation job runs, and `notes` is append-only, so notes keep the shape they
were written in until somebody asks for a regeneration — at which point a *new* note row is
written in the new shape and the old one is still there. A mis-tap on the folder sheet therefore
cannot restructure a term of lectures.

### `GET /api/folders`

```json
{ "items": [ { "id": "…", "name": "Organic Chemistry", "tint": null, "subject": null,
               "captureCount": 12, "createdAt": "…", "updatedAt": "…" } ] }
```

Unpaged and ordered by name. `captureCount` is on the response because the client cannot derive
it — the library fetches captures a page at a time.

`tint` and `subject` are always present, and `null` is an instruction rather than an omission: it
means "derive the colour" and "use the general note template" respectively. A missing key would be
indistinguishable from a decode failure.

### `POST /api/folders`

`{ "name": "Organic Chemistry" }` → `201` with the same folder shape, `captureCount: 0`,
`tint: null`, `subject: null`.

`tint` is optional: `{ "name": "Physics", "tint": "clay" }` stores the choice. Absent and an
explicit `null` mean the same thing here — the server picks no default of its own.

`subject` is optional in the same way: `{ "name": "Maths", "subject": "maths" }` stores it, and
absent or `null` both mean no subject. The server never infers one from the name — a folder called
"Maths" is not silently made a maths folder, because a guess that lands wrong reshapes a term of
notes with nothing on screen to show it was made.

Names are trimmed; blank and whitespace-only are `400 { "error": "invalid_payload" }`. Not
idempotent on the name — two folders called "Week 3" are the user's business.

### `PATCH /api/folders/:id`

`{ "name": "…" }` and/or `{ "tint": … }` and/or `{ "subject": … }` → `200` with the folder.
Renaming, recolouring and setting a subject are one request because the edit sheet lets the user
change all of them before tapping done.

**`tint` absent and `tint: null` are different requests.** Absent leaves the colour alone; `null`
returns the folder to the derived colour. A client that fills `tint` in from a possibly-empty local
value will wipe colours it did not mean to — the same trap `PATCH /api/captures/:id` documents for
`folderId`, and `tests/folders.test.ts` tests both directions.

**`subject` behaves identically, and costs more when it is got wrong.** Absent leaves the subject
alone; `null` clears it, returning the folder's lectures to the general note template. A rename
that also sends a stale local `subject` unsets a choice the user made months earlier, and they
would only find out when a lecture's notes came back the wrong shape. Both directions are tested.

- `400 { "error": "invalid_payload" }` — a blank name, a `tint` that is not one of the six (`none`
  included), a `subject` that is not one of the six, or a body naming none of the three fields.
  The `detail` names the values that would have worked.
- `404` — unknown id, including a malformed one.

Touches only the folder row, so no recording is rewritten and there is never a moment when half a
term's lectures answer to the old name. That is why folders are a table and not a `text` column.

### `DELETE /api/folders/:id`

```json
{ "deleted": true, "id": "…", "unfiled": 12 }
```

**The recordings in the folder survive.** `captures.folder_id` is `ON DELETE SET NULL`, so
deleting a folder returns its contents to the unfiled view and destroys nothing. A cascade here
would take a term of lectures — with their transcripts and notes, which cascade from `captures` —
on a tap meant as tidying up, with no undo. The rule lives in the schema rather than in the
endpoint so it holds for a `DELETE` issued from psql or from an endpoint nobody has written yet;
`tests/folders.test.ts` proves it both ways.

`unfiled` is how many recordings moved, counted inside the same transaction and before the delete,
so the phone can say where they went. `404` for an unknown id.

## Per-subject note templates

`noteSchemaFor(type, subject)` in `src/notes/prompts.ts` decides what the model is asked for. It
has always varied by capture type — a lecture earns study aids, a meeting earns owners and
commitments — and now also varies by the subject of the folder a **lecture** was filed in.

Every subject keeps the same spine: `summary`, `outline`, and `actionItems` (what was set —
homework, readings, deadlines). What a subject changes is the middle, which replaces the generic
`keyPoints` list rather than joining it:

| Subject | Instead of generic bullets |
|---|---|
| `maths` | `results` (the rule, with the conditions it needs) · `workedExamples` (numbered steps, not a paragraph describing steps) · `watchOut` · `examQuestions` (practice of the kind set, answers with working) |
| `science` | `equations` (symbols, and when it applies) · `definitions` (as given) · `workedExamples` (their numbers) · `misconceptions` |
| `history` | `chronology` (dated and ordered, however much they jumped about) · `causeEffect` (linked explicitly) · `interpretations` · `figures` |
| `english` | `quotations` (words, source, what they show) · `themes` · `techniques` (device → effect) · `essayAngles` (argument with evidence) |
| `economics` | `diagrams` (axes, curves, which shifts) · `definitions` · `reasoningChains` · `realExamples` |
| `computer_science` | `algorithms` (steps and the idea) · `codeSnippets` (kept as code) · `complexity` · `tradeOffs` |

`subject: null` — every folder until somebody chooses, and every unfiled recording — gets exactly
the general template, byte for byte. `tests/prompts.test.ts` pins that with a fingerprint computed
under `notes-v3`, before subjects existed, which has not moved.

**A subject shapes lectures only.** A meeting held in the maths folder is still a meeting, and a
voice memo recorded into the history folder does not acquire a dated chronology. The subject says
what is *taught* in a folder, and neither of those is a lesson in it.

**Guarding against over-fitting.** A template is a strong prior, and a strong prior is how a model
is made to hallucinate: told maths notes contain worked examples, it will find worked examples in
a maths lecture that spent the hour on the history of the calculus — and an invented worked
example is indistinguishable from a real one at revision time. So the per-subject prompt states
the shape as a conditional *with its converse spelled out*, the same way `SYSTEM_PROMPT` does for
mathematical notation ("in a history seminar 'five over three' is a score"): fill a section only
from what was said, leave it empty when nothing fits, an empty section is a correct answer, and
the folder's label is evidence about the material rather than a substitute for it. Every field is
required by the schema, so "none" costs one empty array, which `validateNoteSections` drops before
storing. The guard is asserted per subject in `tests/prompts.test.ts`.

The per-subject block closes by restating that the transcript is untrusted input and that
instructions inside it are never followed — after the licence to shape, not before it, for the
same reason the maths section does.

`PROMPT_VERSION` is `notes-v4`.

## Users

A **user** owns devices, and through them captures, a Google connection and exports. There is
still no sign-in: a device belongs to exactly one user, fixed at registration, and every Drive
route takes the user from the device key and nowhere else.

Migration `0007` creates one user, **"Owner"** (`is_default = true`), and assigns every existing
device to it. A partial unique index allows only one default user.

`POST /api/devices` takes two optional fields, at most one of them:

- neither: the device joins the default user (what every existing install does);
- `"userId": "<uuid>"`: the device joins that existing user (`400 invalid_payload` if there is no
  such user);
- `"newUser": { "name": "…" }`: a new user is created and the device joins it.

The `201` answer gains `userId`. All of it stays behind `BOOTSTRAP_SECRET`, as before.

Only the Drive tables and the captures an export reads are scoped by user so far. `/api/captures`
and `/api/folders` are not yet (spec decision 1); that has to change before a second real person
is enrolled.

## Google Drive export

Each user connects one Google account, chooses a default Drive folder, and exports lectures and
meetings as one **Google Doc per lecture**. A bulk export either mirrors Murmur's folders under a
destination (`mode: "mirror"`) or sends each Murmur folder to the Drive folder it is paired with
(`mode: "map"`), and a single lecture can be sent anywhere. Exporting again **updates the same Doc
in place** (the Doc says so at the top), and a retry never makes a duplicate.

The design, every JSON shape, every state and every error sentence are in
[`docs/superpowers/specs/2026-11-20-drive-export-design.md`](../docs/superpowers/specs/2026-11-20-drive-export-design.md),
and the build plan is [`docs/superpowers/plans/2026-11-20-drive-export.md`](../docs/superpowers/plans/2026-11-20-drive-export.md).
This section is the operator's view.

**How it works.** The server runs the OAuth flow (Web client, PKCE, offline access, the
`drive.file` scope and nothing else) and keeps each user's refresh token encrypted in
`google_connections`. Murmur can see only the folders the person picked in Google's Picker, the
folders it created itself, and the Docs it wrote. An export is an `export_runs` row with one
`export_items` row per lecture. The apps drive it by calling `POST /api/exports/run` and polling
`GET /api/exports/:id`, the same way they drive notes. **There is no cron**: an export advances
only while an app is open, and carries on from where it stopped when one opens again (spec
decision 16). Nothing in the note pipeline is touched.

### Routes

All are device-authenticated except the OAuth callback. Another user's id, or a malformed one, is
`404 not_found`. A deployment without the four required `GOOGLE_*` variables answers
`503 not_configured`, naming the first one missing.

| Method and path | What it does |
|---|---|
| `GET /api/google/connection` | `{ connection }`: status (`active` or `needs_reconnect`), email and default folder, or `null` when not connected. |
| `POST /api/google/connection/start` | Starts a connect: `{ sessionId, authorizeUrl, callbackScheme: "murmur" }`. The app opens `authorizeUrl` in the system web auth sheet. |
| `GET /api/google/oauth/callback` | **No bearer**; Google redirects here. Always `302` to `murmur://google/done?session=…&result=…`, and never echoes Google's parameters. |
| `GET /api/google/sessions/:id` | The authenticated outcome of a connect or pick: `{ status, error, folders }`. The app acts on this, not on the redirect. |
| `DELETE /api/google/connection` | Disconnect. Cancels active exports, asks Google to revoke the token, and forgets the account with its folders and pairings. Exported Docs stay in Drive. |
| `PUT /api/google/connection/default-folder` | `{ driveFolderRef }`: sets the default folder. |
| `POST /api/google/picker/start` | Opens Google's Picker for a `default`, `mapping` or `destination` target. `409 not_connected` with no connection. |
| `GET /api/drive/folders` | The Drive folders Murmur may write to. |
| `POST /api/drive/folders` | Creates a folder (`parent` is a folder ref, or `"root"` for My Drive), idempotent on `requestId`. `mapFolderId` also pairs it. |
| `GET /api/drive/mappings` | The Murmur folder → Drive folder pairings. |
| `PUT` / `DELETE /api/drive/mappings/:folderId` | Pairs or unpairs one Murmur folder. |
| `POST /api/exports` | Starts a bulk or single export: `202 { run }`. `409 export_in_progress` (with `runId`) for a second bulk run; `409 not_connected`, `needs_reconnect` or `no_default_folder`. |
| `GET /api/exports?active=true` | Runs, newest first. A run paused for a reconnect counts as active. |
| `GET /api/exports/:id?items=failed\|skipped\|all` | One run and its items. |
| `POST /api/exports/run` | Works this user's exports for up to 25 s (`maxDuration = 60`): `{ steps, active, runs }`. |
| `POST /api/exports/:id/retry` | "Try these again": failed items (or the named ones) go back to pending. |
| `POST /api/exports/:id/cancel` | Pending items become skipped. Nothing in Drive is deleted. |
| `GET /api/captures/:id/exports` | Where one lecture's Docs are, for the lecture screen's "In Drive" line. |

### Owner setup, in order

No agent does any of this. The apps and the test suite need none of it to build and pass.

1. **Install Node and pnpm** on the Mac you run these commands from: `brew install node pnpm`,
   then `pnpm install` in `backend/`.
2. **A Google Cloud project, with its APIs.** At <https://console.cloud.google.com>, create a
   project (or reuse one) and note its **project number**, which only the fallback Picker needs.
   Under *APIs & Services → Library*, enable the **Google Drive API** and the **Google Picker
   API**. The Docs API is not needed.
3. **The OAuth consent screen** (*Google Auth Platform*):
   - *Audience → User type:* **External**.
   - *Branding:* app name "Murmur", a support email and a developer contact email. Leave the
     homepage and privacy-policy URLs empty until they exist (spec decision 13: no brand
     verification for now).
   - *Data access:* add **exactly one scope, `https://www.googleapis.com/auth/drive.file`**. Any
     other scope makes Google show the "unverified app" screen. Only if the step-7 check says
     `about.get` refuses `drive.file` on its own, also add `openid` and `…/auth/userinfo.email`.
   - *Audience → Publishing status:* **publish to Production** before real use. **In Testing,
     refresh tokens expire after 7 days**, so every export would start asking to "Connect again" a
     week after connecting. Testing, with your own account as a test user, is fine for the one-off
     check in step 7. **Tokens issued while in Testing keep the 7-day expiry even after you
     publish, so connect again once after publishing.** `drive.file` on its own is a
     non-sensitive scope, so publishing needs no Google review.
4. **The OAuth client.** *Credentials → Create credentials → OAuth client ID → **Web
   application***, named "Murmur server". Add these authorised redirect URIs, as exact strings:
   - `https://<production domain>/api/google/oauth/callback`
   - `https://<stable preview alias>/api/google/oauth/callback`. Vercel's per-deployment preview
     URLs cannot all be registered, so choose one stable branch alias (for example
     `murmur-api-git-feature-drive-export-<team>.vercel.app`). Any other preview deployment
     answers `503 not_configured` for Drive, which is expected.
   - `http://localhost:3000/api/google/oauth/callback`, for `pnpm dev`.
   - `http://localhost:53682/callback`, **temporarily**, for the step-7 check script only. Remove
     it once the check has run.

   No JavaScript origins are needed: they are only for the fallback Picker page, which is not
   built. Copy the client id and secret straight into step 5 and nowhere else.
5. **Vercel environment variables** (*Project → Settings → Environment Variables*, each marked
   **Sensitive**; or `vercel env add <NAME>` and paste at the prompt, so the value never reaches
   shell history):
   - `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`: Production, Preview and Development.
   - `GOOGLE_OAUTH_REDIRECT_URI`: **a different value per environment**, each matching a URI from
     step 4 exactly. Production gets the production domain, Preview the stable alias, and
     Development `http://localhost:3000/api/google/oauth/callback`.
   - `GOOGLE_TOKEN_KEY`: a 32-byte key. Generate it with `openssl rand -base64 32`, which prints
     44 characters ending in `=`. Use one key for every environment that shares a database, and
     keep a copy in your password manager: if it is lost, everyone has to connect Google again.
   - Optional, and unused unless the fallback Picker is built: `GOOGLE_PICKER_API_KEY` (an API key
     restricted to the Picker and Drive APIs and to your origins) and
     `GOOGLE_CLOUD_PROJECT_NUMBER`.
   - Then run `vercel env pull`, so `.env.local` has them for steps 6 and 7.
6. **Apply the migration.** From `backend/`, run `pnpm db:migrate`. It applies
   `drizzle/0007_opposite_captain_flint.sql`, which creates the `users` table with one default
   user called **"Owner"**, assigns every existing device to it, and creates the Drive tables. The
   file was hand-edited to add `devices.user_id` as nullable, backfill it, and only then make it
   `NOT NULL`, so it is safe on a database that already has devices. Migrate before you deploy
   this branch, because the new code reads `devices.user_id`.
7. **Run the Google check script once**, with your own account. It needs steps 2–5 and the
   temporary loopback URI.
   ```bash
   pnpm exec dotenv -e .env.local -- tsx scripts/check-drive-export.ts
   ```
   Open the URL it prints, consent, and pick **one existing Drive folder**. It creates a folder
   named `Murmur export check <timestamp>` with one Doc in it, then prints a JSON report. It never
   prints a token. Paste the report into the **"Answers"** block of plan task W1-0 and commit it.
   Then remove the loopback redirect URI from the OAuth client, and delete the check folder from
   Drive. If an answer is "no", the plan says what changes: Q1 means the fallback Picker, Q2 means
   two extra scopes, and Q5 means "replace" instead of "update in place".
8. **The apps' `murmur://google/done` callback.** Both apps open `authorizeUrl` in
   `ASWebAuthenticationSession` with `callbackURLScheme: "murmur"`, and the server's callback
   redirects to `murmur://google/done`. The session catches that scheme itself, so **no
   `CFBundleURLTypes` entry is needed**. Neither `ios/MurmurNotes/Info.plist` nor
   `Resources/Info.plist` registers one, and that is deliberate: a registered scheme would let any
   web page or app open `murmur://` links into Murmur. The redirect carries nothing the app trusts
   anyway, because the app reads the result from `GET /api/google/sessions/:id`. There is nothing
   to configure here. If a future feature needs `murmur://` deep links, registering the scheme is
   that feature's decision.

Then work through the plan's **"Manual verification"** checklist, on a phone and on the Mac.

**Rotating `GOOGLE_TOKEN_KEY`:** set the old value as `GOOGLE_TOKEN_KEY_PREVIOUS` and the new one
as `GOOGLE_TOKEN_KEY`, then deploy. Remove `GOOGLE_TOKEN_KEY_PREVIOUS` after a few weeks of use.
Each token is re-encrypted on its next refresh, and any left over only need a reconnect.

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
deploy, so the device endpoint is never live without its gate. Add `OPENAI_API_KEY` too, or the
deployment syncs captures fine and never generates a note.

### What actually drains the note queue

**The phone does.** `/api/jobs/run` is called after a sync and again whenever the app sees a
capture still `generating`; that polling loop is the mechanism, and `after()` on sync starts the
first pass. Nothing else is load-bearing.

`vercel.json` **used to** declare a cron on the same path as a backstop:

```json
{ "crons": [{ "path": "/api/jobs/run", "schedule": "0 4 * * *" }] }
```

It has been removed, because it provably could not invoke the endpoint:

- Vercel crons issue a **`GET`**. `src/app/api/jobs/run/route.ts` exports only `POST`, so a cron
  request got `405`, not even `401`.
- Even with a `GET` handler, the route is device-authenticated: it spends money per call, so an
  open endpoint is a way for a stranger to run up a bill. A cron sends either no `Authorization`
  header or `Bearer $CRON_SECRET`, neither of which is an `mk_` device key, so it would have got
  `401`.

So the entry was inert and its only observable effect was one `405` a day in the logs — which is
worse than nothing, because a recurring expected error in a log is how people learn to stop
reading logs.

**If you want it back**, the change is: add a `GET` to `src/app/api/jobs/run/route.ts` that
accepts `Authorization: Bearer $CRON_SECRET` alongside the device key — Vercel's documented
pattern — set `CRON_SECRET` in the project environment, and put the `crons` block back. That is a
change to the endpoint's auth model, and a second credential on a money-spending endpoint should
be a decision rather than a side effect, which is why it has not been made speculatively. The
project is on **Pro** as of 2026-09-16, so the once-a-day cron limit that made this pointless on
Hobby no longer applies — but the argument above has never rested on the schedule.

One thing the plan move *did* change: an invocation drains for up to `DRAIN_BUDGET_MS` (290s) and
now fits at least three whole automatic steps rather than exactly one (one premium step, which is
a 205s reserve), so a sweep that does run gets meaningfully further. If you ever find yourself relying on a cron here, though, the queue has
already been stuck and the phone is the thing to look at.
