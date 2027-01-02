/** Provider account balances and usage history for the phone's Models and Keys screen. */
import { HostError, type HostCredentialService } from './host.ts'
import {
  mapDeepSeekBalance, deepSeekLinks, DEEPSEEK_BALANCE_PROBLEM, DEEPSEEK_SIGNED_OUT_PROBLEM, DEEPSEEK_STATE_PROBLEM,
} from './provider-account-deepseek.ts'
import { DEFAULT_RETRY_SECONDS, gatewayCall, rateLimitProblem, requestJson } from './provider-account-http.ts'
import {
  CLAUDE_LIMITS_CACHE_MS, MISSING_NINE_ROUTER_KEY_PROBLEM, NO_CLAUDE_PROBLEM, nineRouterProblem, readClaudeLimits,
} from './provider-account-nine-router.ts'
import {
  LOCAL_OLLAMA_PROBLEM, MISSING_OLLAMA_KEY_PROBLEM, OLLAMA_BALANCE_URL, mapOllamaBalance, mapOllamaUsage,
  ollamaProblem, ollamaUsageURL,
} from './provider-account-ollama.ts'
import {
  classifyProvider, resolveRoute, ROUTE_UNAVAILABLE_PROBLEM, UNKNOWN_PROVIDER_PROBLEM, type ProviderTarget,
} from './provider-account-route.ts'
import {
  ACCOUNT_CACHE_MS, ACCOUNT_TIMEOUT_MS, DEFAULT_RANGE, ProviderAccountFailure, RANGES,
  type AccountGateway, type BalanceEntry, type ProviderAccountOptions, type ProviderAccountRange, type ProviderAccountResponse,
} from './provider-account-types.ts'
import { isRecord, malformed } from './provider-account-values.ts'

export {
  ACCOUNT_CACHE_MS, ACCOUNT_TIMEOUT_MS, DEFAULT_RANGE, ProviderAccountFailure, RANGES,
} from './provider-account-types.ts'
export type {
  AccountGateway, BalanceEntry, BalanceLimit, FailureKind, ProviderAccountOptions, ProviderAccountRange,
  ProviderAccountRequest, ProviderAccountResponse, ProviderAccountStatus, ProviderBalance, ProviderCapabilities,
  ProviderUsage, UsageCost, UsageModel,
} from './provider-account-types.ts'
export { DEFAULT_RETRY_SECONDS, MAX_RESPONSE_BYTES } from './provider-account-http.ts'
export { mapOllamaBalance, mapOllamaUsage } from './provider-account-ollama.ts'

type PartResult<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly failure: ProviderAccountFailure }

interface CachedResponse {
  readonly response: ProviderAccountResponse
  readonly expiresAt: number
}

/**
 * Validate a bridge/providerAccount request before any gateway or network call.
 * @throws HostError with code `bridge/invalid` for a malformed request.
 */
export function parseProviderAccountRequest(input: unknown): { readonly provider: string; readonly range: ProviderAccountRange; readonly refresh: boolean } {
  if (!isRecord(input)) throw invalid('A provider is required.')
  if (typeof input.provider !== 'string') throw invalid('A provider is required.')
  const provider = input.provider.trim()
  if (provider.length === 0 || provider.length > 200) throw invalid('A provider is required.')
  if (input.range !== undefined && (typeof input.range !== 'string' || !RANGES.includes(input.range as ProviderAccountRange))) {
    throw invalid('range must be 24h, 7d, or 30d.')
  }
  if (input.refresh !== undefined && typeof input.refresh !== 'boolean') throw invalid('refresh must be true or false.')
  return {
    provider,
    range: (input.range as ProviderAccountRange | undefined) ?? DEFAULT_RANGE,
    refresh: input.refresh === true,
  }
}

function invalid(message: string): HostError {
  return new HostError({ code: 'bridge/invalid', message })
}

/**
 * Cached provider account lookups with per-provider retry cooldowns.
 * Nothing here is persisted, logged, or shared outside this instance.
 */
export class ProviderAccounts {
  private readonly gateway: AccountGateway
  private readonly fetchImpl: typeof fetch
  private readonly now: () => number
  private readonly timeoutMs: number
  private readonly cacheTtlMs: number
  private readonly cache = new Map<string, CachedResponse>()
  /** Provider id -> time before which no account network request may start. */
  private readonly retry = new Map<string, number>()
  /** Provider id -> the 9Router reading with a used-up limit, until that limit resets. */
  private readonly usedUp = new Map<string, CachedResponse>()

  constructor(options: ProviderAccountOptions) {
    this.gateway = options.gateway
    this.fetchImpl = options.fetch ?? fetch
    this.now = options.now ?? Date.now
    this.timeoutMs = positive(options.timeoutMs, ACCOUNT_TIMEOUT_MS)
    this.cacheTtlMs = positive(options.cacheTtlMs, ACCOUNT_CACHE_MS)
  }

  async get(input: unknown): Promise<ProviderAccountResponse> {
    const { provider, range, refresh } = parseProviderAccountRequest(input)
    const key = `${provider}\u0000${range}`
    const now = this.now()
    const cached = this.cache.get(key)
    const retryAt = this.retry.get(provider)
    const retryActive = retryAt !== undefined && now < retryAt
    if (cached !== undefined && (retryActive || (!refresh && now < cached.expiresAt))) return cached.response

    const route = await resolveRoute(this.gateway, provider, this.timeoutMs)
    const target = classifyProvider(provider, route)
    const checkedAt = this.now()
    const retryStillActive = retryAt !== undefined && checkedAt < retryAt
    let response: ProviderAccountResponse
    if (retryStillActive && target.kind === 'ollama-cloud') {
      const seconds = Math.max(1, Math.ceil((retryAt - checkedAt) / 1_000))
      response = {
        provider, name: target.name, status: 'unavailable', checkedAt, capabilities: target.capabilities,
        problem: rateLimitProblem('Ollama Cloud', seconds),
      }
    } else {
      if (retryAt !== undefined && (retryAt <= checkedAt || target.kind !== 'ollama-cloud')) this.retry.delete(provider)
      response = await this.check(target, provider, range, checkedAt)
    }
    // Missing local configuration is not a remote account reading: do not cache it,
    // so adding a key or repairing Models and Keys takes effect on the next check.
    if (response.problem === MISSING_OLLAMA_KEY_PROBLEM || response.problem === MISSING_NINE_ROUTER_KEY_PROBLEM || response.problem === ROUTE_UNAVAILABLE_PROBLEM) {
      this.cache.delete(key)
    } else {
      const ttl = target.kind === 'nine-router' && response.status === 'ready' ? CLAUDE_LIMITS_CACHE_MS : this.cacheTtlMs
      this.cache.set(key, { response, expiresAt: this.now() + ttl })
    }
    return response
  }

  private async check(target: ProviderTarget, provider: string, range: ProviderAccountRange, checkedAt: number): Promise<ProviderAccountResponse> {
    switch (target.kind) {
      case 'deepseek': return this.checkDeepSeek(target, provider, checkedAt)
      case 'ollama-cloud': return this.checkOllamaCloud(target, provider, range, checkedAt)
      case 'nine-router': return this.checkNineRouter(target, provider, checkedAt)
      case 'ollama-local':
        return { provider, name: target.name, status: 'unsupported', checkedAt, capabilities: target.capabilities, problem: LOCAL_OLLAMA_PROBLEM }
      case 'ollama-route-unavailable':
        return { provider, name: target.name, status: 'unavailable', checkedAt, capabilities: target.capabilities, problem: ROUTE_UNAVAILABLE_PROBLEM }
      case 'unknown':
        return { provider, name: target.name, status: 'unsupported', checkedAt, capabilities: target.capabilities, problem: UNKNOWN_PROVIDER_PROBLEM }
    }
  }

  private async checkOllamaCloud(
    target: Extract<ProviderTarget, { kind: 'ollama-cloud' }>, provider: string, range: ProviderAccountRange, checkedAt: number,
  ): Promise<ProviderAccountResponse> {
    const base = { provider, name: target.name, capabilities: target.capabilities }
    const apiKey = await this.resolveCredential(target.apiKeyEnv)
    if (apiKey === undefined) {
      return { ...base, status: 'unavailable', checkedAt, problem: MISSING_OLLAMA_KEY_PROBLEM }
    }
    const [balancePart, usagePart] = await Promise.all([
      attempt(async () => mapOllamaBalance(await requestJson(this.fetchImpl, OLLAMA_BALANCE_URL, apiKey, this.timeoutMs, this.now))),
      attempt(async () => mapOllamaUsage(await requestJson(this.fetchImpl, ollamaUsageURL(range), apiKey, this.timeoutMs, this.now), range)),
    ])
    for (const part of [balancePart, usagePart]) {
      if (!part.ok && part.failure.kind === 'rate-limit') {
        this.recordRateLimit(provider, part.failure.options.retryAfterSeconds ?? DEFAULT_RETRY_SECONDS)
      }
    }
    if (balancePart.ok && usagePart.ok) {
      return { ...base, status: 'ready', checkedAt, balance: balancePart.value, usage: usagePart.value }
    }
    if (balancePart.ok || usagePart.ok) {
      const balanceProblem = balancePart.ok ? undefined : ollamaProblem(balancePart.failure)
      const usageProblem = usagePart.ok ? undefined : ollamaProblem(usagePart.failure)
      const problem = balanceProblem !== undefined
        ? `Balance is unavailable. ${balanceProblem}`
        : `Usage history is unavailable. ${usageProblem}`
      return {
        ...base,
        status: 'ready',
        checkedAt,
        ...(balancePart.ok ? { balance: balancePart.value } : {}),
        ...(usagePart.ok ? { usage: usagePart.value } : {}),
        problem,
      }
    }
    const balanceProblem = ollamaProblem(balancePart.failure)
    const usageProblem = ollamaProblem(usagePart.failure)
    return {
      ...base,
      status: 'unavailable',
      checkedAt,
      problem: balanceProblem === usageProblem
        ? balanceProblem
        : `Balance is unavailable. ${balanceProblem} Usage history is unavailable. ${usageProblem}`,
    }
  }

  private async checkNineRouter(
    target: Extract<ProviderTarget, { kind: 'nine-router' }>, provider: string, checkedAt: number,
  ): Promise<ProviderAccountResponse> {
    const base = { provider, name: target.name, checkedAt, capabilities: target.capabilities }
    const { baseURL } = target
    if (baseURL === undefined) return { ...base, status: 'unavailable', problem: ROUTE_UNAVAILABLE_PROBLEM }
    const apiKey = await this.resolveCredential(target.apiKeyEnv)
    if (apiKey === undefined) return { ...base, status: 'unavailable', problem: MISSING_NINE_ROUTER_KEY_PROBLEM }
    const part = await attempt(() => readClaudeLimits(this.fetchImpl, baseURL, apiKey, this.timeoutMs, this.now))
    if (!part.ok) {
      // After Claude refuses once, 9Router refuses by itself until the limit resets, without saying what is left.
      const usedUp = this.usedUp.get(provider)
      if (part.failure.options.status === 503 && usedUp !== undefined && checkedAt < usedUp.expiresAt) return usedUp.response
      return { ...base, status: 'unavailable', problem: nineRouterProblem(part.failure) }
    }
    const limits = part.value
    if (limits === undefined) return { ...base, status: 'unsupported', problem: NO_CLAUDE_PROBLEM }
    const response: ProviderAccountResponse = { ...base, status: 'ready', balance: { limits } }
    const resets = limits.flatMap(limit => limit.remainingPercent === 0 && limit.resetsAt !== undefined ? [Date.parse(limit.resetsAt)] : [])
    if (resets.length > 0) this.usedUp.set(provider, { response, expiresAt: Math.min(...resets) })
    else this.usedUp.delete(provider)
    return response
  }

  private async checkDeepSeek(
    target: Extract<ProviderTarget, { kind: 'deepseek' }>, provider: string, checkedAt: number,
  ): Promise<ProviderAccountResponse> {
    const base = { provider, name: target.name, capabilities: target.capabilities }
    let state: unknown
    try {
      state = await gatewayCall(this.gateway, 'account/getState', {}, this.timeoutMs)
    } catch {
      return { ...base, status: 'unavailable', checkedAt, problem: DEEPSEEK_STATE_PROBLEM }
    }
    if (!isRecord(state) || (state.status !== 'signed-out' && state.status !== 'credential-stored')) {
      return { ...base, status: 'unavailable', checkedAt, problem: DEEPSEEK_STATE_PROBLEM }
    }
    const links = deepSeekLinks(state.links)
    if (state.status === 'signed-out') {
      return { ...base, ...links, status: 'unavailable', checkedAt, problem: DEEPSEEK_SIGNED_OUT_PROBLEM }
    }
    let balance: unknown
    try {
      balance = await gatewayCall(this.gateway, 'account/getBalance', {
        client: { version: '1.0.0', locale: 'en', timezoneOffsetSeconds: 0 },
      }, this.timeoutMs)
    } catch {
      return { ...base, ...links, status: 'unavailable', checkedAt, problem: DEEPSEEK_BALANCE_PROBLEM }
    }
    if (balance === null) {
      return { ...base, ...links, status: 'unavailable', checkedAt, problem: DEEPSEEK_SIGNED_OUT_PROBLEM }
    }
    if (!isRecord(balance) || (balance.status !== 'ready' && balance.status !== 'failed')) {
      return { ...base, ...links, status: 'unavailable', checkedAt, problem: DEEPSEEK_BALANCE_PROBLEM }
    }
    if (balance.status === 'failed') {
      return { ...base, ...links, status: 'unavailable', checkedAt, problem: DEEPSEEK_BALANCE_PROBLEM }
    }
    let entries: BalanceEntry[]
    try {
      entries = mapDeepSeekBalance(balance)
    } catch {
      return { ...base, ...links, status: 'unavailable', checkedAt, problem: DEEPSEEK_BALANCE_PROBLEM }
    }
    return { ...base, ...links, status: 'ready', checkedAt, balance: { entries } }
  }

  private async resolveCredential(ref: string): Promise<string | undefined> {
    let service: HostCredentialService | undefined
    try {
      service = this.gateway.credentials?.()
    } catch {
      return undefined
    }
    if (service === undefined || typeof service.resolve !== 'function') return undefined
    try {
      const resolved = await service.resolve(ref)
      if (typeof resolved?.value !== 'string') return undefined
      const value = resolved.value.trim()
      return value.length > 0 ? value : undefined
    } catch {
      return undefined
    }
  }

  private recordRateLimit(provider: string, seconds: number): void {
    const retryAt = this.now() + Math.max(0, seconds) * 1_000
    const previous = this.retry.get(provider)
    this.retry.set(provider, previous === undefined ? retryAt : Math.max(previous, retryAt))
  }
}

async function attempt<T>(run: () => Promise<T>): Promise<PartResult<T>> {
  try {
    return { ok: true, value: await run() }
  } catch (error) {
    if (error instanceof ProviderAccountFailure) return { ok: false, failure: error }
    return { ok: false, failure: malformed() }
  }
}

function positive(value: number | undefined, fallback: number): number {
  return value !== undefined && Number.isFinite(value) && value > 0 ? value : fallback
}
