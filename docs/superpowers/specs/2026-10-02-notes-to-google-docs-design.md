# Getting a term's notes into NotebookLM

Written 2026-10-02.

## What this is

The notes are in Postgres and nowhere else. Revision happens in NotebookLM, which cannot read
Postgres. So something has to carry a folder's lectures out of the database and put them somewhere
NotebookLM will read, without the answer being "copy and paste after every lesson".

The answer is **one Google Doc per Murmur folder** — Science, English, SOM, TSK — created by the
server, added to NotebookLM by hand exactly once, and rewritten in full on every push from then on.
Four or five one-time clicks buys a pipeline that never needs touching again.

## What the research settled, and what it rules out

Three facts decide the whole shape of this, and each one closes a door that looks open:

| Fact | What it kills |
|---|---|
| NotebookLM has **no public write API** on a personal Gmail account. The Enterprise API needs a paid Gemini Enterprise licence and Cloud Identity. | Any design where the server adds a source, creates a notebook, or asks a question. |
| A Drive **folder cannot be a NotebookLM source**. Only individual files, and a file added to a folder afterwards is never picked up. | The obvious design: one Doc per lecture in a watched folder. It would work once and then silently stop growing. |
| A Drive-imported **Doc refreshes in NotebookLM when the original is edited**. | Nothing — this is the one door that is open, and the whole design walks through it. |

So the unit of automation is *an edit to a Doc that already exists as a source*. A Doc is created once
per folder and is then permanently the thing that gets written to. The Doc's **id must never change**,
because the id is what the NotebookLM source points at; everything below that looks like a
precaution is protecting that one identifier.

Unofficial clients (`notebooklm-py` and the MCP wrappers around it) drive undocumented internal
endpoints with browser cookies. They are not used. The account they would be used against is the
account holding every lecture note he has, and its own README calls it suitable for prototypes.

## The Doc is a projection, not a log

**Every push rewrites the Doc's entire contents from the database.** Nothing is appended.

This is the central decision and it is worth being blunt about why. Appending was rejected:

- A **regenerate** produces a second note for the same lecture. An appending Doc would then hold
  that lecture twice, and NotebookLM would cheerfully cite both — including the version he
  regenerated *because it was wrong*.
- A **deletion** has no append that expresses it. The lecture would stay in the Doc for ever.
- A **rename** of a lecture, or a change to a folder's subject, likewise.
- An appending push needs to know what it has already sent, which means another piece of state,
  which can be wrong, and whose being wrong produces duplicates.

A projection has none of these. It is idempotent by construction: the Doc after a push is a pure
function of the rows, so two pushes in a row produce identical content, a crashed push costs nothing
but a retry, and **there is no code path that can put two copies of one lecture in the Doc** — not
because something checks, but because nothing accumulates.

The price is that **anything typed into the Doc by hand is destroyed on the next push**. That is
stated in the Doc's own opening lines, because a person who annotates a revision document and loses
it a week later has been actively misled.

## What already exists

Most of the plumbing this needs is built and does not change.

| Already there | What it gives this design |
|---|---|
| `folders` with `name` and `subject` | The Doc's name and the header's subject line. One Doc per row here. |
| `captures.folder_id`, `on delete set null` | Which lectures belong in which Doc. A folder delete unfiles its captures rather than destroying them, which this design relies on. |
| `notes`, append-only and versioned | The content. Versioning is why the projection has to choose a version — see below. |
| `advanceJob` step 3's transaction | The note insert and the capture's flip to `ready` are already one transaction. The owed-mark joins it. |
| `drainNoteJobs` call sites | `/api/captures` (via `after()`) and `/api/jobs/run`. Both already run post-response work on the phone's existing polling; the push attaches after them. |
| `backoffMs(attempts)` | Exponential with a fifteen-minute ceiling, exported. The push reuses it rather than inventing a second retry curve. |
| `STRANDED_AFTER_MS` (5 min) | The shape of the push's lease, for the same reason: a worker that dies holding something must not hold it for ever. |
| `missingGeneratorConfig()` → 503 `not_configured` naming the variable | The pattern the Drive config check copies exactly, including never quoting a value. |

What is missing is a place to keep the Doc id, a renderer, a Drive client, and two triggers.

## Where the state lives

### A new `folder_exports` table

```
folder_exports(
  folder_id       uuid primary key references folders(id) on delete cascade,
  doc_id          text,                                   -- null until the first push creates the Doc
  owed_at         timestamptz,                            -- when the folder last changed
  pushed_at       timestamptz,                            -- when the last pushed content was READ; success only
  claimed_at      timestamptz,                            -- lease held by a worker mid-push; cleared either way
  attempts        integer     not null default 0,          -- consecutive failures; 0 on success
  next_attempt_at timestamptz not null default now(),
  words           integer,                                -- word count of the last successful push
  last_error      text,                                   -- null when the last attempt succeeded, or none was made
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
)
```

**Requires a migration.** Generated with `pnpm db:generate`, applied with `pnpm db:migrate`, and
`db:migrate` is **run by the repository owner and never by an agent** — it writes production.

**A table rather than columns on `folders`, for the reason `note_jobs` is a table rather than
columns on `captures`.** `folders` holds what a person made and named: a name, a colour, a subject.
This is machinery — a lease, an attempt counter, a backoff gate — and the repository has already
decided once that machinery of this shape does not go on the user's row. The row is also absent
until a folder has ever been exported, which states "this folder has no Doc" once instead of as
eight nulls strewn across `folders`.

`on delete cascade` here, and it is safe in a way that cascading from `captures` would not be: the
only thing lost is a Doc id, and the recording is untouched. **The Doc in Drive is deliberately not
deleted** when its folder is. Deleting it would remove one of his NotebookLM sources as a side
effect of tidying his library, which is the same argument `captures.folder_id` makes for `set null`.
The Doc is left frozen at its last contents and nothing will write to it again; he removes it from
NotebookLM himself. A folder recreated with the same name is a new folder and gets a new Doc.

### The Drive folder id is not stored anywhere

The Docs live in a Drive folder called `Murmur Notes` that **the app creates itself** — which is
what makes the `drive.file` scope sufficient, since that scope grants exactly what the app created.

Its id is *resolved* on each push run rather than stored:
`files.list` with `q = "name = 'Murmur Notes' and mimeType = 'application/vnd.google-apps.folder'
and trashed = false"`, which under `drive.file` can only ever return files this app created. Empty
result → create it. More than one (two invocations raced) → take the oldest by `createdTime` and
leave the other alone. Resolved once per invocation and cached for that invocation only.

**The per-folder `doc_id` is the only durable Drive identifier the database holds, because it is the
only one whose stability NotebookLM depends on.** Storing the parent folder's id too would add a
value that can go stale — he trashes the folder, renames it, moves it — with nothing gained: if the
parent is wrong the Docs are merely untidy, whereas a stale `doc_id` breaks a source. Resolving it
is one indexed list call next to an upload, and it is self-healing. A folder he renames is simply
not found, a fresh one is created, and the existing Docs keep their ids and keep working from
wherever they now sit.

This also means the design has **no dependency on the `settings` table** proposed in the
model-selection spec, built or not.

## What the Doc looks like

NotebookLM reads text. It cites by quoting text. So **every piece of structure is in the text**, and
Docs styling carries no meaning: a reader who sees only the characters loses nothing.

The header, which is the first thing in every Doc:

```
Science — Murmur lecture notes

Generated by Murmur from recorded lectures. This document is rewritten in full every time
notes change; anything typed here by hand will be overwritten and lost.
Subject: science. 14 lectures.
```

**There is no "last pushed" timestamp in the Doc**, and that omission is deliberate. A timestamp in
the header would make every push a content change even when not one lecture had changed, which
destroys the byte-identity property that makes the projection checkable at all, and hands NotebookLM
a reason to re-read a source that did not move. When the Doc was last pushed is a *status*, so it
lives in the app, where he can see it next to the Push now button; the Doc holds only facts about
the lectures. Drive's own modified time answers the question anyway.

Then one block per lecture, oldest first:

```
Lecture 2026-09-18 — Rates of reaction

Folder: Science. Recorded Wednesday 18 September 2026, 09:05. 52 minutes.
Notes generated 18 September 2026 by claude-opus-4-8.

Summary
Collision theory explained, then the four factors ...

Key points
- A reaction needs a collision with at least the activation energy.
- ...

Equations
- rate = k[A]^m[B]^n. Rate equation. k is the rate constant, m and n the orders.
  Applies when: the mechanism has a single rate-determining step.

Watch out
- ...
```

Decisions inside that, each with its reason:

- **The heading line carries the date and the title together, as plain text.** A NotebookLM citation
  is a quotation, so a heading of just "Rates of reaction" could be any of three lectures that
  covered it. `Lecture 2026-09-18 — Rates of reaction` identifies the lesson in the citation itself,
  with nothing to open.
- **No lecture number.** An ordinal is positional: filing an older recording into the folder next
  month renumbers every lecture after it, which silently invalidates anything he has already written
  down and anything NotebookLM has already said. The date does not move. (Two lectures on one date
  are disambiguated by the time on the metadata line, which is already there.)
- **Section headings are the same words the app shows** — "Key points", "Watch out", "Worked
  examples" — so what he reads in NotebookLM matches what he reads in Murmur. Drawn from one shared
  label table, not two.
- **Every structured field keeps its label.** A `MathResult` without its `conditions`, an `Equation`
  without its `appliesWhen`, a `Technique` without its `effect`: the schema comments already say
  these are the fields whose loss makes the content wrong, and flattening to prose is exactly how
  they get lost. Each record renders as labelled segments, and an **absent optional field is omitted
  entirely** rather than rendered as an empty label — the same rule `validateNoteSections` already
  applies to empty sections.
- **A filed lecture with no notes gets a two-line stub**, naming its status:
  `Lecture 2026-09-25 — Equilibria` / `No notes yet (transcript_only).` The Doc is then a complete
  inventory of the folder, and a lecture whose generation failed is a visible gap instead of a
  silent absence. A Doc that quietly omits things is the failure shape this repository keeps
  refusing.
- **Exactly one note per lecture: the latest by `generated_at`, tie-broken on `notes.id`.** Notes
  are versioned so a regenerate cannot destroy the previous attempt, but a revision document holding
  three versions of one lesson would have NotebookLM citing contradictory text and attributing both
  to the same lecture. The old versions stay in the database, where that is what they are for.
- **Transcripts are not in the Doc.** They are long, they carry recogniser errors, and a citation
  from a garbled transcript line is worse than no citation. If he ever wants them they belong in a
  *second* Doc per folder — a second source — so this is reversible without redesigning anything.
- **Captures with no folder are not exported at all.** There is no "Unfiled" Doc. Unfiled is the
  state every capture starts in and a holding pen, not a subject, and a Doc of unrelated recordings
  is not something to revise from.

### Ordering

**By `captures.started_at` ascending, tie-broken on `captures.id`.** Three reasons:

1. Teaching order is revision order. Topic 1 precedes topic 5, and a lecture that assumes a concept
   follows the one that introduced it.
2. The common case — a new lecture — then appends at the end, so the Doc's diff and Drive's own
   revision history are both readable, and "did the push land?" is answerable by looking at the
   bottom of the document. Newest-first would move every byte on every push.
3. The tie-break makes the output deterministic. Two lectures with the same `started_at` must not
   swap places between pushes: that would be churn with no content change, and it would make
   NotebookLM re-read the source for nothing.

## Two triggers, one operation

Both triggers call the same function, `pushFolder(folderId)`, which does the same wholesale rewrite.
There is no "quick" path and no "full" path. **That is what makes the manual button a diagnostic**:
if a lecture is not showing up in NotebookLM, pressing Push now and seeing it succeed says the
problem is NotebookLM's sync, and seeing it fail says the problem is here, with the stage named.

### Automatic

Two halves, deliberately separated by the transaction boundary:

**The mark** is written inside `advanceJob` step 3's existing transaction — the one that inserts the
note and sets the capture to `ready`. One statement: set the capture's folder's `owed_at` to the
database's `now()`, when the capture is filed. Being in that transaction means **there is no window
in which a note exists and nothing records that the Doc is behind**. It is a local `UPDATE` with no
network in it, so it cannot make the note job wait on Google or fail because of Google.

A note landing is not the only thing that changes the projection, so it is not the only thing that
sets `owed_at`. The full list, and it is meant to be exhaustive:

- a note lands for a filed capture (in the job's transaction, as above);
- a capture is filed into or out of a folder — **both** folders are marked, since one gained a
  lecture and the other lost one;
- a filed capture's title changes;
- a filed capture is deleted;
- a folder is renamed or its subject changes, because both appear in the Doc.

Every one of those is an **upsert** — `insert … on conflict (folder_id) do update` — because the
`folder_exports` row does not exist until a folder has been touched once, and a mark that silently
updated nothing would be the one bug in this whole design that produces a permanently stale Doc with
no error anywhere.

The rule behind the list: **anything that changes a byte of the projection marks the folder.** And
because the projection is idempotent, the two kinds of mistake are not symmetric — marking too often
costs one redundant push that writes identical bytes, while marking too rarely leaves a Doc quietly
wrong. So a new mutation path errs towards marking.

A folder being *deleted* marks nothing: the row cascades away and the Doc is deliberately left frozen.

**The attempt** runs after `drainNoteJobs` returns, at both of its existing call sites, with its own
try/catch that logs and never rethrows. It takes the folders that are behind and due
(`next_attempt_at <= now()`), up to `MAX_PUSHES_PER_INVOCATION` (8 — more than he has folders, so a
backlog clears in one pass), allowing 15 seconds per push and stopping when less than that remains of
whatever budget the note drain left.

Attaching after the drain rather than inside it is the whole of the failure design, and the reason is
in the next section.

### Manual

`POST /api/folders/:id/push`, device-authenticated like every other route. Runs one push
synchronously and answers with what happened.

It **ignores `next_attempt_at`** — a person pressing a button is not a retry loop, and a diagnostic
that answers "wait fourteen more minutes" is not a diagnostic. It does still take the lease, so it
cannot collide with an automatic push already in flight; if the lease is held it says so rather than
waiting.

```ts
{ ok: true,  docUrl: string, pushedAt: string, lectures: number, words: number, warning: string | null }
{ ok: false, stage: 'config' | 'busy' | 'token' | 'folder' | 'create' | 'update', detail: string }
```

`stage` is the field that makes this a debugging tool rather than a button: it says whether the
deployment is unconfigured, another push is already running, the refresh token was rejected, the
Drive folder could not be resolved, the Doc could not be created, or the content could not be
written. 503 with `error: not_configured`
and the name of the missing environment variable when a credential is absent — the same answer
`/api/jobs/run` gives, for the same reason: nothing is broken, the deployment is incomplete.

`maxDuration = 60`, not 300. There is no model call here; a push that cannot finish in a minute is a
fault to report, not a budget to extend.

### What the folder list says

`FolderSummary` gains one block, **present on every folder response including when it is all nulls**
— for the documented reason `tint` and `subject` are: a missing key is indistinguishable from a
client that failed to decode.

```ts
googleDoc: {
  url: string | null        // null until a Doc exists
  pushedAt: Date | null
  behind: boolean           // derived, never stored
  lastError: string | null  // null when the last attempt succeeded, or none has been made
  warning: string | null    // derived from `words`; null below the threshold
}
```

A URL rather than the id, because opening it is the only thing a client can do with it.

**`behind` is derived, so it cannot drift**:
`owed_at is not null and (pushed_at is null or owed_at > pushed_at)`.

`warning` is derived too, from the stored `words`, so the threshold is stated once on the server and
the client never has to know a number. It is a separate field from `lastError` on purpose:
`lastError` means the last attempt *failed*, and a folder approaching the word limit has not failed at
anything.

## How the Doc is written

One Drive call, not three. `files.update` on the Doc's id with a `text/markdown` media body, which
replaces the Doc's content **in place, keeping its id**, and carries the folder's current name so a
rename in Murmur renames the Doc without breaking the source.

The alternative, Docs `batchUpdate`, needs a `documents.get` to find the end index, then a delete and
an insert. Rejected as the primary path: it is three round trips and index arithmetic to express
"replace everything", and a crash between the delete and the insert leaves an **empty** Doc, which
NotebookLM would then faithfully sync as an empty source.

**This is specified with a verification step, not as a certainty.** That `files.update` with a media
body replaces a native Doc in place was not confirmed against Google's documentation during research.
It is checked by hand once, on one throwaway Doc, before the implementation leans on it. If it is
refused, the fallback is `documents.batchUpdate` with `deleteContentRange` and `insertText` **in a
single batchUpdate request**, which the Docs API applies all-or-nothing and which therefore has no
empty-Doc window either. The fallback needs no schema change and no change to anything above; it is
one function body. The Docs API accepts `drive.file` for files the app created, so it needs no extra
scope.

## OAuth, and the trap in it

Scope: **`drive.file` and nothing else.** It covers creating a folder, creating a Doc inside it, and
updating that Doc — which is the entire set of things this does. The `documents` scope is
**sensitive** and is not requested; neither is the full `drive` scope, which is restricted.

**Service accounts are ruled out.** Google states plainly that service accounts have no storage
quota and cannot own files, and must instead write into a shared drive or act on behalf of a human.
Shared drives need Workspace; this is a personal Gmail account. A service account writing into a
folder shared with it by a Gmail user fails on creation.

Credentials are `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` and `GOOGLE_REFRESH_TOKEN`, **in Vercel
environment variables, never in the repository, and never printed**. The access token is exchanged
from the refresh token and cached in module memory for fifty minutes — per instance, not persisted,
so a cold start pays one exchange and a rotated secret takes effect on the next cold start rather
than being remembered somewhere it can disagree with the variables.

### Publish to Production *before* obtaining the refresh token

This is the single most likely way the integration breaks weeks after it is built, so it is not a
footnote.

The seven-day refresh-token expiry is a property of the OAuth app's **Testing** status. Authorise
while the consent screen is in Testing and the token works perfectly — pushes land, Docs update,
NotebookLM refreshes — **until it stops a week later**, with nothing in the app's behaviour pointing
at the cause. The app must be moved to Production first, and the token obtained afterwards.

`invalid_grant` is therefore given its own message rather than being reported as a generic auth
failure: *"the refresh token was rejected (invalid_grant) — check the OAuth app is still in
Production, and that the token was issued after it was published."*

A refresh token also dies if **unused for six months**. The longest gap in his academic year is the
summer, under three months, and the push runs whenever a lecture's notes land — so nothing is built
to keep it warm. If it ever does lapse, the symptom is `invalid_grant` on the folder and the fix is
step 4 of the setup again.

### Setup, in order

1. Google Cloud project; enable the Drive API (and the Docs API only if the fallback path is used).
2. Configure branding on the consent screen — app name, support email — and add **only** the
   `drive.file` scope.
3. **Publish the consent screen to Production.** Before step 4, not after. See above.
4. Create an OAuth client (Web, with the OAuth Playground as a redirect URI) and authorise with
   `access_type=offline` and `prompt=consent`, **signed in as the same Google account used for
   NotebookLM** — the Docs are never shared with anyone, so the account that owns them must be the
   account that reads them.
5. Exchange the code and put the three values into Vercel environment variables.
6. The repository owner runs the migration. Not an agent.
7. Press Push now on each folder, open each Doc from the link, and add the four or five of them to
   NotebookLM. Once, ever.

## What is inferred rather than established

- **That an unverified app in Production, requesting only non-sensitive scopes, faces neither the
  unverified-app warning screen nor the 100-user cap.** Google documents the warning and the cap for
  *sensitive or restricted* scopes, and documents separately that verification is not mandatory for
  non-sensitive scopes — but does not state the combination in one sentence anywhere that research
  could find. **This is an inference, not a fact.** The worst case is bounded and cheap: a warning
  screen to click through once, during step 4. Neither the warning nor a hundred-user cap can affect
  the running app, because there is one user and consent happens once.
- That the seven-day expiry is tied to Testing status *is* documented, on the Manage App Audience
  page, and Production is not among the listed expiry causes.
- That `files.update` with a media body rewrites a native Doc in place — verified by hand before
  implementation, with the specified fallback if not.
- **That NotebookLM re-reads an edited Doc is documented; how quickly is not.** No latency figure
  exists in Google's help pages or the third-party reports. So this design promises only that the
  Doc is correct within seconds of a push, and deliberately promises nothing about when NotebookLM
  notices. The manual button's diagnostic value rests on exactly that split.
- That a service account fails on a personal account with `storageQuotaExceeded` is
  community-reported; Google's own statement that service accounts cannot own files is enough on its
  own.

## Failure behaviour

**A Drive failure never fails a note job, never retries one, and never touches a capture's status.**
Getting notes into the database is the product; getting them into a Doc is a convenience on top, and
a convenience that can turn a finished lecture into `transcript_only` is not one. Three structural
things enforce that rather than one convention:

- The only thing inside the job's transaction is a local `UPDATE` setting `owed_at`. No network call
  of any kind happens inside `advanceJob`.
- The push runs **after** `drainNoteJobs` has returned, in its own try/catch, and never rethrows. It
  cannot reach `attempts`, `last_error`, the version fence, or the `transcript_only` terminal state,
  because it does not run inside anything that owns them.
- `/api/jobs/run`'s response gains a `pushes: { attempted, succeeded, failed }` block, and
  `outstanding` / `retryInMs` **keep their exact current meaning: notes only**. A folder owing a push
  must never make the phone keep polling — the poll exists to find out when notes are ready, and
  conflating the two would have a Drive outage look like a lecture still generating.

Per failure:

| Failure | What happens |
|---|---|
| No credentials configured | Nothing is claimed and nothing is written. Logged once per invocation, naming the missing variable, the way `/api/captures` already announces a skipped note drain. Pressing Push now returns 503 with the variable named. |
| `invalid_grant` on the token exchange | `attempts` increments, `next_attempt_at` moves out, `last_error` carries the Production/ordering message above. Nothing is recreated. |
| Drive 403 — quota, rate, or revoked grant | Same: counted, backed off, reason recorded. |
| Drive 5xx or a network timeout | Same. These are the ordinary case and the backoff exists for them. |
| **Drive 404 on `files.update`** — he deleted or trashed the Doc | `doc_id` is cleared and the next push creates a fresh Doc. `last_error` says so **loudly**, because the NotebookLM source is now dead and only he can repair it by adding the new Doc. Only a 404 does this; a 403 or a 5xx never recreates a Doc, or a bad hour would litter Drive with them. |
| Content over the word threshold | The push **succeeds**, and carries a warning. See the next section. |

Retry: `next_attempt_at = now() + backoffMs(attempts)`, the same curve note jobs use — 30s, 60s,
120s, to a fifteen-minute ceiling — reset to zero on success. **A push is never abandoned.** There is
no `MAX_ATTEMPTS` here, deliberately: a note job becomes terminal so the user gets the regenerate
button back and the queue stops carrying something unfinishable, whereas a push that gave up would
leave the folder looking settled while silently never syncing again. It stays visibly behind instead,
and the next lecture or the next button press picks it up with nothing lost.

Concurrency: a push claims its folder with one conditional `UPDATE` setting `claimed_at`, matching
rows where `claimed_at` is null or older than five minutes — the same stranded-worker window the job
queue uses. Zero rows matched means someone else holds it and this worker moves on. The lease is
cleared when the push finishes, whether it succeeded or failed, so only a worker that died mid-push
leaves one behind, and the five-minute window is what frees that. The projection makes a lost race
harmless in content terms, but two `files.update` calls interleaving on one Doc is not worth finding
out about.

**The one race that needs naming**: a note landing while a push is in flight. It is handled by what
`pushed_at` means — **the moment the content was read from the database, not the moment Drive
acknowledged it**, and taken from Postgres `now()` in that read, not from the Node process's clock.
A note that lands after the snapshot sets `owed_at` to a later moment, so `owed_at > pushed_at` still
holds and the folder is still behind when the push finishes. Nothing is cleared, so there is nothing
to lose. (Clearing `owed_at` on success is the obvious version of this and is wrong: it would
acknowledge a lecture the push never read. Fencing on the observed `owed_at` value would also work,
but the watermark needs no conditional write and no second read.)

## Rate and size

A NotebookLM source caps at **500,000 words**. His lectures run roughly 5,000 words each, so a folder
reaches that at around a hundred lectures — three school years of one subject. **It is not a concern
for this design, and here is when it becomes one.**

Because the limit bites inside NotebookLM, not in Drive, nothing in the API will report it: Drive
accepts a Doc of any reasonable size and says nothing. So the push counts the words of what it is
about to upload, stores the count in `folder_exports.words`, and warns on its own authority:

- At **400,000 words (80%)** the push succeeds, and `googleDoc.warning` says the folder is
  approaching NotebookLM's per-source limit.
- Past **500,000** the push still succeeds — refusing would be choosing a stale Doc over a complete
  one — and the warning says plainly that NotebookLM may truncate or reject the source.

The count is of the rendered text, which is the thing NotebookLM measures; the thresholds live in one
constant beside the renderer.

The escape hatch, when it is ever needed, is to split by academic year: `Science (2027–28)` becomes a
second Doc and the older one freezes as a finished source. That needs the primary key to become
`(folder_id, part)` and a second row per folder. **Not being built now**, and the 80% warning is
precisely the trigger to build it.

Request rate is not a concern worth engineering for: a push is at most one `files.list`, one
`files.update` and occasionally one `files.create`; a folder is pushed at most once per invocation,
at most eight folders per invocation, and a failing folder is gated by the backoff rather than
retried on every poll — which matters, because the phone polls `/api/jobs/run` every few seconds
while a lecture is generating, and an ungated retry would mean a Drive call every few seconds for as
long as something was broken.

## Testing

The Drive client sits behind a seam — the same arrangement the note generators use — so no test
touches the network, and the renderer is a pure function of rows to a string, which is where most of
these assertions land.

1. A capture with no folder never appears in any Doc.
2. Two consecutive pushes of an unchanged folder produce **byte-identical** content — asserted with
   the clock moved between them, since nothing in the Doc may vary with the push time.
3. A regenerated lecture appears **once**, with the newer note — the duplicate that appending would
   have produced, pinned directly.
4. A deleted capture is gone from the Doc on the next push.
5. Ordering is `started_at` ascending with an `id` tie-break, and two captures sharing a timestamp do
   not swap between pushes.
6. A filed capture with no notes renders as a stub naming its status, rather than being omitted.
7. Absent optional fields are omitted, not rendered as empty labels; a present `appliesWhen` /
   `conditions` / `effect` always survives into the text.
8. A Drive failure leaves the note job `done` and the capture `ready` — **asserted on the rows**, not
   on a response.
9. A Drive failure increments `attempts`, moves `next_attempt_at` by `backoffMs`, and records a
   reason; a later success resets `attempts` to zero.
10. A note landing between the snapshot and the Drive call leaves the folder `behind` afterwards —
    the watermark rule.
11. A 404 from `files.update` clears `doc_id`, the next push creates a Doc, and `last_error` says the
    Doc was recreated. A 403 and a 5xx do **not** clear `doc_id`.
12. A successful push of an existing Doc calls `files.update` with the stored id and never
    `files.create` — the Doc id does not change.
13. A folder rename changes the Doc's name in the same update, with the same id.
14. `last_error` never contains credential material: a failure whose body carries a token-shaped
    string is recorded without it.
15. An unconfigured deployment claims nothing and writes nothing; `POST /api/folders/:id/push`
    returns 503 naming the missing variable, and the folder's `attempts` is untouched.
16. `POST /api/folders/:id/push` refuses an unauthenticated request, and 404s on an unknown or
    malformed id.
17. Two concurrent pushes of one folder: the second claims nothing, and exactly one Drive update is
    made. A lease older than five minutes is reclaimable, and a finished push clears the lease
    whether it succeeded or failed.
18. `behind` is false immediately after a successful push and true immediately after a note lands.
19. Each marking path sets `owed_at`: a capture refiled marks **both** folders; a title change, a
    delete, a folder rename and a subject change each mark theirs.
20. The automatic path skips a folder whose `next_attempt_at` is in the future; the manual push does
    not.
21. `/api/jobs/run`'s `outstanding` and `retryInMs` are unaffected by a folder owing or failing a
    push, and its `pushes` block counts what the push run did.
22. The 80% word warning appears in `googleDoc.warning` and the push still succeeds.
23. The Doc's opening lines contain the "rewritten in full" warning. It is content, so it is asserted.

## Not building

- **Any call to NotebookLM.** No notebook creation, no source registration, no automated question.
  There is no API to call on a personal account, and the unofficial clients are not worth the account
  that holds his notes.
- **A Doc per lecture.** A Drive folder cannot be a source and new files in one are never picked up,
  which is the fact the whole design is built around.
- **An "Unfiled" Doc.** Captures with no folder are not exported.
- **Transcripts in the Doc.** A second Doc per folder later, if ever.
- **Bidirectional sync.** Edits made in the Doc are destroyed by the next push, and the Doc says so
  at the top. Reading his Doc edits back into Postgres would mean parsing generated prose into
  `NoteSections`, and getting it wrong would corrupt notes that are currently safe.
- **A second Doc per folder for the 500k split.** The 80% warning is the trigger to build it.
- **A keep-warm cron for the six-month expiry.** The academic year has no three-month gap.
- **Sharing or permission management.** The Docs stay private to the one account.
- **A `settings` row or any other global Drive state.** The parent folder is resolved, not
  remembered.
- **Selective or incremental pushes.** One operation, both triggers, which is what makes the button
  a diagnostic.

## Success criteria

1. A lecture recorded and filed into Science appears in the Science Doc with nobody opening Drive,
   and **the Doc's id is unchanged**, so the NotebookLM source keeps working.
2. Regenerating that lecture leaves **exactly one** section for it in the Doc, carrying the newer
   notes.
3. Deleting a lecture removes it from the Doc on the next push.
4. Pressing Push now on a folder that is already up to date rewrites the Doc to byte-identical
   content and reports success — so the button is always safe to press, and pressing it answers
   whether a missing lecture is this pipeline's fault or NotebookLM's.
5. Google being unreachable for an hour costs nothing: notes still generate, captures still reach
   `ready`, the affected folders show as behind with a reason, and the next push catches up with no
   lecture lost or duplicated.
6. A rejected or expired token shows up as a named error on the folder — `invalid_grant`, with the
   Production check spelled out — rather than as notes that quietly stop arriving in NotebookLM.
7. After the four or five Docs are added to NotebookLM once, no further action is needed there for
   the rest of the year.
