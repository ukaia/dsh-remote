import assert from 'node:assert/strict'
import { mkdtemp } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { pathToFileURL } from 'node:url'
import { build } from 'esbuild'
import { newKey, parseLink, Phone } from './phone.mjs'

const directory = await mkdtemp(join(tmpdir(), 'provider-account-test-'))
await build({
  stdin: {
    contents: "export * from './src/provider-account.ts'; export * from './src/host.ts'; export * from './src/server.ts'; export * from './src/store.ts'",
    resolveDir: '.', loader: 'ts',
  },
  outfile: join(directory, 'p.mjs'), bundle: true, platform: 'node', format: 'esm',
  banner: { js: "import { createRequire } from 'node:module'; const require = createRequire(import.meta.url);" },
})
const { ProviderAccounts, BridgeServer, BridgeStore, createGateway, mapOllamaBalance, mapOllamaUsage } = await import(pathToFileURL(join(directory, 'p.mjs')).href)

const NOW = 1_800_000_000_000
const COMPUTER = process.platform === 'darwin' ? 'Mac' : process.platform === 'win32' ? 'PC' : 'computer'
const OLLAMA_CLOUD = 'https://ollama.com/api/balance'
const OLLAMA_USAGE_7D = 'https://ollama.com/api/usage?range=7d&group_by=model'
const UNKNOWN_PROBLEM = 'This provider does not have a supported account usage or balance API.'
const DEEPSEEK_CLIENT = { version: '1.0.0', locale: 'en', timezoneOffsetSeconds: 0 }

function clock(start = NOW) {
  const state = { now: start }
  return { state, now: () => state.now }
}

const json = (value, status = 200, headers = {}) =>
  new Response(JSON.stringify(value), { status, headers: { 'content-type': 'application/json', ...headers } })

const CURRENT_BALANCE = {
  included: {
    balance_usd: 72.5,
    allowance_usd: 100,
    period: { from: '2026-09-15T09:30:00Z', until: '2026-10-15T09:30:00Z' },
  },
  purchased: { balance_usd: 25 },
}

const LEGACY_BALANCE = {
  included: {
    session: { remaining_percent: 75, resets_at: '2026-10-01T07:00:00Z' },
    weekly: { remaining_percent: 40, resets_at: '2026-10-05T00:00:00Z' },
  },
  purchased: { balance_usd: 25 },
}

const USAGE = (overrides = {}) => ({
  range: '7d',
  scope: 'self',
  granularity: 'day',
  from: '2026-09-24T00:00:00Z',
  until: '2026-10-01T02:30:00Z',
  totals: {
    request_count: 16,
    usage_usd: 0.0268,
    input_tokens: 116_000,
    cached_input_tokens: 60_000,
    output_tokens: 15_000,
    groups: [
      { model: 'glm-5.3-flash', request_count: 12, usage_usd: 0.0132, input_tokens: 96_000, cached_input_tokens: 60_000, output_tokens: 12_000 },
      { model: 'gpt-oss:120b', request_count: 2, usage_usd: 0.0036, input_tokens: 16_000, cached_input_tokens: 0, output_tokens: 2_000 },
      { model: 'glm-5.3', request_count: 2, usage_usd: 0.01, input_tokens: 4_000, cached_input_tokens: 0, output_tokens: 1_000 },
    ],
  },
  buckets: [],
  ...overrides,
})

/** A route and matching settings tree shaped like DSH's provider directory. */
function ollamaRoute({
  provider = 'ollama', displayName = 'Ollama Cloud', baseURL = 'https://ollama.com/v1',
  defaultBaseURL, apiKeyEnv = 'OLLAMA_API_KEY',
} = {}) {
  const providers = [{
    provider, displayName, settingsNs: 'llm-pi-ai', settingsPath: ['providers', provider],
    ...(defaultBaseURL === undefined ? {} : { defaultBaseURL }),
  }]
  const settings = {
    writable: true, hasDocument: true,
    namespaces: [{
      ns: 'llm-pi-ai',
      value: {
        providers: {
          [provider]: {
            ...(baseURL === undefined ? {} : { baseURL }),
            ...(apiKeyEnv === undefined ? {} : { apiKeyEnv }),
          },
        },
      },
    }],
  }
  return { providers, settings }
}

function credentialService(...values) {
  const refs = []
  let index = 0
  return {
    refs,
    async resolve(ref) {
      refs.push(ref)
      const value = values[Math.min(index, values.length - 1)]
      index += 1
      return value === undefined ? undefined : { value, source: 'file' }
    },
  }
}

/** Minimal HostGateway for account tests: provider directory, settings, and DeepSeek account. */
function makeGateway({ providers = [], settings, credentials, account, fail } = {}) {
  const calls = []
  const peers = []
  const gateway = {
    async call(endpoint, args, peer, signal) {
      calls.push({ endpoint, args: structuredClone(args), hasSignal: signal instanceof AbortSignal })
      const failure = fail?.(endpoint, args)
      if (failure !== undefined) throw failure
      if (endpoint === 'llm/listConfigurableProviders') return providers
      if (endpoint === 'settings/describe') return settings ?? { writable: true, hasDocument: true, namespaces: [] }
      if (endpoint === 'account/getState') return account?.state
      if (endpoint === 'account/getBalance') return account?.balance
      throw new Error(`unexpected gateway endpoint ${endpoint}`)
    },
    openPeer() {
      const peer = { disposed: false, dispose: async () => { peer.disposed = true } }
      peers.push(peer)
      return peer
    },
    ...(credentials === undefined ? {} : { credentials: () => credentials }),
  }
  return { gateway, calls, peers }
}

function scriptedFetch(handler) {
  const calls = []
  const fetchImpl = async (url, init) => {
    const entry = {
      url: String(url),
      method: init?.method,
      headers: new Headers(init?.headers),
      signal: init?.signal,
      body: init?.body,
    }
    calls.push(entry)
    return handler(entry, calls.length)
  }
  return { fetch: fetchImpl, calls }
}

function accountsFor({ providers, settings, credentials, fetch, clock: tick = clock() }) {
  const made = makeGateway({ providers, settings, credentials })
  const accounts = new ProviderAccounts({ gateway: made.gateway, fetch, now: tick.now })
  return { accounts, ...made }
}

const healthyNetwork = () => scriptedFetch(({ url }) =>
  url.endsWith('/api/balance') ? json(CURRENT_BALANCE) : json(USAGE()))

const DEEPSEEK_PROVIDERS = [{
  provider: 'deepseek-official', displayName: 'DeepSeek API', settingsNs: 'llm-deepseek-api-key', settingsPath: [],
}]
const DEEPSEEK_SETTINGS = {
  writable: true, hasDocument: true,
  namespaces: [{ ns: 'llm-deepseek-api-key', value: { apiKeyEnv: 'DEEPSEEK_API_KEY' } }],
}
const DEEPSEEK_LINKS = { usageUrl: 'https://platform.deepseek.com/usage', topUpUrl: 'https://platform.deepseek.com/top_up' }

test('createGateway exposes DSH credentials per operation and tolerates their absence', () => {
  let current
  const ctx = {
    connection: {
      createSharedFetchHandler: () => ({ fetch: async () => Response.json({ result: { ok: true, value: null } }) }),
      createPeer: () => ({ dispose: async () => {} }),
    },
    typertGateway: {
      wireStream: {
        open: async () => (async function* () {})(),
        failure: error => ({ code: 'test/failed', message: String(error) }),
      },
    },
    get: name => name === 'credentials' ? current : undefined,
    inject() {},
    effect() {},
  }
  const gateway = createGateway(ctx)
  assert.equal(gateway.credentials?.(), undefined)
  const service = { resolve: async ref => ({ value: `key-${ref}`, source: 'env' }) }
  current = service
  assert.equal(gateway.credentials?.(), service)
  // Builds that mount credentials as a context property work too.
  const propertyGateway = createGateway({ ...ctx, get: undefined, credentials: service })
  assert.equal(propertyGateway.credentials?.(), service)
})

test('Ollama Cloud maps current included/purchased credits and model usage', async () => {
  const route = ollamaRoute()
  const creds = credentialService('sk-ollama-secret')
  const network = healthyNetwork()
  const { accounts, calls, peers } = accountsFor({
    providers: route.providers, settings: route.settings, credentials: creds, fetch: network.fetch,
  })
  const response = await accounts.get({ provider: 'ollama' })

  assert.equal(response.provider, 'ollama')
  assert.equal(response.name, 'Ollama Cloud')
  assert.equal(response.status, 'ready')
  assert.equal(response.checkedAt, NOW)
  assert.deepEqual(response.capabilities, { tokenUsage: true, balance: true, history: true })
  assert.equal('problem' in response, false)
  assert.equal('usageUrl' in response, false)
  assert.equal('topUpUrl' in response, false)
  assert.deepEqual(response.balance, {
    entries: [
      {
        id: 'included', label: 'Included credits', amount: '72.5', currency: 'USD',
        allowance: '100', from: '2026-09-15T09:30:00Z', until: '2026-10-15T09:30:00Z',
      },
      { id: 'purchased', label: 'Purchased credits', amount: '25', currency: 'USD' },
    ],
  })
  assert.deepEqual(response.usage, {
    range: '7d', from: '2026-09-24T00:00:00Z', until: '2026-10-01T02:30:00Z', requestCount: 16,
    cost: { amount: '0.0268', currency: 'USD' },
    inputTokens: 116_000, cachedInputTokens: 60_000, outputTokens: 15_000,
    models: [
      { name: 'glm-5.3-flash', requestCount: 12, cost: { amount: '0.0132', currency: 'USD' }, inputTokens: 96_000, cachedInputTokens: 60_000, outputTokens: 12_000 },
      { name: 'gpt-oss:120b', requestCount: 2, cost: { amount: '0.0036', currency: 'USD' }, inputTokens: 16_000, cachedInputTokens: 0, outputTokens: 2_000 },
      { name: 'glm-5.3', requestCount: 2, cost: { amount: '0.01', currency: 'USD' }, inputTokens: 4_000, cachedInputTokens: 0, outputTokens: 1_000 },
    ],
  })

  assert.equal(network.calls.length, 2)
  assert.deepEqual(network.calls.map(call => call.url).sort(), [OLLAMA_CLOUD, OLLAMA_USAGE_7D])
  for (const call of network.calls) {
    assert.equal(call.method, 'GET')
    assert.equal(call.headers.get('authorization'), 'Bearer sk-ollama-secret')
    assert.ok(call.signal instanceof AbortSignal)
  }
  assert.deepEqual(creds.refs, ['OLLAMA_API_KEY'])
  assert.ok(calls.some(call => call.endpoint === 'llm/listConfigurableProviders'))
  assert.ok(calls.some(call => call.endpoint === 'settings/describe'))
  assert.ok(peers.length > 0 && peers.every(peer => peer.disposed))
  assert.ok(!JSON.stringify(response).includes('sk-ollama-secret'))
})

test('Ollama Cloud maps legacy session/weekly limits and omits absent optional data', async () => {
  const route = ollamaRoute({ displayName: 'Ollama' })
  const minimalUsage = {
    range: '7d', scope: 'self', granularity: 'day',
    from: '2026-09-24T00:00:00Z', until: '2026-10-01T02:30:00Z',
    totals: { request_count: 0 }, buckets: [],
  }
  const network = scriptedFetch(({ url }) => url.endsWith('/api/balance') ? json(LEGACY_BALANCE) : json(minimalUsage))
  const { accounts } = accountsFor({
    providers: route.providers, settings: route.settings, credentials: credentialService('sk-key'), fetch: network.fetch,
  })
  const response = await accounts.get({ provider: 'ollama' })

  assert.equal(response.status, 'ready')
  assert.equal(response.name, 'Ollama')
  assert.deepEqual(response.balance, {
    entries: [{ id: 'purchased', label: 'Purchased credits', amount: '25', currency: 'USD' }],
    limits: [
      { id: 'session', label: 'Session', remainingPercent: 75, resetsAt: '2026-10-01T07:00:00Z' },
      { id: 'weekly', label: 'Weekly', remainingPercent: 40, resetsAt: '2026-10-05T00:00:00Z' },
    ],
  })
  assert.deepEqual(response.usage, {
    range: '7d', from: '2026-09-24T00:00:00Z', until: '2026-10-01T02:30:00Z', requestCount: 0,
  })
  for (const key of ['cost', 'inputTokens', 'cachedInputTokens', 'outputTokens', 'models']) {
    assert.equal(key in response.usage, false, `${key} should be omitted`)
  }
})

test('Ollama mappers keep partial data and reject unsafe numbers, ranges, and timestamps', () => {
  assert.deepEqual(mapOllamaBalance({ included: { balance_usd: 5 } }), {
    entries: [{ id: 'included', label: 'Included credits', amount: '5', currency: 'USD' }],
  })
  assert.deepEqual(mapOllamaBalance({
    included: { balance_usd: 1e-7, allowance_usd: 0, period: { from: '2026-01-01T00:00:00Z' } },
  }), {
    entries: [{
      id: 'included', label: 'Included credits', amount: '0.0000001', currency: 'USD',
      allowance: '0', from: '2026-01-01T00:00:00Z',
    }],
  })
  assert.deepEqual(mapOllamaBalance({ included: { session: { remaining_percent: 100 } } }), {
    limits: [{ id: 'session', label: 'Session', remainingPercent: 100 }],
  })
  assert.deepEqual(mapOllamaBalance({ included: { balance_usd: 0 }, purchased: { balance_usd: 0 } }), {
    entries: [
      { id: 'included', label: 'Included credits', amount: '0', currency: 'USD' },
      { id: 'purchased', label: 'Purchased credits', amount: '0', currency: 'USD' },
    ],
  })

  for (const bad of [
    null,
    [],
    {},
    { included: null },
    { included: { balance_usd: Number.NaN } },
    { included: { balance_usd: Number.POSITIVE_INFINITY } },
    { included: { balance_usd: -1 } },
    { included: { balance_usd: '5' } },
    { included: { allowance_usd: 5 } },
    { included: { balance_usd: 5, allowance_usd: -1 } },
    { included: { balance_usd: 5, period: 'soon' } },
    { included: { balance_usd: 5, period: { from: 'not-a-date', until: '2026-01-01T00:00:00Z' } } },
    { included: { balance_usd: 5, period: { from: '2026-02-31T00:00:00Z', until: '2026-03-01T00:00:00Z' } } },
    { included: { session: { remaining_percent: 101, resets_at: '2026-10-01T07:00:00Z' } } },
    { included: { session: { remaining_percent: 50, resets_at: 123 } } },
    { purchased: { balance_usd: -0.01 } },
    { purchased: {} },
  ]) {
    assert.throws(() => mapOllamaBalance(bad), /malformed/, JSON.stringify(bad))
  }

  const partial = {
    range: '7d', from: '2026-09-24T00:00:00Z', until: '2026-10-01T02:30:00Z',
    totals: { request_count: 3, groups: [{ model: 'model-a', request_count: 2 }] },
  }
  assert.deepEqual(mapOllamaUsage(partial, '7d'), {
    range: '7d', from: '2026-09-24T00:00:00Z', until: '2026-10-01T02:30:00Z', requestCount: 3,
    models: [{ name: 'model-a', requestCount: 2 }],
  })
  assert.deepEqual(mapOllamaUsage({ ...partial, totals: { request_count: 0, groups: [] } }, '7d'), {
    range: '7d', from: '2026-09-24T00:00:00Z', until: '2026-10-01T02:30:00Z', requestCount: 0, models: [],
  })
  assert.deepEqual(mapOllamaUsage({
    range: '24h', from: '2026-09-30T02:00:00Z', until: '2026-10-01T02:30:00Z',
    totals: { request_count: 1, usage_usd: 0, input_tokens: 0, cached_input_tokens: 0, output_tokens: 0 },
  }, '24h'), {
    range: '24h', from: '2026-09-30T02:00:00Z', until: '2026-10-01T02:30:00Z', requestCount: 1,
    cost: { amount: '0', currency: 'USD' }, inputTokens: 0, cachedInputTokens: 0, outputTokens: 0,
  })

  for (const bad of [
    null,
    { ...USAGE(), range: '24h' },
    { ...USAGE(), from: 'yesterday' },
    { ...USAGE(), until: '' },
    { ...USAGE(), totals: null },
    { ...USAGE(), totals: { ...USAGE().totals, request_count: -1 } },
    { ...USAGE(), totals: { ...USAGE().totals, request_count: 1.5 } },
    { ...USAGE(), totals: { ...USAGE().totals, request_count: Number.MAX_SAFE_INTEGER + 1 } },
    { ...USAGE(), totals: { ...USAGE().totals, usage_usd: -0.1 } },
    { ...USAGE(), totals: { ...USAGE().totals, input_tokens: 1.2 } },
    { ...USAGE(), totals: { ...USAGE().totals, output_tokens: Number.NaN } },
    { ...USAGE(), totals: { ...USAGE().totals, groups: [{ request_count: 1 }] } },
    { ...USAGE(), totals: { ...USAGE().totals, groups: [{ model: 'x', request_count: -1 }] } },
    { ...USAGE(), totals: { ...USAGE().totals, groups: {} } },
  ]) {
    assert.throws(() => mapOllamaUsage(bad, '7d'), /malformed/, JSON.stringify(bad))
  }
})

test('local Ollama returns unsupported for balance and history without network or key lookup', async () => {
  for (const baseURL of [
    'http://localhost:11434', 'http://localhost:11434/v1', 'http://127.0.0.1:11434/v1',
    'http://[::1]:11434/v1', 'https://localhost:11434',
  ]) {
    const route = ollamaRoute({ displayName: 'Ollama (local)', baseURL })
    const creds = credentialService('sk-never-used')
    const network = scriptedFetch(() => { throw new Error('network must not be called') })
    const { accounts, calls } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: creds, fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'ollama' })
    assert.equal(response.status, 'unsupported', baseURL)
    assert.equal(response.name, 'Ollama (local)')
    assert.equal(response.checkedAt, NOW)
    assert.deepEqual(response.capabilities, { tokenUsage: true, balance: false, history: false })
    assert.equal(response.problem, `Ollama on this ${COMPUTER} does not provide account usage or balance.`)
    assert.equal('balance' in response, false)
    assert.equal('usage' in response, false)
    assert.equal(network.calls.length, 0)
    assert.deepEqual(creds.refs, [])
    assert.equal(calls.some(call => call.endpoint.startsWith('account/')), false)
  }

  // A custom id aimed at Ollama's default local port is not mistaken for the cloud.
  const route = ollamaRoute({ provider: 'my-local', displayName: 'My Local', baseURL: 'http://192.168.1.5:11434/v1' })
  const network = scriptedFetch(() => { throw new Error('network must not be called') })
  const { accounts } = accountsFor({
    providers: route.providers, settings: route.settings, credentials: credentialService('sk-never'), fetch: network.fetch,
  })
  const response = await accounts.get({ provider: 'my-local' })
  assert.equal(response.status, 'unsupported')
  assert.equal(response.problem, `Ollama on this ${COMPUTER} does not provide account usage or balance.`)
  assert.equal(network.calls.length, 0)
})

test('Ollama Cloud is selected by endpoint hostname as well as by provider id', async () => {
  // A custom id routed to ollama.com.
  {
    const route = ollamaRoute({
      provider: 'router', displayName: 'Router', baseURL: 'https://ollama.com/v1', apiKeyEnv: 'ROUTER_KEY',
    })
    const creds = credentialService('sk-router')
    const network = healthyNetwork()
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: creds, fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'router' })
    assert.equal(response.status, 'ready')
    assert.equal(response.name, 'Router')
    assert.equal(network.calls.length, 2)
    assert.deepEqual(creds.refs, ['ROUTER_KEY'])
    assert.ok(network.calls.every(call => call.url.startsWith('https://ollama.com/api/')))
    assert.equal(network.calls[0].headers.get('authorization'), 'Bearer sk-router')
  }
  // An ollama-id route with no baseURL uses the item's defaultBaseURL.
  {
    const route = ollamaRoute({
      provider: 'ollama-cloud', displayName: 'Ollama Cloud', baseURL: undefined, defaultBaseURL: 'https://ollama.com',
    })
    const network = healthyNetwork()
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: credentialService('sk-default'), fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'ollama-cloud' })
    assert.equal(response.status, 'ready')
    assert.equal(network.calls.length, 2)
  }
  // An ollama id with no configured endpoint still targets the fixed cloud endpoints.
  {
    const route = ollamaRoute({ provider: 'ollama', displayName: 'Ollama Cloud', baseURL: undefined })
    const network = healthyNetwork()
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: credentialService('sk-id'), fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'ollama' })
    assert.equal(response.status, 'ready')
    assert.equal(network.calls.length, 2)
  }
})

test('unknown custom and unlisted providers are unsupported without probing', async () => {
  const provider = 'custom-openai'
  const providers = [{
    provider, displayName: 'Custom OpenAI', settingsNs: 'llm-pi-ai', settingsPath: ['providers', provider],
  }]
  const settings = {
    writable: true, hasDocument: true,
    namespaces: [{
      ns: 'llm-pi-ai',
      value: { providers: { [provider]: { baseURL: 'https://api.example.com/v1', apiKeyEnv: 'CUSTOM_KEY' } } },
    }],
  }
  {
    const creds = credentialService('sk-custom')
    const network = scriptedFetch(() => { throw new Error('network must not be called') })
    const { accounts, calls } = accountsFor({ providers, settings, credentials: creds, fetch: network.fetch })
    const response = await accounts.get({ provider })
    assert.equal(response.status, 'unsupported')
    assert.equal(response.name, 'Custom OpenAI')
    assert.equal(response.checkedAt, NOW)
    assert.deepEqual(response.capabilities, { tokenUsage: true, balance: false, history: false })
    assert.equal(response.problem, UNKNOWN_PROBLEM)
    assert.equal(network.calls.length, 0)
    assert.deepEqual(creds.refs, [])
    assert.equal(calls.some(call => call.endpoint.startsWith('account/')), false)
  }
  {
    const network = scriptedFetch(() => { throw new Error('network must not be called') })
    const { accounts } = accountsFor({ providers: [], settings: undefined, fetch: network.fetch })
    const response = await accounts.get({ provider: 'mystery' })
    assert.equal(response.status, 'unsupported')
    assert.equal(response.name, 'mystery')
    assert.equal(response.problem, UNKNOWN_PROBLEM)
    assert.equal(network.calls.length, 0)
  }
})

test('Ollama Cloud without a resolvable key is unavailable, credentials resolve per operation, and absent credentials degrade safely', async () => {
  const route = ollamaRoute()
  const creds = credentialService(undefined, 'sk-late-key')
  const network = healthyNetwork()
  const { accounts } = accountsFor({
    providers: route.providers, settings: route.settings, credentials: creds, fetch: network.fetch,
  })
  const first = await accounts.get({ provider: 'ollama' })
  assert.equal(first.status, 'unavailable')
  assert.equal(first.problem, 'Add an Ollama API key in Models and Keys.')
  assert.equal(first.checkedAt, NOW)
  assert.deepEqual(first.capabilities, { tokenUsage: true, balance: true, history: true })
  assert.equal('balance' in first, false)
  assert.equal('usage' in first, false)
  assert.equal(network.calls.length, 0)
  assert.deepEqual(creds.refs, ['OLLAMA_API_KEY'])

  // A missing key is local configuration, not remote data: it is not cached, so the next
  // check re-resolves the key for that operation and succeeds once a key exists.
  const second = await accounts.get({ provider: 'ollama' })
  assert.equal(second.status, 'ready')
  assert.equal(network.calls.length, 2)
  assert.deepEqual(creds.refs, ['OLLAMA_API_KEY', 'OLLAMA_API_KEY'])
  assert.ok(network.calls.every(call => call.headers.get('authorization') === 'Bearer sk-late-key'))

  // DSH without a credentials service behaves like a missing key, never an exception.
  const noCredentials = makeGateway({ providers: route.providers, settings: route.settings })
  const network2 = scriptedFetch(() => { throw new Error('network must not be called') })
  const accounts2 = new ProviderAccounts({ gateway: noCredentials.gateway, fetch: network2.fetch, now: () => NOW })
  const third = await accounts2.get({ provider: 'ollama' })
  assert.equal(third.status, 'unavailable')
  assert.equal(third.problem, 'Add an Ollama API key in Models and Keys.')
  assert.equal(network2.calls.length, 0)
})

test('Ollama Cloud reports safe problems for 401, 403, 503, and other HTTP failures', async () => {
  const body = '{"error":"raw-response-secret"}'
  for (const [status, pattern] of [[401, /HTTP 401/], [403, /HTTP 403/], [503, /HTTP 503/], [500, /HTTP 500/]]) {
    const route = ollamaRoute()
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings,
      credentials: credentialService('sk-status-secret'), fetch: scriptedFetch(() =>
        new Response(body, { status, headers: { 'content-type': 'application/json' } })).fetch,
    })
    const response = await accounts.get({ provider: 'ollama' })
    assert.equal(response.status, 'unavailable', `status ${status}`)
    assert.match(response.problem, pattern)
    assert.equal(response.problem.includes('raw-response-secret'), false)
    assert.equal(response.problem.includes('sk-status-secret'), false)
    assert.equal('balance' in response, false)
    assert.equal('usage' in response, false)
    assert.equal('usageUrl' in response, false)
    assert.equal('topUpUrl' in response, false)
    assert.ok(!JSON.stringify(response).includes('raw-response-secret'))
  }
})

test('a partial Ollama Cloud failure keeps the successful part and names the failed part', async () => {
  const route = ollamaRoute()
  // Balance succeeds, usage returns 503.
  {
    const network = scriptedFetch(({ url }) =>
      url.endsWith('/api/balance') ? json(CURRENT_BALANCE) : new Response('{"error":"raw-usage-secret"}', { status: 503 }))
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: credentialService('sk-partial'), fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'ollama' })
    assert.equal(response.status, 'ready')
    assert.ok(response.balance !== undefined)
    assert.equal('usage' in response, false)
    assert.match(response.problem, /^Usage history is unavailable\./)
    assert.match(response.problem, /HTTP 503/)
    assert.equal(JSON.stringify(response).includes('raw-usage-secret'), false)
  }
  // Usage succeeds, balance returns 500.
  {
    const network = scriptedFetch(({ url }) =>
      url.endsWith('/api/balance') ? new Response('{"error":"raw-balance-secret"}', { status: 500 }) : json(USAGE()))
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: credentialService('sk-partial'), fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'ollama' })
    assert.equal(response.status, 'ready')
    assert.equal('balance' in response, false)
    assert.ok(response.usage !== undefined)
    assert.match(response.problem, /^Balance is unavailable\./)
    assert.match(response.problem, /HTTP 500/)
    assert.equal(JSON.stringify(response).includes('raw-balance-secret'), false)
  }
  // Both fail with different reasons: unavailable, and both parts are named.
  {
    const network = scriptedFetch(({ url }) =>
      url.endsWith('/api/balance') ? new Response('{}', { status: 401 }) : new Response('{}', { status: 503 }))
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: credentialService('sk-partial'), fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'ollama' })
    assert.equal(response.status, 'unavailable')
    assert.match(response.problem, /Balance is unavailable\./)
    assert.match(response.problem, /Usage history is unavailable\./)
    assert.equal('balance' in response, false)
    assert.equal('usage' in response, false)
  }
})

test('429 Retry-After blocks refresh and avoids hammering until the delay passes', async () => {
  const tick = clock()
  const route = ollamaRoute()
  let limited = true
  const network = scriptedFetch(({ url }) => {
    if (limited) return new Response('{"error":"raw-rate-secret"}', { status: 429, headers: { 'retry-after': '30' } })
    return url.endsWith('/api/balance') ? json(CURRENT_BALANCE) : json(USAGE())
  })
  const { accounts } = accountsFor({
    providers: route.providers, settings: route.settings,
    credentials: credentialService('sk-rate'), fetch: network.fetch, clock: tick,
  })
  const first = await accounts.get({ provider: 'ollama' })
  assert.equal(first.status, 'unavailable')
  assert.match(first.problem, /rate limiting/)
  assert.match(first.problem, /30 seconds/)
  assert.equal(first.problem.includes('raw-rate-secret'), false)
  assert.equal(network.calls.length, 2)

  // refresh=true during the retry delay returns the cached result without touching the network.
  const blocked = await accounts.get({ provider: 'ollama', refresh: true })
  assert.deepEqual(blocked, first)
  assert.equal(network.calls.length, 2)

  // The cooldown is provider-wide: another range is also answered locally while it lasts.
  const otherRange = await accounts.get({ provider: 'ollama', range: '24h', refresh: true })
  assert.equal(otherRange.status, 'unavailable')
  assert.match(otherRange.problem, /rate limiting/)
  assert.match(otherRange.problem, /30 seconds/)
  assert.equal(network.calls.length, 2)

  // Once Retry-After has passed, a refresh retries both endpoints.
  tick.state.now += 30_001
  limited = false
  const recovered = await accounts.get({ provider: 'ollama', refresh: true })
  assert.equal(recovered.status, 'ready')
  assert.equal(recovered.checkedAt, NOW + 30_001)
  assert.equal(network.calls.length, 4)
})

test('a 429 during refresh keeps the successful part and blocks further refreshes', async () => {
  const tick = clock()
  const route = ollamaRoute()
  let balanceLimited = false
  const network = scriptedFetch(({ url }) => {
    if (url.endsWith('/api/balance') && balanceLimited) {
      return new Response('{}', { status: 429, headers: { 'retry-after': '45' } })
    }
    return url.endsWith('/api/balance') ? json(CURRENT_BALANCE) : json(USAGE())
  })
  const { accounts } = accountsFor({
    providers: route.providers, settings: route.settings,
    credentials: credentialService('sk-rate2'), fetch: network.fetch, clock: tick,
  })
  const healthy = await accounts.get({ provider: 'ollama' })
  assert.equal(healthy.status, 'ready')
  assert.equal(network.calls.length, 2)

  tick.state.now += 1_000
  balanceLimited = true
  const partial = await accounts.get({ provider: 'ollama', refresh: true })
  assert.equal(partial.status, 'ready')
  assert.equal('balance' in partial, false)
  assert.ok(partial.usage !== undefined)
  assert.match(partial.problem, /^Balance is unavailable\./)
  assert.match(partial.problem, /45 seconds/)
  assert.equal(network.calls.length, 4)

  // Refresh during the cooldown returns the partial result and does not fetch again.
  const blocked = await accounts.get({ provider: 'ollama', refresh: true })
  assert.deepEqual(blocked, partial)
  assert.equal(network.calls.length, 4)

  tick.state.now += 45_001
  balanceLimited = false
  const recovered = await accounts.get({ provider: 'ollama', refresh: true })
  assert.equal(recovered.status, 'ready')
  assert.ok(recovered.balance !== undefined)
  assert.equal('problem' in recovered, false)
  assert.equal(network.calls.length, 6)
})

test('429 without Retry-After uses a conservative cooldown', async () => {
  const route = ollamaRoute()
  const network = scriptedFetch(() => new Response('{}', { status: 429 }))
  const { accounts } = accountsFor({
    providers: route.providers, settings: route.settings, credentials: credentialService('sk-rate3'), fetch: network.fetch,
  })
  const first = await accounts.get({ provider: 'ollama' })
  assert.equal(first.status, 'unavailable')
  assert.match(first.problem, /60 seconds/)
  assert.equal(network.calls.length, 2)
  const blocked = await accounts.get({ provider: 'ollama', refresh: true })
  assert.deepEqual(blocked, first)
  assert.equal(network.calls.length, 2)
})

test('malformed, oversized, and timed-out Ollama Cloud responses become safe unavailable states', async () => {
  const route = ollamaRoute()
  // Malformed JSON on both endpoints.
  {
    const network = scriptedFetch(() => new Response('{"included":', { status: 200 }))
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: credentialService('sk-bad'), fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'ollama' })
    assert.equal(response.status, 'unavailable')
    assert.match(response.problem, /unexpected response/)
    assert.equal('balance' in response, false)
    assert.equal('usage' in response, false)
    assert.equal(network.calls.length, 2)
  }
  // Structurally invalid payloads (negative amounts and an invalid timestamp).
  {
    const network = scriptedFetch(({ url }) => url.endsWith('/api/balance')
      ? json({ included: { balance_usd: -1 }, purchased: { balance_usd: 1 } })
      : json({ ...USAGE(), from: 'yesterday', totals: { ...USAGE().totals, usage_usd: -0.1 } }))
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: credentialService('sk-bad'), fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'ollama' })
    assert.equal(response.status, 'unavailable')
    assert.match(response.problem, /unexpected response/)
    assert.equal('balance' in response, false)
    assert.equal('usage' in response, false)
  }
  // Oversized response body (over 1 MiB) on both endpoints.
  {
    const oversized = 'x'.repeat(1_048_577)
    const network = scriptedFetch(() => new Response(oversized, { status: 200 }))
    const { accounts } = accountsFor({
      providers: route.providers, settings: route.settings, credentials: credentialService('sk-big'), fetch: network.fetch,
    })
    const response = await accounts.get({ provider: 'ollama' })
    assert.equal(response.status, 'unavailable')
    assert.match(response.problem, /unexpectedly large/)
    assert.equal('balance' in response, false)
    assert.equal('usage' in response, false)
    assert.equal(network.calls.length, 2)
  }
  // A hanging endpoint is bounded by the configured timeout (25 ms here, 8 s by default).
  {
    const network = scriptedFetch(() => new Promise(() => {}))
    const { gateway } = makeGateway({
      providers: route.providers, settings: route.settings, credentials: credentialService('sk-slow'),
    })
    const started = Date.now()
    const response = await new ProviderAccounts({
      gateway,
      fetch: network.fetch, now: () => NOW, timeoutMs: 25,
    }).get({ provider: 'ollama' })
    assert.equal(response.status, 'unavailable')
    assert.match(response.problem, /did not respond in time/)
    assert.ok(Date.now() - started < 2_000)
    assert.equal(network.calls.length, 2)
  }
})

test('results are cached per provider and range for 60s, and refresh bypasses the cache', async () => {
  const tick = clock()
  const route = ollamaRoute()
  const creds = credentialService('sk-first', 'sk-second')
  const network = scriptedFetch(({ url }) => {
    const parsed = new URL(url)
    if (parsed.pathname === '/api/balance') return json(CURRENT_BALANCE)
    const range = parsed.searchParams.get('range')
    return json(USAGE({ range }))
  })
  const { accounts, calls } = accountsFor({
    providers: route.providers, settings: route.settings, credentials: creds, fetch: network.fetch, clock: tick,
  })
  const first = await accounts.get({ provider: 'ollama' })
  assert.equal(first.status, 'ready')
  assert.equal(first.usage.range, '7d')
  assert.equal(network.calls.length, 2)
  assert.equal(creds.refs.length, 1)
  const routeCalls = calls.length

  // A cache hit skips route resolution, key resolution, and the network.
  const cached = await accounts.get({ provider: 'ollama' })
  assert.deepEqual(cached, first)
  assert.equal(network.calls.length, 2)
  assert.equal(calls.length, routeCalls)
  assert.equal(creds.refs.length, 1)

  // Each range is cached separately and hits the exact usage URL for that range.
  const day = await accounts.get({ provider: 'ollama', range: '24h' })
  assert.equal(day.status, 'ready')
  assert.equal(day.usage.range, '24h')
  assert.equal(network.calls.length, 4)
  assert.deepEqual(network.calls.slice(2).map(call => call.url).sort(), [
    'https://ollama.com/api/balance',
    'https://ollama.com/api/usage?range=24h&group_by=model',
  ])
  const dayAgain = await accounts.get({ provider: 'ollama', range: '24h' })
  assert.deepEqual(dayAgain, day)
  assert.equal(network.calls.length, 4)

  // refresh=true bypasses the cache and re-resolves the key for the operation.
  const refreshed = await accounts.get({ provider: 'ollama', refresh: true })
  assert.equal(refreshed.status, 'ready')
  assert.equal(refreshed.checkedAt, NOW)
  assert.equal(network.calls.length, 6)
  assert.equal(creds.refs.length, 3)
  assert.ok(network.calls.slice(4).every(call => call.headers.get('authorization') === 'Bearer sk-second'))
  assert.equal(JSON.stringify(refreshed).includes('sk-first'), false)
  assert.equal(JSON.stringify(refreshed).includes('sk-second'), false)

  // After 60 s even a non-refresh call re-checks.
  tick.state.now += 60_001
  const expired = await accounts.get({ provider: 'ollama' })
  assert.equal(expired.status, 'ready')
  assert.equal(expired.checkedAt, NOW + 60_001)
  assert.equal(network.calls.length, 8)
})

test('DeepSeek account state and wallets map through the gateway without direct network calls', async () => {
  const state = { status: 'credential-stored', links: DEEPSEEK_LINKS, attempt: null }
  const balance = {
    status: 'ready',
    value: [{ balance: '12.30', currency: 'CNY' }],
    bonusWallets: [{ balance: '0.50', currency: 'CNY' }],
  }
  const { gateway, calls, peers } = makeGateway({
    providers: DEEPSEEK_PROVIDERS, settings: DEEPSEEK_SETTINGS, account: { state, balance },
  })
  const network = scriptedFetch(() => { throw new Error('DeepSeek must not use direct fetch') })
  const accounts = new ProviderAccounts({ gateway, fetch: network.fetch, now: () => NOW })

  for (const provider of ['deepseek-official', 'deepseek', 'deepseek-account']) {
    const response = await accounts.get({ provider })
    assert.equal(response.provider, provider)
    assert.equal(response.status, 'ready')
    assert.equal(response.checkedAt, NOW)
    assert.deepEqual(response.capabilities, { tokenUsage: true, balance: true, history: false })
    assert.equal(response.usageUrl, DEEPSEEK_LINKS.usageUrl)
    assert.equal(response.topUpUrl, DEEPSEEK_LINKS.topUpUrl)
    assert.deepEqual(response.balance, {
      entries: [
        { id: 'recharge', label: 'Balance', amount: '12.30', currency: 'CNY' },
        { id: 'bonus', label: 'Bonus', amount: '0.50', currency: 'CNY' },
      ],
    })
    assert.equal('usage' in response, false)
    assert.equal('problem' in response, false)
  }
  assert.equal(network.calls.length, 0)

  // The official route's display name wins; other ids fall back to a sensible name and alias match.
  const official = await accounts.get({ provider: 'deepseek-official' })
  assert.equal(official.name, 'DeepSeek API')
  const accountAlias = await accounts.get({ provider: 'deepseek-account' })
  assert.equal(accountAlias.name, 'DeepSeek Account')

  const accountCalls = calls.filter(call => call.endpoint === 'account/getState' || call.endpoint === 'account/getBalance')
  assert.equal(accountCalls.filter(call => call.endpoint === 'account/getState').length, 3)
  const balanceCalls = accountCalls.filter(call => call.endpoint === 'account/getBalance')
  assert.equal(balanceCalls.length, 3)
  for (const call of balanceCalls) {
    assert.deepEqual(call.args, { client: DEEPSEEK_CLIENT })
    assert.equal(call.hasSignal, true)
  }
  assert.ok(peers.length > 0 && peers.every(peer => peer.disposed))
})

test('DeepSeek routes are selected by id or API host and cache separately from Ollama', async () => {
  const provider = 'my-deepseek'
  const providers = [{
    provider, displayName: 'My DeepSeek', settingsNs: 'llm-pi-ai', settingsPath: ['providers', provider],
  }]
  const settings = {
    writable: true, hasDocument: true,
    namespaces: [{
      ns: 'llm-pi-ai',
      value: { providers: { [provider]: { baseURL: 'https://api.deepseek.com/v1', apiKeyEnv: 'DEEPSEEK_API_KEY' } } },
    }],
  }
  const state = { status: 'credential-stored', links: DEEPSEEK_LINKS, attempt: null }
  const balance = { status: 'ready', value: [{ balance: '3.00', currency: 'USD' }], bonusWallets: [] }
  const { gateway, calls } = makeGateway({ providers, settings, account: { state, balance } })
  const network = scriptedFetch(() => { throw new Error('no direct fetch') })
  const accounts = new ProviderAccounts({ gateway, fetch: network.fetch, now: () => NOW })
  const first = await accounts.get({ provider })
  assert.equal(first.status, 'ready')
  assert.equal(first.name, 'My DeepSeek')
  assert.deepEqual(first.balance, {
    entries: [{ id: 'recharge', label: 'Balance', amount: '3.00', currency: 'USD' }],
  })
  assert.equal(network.calls.length, 0)
  const stateCalls = calls.filter(call => call.endpoint === 'account/getState').length
  const cached = await accounts.get({ provider })
  assert.deepEqual(cached, first)
  assert.equal(calls.filter(call => call.endpoint === 'account/getState').length, stateCalls)
  await accounts.get({ provider, refresh: true })
  assert.equal(calls.filter(call => call.endpoint === 'account/getState').length, stateCalls + 1)
})

test('DeepSeek signed-out, failed, and malformed balances are safe and never expose gateway details', async () => {
  const base = { providers: DEEPSEEK_PROVIDERS, settings: DEEPSEEK_SETTINGS }
  // Signed out: no balance query, links kept, safe sign-in problem.
  {
    const { gateway, calls } = makeGateway({
      ...base,
      account: { state: { status: 'signed-out', links: DEEPSEEK_LINKS, attempt: null }, balance: { status: 'ready', value: [], bonusWallets: [] } },
    })
    const accounts = new ProviderAccounts({ gateway, fetch: scriptedFetch(() => { throw new Error('no fetch') }).fetch, now: () => NOW })
    const response = await accounts.get({ provider: 'deepseek-official' })
    assert.equal(response.status, 'unavailable')
    assert.equal(response.problem, `Sign in to DeepSeek on your ${COMPUTER}.`)
    assert.equal('balance' in response, false)
    assert.equal(response.usageUrl, DEEPSEEK_LINKS.usageUrl)
    assert.equal(response.topUpUrl, DEEPSEEK_LINKS.topUpUrl)
    assert.equal(calls.filter(call => call.endpoint === 'account/getBalance').length, 0)
  }
  // Balance query reports failed.
  {
    const { gateway } = makeGateway({
      ...base,
      account: { state: { status: 'credential-stored', links: DEEPSEEK_LINKS, attempt: null }, balance: { status: 'failed' } },
    })
    const accounts = new ProviderAccounts({ gateway, fetch: scriptedFetch(() => { throw new Error('no fetch') }).fetch, now: () => NOW })
    const response = await accounts.get({ provider: 'deepseek-official' })
    assert.equal(response.status, 'unavailable')
    assert.match(response.problem, /DeepSeek balance/)
    assert.equal('balance' in response, false)
    assert.equal(response.usageUrl, DEEPSEEK_LINKS.usageUrl)
  }
  // A gateway error message carrying sensitive text never reaches the phone.
  {
    const { gateway } = makeGateway({
      ...base,
      fail: endpoint => endpoint === 'account/getBalance'
        ? Object.assign(new Error('secret-gateway-body sk-leak'), { code: 'gateway/internal' })
        : undefined,
      account: { state: { status: 'credential-stored', links: DEEPSEEK_LINKS, attempt: null } },
    })
    const accounts = new ProviderAccounts({ gateway, fetch: scriptedFetch(() => { throw new Error('no fetch') }).fetch, now: () => NOW })
    const response = await accounts.get({ provider: 'deepseek-official' })
    assert.equal(response.status, 'unavailable')
    assert.match(response.problem, /DeepSeek balance/)
    assert.equal(JSON.stringify(response).includes('secret-gateway-body'), false)
    assert.equal(JSON.stringify(response).includes('sk-leak'), false)
  }
  // getState throwing is reported safely too.
  {
    const { gateway } = makeGateway({
      ...base, fail: endpoint => endpoint === 'account/getState' ? new Error('raw-state-secret') : undefined,
    })
    const accounts = new ProviderAccounts({ gateway, fetch: scriptedFetch(() => { throw new Error('no fetch') }).fetch, now: () => NOW })
    const response = await accounts.get({ provider: 'deepseek-official' })
    assert.equal(response.status, 'unavailable')
    assert.match(response.problem, /DeepSeek account/)
    assert.equal(JSON.stringify(response).includes('raw-state-secret'), false)
  }
  // Non-HTTPS links are omitted; empty bonus wallets are omitted from entries.
  {
    const { gateway } = makeGateway({
      ...base,
      account: {
        state: { status: 'credential-stored', links: { usageUrl: 'http://insecure.example/usage', topUpUrl: 'javascript:alert(1)' }, attempt: null },
        balance: { status: 'ready', value: [{ balance: '0', currency: 'USD' }], bonusWallets: [] },
      },
    })
    const accounts = new ProviderAccounts({ gateway, fetch: scriptedFetch(() => { throw new Error('no fetch') }).fetch, now: () => NOW })
    const response = await accounts.get({ provider: 'deepseek-official' })
    assert.equal(response.status, 'ready')
    assert.equal('usageUrl' in response, false)
    assert.equal('topUpUrl' in response, false)
    assert.deepEqual(response.balance, {
      entries: [{ id: 'recharge', label: 'Balance', amount: '0', currency: 'USD' }],
    })
  }
  // Malformed wallet amounts fail the balance part safely.
  {
    const { gateway } = makeGateway({
      ...base,
      account: {
        state: { status: 'credential-stored', links: DEEPSEEK_LINKS, attempt: null },
        balance: { status: 'ready', value: [{ balance: '1e3', currency: 'USD' }], bonusWallets: [] },
      },
    })
    const accounts = new ProviderAccounts({ gateway, fetch: scriptedFetch(() => { throw new Error('no fetch') }).fetch, now: () => NOW })
    const response = await accounts.get({ provider: 'deepseek-official' })
    assert.equal(response.status, 'unavailable')
    assert.match(response.problem, /DeepSeek balance/)
    assert.equal('balance' in response, false)
  }
})

test('DeepSeek ready with no wallets has empty entries; malformed provider input is rejected', async () => {
  const { gateway } = makeGateway({
    providers: DEEPSEEK_PROVIDERS, settings: DEEPSEEK_SETTINGS,
    account: {
      state: { status: 'credential-stored', links: DEEPSEEK_LINKS, attempt: null },
      balance: { status: 'ready', value: [], bonusWallets: [] },
    },
  })
  const accounts = new ProviderAccounts({ gateway, fetch: scriptedFetch(() => { throw new Error('no fetch') }).fetch, now: () => NOW })
  const response = await accounts.get({ provider: 'deepseek-official' })
  assert.equal(response.status, 'ready')
  assert.deepEqual(response.balance, { entries: [] })

  for (const bad of [undefined, null, {}, { provider: '' }, { provider: '   ' }, { provider: 42 }]) {
    await assert.rejects(accounts.get(bad), error => error.failure?.code === 'bridge/invalid')
  }
  await assert.rejects(accounts.get({ provider: 'deepseek-official', range: '1y' }), error => error.failure?.code === 'bridge/invalid')
  await assert.rejects(accounts.get({ provider: 'deepseek-official', range: 7 }), error => error.failure?.code === 'bridge/invalid')
  await assert.rejects(accounts.get({ provider: 'deepseek-official', refresh: 'yes' }), error => error.failure?.code === 'bridge/invalid')
})

const NINE_ROUTER = ollamaRoute({
  provider: 'nine-router', displayName: '9Router', baseURL: 'https://9router.example.com/v1', apiKeyEnv: 'NINE_ROUTER_API_KEY',
})
const NINE_ROUTER_MODELS = { data: [{ id: 'ollama/hy4' }, { id: 'cc/claude-opus-5-6' }, { id: 'cc/claude-haiku-5-5' }, { id: 'cc/claude-haiku-4-5' }] }
const CLAUDE_LIMITS = {
  'anthropic-ratelimit-unified-5h-utilization': '0.11', 'anthropic-ratelimit-unified-5h-reset': '1800010800',
  'anthropic-ratelimit-unified-7d-utilization': '0.035', 'anthropic-ratelimit-unified-7d-reset': '1800600000',
}

/** 9Router answering its model list, and `reply()` for the message that carries the limits. */
const nineRouter = (reply, models = NINE_ROUTER_MODELS) => scriptedFetch(({ url }) => url.endsWith('/models') ? json(models) : reply())

test('9Router shows the Claude limits that come with a one-token message, and asks again only after five minutes', async () => {
  const tick = clock()
  const creds = credentialService('sk-9router-secret')
  const network = nineRouter(() => json({ choices: [] }, 200, CLAUDE_LIMITS))
  const { accounts } = accountsFor({ ...NINE_ROUTER, credentials: creds, fetch: network.fetch, clock: tick })
  assert.deepEqual(await accounts.get({ provider: 'nine-router' }), {
    provider: 'nine-router', name: '9Router', status: 'ready', checkedAt: NOW,
    capabilities: { tokenUsage: true, balance: true, history: false },
    balance: {
      limits: [
        { id: 'session', label: 'Claude session', remainingPercent: 89, resetsAt: '2027-01-15T11:00:00.000Z' },
        { id: 'weekly', label: 'Claude weekly', remainingPercent: 96.5, resetsAt: '2027-01-22T06:40:00.000Z' },
      ],
    },
  })
  assert.deepEqual(network.calls.map(call => `${call.method} ${call.url}`), [
    'GET https://9router.example.com/v1/models', 'POST https://9router.example.com/v1/chat/completions',
  ])
  assert.ok(network.calls.every(call => call.headers.get('authorization') === 'Bearer sk-9router-secret'))
  const message = JSON.parse(network.calls[1].body)
  assert.equal(message.model, 'cc/claude-haiku-5-5')
  assert.equal(message.max_tokens, 1)
  assert.deepEqual(creds.refs, ['NINE_ROUTER_API_KEY'])

  // Each check spends a little of the allowance it reports, so only Refresh asks sooner.
  tick.state.now += 299_000
  await accounts.get({ provider: 'nine-router' })
  assert.equal(network.calls.length, 2)
  await accounts.get({ provider: 'nine-router', refresh: true })
  assert.equal(network.calls.length, 4)
  tick.state.now += 300_001
  await accounts.get({ provider: 'nine-router' })
  assert.equal(network.calls.length, 6)
})

test('9Router keeps showing a used-up Claude limit until it resets', async () => {
  const tick = clock()
  // The first refusal passes Claude's headers on; after that 9Router refuses by itself, without them.
  let limits = { ...CLAUDE_LIMITS, 'anthropic-ratelimit-unified-5h-utilization': '1.02' }
  const network = nineRouter(() => json({ error: { message: 'raw-router-secret' } }, 503, { 'retry-after': '10800', ...limits }))
  const { accounts } = accountsFor({ ...NINE_ROUTER, credentials: credentialService('sk-9r'), fetch: network.fetch, clock: tick })
  const usedUp = await accounts.get({ provider: 'nine-router' })
  assert.equal(usedUp.status, 'ready')
  assert.deepEqual(usedUp.balance.limits.map(limit => limit.remainingPercent), [0, 96.5])

  limits = {}
  tick.state.now += 600_000
  assert.deepEqual(await accounts.get({ provider: 'nine-router', refresh: true }), usedUp)

  tick.state.now = NOW + 10_800_001
  const afterReset = await accounts.get({ provider: 'nine-router', refresh: true })
  assert.equal(afterReset.status, 'unavailable')
  assert.equal(afterReset.problem, "9Router can't use your Claude account right now (HTTP 503). Try again later.")
  assert.equal(JSON.stringify(afterReset).includes('raw-router-secret'), false)
})

test('9Router without a key, a Claude account, or readable limits says so', async () => {
  const ask = async (network, credentials = credentialService('sk-9r')) => {
    const { accounts } = accountsFor({ ...NINE_ROUTER, credentials, fetch: network.fetch })
    const { status, problem, balance } = await accounts.get({ provider: 'nine-router' })
    assert.equal(balance, undefined)
    return [status, problem]
  }
  const healthy = nineRouter(() => json({}, 200, CLAUDE_LIMITS))
  assert.deepEqual(await ask(healthy, credentialService(undefined)), ['unavailable', 'Add a 9Router API key in Models and Keys.'])
  assert.equal(healthy.calls.length, 0)

  const unlisted = accountsFor({ credentials: credentialService('sk-9r'), fetch: healthy.fetch })
  assert.equal((await unlisted.accounts.get({ provider: 'nine-router' })).problem, 'Could not read Models and Keys from DSH.')
  assert.equal(healthy.calls.length, 0)

  const noClaude = nineRouter(() => json({}, 200, CLAUDE_LIMITS), { data: [{ id: 'ollama/hy4' }] })
  assert.deepEqual(await ask(noClaude), ['unsupported', 'No Claude account is connected to 9Router.'])
  assert.equal(noClaude.calls.length, 1)

  assert.deepEqual(await ask(nineRouter(() => json({}, 401))), ['unavailable', '9Router rejected the API key (HTTP 401). Check the key in Models and Keys.'])
  for (const headers of [{}, { 'anthropic-ratelimit-unified-5h-utilization': '' }, { 'anthropic-ratelimit-unified-5h-utilization': '-1' }]) {
    assert.deepEqual(await ask(nineRouter(() => json({}, 200, headers))), ['unavailable', '9Router returned an unexpected response.'])
  }
})

test('bridge/providerAccount serves DeepSeek, local Ollama, unknown routes, cloud Ollama, and rejects bad requests', async () => {
  const tick = clock()
  const ollama = ollamaRoute()
  const local = ollamaRoute({ provider: 'ollama-local', displayName: 'Ollama Local', baseURL: 'http://localhost:11434/v1' })
  const customProvider = 'custom-openai'
  const providers = [
    ...DEEPSEEK_PROVIDERS, ...ollama.providers, ...local.providers,
    { provider: customProvider, displayName: 'Custom OpenAI', settingsNs: 'llm-pi-ai', settingsPath: ['providers', customProvider] },
  ]
  const piAiProviders = {
    ...ollama.settings.namespaces[0].value.providers,
    ...local.settings.namespaces[0].value.providers,
    [customProvider]: { baseURL: 'https://api.example.com/v1', apiKeyEnv: 'CUSTOM_KEY' },
  }
  const settings = {
    writable: true, hasDocument: true,
    namespaces: [
      ...DEEPSEEK_SETTINGS.namespaces,
      { ns: 'llm-pi-ai', value: { providers: piAiProviders } },
    ],
  }
  const state = { status: 'credential-stored', links: DEEPSEEK_LINKS, attempt: null }
  const balance = {
    status: 'ready',
    value: [{ balance: '7.50', currency: 'USD' }],
    bonusWallets: [{ balance: '2.00', currency: 'USD' }],
  }
  const creds = credentialService('sk-bridge-secret')
  const { gateway } = makeGateway({
    providers, settings, credentials: creds,
    account: { state, balance },
  })
  // The bridge also needs the full gateway surface used by phone sessions.
  gateway.stream = async () => { throw new Error('stream not used') }
  gateway.failure = error => ({ code: error.code ?? 'internal', message: error.message })

  const network = scriptedFetch(({ url }) =>
    url.endsWith('/api/balance') ? json(CURRENT_BALANCE) : json(USAGE()))
  const accounts = new ProviderAccounts({ gateway, fetch: network.fetch, now: tick.now })
  const store = new BridgeStore(join(directory, 'bridge-state'))
  const logs = []
  const server = new BridgeServer(store, gateway, { port: 0, host: '127.0.0.1', version: 'test', log: message => { logs.push(message) }, accounts })
  const phone = await (async () => {
    while (!server.status().listening) await new Promise(resolve => setTimeout(resolve, 10))
    return Phone.connect({ ...parseLink(server.invite().url), key: newKey() })
  })()
  try {
    const deepseek = await phone.call('bridge/providerAccount', { provider: 'deepseek-official' })
    assert.equal(deepseek.provider, 'deepseek-official')
    assert.equal(deepseek.name, 'DeepSeek API')
    assert.equal(deepseek.status, 'ready')
    assert.deepEqual(deepseek.capabilities, { tokenUsage: true, balance: true, history: false })
    assert.deepEqual(deepseek.balance, {
      entries: [
        { id: 'recharge', label: 'Balance', amount: '7.50', currency: 'USD' },
        { id: 'bonus', label: 'Bonus', amount: '2.00', currency: 'USD' },
      ],
    })
    assert.equal(deepseek.usageUrl, DEEPSEEK_LINKS.usageUrl)
    assert.equal(deepseek.topUpUrl, DEEPSEEK_LINKS.topUpUrl)
    assert.equal(network.calls.length, 0)

    const localResponse = await phone.call('bridge/providerAccount', { provider: 'ollama-local' })
    assert.equal(localResponse.status, 'unsupported')
    assert.equal(localResponse.problem, `Ollama on this ${COMPUTER} does not provide account usage or balance.`)
    assert.equal(network.calls.length, 0)

    const custom = await phone.call('bridge/providerAccount', { provider: customProvider })
    assert.equal(custom.status, 'unsupported')
    assert.equal(custom.problem, UNKNOWN_PROBLEM)
    assert.equal(network.calls.length, 0)

    const cloud = await phone.call('bridge/providerAccount', { provider: 'ollama', refresh: true })
    assert.equal(cloud.status, 'ready')
    assert.equal(cloud.usage.range, '7d')
    assert.equal(network.calls.length, 2)
    assert.equal(network.calls[0].headers.get('authorization'), 'Bearer sk-bridge-secret')
    assert.equal(JSON.stringify(cloud).includes('sk-bridge-secret'), false)
    assert.equal(JSON.stringify(deepseek).includes('sk-bridge-secret'), false)

    await assert.rejects(
      phone.call('bridge/providerAccount', { provider: 'deepseek-official', range: '1y' }),
      error => error.code === 'bridge/invalid',
    )
    await assert.rejects(
      phone.call('bridge/providerAccount', {}),
      error => error.code === 'bridge/invalid',
    )
    await assert.rejects(
      phone.call('bridge/providerAccount', { provider: 'deepseek-official', refresh: 'yes' }),
      error => error.code === 'bridge/invalid',
    )
    assert.equal(logs.some(message => message.includes('sk-bridge-secret')), false)
    assert.equal(logs.some(message => message.includes('sk-ollama')), false)
  } finally {
    await phone.close()
    await server.close()
  }
})
