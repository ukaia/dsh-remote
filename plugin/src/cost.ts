/** What chats probably cost: the tokens DSH recorded for each request times the model's price. */
import { stat } from 'node:fs/promises'
import { HostError } from './host.ts'
import { costOf, typedRates, type Price, type PriceBook, type TokenCounts } from './prices.ts'
import { classifyProvider, resolveRoute } from './provider-account-route.ts'
import { ACCOUNT_TIMEOUT_MS, type AccountGateway } from './provider-account-types.ts'
import { formatAmount, isRecord, nonNegativeInteger, text } from './provider-account-values.ts'

const DAY = 86_400_000
const ROUTE_CACHE_MS = 60_000
/** Chats touched by a plan's sign-in are not billed by the token; their cost is only a comparison. */
const PLANS = /^(openai-codex|github-copilot|kimi-coding|google-ai-ultra|zai-coding-cn|opencode-go)$|token-plan/

/** The parts of DSH's session storage this reads. */
export interface SessionStorage {
  list(): Promise<readonly StoredSession[]>
  open(id: string, access: 'read'): Promise<{ read(): Promise<{ events: readonly unknown[] }>; close(): Promise<void> }>
}

interface StoredSession {
  readonly header: { readonly id: string; readonly parentSession?: string; readonly origin?: string }
  readonly revision: string
  readonly location?: { readonly kind: string; readonly path: string }
}

export interface UsageRecord extends TokenCounts {
  /** The same in every copy of a chat, so a copied chat is not charged again. */
  readonly id: string
  readonly time: number
  readonly provider: string
  readonly model: string
}

/**
 * Where a model's price comes from. `account`: the provider reports cost itself.
 * `local`: it runs on this computer or its network, which has no cost per token.
 */
export type PriceOrigin = 'dsh' | 'custom' | 'account' | 'local' | 'none'

interface Rated {
  readonly origin: PriceOrigin
  readonly plan: boolean
  readonly at?: (time: number) => Price
}

export interface ModelCost {
  readonly provider: string
  readonly model: string
  readonly origin: PriceOrigin
  readonly plan: boolean
  readonly amount?: string
  readonly price?: Price
  readonly requests: number
  readonly inputTokens: number
  readonly outputTokens: number
  readonly cacheReadTokens: number
  readonly cacheWriteTokens: number
}

/** US dollars. `amount` is absent when nothing in it has a price. */
export interface CostTotal {
  readonly amount?: string
  readonly requests: number
  /** Requests to paid models without a known price, which the amount leaves out. */
  readonly unpriced: number
  readonly models: readonly ModelCost[]
}

/** The requests one chat's log records. Failed attempts name no model and are left out. */
export function usageRecords(events: readonly unknown[]): UsageRecord[] {
  return events.flatMap((event) => {
    if (!isRecord(event) || !isRecord(event.data) || !isRecord(event.data.usage)) return []
    const { data } = event
    let source: unknown
    let id: unknown
    if (event.type === 'assistant/message' && isRecord(data.message)) [source, id] = [data.message.source, data.message.id]
    else if (event.type === 'compaction/summary') [source, id] = [data, data.compactionId]
    if (!isRecord(source) || typeof source.provider !== 'string' || typeof source.model !== 'string') return []
    const usage = data.usage as Record<string, unknown>
    const time = nonNegativeInteger(event.time) ?? 0
    return [{
      id: typeof id === 'string' ? id : `${time}.${String(event.seq)}`, time, provider: source.provider, model: source.model,
      input: nonNegativeInteger(usage.inputTokens) ?? 0, output: nonNegativeInteger(usage.outputTokens) ?? 0,
      cacheRead: nonNegativeInteger(usage.cacheReadTokens) ?? 0, cacheWrite: nonNegativeInteger(usage.cacheWriteTokens) ?? 0,
    }]
  })
}

export interface CostOptions {
  readonly gateway: AccountGateway
  readonly storage: () => SessionStorage | undefined
  readonly prices: PriceBook
  readonly now?: () => number
  readonly timeoutMs?: number
}

export class CostEstimates {
  private readonly read = new Map<string, { revision: string; records: UsageRecord[] }>()
  private readonly routes = new Map<string, { until: number; route: Promise<Route> }>()
  private queue: Promise<unknown> = Promise.resolve()
  private readonly now: () => number

  constructor(private readonly options: CostOptions) {
    this.now = options.now ?? Date.now
  }

  /** `{chat}` for one chat and its subagents, or `{provider, today}` for a provider's recent use. */
  async get(args: Record<string, unknown>): Promise<object> {
    const chat = text(args.chat, 200)
    if (chat !== undefined) return this.chat(chat)
    const provider = text(args.provider, 200)
    if (provider === undefined) throw new HostError({ code: 'bridge/invalid', message: 'A chat or provider is required.' })
    return this.provider(provider, args.today)
  }

  setPrice(args: Record<string, unknown>): object {
    const [provider, model] = [text(args.provider, 200), text(args.model, 400)]
    const price = args.price === null ? undefined : typedRates(args.price)
    if (provider === undefined || model === undefined || (price === undefined && args.price !== null)) {
      throw new HostError({ code: 'bridge/invalid', message: 'Enter the input and output price for one million tokens.' })
    }
    this.options.prices.setCustom(provider, model, price)
    return { saved: true }
  }

  private async chat(id: string): Promise<object> {
    const sessions = await this.sessions()
    const family = new Set([id])
    // A subagent can start subagents of its own, in any order of the list.
    for (let size = 0; size !== family.size;) {
      size = family.size
      for (const { header } of sessions) {
        if (header.origin === 'subagent' && header.parentSession !== undefined && family.has(header.parentSession)) family.add(header.id)
      }
    }
    const records = await this.load(sessions.filter(session => family.has(session.header.id)))
    const helpers = [...records].flatMap(([session, list]) => session === id ? [] : list)
    return {
      currency: 'USD', chat: await this.total(records.get(id) ?? []),
      ...(helpers.length > 0 && { subagents: await this.total(unique(helpers)) }),
    }
  }

  private async provider(provider: string, today: unknown): Promise<object> {
    const now = this.now()
    const month = now - 30 * DAY
    // The phone says when its day began: the computer can be in another time zone.
    const start = typeof today === 'number' && today <= now && today > now - 2 * DAY ? today : now - DAY
    const records = await this.load(await this.sessions(), month)
    const used = unique([...records.values()].flat()).filter(record => record.provider === provider && record.time >= month)
    const since = (from: number): Promise<CostTotal> => this.total(used.filter(record => record.time >= from))
    const [day, week, all] = await Promise.all([since(start), since(now - 7 * DAY), since(month)])
    const brief = ({ models: _, ...total }: CostTotal): object => total
    return { currency: 'USD', today: brief(day), week: brief(week), month: all }
  }

  private async sessions(): Promise<readonly StoredSession[]> {
    const storage = this.options.storage()
    if (storage === undefined) throw new HostError({ code: 'bridge/unsupported', message: 'This DSH version does not let plug-ins read past usage.' })
    return storage.list()
  }

  /** Read chats one at a time, and each only again after it changed. */
  private load(sessions: readonly StoredSession[], since = 0): Promise<Map<string, UsageRecord[]>> {
    const run = async (): Promise<Map<string, UsageRecord[]>> => {
      const found = new Map<string, UsageRecord[]>()
      for (const session of sessions) {
        const { id } = session.header
        const known = this.read.get(id)
        if (known?.revision === session.revision) { found.set(id, known.records); continue }
        if (await untouchedSince(session, since)) continue
        try {
          const handle = await this.options.storage()!.open(id, 'read')
          try {
            const records = usageRecords((await handle.read()).events)
            this.read.set(id, { revision: session.revision, records })
            found.set(id, records)
          } finally { await handle.close() }
        } catch {
          // Deleted meanwhile, or from a DSH version this one cannot read: it has nothing to add.
        }
      }
      return found
    }
    const result = this.queue.then(run)
    this.queue = result.catch(() => {})
    return result
  }

  private async total(records: readonly UsageRecord[]): Promise<CostTotal> {
    const groups = new Map<string, UsageRecord[]>()
    for (const record of records) {
      const key = JSON.stringify([record.provider, record.model])
      const group = groups.get(key)
      if (group === undefined) groups.set(key, [record])
      else group.push(record)
    }
    let amount = 0
    let priced = false
    let unpriced = 0
    const models: (ModelCost & { cost: number })[] = []
    for (const group of groups.values()) {
      const { provider, model } = group[0]!
      const { origin, plan, at } = await this.rate(provider, model)
      const cost = at === undefined ? 0 : group.reduce((sum, record) => sum + costOf(record, at(record.time)), 0)
      if (origin === 'none') unpriced += group.length
      // What a plan would have cost is shown for its model but is not money spent.
      if (at !== undefined && !plan) { amount += cost; priced = true }
      const sum = (count: keyof TokenCounts): number => group.reduce((total, record) => total + record[count], 0)
      models.push({
        provider, model, origin, plan, cost, ...(at !== undefined && { amount: dollars(cost), price: at(this.now()) }),
        requests: group.length, inputTokens: sum('input'), outputTokens: sum('output'), cacheReadTokens: sum('cacheRead'), cacheWriteTokens: sum('cacheWrite'),
      })
    }
    models.sort((a, b) => b.cost - a.cost || b.requests - a.requests)
    return { ...(priced && { amount: dollars(amount) }), requests: records.length, unpriced, models: models.map(({ cost: _, ...model }) => model) }
  }

  private async rate(provider: string, model: string): Promise<Rated> {
    const plan = PLANS.test(provider)
    const custom = this.options.prices.custom(provider, model)
    if (custom !== undefined) return { origin: 'custom', plan, at: () => custom }
    const route = await this.route(provider)
    if (route.origin !== undefined) return { origin: route.origin, plan }
    const listed = this.options.prices.listed(provider, model, route.host)
    if (listed === undefined) return { origin: 'none', plan }
    // Anthropic charges twice the input price to keep a cache for an hour instead of five minutes.
    return { origin: 'dsh', plan, at: route.keepsCacheLong && provider === 'anthropic' ? time => longCache(listed(time)) : listed }
  }

  private route(provider: string): Promise<Route> {
    const known = this.routes.get(provider)
    if (known !== undefined && known.until > this.now()) return known.route
    const route = resolveRoute(this.options.gateway, provider, this.options.timeoutMs ?? ACCOUNT_TIMEOUT_MS).then((info): Route => {
      const { kind } = classifyProvider(provider, info)
      const host = hostname(info.baseURL)
      return {
        ...(kind === 'ollama-cloud' || kind === 'ollama-route-unavailable' ? { origin: 'account' as const } : kind === 'ollama-local' || isPrivate(host) ? { origin: 'local' as const } : {}),
        ...(host !== undefined && { host }), keepsCacheLong: info.cacheRetention === 'long',
      }
    })
    this.routes.set(provider, { until: this.now() + ROUTE_CACHE_MS, route })
    return route
  }
}

interface Route { readonly origin?: 'account' | 'local'; readonly host?: string; readonly keepsCacheLong: boolean }

function unique(records: readonly UsageRecord[]): UsageRecord[] {
  return [...new Map(records.map(record => [record.id, record])).values()]
}

async function untouchedSince({ location }: StoredSession, since: number): Promise<boolean> {
  if (since === 0 || location?.kind !== 'jsonl') return false
  try { return (await stat(location.path)).mtimeMs < since } catch { return false }
}

function longCache(price: Price): Price {
  const long = <T extends { input: number }>(rates: T): T => ({ ...rates, cacheWrite: rates.input * 2 })
  return { ...long(price), ...(price.tiers !== undefined && { tiers: price.tiers.map(long) }) }
}

/** Fractions of a cent matter here: many requests cost less than one. */
const dollars = (amount: number): string => formatAmount(Number(amount.toFixed(6)))

function hostname(url: string | undefined): string | undefined {
  try { return url === undefined ? undefined : new URL(url).hostname.toLowerCase().replace(/^\[|\]$/g, '') } catch { return undefined }
}

/** This computer or its own network, where nobody bills by the token. */
function isPrivate(host: string | undefined): boolean {
  if (host === undefined) return false
  return host === 'localhost' || host === '::1' || host.endsWith('.local') || host.endsWith('.ts.net')
    || /^(127|10)\.\d+\.\d+\.\d+$|^192\.168\.\d+\.\d+$|^172\.(1[6-9]|2\d|3[01])\.\d+\.\d+$|^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d+\.\d+$/.test(host)
}
