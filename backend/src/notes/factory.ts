import { AnthropicNoteGenerator, PREMIUM_MODEL } from '@/notes/anthropic'
import { OpenAINoteGenerator, DEFAULT_MODEL } from '@/notes/openai'
import type { NoteGenerator } from '@/notes/generator'
import type { GeneratorFactory } from '@/notes/job'

/**
 * The one place a model name becomes a client.
 *
 * It lives in its own module rather than in either provider's, because the alternative is that
 * `notes/anthropic.ts` imports `notes/openai.ts` — which would make the Anthropic provider
 * depend on the OpenAI one, load the OpenAI SDK on a deployment that never calls it, and quietly
 * put the routing rules in a file named after one of the two things it routes between. Both
 * provider modules stay leaves; this is the only thing that knows both exist.
 *
 * Provider choice is a property of the *model*, not of the caller, because that is how the job
 * row already works: `note_jobs.model` pins each job to a model at enqueue time, so a sync's job
 * and a user's regenerate can sit in the same queue on different providers and `drainNoteJobs`
 * resolves each one separately. See the note on `generatorFor` in `notes/job.ts`.
 */

interface Provider {
  readonly name: string
  /** The environment variable this provider's SDK reads its credential from. */
  readonly apiKeyVar: string
  /**
   * Model-name prefixes this provider owns.
   *
   * Prefix matching rather than an exhaustive map of known model ids, because an exhaustive map
   * is wrong the day a model ships: `gpt-6-astra` did not exist when the OpenAI entry below was
   * written, and it routes correctly anyway — so adopting a new model is an environment change
   * (`MURMUR_NOTES_MODEL`) rather than a deploy. Both vendors stamp their family into the name,
   * which is what makes the prefixes unambiguous; nothing here is a wildcard, and a name that
   * matches nothing is rejected rather than handed to a default.
   */
  readonly prefixes: readonly string[]
  build(model: string): NoteGenerator
}

const PROVIDERS: readonly Provider[] = [
  {
    name: 'anthropic',
    apiKeyVar: 'ANTHROPIC_API_KEY',
    prefixes: ['claude-'],
    build: (model) => new AnthropicNoteGenerator({ model }),
  },
  {
    name: 'openai',
    apiKeyVar: 'OPENAI_API_KEY',
    // `gpt-` covers the gpt-4/4.1/5/5.x/6 families and `chatgpt-4o-latest`; `o1`/`o3`/`o4` cover
    // the reasoning series; `codex-` covers `codex-mini-latest`. Taken from the `ChatModel` and
    // `ResponsesModel` unions in `node_modules/openai/resources/shared.d.ts`, which between them
    // are the complete list of identifiers the installed SDK admits.
    prefixes: ['gpt-', 'chatgpt-', 'codex-', 'o1', 'o3', 'o4'],
    build: (model) => new OpenAINoteGenerator({ model }),
  },
]

/**
 * Which provider owns a model name, or null if none does.
 *
 * Null is a real answer and never a default. A typo in `MURMUR_NOTES_MODEL` that silently
 * resolved to "whichever provider is listed first" would bill the wrong account and produce
 * notes attributed to a model nobody asked for — and, because `GeneratedNote.model` reports what
 * answered, the mis-selection would be invisible in exactly the string meant to reveal it.
 */
function providerFor(model: string): Provider | null {
  return PROVIDERS.find((p) => p.prefixes.some((prefix) => model.startsWith(prefix))) ?? null
}

/**
 * The model the automatic pass runs on: whatever the job pinned, else `MURMUR_NOTES_MODEL`, else
 * the OpenAI default. Null means "use the configured default" — see `GeneratorFactory`.
 */
function resolveModel(model: string | null): string {
  return model ?? process.env.MURMUR_NOTES_MODEL ?? DEFAULT_MODEL
}

/**
 * Says what is stopping this deployment generating on the path being asked about, or null when
 * nothing is.
 *
 * Exists so a caller can find out *before* it starts doing anything expensive or stateful.
 * `createNoteGenerator` throws, and `drainNoteJobs` calls it only after it has already claimed a
 * job — so an endpoint that skipped this check would discover the problem with a row already
 * flipped to `running`. (`drainNoteJobs` no longer lets such a throw escape or strand the row;
 * this check is what keeps the queue untouched in the first place, which is still better.)
 *
 * Takes a model, because with two providers there is no longer one answer. Omitting it — which is
 * what the drain endpoints do — asks about the *default* path, the one every recording takes
 * automatically. That deliberately reports "ready" on a deployment that has only
 * `OPENAI_API_KEY`: the automatic pass works there and regenerate does not, which is a perfectly
 * coherent way to run this, and answering "not configured" would switch off the working path to
 * protest about the other one. The path that would not work is refused at the point it is
 * *requested* instead, by the regenerate route, which asks about the premium model by name.
 *
 * Returns a whole operator-facing sentence rather than a bare variable name, because the two
 * faults it reports need different sentences: a key that is absent is "not set", while a model
 * name that routes nowhere comes from a variable that *is* set, to something wrong. Callers used
 * to append " is not set" to the return value, which said the opposite of the truth in the second
 * case and sent the operator to the wrong dashboard field in every case. It always names the
 * variable and never quotes a key's value — there is nothing to leak today, but a function whose
 * whole purpose is to talk about secrets should never be in the habit. A model name is not a
 * secret and is quoted, because an operator staring at a dashboard needs to see which string is
 * the problem.
 */
export function missingGeneratorConfig(model: string | null = null): string | null {
  const resolved = resolveModel(model)
  const provider = providerFor(resolved)
  // A model no provider claims is a configuration fault too, and one that needs saying out loud
  // rather than being reported as a missing key that is probably already set.
  if (!provider) {
    return `${sourceOf(model)} names a model no provider handles: "${resolved}"`
  }
  return process.env[provider.apiKeyVar] ? null : `${provider.apiKeyVar} is not set`
}

/**
 * Where the model name being complained about came from, so the operator is sent to the field
 * that actually holds it.
 *
 * Hardcoding `MURMUR_NOTES_MODEL` here was wrong: with `MURMUR_NOTES_MODEL_PREMIUM=llama-3-70b`,
 * a regenerate would name a variable that is very probably correct and leave the broken one
 * unmentioned. The argument is the *unresolved* model — null means the caller asked about the
 * default path, which by definition reads `MURMUR_NOTES_MODEL`.
 */
function sourceOf(model: string | null): string {
  if (model === null) return 'MURMUR_NOTES_MODEL'
  if (model === process.env.MURMUR_NOTES_MODEL_PREMIUM) return 'MURMUR_NOTES_MODEL_PREMIUM'
  if (model === process.env.MURMUR_NOTES_MODEL) return 'MURMUR_NOTES_MODEL'
  // Neither variable holds it, so it is a model pinned on the job row itself — written there by
  // a regenerate under a configuration that has since changed. No variable to name; say so
  // rather than guessing at one.
  return 'the model pinned on this job'
}

/**
 * Turn a job's stored model into a generator.
 *
 * Fails loudly on a missing key or an unroutable model rather than letting a job burn its three
 * attempts discovering that the deployment was never configured.
 */
export const createNoteGenerator: GeneratorFactory = (model) => {
  const resolved = resolveModel(model)
  const provider = providerFor(resolved)
  if (!provider) {
    throw new Error(`no provider handles the model "${resolved}"`)
  }
  if (!process.env[provider.apiKeyVar]) {
    throw new Error(`${provider.apiKeyVar} is not set`)
  }
  return provider.build(resolved)
}

/**
 * The model an explicit regeneration pins its job to — still Claude, and deliberately a
 * different provider from the automatic pass rather than merely a bigger model from the same
 * one. "These notes are not good enough" is better answered by a second opinion than by more of
 * the first.
 */
export function premiumModel(): string {
  return process.env.MURMUR_NOTES_MODEL_PREMIUM ?? PREMIUM_MODEL
}
