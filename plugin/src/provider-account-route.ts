/** Resolve one DSH provider route and choose its account adapter without probing endpoints. */
import { gatewayCall } from './provider-account-http.ts'
import type { AccountGateway, ProviderCapabilities } from './provider-account-types.ts'
import { isRecord, optional, text } from './provider-account-values.ts'

export const UNKNOWN_PROVIDER_PROBLEM = 'This provider does not have a supported account usage or balance API.'
export const ROUTE_UNAVAILABLE_PROBLEM = 'Could not read Models and Keys from DSH.'
const MAX_NAME_LENGTH = 200
const MAX_URL_LENGTH = 2_048

export interface RouteInfo {
  readonly listOk: boolean
  readonly displayName?: string
  readonly baseURL?: string
  readonly apiKeyEnv?: string
  /** How long the provider is asked to keep prompts cached, when the profile says. */
  readonly cacheRetention?: string
}

export type ProviderTarget =
  | { readonly kind: 'deepseek'; readonly name: string; readonly capabilities: ProviderCapabilities }
  | { readonly kind: 'ollama-cloud'; readonly name: string; readonly capabilities: ProviderCapabilities; readonly apiKeyEnv: string }
  | { readonly kind: 'ollama-local'; readonly name: string; readonly capabilities: ProviderCapabilities }
  | { readonly kind: 'ollama-route-unavailable'; readonly name: string; readonly capabilities: ProviderCapabilities }
  | { readonly kind: 'nine-router'; readonly name: string; readonly capabilities: ProviderCapabilities; readonly baseURL?: string; readonly apiKeyEnv: string }
  | { readonly kind: 'unknown'; readonly name: string; readonly capabilities: ProviderCapabilities }

export const CAPABILITIES = {
  tokenUsageOnly: { tokenUsage: true, balance: false, history: false },
  deepseek: { tokenUsage: true, balance: true, history: false },
  ollamaCloud: { tokenUsage: true, balance: true, history: true },
  nineRouter: { tokenUsage: true, balance: true, history: false },
} as const satisfies Record<string, ProviderCapabilities>

/**
 * Resolve the provider route's display name, base URL, and credential reference.
 * Provider directory and settings failures are tolerated: DeepSeek account calls
 * and local/unknown routes do not depend on them.
 */
export async function resolveRoute(gateway: AccountGateway, provider: string, timeoutMs: number): Promise<RouteInfo> {
  const [providerList, settings] = await Promise.allSettled([
    gatewayCall(gateway, 'llm/listConfigurableProviders', {}, timeoutMs),
    gatewayCall(gateway, 'settings/describe', {}, timeoutMs),
  ])
  const entries = providerList.status === 'fulfilled' && Array.isArray(providerList.value) ? providerList.value : undefined
  const listOk = entries !== undefined
  const item = entries?.find((entry): entry is Record<string, unknown> => isRecord(entry) && entry.provider === provider)
  let profile: Record<string, unknown> | undefined
  if (item !== undefined && settings.status === 'fulfilled' && isRecord(settings.value)) {
    const namespaces = settings.value.namespaces
    if (Array.isArray(namespaces)) {
      const namespace = namespaces.find(entry => isRecord(entry) && entry.ns === item.settingsNs)
      if (isRecord(namespace)) {
        let value: unknown = namespace.value
        const path = Array.isArray(item.settingsPath) ? item.settingsPath : []
        for (const segment of path) {
          if (typeof segment !== 'string' || !isRecord(value)) {
            value = undefined
            break
          }
          value = value[segment]
        }
        if (isRecord(value)) profile = value
      }
    }
  }
  return {
    listOk,
    ...optional('displayName', text(profile?.displayName, 120) ?? text(item?.displayName, 120)),
    ...optional('baseURL', text(profile?.baseURL, MAX_URL_LENGTH) ?? text(item?.defaultBaseURL, MAX_URL_LENGTH)),
    ...optional('apiKeyEnv', text(profile?.apiKeyEnv, MAX_NAME_LENGTH)),
    ...optional('cacheRetention', text(profile?.cacheRetention, 20)),
  }
}

/** Classify one route from its id and configured/default endpoint without probing anything. */
export function classifyProvider(provider: string, route: RouteInfo): ProviderTarget {
  const id = provider.toLowerCase()
  const baseURL = route.baseURL
  const parsed = parseURL(baseURL)
  const host = parsed?.hostname.toLowerCase()
  if (id === 'deepseek' || id === 'deepseek-official' || id === 'deepseek-account' || host === 'api.deepseek.com') {
    const fallback = id === 'deepseek-official' ? 'DeepSeek API' : id === 'deepseek-account' ? 'DeepSeek Account' : 'DeepSeek'
    return { kind: 'deepseek', name: route.displayName ?? fallback, capabilities: CAPABILITIES.deepseek }
  }
  const ollamaId = id.includes('ollama')
  const cloudHost = host === 'ollama.com'
  const local = baseURL !== undefined && !cloudHost && isLocalOllamaURL(parsed, ollamaId)
  if (ollamaId || cloudHost || local) {
    if (local) {
      return { kind: 'ollama-local', name: route.displayName ?? 'Ollama', capabilities: CAPABILITIES.tokenUsageOnly }
    }
    if (ollamaId && baseURL === undefined && !route.listOk) {
      return {
        kind: 'ollama-route-unavailable',
        name: route.displayName ?? 'Ollama Cloud',
        capabilities: CAPABILITIES.ollamaCloud,
      }
    }
    return {
      kind: 'ollama-cloud',
      name: route.displayName ?? 'Ollama Cloud',
      capabilities: CAPABILITIES.ollamaCloud,
      apiKeyEnv: route.apiKeyEnv ?? 'OLLAMA_API_KEY',
    }
  }
  // 9Router runs wherever it was installed, so only the id its own DSH setup uses tells it apart.
  if (id === 'nine-router') {
    return {
      kind: 'nine-router', name: route.displayName ?? '9Router', capabilities: CAPABILITIES.nineRouter,
      ...optional('baseURL', baseURL), apiKeyEnv: route.apiKeyEnv ?? 'NINE_ROUTER_API_KEY',
    }
  }
  return { kind: 'unknown', name: route.displayName ?? provider, capabilities: CAPABILITIES.tokenUsageOnly }
}

function isLocalOllamaURL(url: URL | undefined, ollamaId: boolean): boolean {
  if (url === undefined) return ollamaId
  const host = url.hostname.toLowerCase().replace(/^\[|\]$/g, '')
  if (host === 'ollama.com') return false
  const loopback = host === 'localhost' || host === '127.0.0.1' || host === '::1'
  if (url.port === '11434') return true
  return ollamaId && (loopback || url.protocol !== 'https:')
}

function parseURL(value: string | undefined): URL | undefined {
  if (value === undefined) return undefined
  try {
    return new URL(value)
  } catch {
    return undefined
  }
}
