import assert from 'node:assert/strict'
import { mkdir, mkdtemp, utimes, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { pathToFileURL } from 'node:url'
import { build } from 'esbuild'

const directory = await mkdtemp(join(tmpdir(), 'cost-test-'))
await build({ stdin: { contents: "export * from './src/cost.ts'; export * from './src/prices.ts'; export * from './src/store.ts'", resolveDir: '.', loader: 'ts' }, outfile: join(directory, 'c.mjs'), bundle: true, platform: 'node', format: 'esm' })
const { CostEstimates, PriceBook, BridgeStore, costOf, dshPrices, listedPrice, typedRates, usageRecords } = await import(pathToFileURL(join(directory, 'c.mjs')).href)

const NOW = Date.UTC(2027, 0, 10, 12)
const HOUR = 3_600_000
const MILLION = 1_000_000
const sonnet = { price: { input: 2, output: 10, cacheRead: 0.1, cacheWrite: 2.5 }, host: 'api.anthropic.com' }
let seq = 0
const reply = (id, usage, { time = NOW - HOUR, provider = 'anthropic', model = 'sonnet' } = {}) =>
  ({ type: 'assistant/message', seq: ++seq, time, data: { message: { id, source: { kind: 'model', provider, model } }, usage } })
const tokens = (inputTokens = 0, outputTokens = 0, cacheReadTokens = 0, cacheWriteTokens = 0) => ({ inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens })

function setup(chats, { lists = { anthropic: { sonnet } }, profiles = {} } = {}) {
  let records
  let now = NOW
  const opened = []
  const source = provider => lists[provider] && new Map(Object.entries(lists[provider]))
  const memory = { read: () => records, write: (value) => { records = structuredClone(value) } }
  const storage = {
    list: async () => Object.entries(chats).map(([id, chat]) => ({ header: { id, ...chat.header }, revision: String(chat.events.length), location: chat.location })),
    open: async (id, access) => {
      assert.equal(access, 'read')
      opened.push(id)
      if (chats[id].broken) throw new Error('unreadable')
      return { read: async () => ({ events: chats[id].events }), close: async () => {} }
    },
  }
  const gateway = {
    async call(endpoint) {
      if (endpoint === 'llm/listConfigurableProviders') return Object.keys(profiles).map(provider => ({ provider, settingsNs: 'llm', settingsPath: ['providers', provider] }))
      return { namespaces: [{ ns: 'llm', value: { providers: profiles } }] }
    },
  }
  const costs = new CostEstimates({ gateway, storage: () => storage, prices: new PriceBook(source, memory, () => now), now: () => now })
  return { costs, opened, lists, memory, setNow: (value) => { now = value } }
}

test('a request costs each kind of token at its own price', () => {
  assert.equal(costOf({ input: MILLION, output: MILLION, cacheRead: MILLION, cacheWrite: MILLION }, sonnet.price), 14.6)
})

test('a long request moves wholly to the highest tier it passes', () => {
  const price = { input: 1, output: 1, cacheRead: 1, cacheWrite: 1, tiers: [{ above: 500, input: 3, output: 3, cacheRead: 3, cacheWrite: 3 }, { above: 200, input: 2, output: 2, cacheRead: 2, cacheWrite: 2 }] }
  const cost = input => costOf({ input, output: 0, cacheRead: 0, cacheWrite: 0 }, price) * MILLION
  assert.deepEqual([cost(200), cost(201), cost(501)], [200, 402, 1503])
  assert.equal(costOf({ input: 1, output: 0, cacheRead: 500, cacheWrite: 0 }, price) * MILLION, 1503, 'cached input counts towards the size')
})

test('prices are read from the model library, and a zero price is no price', () => {
  assert.deepEqual(listedPrice({ baseUrl: 'https://api.x.ai/v1', cost: { input: 2, output: 6, cacheRead: 0.5, cacheWrite: 0, tiers: [{ inputTokensAbove: 200000, input: 4, output: 12, cacheRead: 1, cacheWrite: 0 }] } }), {
    host: 'api.x.ai', price: { input: 2, output: 6, cacheRead: 0.5, cacheWrite: 0, tiers: [{ above: 200000, input: 4, output: 12, cacheRead: 1, cacheWrite: 0 }] },
  })
  assert.equal(listedPrice({ cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } }), undefined)
  assert.equal(listedPrice({ cost: { input: 'free' } }), undefined)
})

test('the price list is found next to the running DSH, and nowhere else', async () => {
  const root = await mkdtemp(join(tmpdir(), 'dsh-'))
  const put = async (path, text) => { await mkdir(join(root, path, '..'), { recursive: true }); await writeFile(join(root, path), text) }
  // As DSH ships it: nested under the part that uses it, and closed to `require`.
  const library = 'node_modules/@deepseek-ai/dsh-llm-pi-ai/node_modules/@earendil-works/pi-ai'
  await put('node_modules/@deepseek-ai/dsh-llm-pi-ai/package.json', '{}')
  await put(`${library}/package.json`, JSON.stringify({ exports: { '.': { import: './dist/index.js' } } }))
  const list = models => JSON.stringify({ 'anthropic-messages': Object.fromEntries(models.map(model => [`chat:${model.id}`, model])) })
  await put(library + '/dist/providers/data/deepseek.json', list([{ id: 'flash', baseUrl: 'https://api.deepseek.com', cost: { input: 0.3, output: 1.2, cacheRead: 0.006, cacheWrite: 0 } }]))
  await put('main.js', '')
  const prices = dshPrices(join(root, 'main.js'))
  assert.equal(prices('deepseek-official').get('flash').price.input, 0.3)
  assert.equal(prices('anthropic'), undefined)
  assert.equal(prices('../../secret'), undefined)
  assert.equal(dshPrices(join(tmpdir(), 'no-such-file.js'))('deepseek'), undefined)
})

test('usage comes from replies and compactions, never from events without a model', () => {
  const records = usageRecords([
    reply('a', tokens(1, 2, 3, 4)), { type: 'user/message', data: {} }, { type: 'assistant/attempt', data: { usage: tokens(9) } }, null,
    { type: 'compaction/summary', seq: 5, time: 7, data: { compactionId: 'c', provider: 'anthropic', model: 'sonnet', usage: { inputTokens: 5, outputTokens: 6, totalTokens: 11 } } },
  ])
  assert.deepEqual(records.map(({ id, input, output, cacheRead, cacheWrite }) => [id, input, output, cacheRead, cacheWrite]), [['a', 1, 2, 3, 4], ['c', 5, 6, 0, 0]])
})

test('a chat is priced by the model of each reply, with its subagents apart', async () => {
  const { costs } = setup({
    main: { events: [reply('a', tokens(MILLION)), reply('b', tokens(0, 100_000), { model: 'other' })] },
    nested: { header: { parentSession: 'child', origin: 'subagent' }, events: [reply('d', tokens(0, MILLION))] },
    child: { header: { parentSession: 'main', origin: 'subagent' }, events: [reply('c', tokens(MILLION))] },
    side: { header: { parentSession: 'main', origin: 'side' }, events: [reply('e', tokens(MILLION))] },
  })
  const { currency, chat, subagents } = await costs.get({ chat: 'main' })
  assert.equal(currency, 'USD')
  assert.deepEqual([chat.amount, chat.requests, chat.unpriced], ['2', 2, 1])
  assert.deepEqual(chat.models.map(({ model, origin, amount }) => [model, origin, amount]), [['sonnet', 'dsh', '2'], ['other', 'none', undefined]])
  assert.deepEqual([subagents.amount, subagents.requests], ['12', 2])
  const empty = await costs.get({ chat: 'gone' })
  assert.deepEqual([empty.chat.amount, empty.chat.requests, empty.subagents], [undefined, 0, undefined])
})

test('a provider adds up today, a week and a month, and counts a copied chat once', async () => {
  const day = 24 * HOUR
  const events = [reply('old', tokens(MILLION), { time: NOW - 31 * day }), reply('month', tokens(MILLION), { time: NOW - 20 * day }),
    reply('week', tokens(MILLION), { time: NOW - 3 * day }), reply('yesterday', tokens(MILLION), { time: NOW - 14 * HOUR }), reply('today', tokens(MILLION))]
  const { costs } = setup({ one: { events }, copy: { events: [...events, reply('new', tokens(MILLION))] }, bad: { events: [], broken: true }, other: { events: [reply('x', tokens(MILLION), { provider: 'openai' })] } })
  const midnight = NOW - 12 * HOUR
  const { today, week, month } = await costs.get({ provider: 'anthropic', today: midnight })
  assert.deepEqual([today.amount, week.amount, month.amount], ['4', '8', '10'])
  assert.equal(today.models, undefined)
  assert.equal(month.models[0].requests, 5)
  const rolling = await costs.get({ provider: 'anthropic', today: NOW + HOUR })
  assert.equal(rolling.today.amount, '6', 'a day that has not begun falls back to 24 hours')
})

test('a chat is read again only after it changed, and old files are not read at all', async () => {
  const path = join(directory, 'old.zstd')
  await writeFile(path, '')
  await utimes(path, new Date(NOW - 40 * 24 * HOUR), new Date(NOW - 40 * 24 * HOUR))
  const chats = { one: { events: [reply('a', tokens(MILLION))] }, old: { events: [reply('z', tokens(MILLION))], location: { kind: 'jsonl', path } } }
  const { costs, opened } = setup(chats)
  await Promise.all([costs.get({ provider: 'anthropic' }), costs.get({ provider: 'anthropic' })])
  assert.deepEqual(opened, ['one'])
  chats.one.events.push(reply('b', tokens(MILLION)))
  assert.equal((await costs.get({ provider: 'anthropic' })).month.amount, '4')
  assert.equal((await costs.get({ chat: 'old' })).chat.amount, '2', 'opening an old chat reads it')
  assert.deepEqual(opened, ['one', 'one', 'old'])
})

test('a new price covers only later use', async () => {
  const chats = { one: { events: [reply('a', tokens(MILLION), { time: NOW - HOUR })] } }
  const setting = setup(chats)
  assert.equal((await setting.costs.get({ chat: 'one' })).chat.amount, '2')
  setting.lists.anthropic.sonnet = { ...sonnet, price: { ...sonnet.price, input: 5 } }
  await setting.costs.get({ chat: 'one' })
  chats.one.events.push(reply('b', tokens(MILLION), { time: NOW + HOUR }))
  setting.setNow(NOW + 2 * HOUR)
  const { chat } = await setting.costs.get({ chat: 'one' })
  assert.equal(chat.amount, '7')
  assert.equal(chat.models[0].price.input, 5)
  setting.lists.anthropic.sonnet = sonnet
})

test('no price is made up for plans, local models, other addresses, or providers that report cost', async () => {
  const use = (id, provider) => reply(id, tokens(MILLION), { provider })
  const { costs } = setup({ one: { events: ['openai-codex', 'mlx', 'ollama', 'anthropic'].map(provider => use(provider, provider)) } }, {
    lists: { 'openai-codex': { sonnet }, 'mlx': { sonnet }, 'ollama': { sonnet }, 'anthropic': { sonnet } },
    profiles: { 'mlx': { baseURL: 'http://127.0.0.1:8080/v1' }, 'ollama': { baseURL: 'https://ollama.com' }, 'anthropic': { baseURL: 'https://proxy.example.com' } },
  })
  const { chat } = await costs.get({ chat: 'one' })
  assert.deepEqual([chat.amount, chat.unpriced], [undefined, 1])
  assert.deepEqual(Object.fromEntries(chat.models.map(({ provider, origin, plan, amount }) => [provider, [origin, plan, amount]])), {
    'openai-codex': ['dsh', true, '2'], 'mlx': ['local', false, undefined], 'ollama': ['account', false, undefined], 'anthropic': ['none', false, undefined],
  })
})

test('an hour-long Anthropic cache costs twice the input price to write', async () => {
  const { costs } = setup({ one: { events: [reply('a', tokens(0, 0, 0, MILLION))] } }, { profiles: { anthropic: { cacheRetention: 'long' } } })
  assert.equal((await costs.get({ chat: 'one' })).chat.amount, '4')
})

test('an own price wins, applies to past use, and can be removed', async () => {
  const { costs } = setup({ one: { events: [reply('a', tokens(MILLION), { provider: 'mlx', model: 'mine/x' })] } })
  const price = { input: 0.25, output: 1 }
  assert.deepEqual(costs.setPrice({ provider: 'mlx', model: 'mine/x', price }), { saved: true })
  const { chat } = await costs.get({ chat: 'one' })
  assert.deepEqual([chat.amount, chat.unpriced, chat.models[0].origin], ['0.25', 0, 'custom'])
  costs.setPrice({ provider: 'mlx', model: 'mine/x', price: null })
  assert.equal((await costs.get({ chat: 'one' })).chat.unpriced, 1)
  for (const bad of [undefined, {}, { input: -1, output: 1 }, { input: 1 }, { input: 1, output: Number.MAX_VALUE }, { input: '1', output: 1 }]) {
    assert.throws(() => costs.setPrice({ provider: 'mlx', model: 'mine/x', price: bad }), /one million tokens/)
  }
  assert.throws(() => costs.setPrice({ model: 'x', price }))
  assert.equal(typedRates({ input: 1, output: 2 }).cacheRead, 0)
  await assert.rejects(costs.get({}), /chat or provider/)
})

test('prices survive a restart, and a damaged file starts over', async () => {
  const folder = join(directory, 'state')
  const store = new BridgeStore(folder)
  assert.equal(store.prices(), undefined)
  store.savePrices({ custom: { a: { input: 1, output: 2, cacheRead: 0, cacheWrite: 0 } }, history: {} })
  assert.equal(new BridgeStore(folder).prices().custom.a.output, 2)
  await writeFile(join(folder, 'prices.json'), '{')
  assert.equal(new BridgeStore(folder).prices(), undefined)
})
