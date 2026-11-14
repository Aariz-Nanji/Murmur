# Choosing the model that writes a lecture's notes

Written 2026-10-01.

## What this is

Today the notes model is whatever `MURMUR_NOTES_MODEL` says on the server. Changing it means
editing an environment variable and redeploying. That is fine for an operator and useless for the
person using the app, who should be able to pick a model once, in a settings screen, and have every
lecture from then on use it — and change their mind later without touching a file.

## The bug this surfaces

`MURMUR_NOTES_MODEL_PREMIUM` is unset, so the premium path falls through to `PREMIUM_MODEL`, which
is `gpt-5.5-pro`. With `MURMUR_NOTES_MODEL=claude-opus-4-8` and a rejected OpenAI key, that means
**everyday notes work and Regenerate fails with an auth error** — two paths on two providers, one of
them broken, and nothing in the app says so.

This is why the setting covers **both profiles** rather than one. A single "which model" control
that silently left the expensive path on another vendor would reproduce exactly this.

## What already exists

Most of this is built. That is the main finding, and it is what makes the work small.

| Already there | What it does |
|---|---|
| `note_jobs.model` | Nullable column: "which model to use, or null for the configured default". The job carries its model, so a setting changed mid-flight cannot rewrite work already queued. |
| `note_jobs.profile` | Separate column, deliberately. "Which model" and "how hard to think" are independent decisions; this design does not merge them. |
| `notes.model` | Records which model produced a note, so results stay comparable across models. |
| `providerFor(model)` | Routes by prefix: `claude-*` → `ANTHROPIC_API_KEY`, `gpt-`/`chatgpt-`/`codex-`/`o1`/`o3`/`o4` → `OPENAI_API_KEY`. Null for anything it does not own. |
| `missingGeneratorConfig(model)` | Already answers "is this model's key configured", with the reason. |
| `sourceOf(model)` | Names *where* a model came from so an error points at the right field. Gains a case here. |

What is missing is somewhere to store a choice, a way to set it, and a trustworthy list to pick from.

## Five pieces

### 1. A `settings` table

```
settings(key text primary key, value text not null, updated_at timestamptz not null)
```

Two keys: `notes.model.automatic` and `notes.model.premium`.

A key/value table rather than columns on `devices`, because this is an account-wide choice and a
device row is not the account — a setting stored per device would mean notes generated for a lecture
recorded on the Mac could use a different model from one recorded on the phone, which is not a thing
anyone asked for. v1 is single-user and has no users table; when that changes this table grows a
scope column rather than being rebuilt.

**Requires a migration.** Run by the repository owner, never by an agent.

### 2. Resolution order

```
job-pinned model  →  stored setting  →  env var  →  code default
```

**The stored setting beats the environment variable.** This is the one ordering decision with a trap
in it: `MURMUR_NOTES_MODEL` is currently set, so if the env var won, the new picker would appear to
do nothing and the user would be right to conclude it was broken. The env var keeps its job as the
default for a deployment nobody has configured through the UI.

`sourceOf()` gains a case so an error about a model chosen in the app names the setting, not
`MURMUR_NOTES_MODEL`.

### 3. `GET /api/models`

Asks each provider what its configured key can actually use and returns one flat list:

```ts
{ id: string, provider: 'anthropic' | 'openai', available: boolean, reason: string | null }
```

Two filters:

- **A model appears only if `providerFor(id)` can route it.** The picker must never offer something
  the factory would reject. `factory.ts` already warns a hardcoded model list "is wrong the day a
  model ships"; reusing the routing table rather than writing a second list is what stops them
  drifting apart.
- **A provider whose key is missing or rejected still contributes its models**, marked
  `available: false` with the reason.

**Unavailable models are shown disabled, not hidden.** Omitting them gives a silently shorter menu
with no statement that anything is wrong — the shape of failure that cost four lectures. The app
already surfaces a missing speech model rather than hiding it; this follows that.

**Authenticated by device key**, like every other route. It spends outbound calls against the
configured provider keys, so an unauthenticated version would let anyone who found the URL drive
traffic on the owner's account.

**Cached in memory for 10 minutes**, per provider. A settings screen opened twice must not cost two
round trips, and model lists change on the order of weeks. Per-instance and not persisted: a cold
start paying one listing call is easier to reason about than a cache that can disagree with the keys
currently configured. A provider whose listing **failed is not cached**, so repairing a key shows up
on the next open rather than up to ten minutes later.

### 4. `GET` / `PUT /api/settings/models`

Reads and writes the two values. `PUT` validates each — routable, and its provider's key configured
— and rejects with the reason rather than storing something that will fail at generation time.

Storing is deliberately allowed to be *partial*: setting the everyday model without touching the
premium one is normal, and the one being left alone is not overwritten.

### 5. The clients

**iOS Settings** and **macOS Settings** both gain the same two pickers — "Everyday notes" and
"Regenerate" — drawn from the same endpoint, with unavailable entries disabled and labelled.

The Mac can have this now precisely because it is a global setting; it has a Settings window today.
A per-lecture control could not have shipped there until Phase 2 gives it a lecture detail view.

## Failure behaviour

- **A provider's list call fails** → its models are marked unavailable with the reason; the rest of
  the list still returns. The picker is never blank and never silently shortens.
- **Both fail** → every known-routable model returns unavailable, each with its reason.
- **A stored model stops being valid** (key removed, model retired) → generation fails the way it
  does today, and `sourceOf()` names the setting so the message points at the field to fix.
- **A model vanishes between listing and saving** → `PUT` validation catches it.

## Testing

The provider list calls sit behind a seam so tests never hit the network.

1. The routing filter excludes a model with an unknown prefix.
2. A provider with a rejected key yields `available: false` **with a reason**, not omission.
3. One provider failing still returns the other's models.
4. A successful listing is served from cache within the window; a **failed one is not cached**.
5. `GET /api/models` refuses an unauthenticated request.
6. `PUT` rejects an unroutable model **without storing it** — asserted on the table, not the status.
7. `PUT` of one key leaves the other untouched.
8. **A stored setting beats `MURMUR_NOTES_MODEL`** — the ordering trap, pinned directly.
9. With nothing stored, resolution is byte-identical to today's behaviour.
10. A queued job keeps the model it was queued with after the setting changes.

## Not building

- A per-lecture override on Regenerate. "Set once and forget" is the request; the job already
  carries its own model, so adding this later is a parameter, not a redesign.
- Cost guards or spend limits. Single user, and a wrong guess costs one regenerate.
- Per-model prompt tuning. `PROMPT_VERSION` stays shared so notes remain comparable across models,
  which is the point of recording `notes.model` at all.

## Success criteria

1. Choosing a model in Settings makes every subsequent lecture's notes come back recorded against
   that model in `notes.model`, with no redeploy.
2. Changing it again takes effect on the next lecture, and leaves already-queued jobs alone.
3. With a rejected OpenAI key, GPT entries appear disabled and say why; Claude entries work.
4. Setting the premium model to a Claude model makes Regenerate work on this configuration — the
   bug named at the top of this document.
5. A deployment that has never used the picker behaves exactly as it does today.
