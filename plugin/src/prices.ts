/** What a model costs per million tokens: DSH's own price list, or a price the person set. */
import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { isRecord, nonNegativeNumber } from './provider-account-values.ts'

/** US dollars per million tokens. */
export interface Rates {
  readonly input: number
  readonly output: number
  readonly cacheRead: number
  readonly cacheWrite: number
}

/** A higher price some models charge for the whole request once its input is long. */
export interface Tier extends Rates { readonly above: number }
export interface Price extends Rates { readonly tiers?: readonly Tier[] }
export interface ListedPrice { readonly price: Price; readonly host?: string }

/** One provider's price list, by model id. Undefined when DSH has none for it. */
export type PriceSource = (provider: string) => ReadonlyMap<string, ListedPrice> | undefined

export interface TokenCounts {
  /** Input that was neither read from nor written to a cache. */
  readonly input: number
  readonly output: number
  readonly cacheRead: number
  readonly cacheWrite: number
}

/** What is kept between runs: prices the person set, and how DSH's list changed. */
export interface PriceRecords {
  custom: Record<string, Rates>
  history: Record<string, { from: number; price: Price }[]>
}

export interface PriceRecordStore {
  read(): PriceRecords | undefined
  write(records: PriceRecords): void
}

const MAX_RATE = 100_000
const MAX_CUSTOM = 500

export function costOf(tokens: TokenCounts, price: Price): number {
  const size = tokens.input + tokens.cacheRead + tokens.cacheWrite
  let rates: Rates = price
  let matched = -1
  for (const tier of price.tiers ?? []) {
    if (size > tier.above && tier.above > matched) [rates, matched] = [tier, tier.above]
  }
  return (tokens.input * rates.input + tokens.output * rates.output + tokens.cacheRead * rates.cacheRead + tokens.cacheWrite * rates.cacheWrite) / 1_000_000
}

function ratesOf(value: unknown): Rates | undefined {
  if (!isRecord(value)) return undefined
  const [input, output] = [nonNegativeNumber(value.input), nonNegativeNumber(value.output)]
  if (input === undefined || output === undefined) return undefined
  return { input, output, cacheRead: nonNegativeNumber(value.cacheRead) ?? 0, cacheWrite: nonNegativeNumber(value.cacheWrite) ?? 0 }
}

/** DSH writes zero for a price it does not know, so an all-zero price is no price. */
export function listedPrice(model: unknown): ListedPrice | undefined {
  if (!isRecord(model)) return undefined
  const rates = ratesOf(model.cost)
  if (rates === undefined || (rates.input === 0 && rates.output === 0)) return undefined
  const tiers = ((model.cost as Record<string, unknown>).tiers as unknown[] | undefined ?? []).flatMap((tier) => {
    const above = isRecord(tier) ? nonNegativeNumber(tier.inputTokensAbove) : undefined
    const at = ratesOf(tier)
    return above === undefined || at === undefined ? [] : [{ ...at, above }]
  })
  return { price: tiers.length === 0 ? rates : { ...rates, tiers }, ...hostOf(model.baseUrl) }
}

function hostOf(url: unknown): { host?: string } {
  try { return typeof url === 'string' ? { host: new URL(url).hostname.toLowerCase() } : {} } catch { return {} }
}

/**
 * DSH's model library ships a price for most built-in models but offers plug-ins no call for it,
 * so this reads the library's data file next to the running DSH. Updating DSH updates the prices;
 * if the file moves, models have no listed price rather than a wrong one.
 */
export function dshPrices(entry = process.argv[1]): PriceSource {
  const lists = new Map<string, ReadonlyMap<string, ListedPrice> | undefined>()
  let folder: string | null | undefined
  return (provider) => {
    const name = provider.startsWith('deepseek-') ? 'deepseek' : provider
    if (!/^[a-z0-9][a-z0-9-]*$/.test(name)) return undefined
    if (!lists.has(name)) {
      folder ??= dataFolder(entry)
      lists.set(name, folder === null ? undefined : readList(join(folder, `${name}.json`)))
    }
    return lists.get(name)
  }
}

function dataFolder(entry: string | undefined): string | null {
  if (!entry) return null
  try {
    const start = realpathSync(entry)
    // The library sits beside DSH, or beside the DSH part that uses it.
    const library = findPackage('@earendil-works/pi-ai', start)
      ?? findPackage('@earendil-works/pi-ai', join(findPackage('@deepseek-ai/dsh-llm-pi-ai', start) ?? start, 'index.js'))
    return library === undefined ? null : join(library, 'dist', 'providers', 'data')
  } catch {
    return null
  }
}

/** Node's own lookup refuses packages that only offer `import`, so look through the folders. */
function findPackage(name: string, from: string): string | undefined {
  for (let folder = dirname(from); ; folder = dirname(folder)) {
    const found = join(folder, 'node_modules', name)
    if (existsSync(join(found, 'package.json'))) return realpathSync(found)
    if (folder === dirname(folder)) return undefined
  }
}

function readList(path: string): ReadonlyMap<string, ListedPrice> | undefined {
  try {
    const list = new Map<string, ListedPrice>()
    for (const models of Object.values(JSON.parse(readFileSync(path, 'utf8')) as Record<string, unknown>)) {
      if (!isRecord(models)) continue
      for (const model of Object.values(models)) {
        const price = listedPrice(model)
        if (price !== undefined && typeof (model as { id?: unknown }).id === 'string') list.set((model as { id: string }).id, price)
      }
    }
    return list
  } catch {
    return undefined
  }
}

export class PriceBook {
  private readonly records: PriceRecords

  constructor(private readonly source: PriceSource, private readonly store: PriceRecordStore, private readonly now: () => number = Date.now) {
    this.records = store.read() ?? { custom: {}, history: {} }
  }

  custom(provider: string, model: string): Rates | undefined {
    return this.records.custom[key(provider, model)]
  }

  /** Set the person's own price, or go back to DSH's. It applies to all of this model's use. */
  setCustom(provider: string, model: string, rates: Rates | undefined): void {
    const id = key(provider, model)
    if (rates === undefined) delete this.records.custom[id]
    else {
      if (this.records.custom[id] === undefined && Object.keys(this.records.custom).length >= MAX_CUSTOM) throw new Error('too many prices')
      this.records.custom[id] = rates
    }
    this.store.write(this.records)
  }

  /**
   * DSH's price for a model by the time of use. The first price seen covers everything before it,
   * and each later change covers only use after the change was noticed.
   */
  listed(provider: string, model: string, host?: string): ((time: number) => Price) | undefined {
    const listed = this.source(provider)?.get(model)
    // An own address is a proxy or another service, which has prices of its own.
    if (listed === undefined || (host !== undefined && listed.host !== undefined && host !== listed.host)) return undefined
    const id = key(provider, model)
    const known = this.records.history[id] ??= []
    if (JSON.stringify(known.at(-1)?.price) !== JSON.stringify(listed.price)) {
      known.push({ from: known.length === 0 ? 0 : this.now(), price: listed.price })
      this.store.write(this.records)
    }
    return time => (known.findLast(entry => entry.from <= time) ?? known[0]!).price
  }
}

const key = (provider: string, model: string): string => JSON.stringify([provider, model])

/** A price typed on the phone. Undefined when it is not one. */
export function typedRates(value: unknown): Rates | undefined {
  const rates = ratesOf(value)
  return rates !== undefined && Object.values(rates).every(rate => rate <= MAX_RATE) ? rates : undefined
}
