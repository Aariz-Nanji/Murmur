# Choosing the model that writes a lecture's notes

Written 2026-10-01.

## What this is

Today the notes model is whatever `MURMUR_NOTES_MODEL` says on the server. Changing it means
editing an environment variable and redeploying — which is fine for picking a default and useless
for the thing a user actually wants to do, which is read a set of notes, find them thin, and ask a
better model to try again on *that lecture*.

This exposes that choice at the moment it matters: the Regenerate button.

## What already exists

Most of this is built. That is the main finding, and it is what makes the work small.

| Already there | What it does |
|---|---|
| `note_jobs.model` | Nullable column, documented as "which model to use, or null for the configured default". Nothing populates it from a user choice yet. |
| `note_jobs.profile` | Separate column, deliberately. The schema argues that "which model" and "how hard to think" are two decisions the caller makes independently, and that deriving one from the other is wrong. This design does not merge them. |
| `notes.model` | Records which model produced a note, so results can be compared across models. |
| `providerFor(model)` in `notes/factory.ts` | Routes by model-name prefix: `claude-*` → `ANTHROPIC_API_KEY`, `gpt-`/`chatgpt-`/`codex-`/`o1`/`o3`/`o4` → `OPENAI_API_KEY`. Returns null for anything it does not own. |
| `POST /api/captures/[id]/notes` | The regenerate endpoint. Calls `premiumModel()` server-side and pins `profile: 'premium'`. |

So the plumbing carries a per-job model from end to end. What is missing is a way for the client to
say which one, and a trustworthy list to choose from.

## The job

**Per-lecture, on regenerate.** Automatic notes keep running on the server default. The decision
"these notes are not good enough" is already the moment the premium path exists for, and it is the
only moment a model choice has a question behind it.

Rejected: a global setting. It cannot A/B two models on the same lecture, and a bad pick silently
degrades every future recording until someone notices — a failure that announces itself late, which
is the shape of failure this codebase keeps refusing.

## Three pieces

### 1. `GET /api/models`

New endpoint. Asks each provider what its configured key can actually use and returns one flat list:

```ts
{ id: string, provider: 'anthropic' | 'openai', available: boolean, reason: string | null }
```

Two filters:

- **A model appears only if `providerFor(id)` can route it.** The picker must never offer something
  the factory would reject. `factory.ts` already warns that a hardcoded model list "is wrong the day
  a model ships"; reusing the routing table rather than a second list is what stops the two drifting.
- **A provider whose key is missing or rejected still contributes its models**, marked
  `available: false` with the reason.

**Unavailable models are shown, not hidden.** Omitting them produces a silently shorter menu with no
statement that anything is wrong — the same shape as the bug that cost four lectures. The app
already surfaces a missing speech model rather than hiding it; this follows that.

**Authenticated like every other route**, by device key. It is not a public endpoint: it spends
outbound calls against the configured provider keys, so an unauthenticated version would let anyone
who found the URL drive traffic on the owner's account.

**Cached in memory for 10 minutes**, keyed by provider. A picker opened twice in a row must not
cost two round trips per provider, and a model list changes on the order of weeks. The cache is
per-instance and deliberately not persisted — a cold serverless instance paying one listing call is
cheaper to reason about than a cache that can disagree with the keys currently configured. A
provider whose listing failed is **not** cached, so fixing a key is visible on the next open rather
than up to ten minutes later.

### 2. `POST /api/captures/[id]/notes` accepts an optional `model`

Body gains one optional field. When present it is validated — routable, and its provider's key
configured — and written to `note_jobs.model`. When absent, behaviour is exactly as today.

`profile: 'premium'` is unchanged and still stated explicitly at the call site.

An unroutable model, or one whose provider key is missing, is a **400 with the reason**. It is never
a queued job that fails minutes later: the caller is standing there, and that is the cheapest moment
to be told.

### 3. iOS `CaptureDetailView`

Regenerate becomes a menu rather than a single action: **Default** first, then models grouped by
provider. Unavailable entries are shown disabled with their reason.

The Mac inherits this in Phase 2, when it gets a lecture detail view. It has none today, so there is
nowhere to put the control.

## Failure behaviour

- **A provider's list call fails** → that provider's models are marked unavailable with the reason;
  the rest of the list still returns. The picker is never blank and never silently shortens.
- **Both providers fail** → the list returns every known-routable model as unavailable, each with its
  reason. The user sees why, not an empty sheet.
- **A model vanishes between listing and regenerating** → the 400 from piece 2 catches it.

## Testing

The provider list calls sit behind a seam so tests never hit the network.

1. The routing filter excludes a model with an unknown prefix.
2. A provider with a rejected key yields `available: false` **with a reason**, not omission.
3. One provider failing still returns the other's models.
4. Validation rejects an unroutable model **before anything is queued** — asserted on the job table,
   not just the status code.
5. A valid choice lands in `note_jobs.model`.
6. A request with no `model` still queues exactly as it does today.
7. A successful listing is served from cache on the second call within the window; a *failed* one
   is not cached, so a repaired key shows up on the next open.
8. The endpoint refuses an unauthenticated request.

## Not building

- A global default setting. The env var stays the default.
- Cost guards or spend limits. Single user, and a wrong guess costs one regenerate.
- Per-model prompt tuning. `PROMPT_VERSION` is shared on purpose, so notes stay comparable across
  models — which is the point of recording `notes.model` at all.

## Success criteria

1. Regenerating a lecture on a chosen model produces notes recorded against that model in
   `notes.model`.
2. With a rejected OpenAI key, GPT entries appear disabled and say why; Claude entries work.
3. Choosing an unroutable model is refused before a job exists.
4. Regenerating without choosing behaves exactly as it does today.
