/** Ollama Cloud balance and usage payloads, mapped to the account wire schema. */
import { computerNoun } from './platform.ts'
import { DEFAULT_RETRY_SECONDS } from './provider-account-http.ts'
import {
  ProviderAccountFailure, type BalanceEntry, type BalanceLimit, type Mutable,
  type ProviderAccountRange, type ProviderBalance, type ProviderUsage, type UsageCost, type UsageModel,
} from './provider-account-types.ts'
import {
  formatAmount, has, isRecord, malformed, nonNegativeInteger, nonNegativeNumber, text, timestamp,
} from './provider-account-values.ts'

export const OLLAMA_BALANCE_URL = 'https://ollama.com/api/balance'
export const OLLAMA_USAGE_URL = 'https://ollama.com/api/usage'
export const MISSING_OLLAMA_KEY_PROBLEM = 'Add an Ollama API key in Models and Keys.'
export const LOCAL_OLLAMA_PROBLEM = `Ollama on this ${computerNoun()} does not provide account usage or balance.`
const MAX_NAME_LENGTH = 200

export function ollamaUsageURL(range: ProviderAccountRange): string {
  const url = new URL(OLLAMA_USAGE_URL)
  url.searchParams.set('range', range)
  url.searchParams.set('group_by', 'model')
  return url.href
}

export function rateLimitProblem(seconds: number): string {
  return `Ollama Cloud is rate limiting requests (HTTP 429). Try again in ${seconds} ${seconds === 1 ? 'second' : 'seconds'}.`
}

/** Translate one classified Ollama Cloud failure into a safe, concise sentence. */
export function ollamaProblem(failure: ProviderAccountFailure): string {
  switch (failure.kind) {
    case 'rate-limit': {
      const seconds = Math.max(0, Math.ceil(failure.options.retryAfterSeconds ?? DEFAULT_RETRY_SECONDS))
      return seconds > 0 ? rateLimitProblem(seconds) : 'Ollama Cloud is rate limiting requests (HTTP 429). Try again shortly.'
    }
    case 'http': {
      const status = failure.options.status ?? 0
      if (status === 401) return 'Ollama Cloud rejected the API key (HTTP 401). Check the key in Models and Keys.'
      if (status === 403) return 'Ollama Cloud refused access to this account (HTTP 403).'
      if (status === 503) return 'Ollama Cloud is temporarily unavailable (HTTP 503). Try again later.'
      return `Ollama Cloud returned HTTP ${status}.`
    }
    case 'malformed': return 'Ollama Cloud returned an unexpected response.'
    case 'oversized': return 'Ollama Cloud returned an unexpectedly large response.'
    case 'timeout': return 'Ollama Cloud did not respond in time.'
    case 'network': return 'Could not reach Ollama Cloud.'
  }
}

/**
 * Normalize Ollama Cloud's current (included/purchased) or legacy (session/weekly)
 * balance payload. Missing optional fields stay missing; invalid values fail the part.
 */
export function mapOllamaBalance(payload: unknown): ProviderBalance {
  if (!isRecord(payload)) throw malformed()
  const entries: BalanceEntry[] = []
  const limits: BalanceLimit[] = []
  if (has(payload, 'included') && payload.included !== undefined) {
    const included = payload.included
    if (!isRecord(included)) throw malformed()
    const current = has(included, 'balance_usd') || has(included, 'allowance_usd') || has(included, 'period')
    if (current) {
      const balance = nonNegativeNumber(included.balance_usd)
      if (balance === undefined) throw malformed()
      const entry: Mutable<BalanceEntry> = { id: 'included', label: 'Included credits', amount: formatAmount(balance), currency: 'USD' }
      if (has(included, 'allowance_usd') && included.allowance_usd !== undefined) {
        const allowance = nonNegativeNumber(included.allowance_usd)
        if (allowance === undefined) throw malformed()
        entry.allowance = formatAmount(allowance)
      }
      if (has(included, 'period') && included.period !== undefined) {
        const period = included.period
        if (!isRecord(period)) throw malformed()
        if (has(period, 'from') && period.from !== undefined) {
          const from = timestamp(period.from)
          if (from === undefined) throw malformed()
          entry.from = from
        }
        if (has(period, 'until') && period.until !== undefined) {
          const until = timestamp(period.until)
          if (until === undefined) throw malformed()
          entry.until = until
        }
      }
      entries.push(entry)
    }
    for (const [key, id, label] of [['session', 'session', 'Session'], ['weekly', 'weekly', 'Weekly']] as const) {
      if (!has(included, key) || included[key] === undefined) continue
      const raw = included[key]
      if (!isRecord(raw)) throw malformed()
      const remainingPercent = nonNegativeNumber(raw.remaining_percent)
      if (remainingPercent === undefined || remainingPercent > 100) throw malformed()
      const limit: Mutable<BalanceLimit> = { id, label, remainingPercent }
      if (has(raw, 'resets_at') && raw.resets_at !== undefined) {
        const resetsAt = timestamp(raw.resets_at)
        if (resetsAt === undefined) throw malformed()
        limit.resetsAt = resetsAt
      }
      limits.push(limit)
    }
  }
  if (has(payload, 'purchased') && payload.purchased !== undefined) {
    const purchased = payload.purchased
    if (!isRecord(purchased)) throw malformed()
    const balance = nonNegativeNumber(purchased.balance_usd)
    if (balance === undefined) throw malformed()
    entries.push({ id: 'purchased', label: 'Purchased credits', amount: formatAmount(balance), currency: 'USD' })
  }
  if (entries.length === 0 && limits.length === 0) throw malformed()
  const result: Mutable<ProviderBalance> = {}
  if (entries.length > 0) result.entries = entries
  if (limits.length > 0) result.limits = limits
  return result
}

/** Normalize Ollama Cloud usage totals and optional per-model groups for one requested range. */
export function mapOllamaUsage(payload: unknown, range: ProviderAccountRange): ProviderUsage {
  if (!isRecord(payload)) throw malformed()
  if (payload.range !== range) throw malformed()
  const from = timestamp(payload.from)
  const until = timestamp(payload.until)
  if (from === undefined || until === undefined) throw malformed()
  const totals = payload.totals
  if (!isRecord(totals)) throw malformed()
  const requestCount = nonNegativeInteger(totals.request_count)
  if (requestCount === undefined) throw malformed()
  const usage: Mutable<ProviderUsage> = { range, from, until, requestCount }
  assignMetrics(usage, totals)
  if (has(totals, 'groups') && totals.groups !== undefined) {
    if (!Array.isArray(totals.groups)) throw malformed()
    const models: UsageModel[] = []
    for (const raw of totals.groups) {
      if (!isRecord(raw)) throw malformed()
      const name = text(raw.model, MAX_NAME_LENGTH)
      if (name === undefined) throw malformed()
      const modelRequestCount = nonNegativeInteger(raw.request_count)
      if (modelRequestCount === undefined) throw malformed()
      const model: Mutable<UsageModel> = { name, requestCount: modelRequestCount }
      assignMetrics(model, raw)
      models.push(model)
    }
    usage.models = models
  }
  return usage
}

type Metrics = {
  cost?: UsageCost
  inputTokens?: number
  cachedInputTokens?: number
  outputTokens?: number
}

function assignMetrics(target: Mutable<Metrics>, raw: Record<string, unknown>): void {
  if (has(raw, 'usage_usd') && raw.usage_usd !== undefined) {
    const usd = nonNegativeNumber(raw.usage_usd)
    if (usd === undefined) throw malformed()
    target.cost = { amount: formatAmount(usd), currency: 'USD' }
  }
  for (const [key, name] of [
    ['input_tokens', 'inputTokens'], ['cached_input_tokens', 'cachedInputTokens'], ['output_tokens', 'outputTokens'],
  ] as const) {
    if (!has(raw, key) || raw[key] === undefined) continue
    const count = nonNegativeInteger(raw[key])
    if (count === undefined) throw malformed()
    target[name] = count
  }
}
