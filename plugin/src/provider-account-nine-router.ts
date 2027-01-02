/** Claude subscription limits, from the headers 9Router passes on with every Claude reply. */
import { accountProblem, requestJson } from './provider-account-http.ts'
import type { BalanceLimit, ProviderAccountFailure } from './provider-account-types.ts'
import { isRecord, malformed } from './provider-account-values.ts'

export const MISSING_NINE_ROUTER_KEY_PROBLEM = 'Add a 9Router API key in Models and Keys.'
export const NO_CLAUDE_PROBLEM = 'No Claude account is connected to 9Router.'
/** A reading costs a short Claude message, so it is kept longer than the free ones. */
export const CLAUDE_LIMITS_CACHE_MS = 300_000

/**
 * 9Router's quota page needs its dashboard login. The API key DSH has only reaches the limits
 * through a Claude reply, so this asks the smallest model for a single token.
 * ponytail: reads the one Claude account 9Router picks; list them all once its quota API takes an API key.
 * @returns undefined when 9Router offers no Claude model.
 */
export async function readClaudeLimits(
  fetchImpl: typeof fetch, baseURL: string, apiKey: string, timeoutMs: number, now: () => number,
): Promise<BalanceLimit[] | undefined> {
  const base = baseURL.replace(/\/+$/, '')
  const list = await requestJson(fetchImpl, `${base}/models`, apiKey, timeoutMs, now)
  if (!isRecord(list) || !Array.isArray(list.data)) throw malformed()
  const claude = list.data.flatMap((model: unknown) =>
    isRecord(model) && typeof model.id === 'string' && model.id.startsWith('cc/claude-') ? [model.id] : [])
  const model = claude.find(id => id.startsWith('cc/claude-haiku-')) ?? claude[0]
  if (model === undefined) return undefined

  let headers = new Headers()
  let refusal: unknown
  try {
    await requestJson(fetchImpl, `${base}/chat/completions`, apiKey, timeoutMs, now, {
      body: { model, max_tokens: 1, stream: false, messages: [{ role: 'user', content: 'hi' }] },
      onHeaders: (received) => { headers = received },
    })
  } catch (error) {
    refusal = error
  }
  // A refusal because a limit is used up still says what the limits are.
  const limits = claudeLimits(headers)
  if (limits.length === 0) throw refusal ?? malformed()
  return limits
}

export function nineRouterProblem(failure: ProviderAccountFailure): string {
  // 9Router answers 503 while it holds back an account that Claude refused.
  return failure.options.status === 503
    ? "9Router can't use your Claude account right now (HTTP 503). Try again later."
    : accountProblem('9Router', failure)
}

function claudeLimits(headers: Headers): BalanceLimit[] {
  return ([['5h', 'session', 'Claude session'], ['7d', 'weekly', 'Claude weekly']] as const).flatMap(([window, id, label]) => {
    // Claude reports the used share as 0...1, slightly above 1 when a limit is overrun.
    const used = Number(headers.get(`anthropic-ratelimit-unified-${window}-utilization`) || NaN)
    if (!(used >= 0)) return []
    const reset = Number(headers.get(`anthropic-ratelimit-unified-${window}-reset`))
    return [{
      id, label, remainingPercent: Math.max(0, Math.round((1 - used) * 1_000) / 10),
      ...(reset > 0 && { resetsAt: new Date(reset * 1_000).toISOString() }),
    }]
  })
}
