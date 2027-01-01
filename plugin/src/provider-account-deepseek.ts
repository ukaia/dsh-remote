/** DeepSeek account links and wallet normalization for the account wire schema. */
import { computerNoun } from './platform.ts'
import type { BalanceEntry } from './provider-account-types.ts'
import { decimalString, isRecord, malformed, optional, text } from './provider-account-values.ts'

export const DEEPSEEK_SIGNED_OUT_PROBLEM = `Sign in to DeepSeek on your ${computerNoun()}.`
export const DEEPSEEK_STATE_PROBLEM = 'Could not check your DeepSeek account.'
export const DEEPSEEK_BALANCE_PROBLEM = 'Could not load your DeepSeek balance.'
const MAX_URL_LENGTH = 2_048

/** Map DeepSeek's recharge and bonus wallets to balance entries, keeping decimal strings verbatim. */
export function mapDeepSeekBalance(payload: Record<string, unknown>): BalanceEntry[] {
  const recharge = walletList(payload.value)
  const bonus = walletList(payload.bonusWallets)
  const entries: BalanceEntry[] = []
  recharge.forEach((wallet, index) => {
    entries.push({ id: index === 0 ? 'recharge' : `recharge-${index + 1}`, label: 'Balance', amount: wallet.balance, currency: wallet.currency })
  })
  bonus.forEach((wallet, index) => {
    entries.push({ id: index === 0 ? 'bonus' : `bonus-${index + 1}`, label: 'Bonus', amount: wallet.balance, currency: wallet.currency })
  })
  return entries
}

/** Keep only safe HTTPS usage and top-up destinations from DSH's account state. */
export function deepSeekLinks(value: unknown): { readonly usageUrl?: string; readonly topUpUrl?: string } {
  if (!isRecord(value)) return {}
  return {
    ...optional('usageUrl', httpsURL(value.usageUrl)),
    ...optional('topUpUrl', httpsURL(value.topUpUrl)),
  }
}

function walletList(value: unknown): { readonly balance: string; readonly currency: string }[] {
  if (value === undefined || value === null) return []
  if (!Array.isArray(value)) throw malformed()
  return value.map((raw) => {
    if (!isRecord(raw)) throw malformed()
    const balance = decimalString(raw.balance)
    const currency = text(raw.currency, 8)
    if (balance === undefined || currency === undefined || !/^[A-Z]{3}$/.test(currency)) throw malformed()
    return { balance, currency }
  })
}

function httpsURL(value: unknown): string | undefined {
  if (typeof value !== 'string' || value.length > MAX_URL_LENGTH) return undefined
  try {
    const url = new URL(value.trim())
    if (url.protocol !== 'https:' || url.username !== '' || url.password !== '') return undefined
    return url.href
  } catch {
    return undefined
  }
}
