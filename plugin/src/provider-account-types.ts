/** Wire contract and dependency types for provider account balance and usage lookups. */
import type { HostCredentialService, PeerScope } from './host.ts'

export const RANGES = ['24h', '7d', '30d'] as const
export type ProviderAccountRange = (typeof RANGES)[number]
export const DEFAULT_RANGE: ProviderAccountRange = '7d'

export const ACCOUNT_CACHE_MS = 60_000
export const ACCOUNT_TIMEOUT_MS = 8_000

export interface ProviderAccountRequest {
  readonly provider: string
  readonly range?: ProviderAccountRange
  readonly refresh?: boolean
}

export interface BalanceEntry {
  readonly id: string
  readonly label: string
  readonly amount: string
  readonly currency: string
  readonly allowance?: string
  readonly from?: string
  readonly until?: string
}

export interface BalanceLimit {
  readonly id: string
  readonly label: string
  readonly remainingPercent: number
  readonly resetsAt?: string
}

export interface ProviderBalance {
  readonly entries?: readonly BalanceEntry[]
  readonly limits?: readonly BalanceLimit[]
}

export interface UsageCost {
  readonly amount: string
  readonly currency: string
}

export interface UsageModel {
  readonly name: string
  readonly requestCount: number
  readonly cost?: UsageCost
  readonly inputTokens?: number
  readonly cachedInputTokens?: number
  readonly outputTokens?: number
}

export interface ProviderUsage {
  readonly range: ProviderAccountRange
  readonly from: string
  readonly until: string
  readonly requestCount: number
  readonly cost?: UsageCost
  readonly inputTokens?: number
  readonly cachedInputTokens?: number
  readonly outputTokens?: number
  readonly models?: readonly UsageModel[]
}

export interface ProviderCapabilities {
  readonly tokenUsage: boolean
  readonly balance: boolean
  readonly history: boolean
}

export type ProviderAccountStatus = 'ready' | 'unsupported' | 'unavailable'

export interface ProviderAccountResponse {
  readonly provider: string
  readonly name: string
  readonly status: ProviderAccountStatus
  readonly checkedAt: number
  readonly capabilities: ProviderCapabilities
  readonly problem?: string
  readonly usageUrl?: string
  readonly topUpUrl?: string
  readonly balance?: ProviderBalance
  readonly usage?: ProviderUsage
}

/** The gateway calls this service needs; a full HostGateway satisfies it. */
export interface AccountGateway {
  call(endpoint: string, args: object, peer: PeerScope, signal: AbortSignal): Promise<unknown>
  openPeer?(): PeerScope
  credentials?(): HostCredentialService | undefined
}

export interface ProviderAccountOptions {
  readonly gateway: AccountGateway
  /** Native fetch by default; tests may supply a scripted network. */
  readonly fetch?: typeof fetch
  readonly now?: () => number
  readonly timeoutMs?: number
  readonly cacheTtlMs?: number
}

export type FailureKind = 'http' | 'rate-limit' | 'malformed' | 'oversized' | 'timeout' | 'network'

/** A classified account lookup failure. It never carries a response body or credential. */
export class ProviderAccountFailure extends Error {
  constructor(
    readonly kind: FailureKind,
    readonly options: { readonly status?: number; readonly retryAfterSeconds?: number } = {},
  ) {
    super(kind)
    this.name = 'ProviderAccountFailure'
  }
}

export type Mutable<T> = { -readonly [K in keyof T]: T[K] }
