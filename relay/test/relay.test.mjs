import assert from 'node:assert/strict'
import { generateKeyPairSync, randomBytes, verify } from 'node:crypto'
import { after, before, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { createTestHarness } from 'wrangler'

const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
const TOKEN = 'ab'.repeat(32)
const sent = []
let answer = () => new Response(null, { status: 200 })
let relay

// The harness sends the relay's own requests through this process, so Apple can be played here.
const realFetch = globalThis.fetch

before(async () => {
  relay = createTestHarness({
    root: fileURLToPath(new URL('..', import.meta.url)),
    workers: [{
      configPath: './wrangler.toml',
      secrets: {
        APNS_KEY: privateKey.export({ type: 'pkcs8', format: 'pem' }), APNS_KEY_ID: 'KEYID', APNS_TEAM_ID: 'TEAMID',
        APNS_TOPIC: 'example.app', ADDRESS_KEY: randomBytes(32).toString('base64'),
      },
    }],
  })
  globalThis.fetch = async (input, init) => {
    const request = new Request(input, init)
    if (!new URL(request.url).hostname.endsWith('push.apple.com')) return realFetch(input, init)
    sent.push({ url: request.url, headers: Object.fromEntries(request.headers), body: await request.json() })
    return answer()
  }
  await relay.listen()
})
after(async () => { globalThis.fetch = realFetch; await relay.close() })

const post = async (path, body, ip = '192.0.2.1') => {
  const response = await relay.fetch(path, {
    method: 'POST', body: typeof body === 'string' ? body : JSON.stringify(body), headers: { 'cf-connecting-ip': ip },
  })
  return { status: response.status, ...await response.json() }
}
const register = async (token = TOKEN, environment = 'production', ip = undefined) => (await post('/v1/register', { token, environment }, ip)).address

test('an alert reaches Apple signed, encrypted, and with nothing readable in it', async () => {
  const address = await register()
  assert.ok(!address.includes(TOKEN) && !Buffer.from(address.slice(2), 'base64url').includes(TOKEN))
  sent.length = 0
  assert.equal((await post('/v1/push', { address, alert: 'c2VjcmV0', collapse: 'chat_1' })).status, 200)
  const [request] = sent
  assert.equal(request.url, `https://api.push.apple.com/3/device/${TOKEN}`)
  assert.equal(request.headers['apns-topic'], 'example.app')
  assert.equal(request.headers['apns-collapse-id'], 'chat_1')
  assert.deepEqual(request.body, { aps: { alert: { 'loc-key': 'PUSH_FALLBACK' }, sound: 'default', 'mutable-content': 1 }, e: 'c2VjcmV0' })
  const [head, claims, signature] = request.headers.authorization.slice('bearer '.length).split('.')
  assert.ok(verify('sha256', Buffer.from(`${head}.${claims}`), { key: publicKey, dsaEncoding: 'ieee-p1363' }, Buffer.from(signature, 'base64url')))
  assert.equal(JSON.parse(Buffer.from(claims, 'base64url')).iss, 'TEAMID')
})

test('the sign-in for Apple is reused, also when alerts arrive together', async () => {
  const address = await register()
  sent.length = 0
  await Promise.all(Array.from({ length: 5 }, () => post('/v1/push', { address, alert: 'YQ==' })))
  assert.equal(sent.length, 5)
  assert.equal(new Set(sent.map((request) => request.headers.authorization)).size, 1)
})

test('test builds go to the sandbox', async () => {
  const address = await register('cd'.repeat(32), 'sandbox')
  sent.length = 0
  await post('/v1/push', { address, alert: 'YQ==' })
  assert.ok(sent[0].url.startsWith('https://api.sandbox.push.apple.com/'))
})

test('an address the relay did not issue is refused', async () => {
  const address = await register()
  const changed = address.slice(0, -2) + (address.endsWith('AA') ? 'BB' : 'AA')
  sent.length = 0
  for (const bad of [changed, TOKEN, `1.${randomBytes(90).toString('base64url')}`, '', null, 7]) {
    assert.equal((await post('/v1/push', { address: bad, alert: 'YQ==' })).status, 403)
  }
  assert.equal(sent.length, 0)
})

test('malformed and oversized requests are refused', async () => {
  const address = await register()
  sent.length = 0
  for (const body of ['', 'null', '[]', '{', { address }, { address, alert: 'not base64!' }, { address, alert: 'A'.repeat(3_300) }, { address, alert: 'A'.repeat(9_000) }, { address, alert: 'YQ==', collapse: 'a b' }]) {
    assert.equal((await post('/v1/push', body)).status, 400)
  }
  for (const body of [{ token: '../x', environment: 'production' }, { token: TOKEN, environment: 'toString' }, { token: TOKEN }]) {
    assert.equal((await post('/v1/register', body, '192.0.2.9')).status, 400)
  }
  assert.equal((await post('/other', {})).status, 404)
  assert.equal(sent.length, 0)
})

test('a device that is gone is reported, other refusals are not blamed on it', async () => {
  const address = await register('ef'.repeat(32), 'production', '192.0.2.2')
  answer = () => Response.json({ reason: 'Unregistered' }, { status: 410 })
  assert.equal((await post('/v1/push', { address, alert: 'YQ==' })).status, 410)
  answer = () => Response.json({ reason: 'BadDeviceToken' }, { status: 400 })
  assert.equal((await post('/v1/push', { address, alert: 'YQ==' })).status, 410)
  answer = () => Response.json({ reason: 'InvalidProviderToken' }, { status: 403 })
  assert.equal((await post('/v1/push', { address, alert: 'YQ==' })).status, 502)
  answer = () => new Response(null, { status: 200 })
})

test('a flood is slowed down for one address and leaves others alone', async () => {
  const address = await register('12'.repeat(32), 'production', '192.0.2.3')
  const other = await register('34'.repeat(32), 'production', '192.0.2.3')
  const results = await Promise.all(Array.from({ length: 40 }, () => post('/v1/push', { address, alert: 'YQ==' })))
  assert.ok(results.some((result) => result.status === 429))
  assert.equal((await post('/v1/push', { address: other, alert: 'YQ==' })).status, 200)
  const signups = await Promise.all(Array.from({ length: 15 }, () => post('/v1/register', { token: TOKEN, environment: 'production' }, '192.0.2.4')))
  assert.ok(signups.some((result) => result.status === 429))
})

test('a Live Activity update reaches Apple sealed, with nothing readable in it', async () => {
  const token = '56'.repeat(32)
  const address = await register(token, 'production', '198.51.100.1')
  sent.length = 0
  const before = Math.floor(Date.now() / 1000)
  const timestamp = 1_767_225_600
  const state = 'c2VjcmV0'
  const result = await post('/v1/activity', { address, state, event: 'update', timestamp, title: 'Private chat', chat: 'c1', host: 'h1', alert: 'plaintext' })
  const after = Math.floor(Date.now() / 1000)
  assert.equal(result.status, 200)
  assert.equal(result.ok, true)
  assert.equal(sent.length, 1)
  const [request] = sent
  assert.equal(request.url, `https://api.push.apple.com/3/device/${token}`)
  assert.equal(request.headers['apns-topic'], 'example.app.push-type.liveactivity')
  assert.equal(request.headers['apns-push-type'], 'liveactivity')
  assert.equal(request.headers['apns-priority'], '10')
  const expiration = Number(request.headers['apns-expiration'])
  assert.ok(Number.isSafeInteger(expiration) && expiration - 300 >= before && expiration - 300 <= after)
  assert.deepEqual(request.body, { aps: { timestamp, event: 'update', 'content-state': { sealed: state } } })
  assert.ok(request.headers.authorization.startsWith('bearer '))
})

test('ending a Live Activity dismisses it 300 seconds after the state timestamp', async () => {
  const address = await register('78'.repeat(32), 'production', '198.51.100.2')
  const timestamp = 1_767_225_600
  sent.length = 0
  assert.equal((await post('/v1/activity', { address, state: 'YQ==', event: 'update', timestamp })).status, 200)
  assert.equal((await post('/v1/activity', { address, state: 'YQ==', event: 'end', timestamp })).status, 200)
  assert.equal(sent.length, 2)
  assert.deepEqual(sent[0].body, { aps: { timestamp, event: 'update', 'content-state': { sealed: 'YQ==' } } })
  assert.deepEqual(sent[1].body, { aps: { timestamp, event: 'end', 'content-state': { sealed: 'YQ==' }, 'dismissal-date': timestamp + 300 } })
  assert.equal(sent[1].headers['apns-push-type'], 'liveactivity')
  assert.equal(sent[1].headers['apns-topic'], 'example.app.push-type.liveactivity')
})

test('Live Activity pushes for test builds go to the sandbox', async () => {
  const token = '9a'.repeat(32)
  const address = await register(token, 'sandbox', '198.51.100.3')
  sent.length = 0
  assert.equal((await post('/v1/activity', { address, state: 'YQ==', event: 'update', timestamp: 1 })).status, 200)
  assert.equal(sent.length, 1)
  assert.equal(sent[0].url, `https://api.sandbox.push.apple.com/3/device/${token}`)
  assert.equal(sent[0].headers['apns-topic'], 'example.app.push-type.liveactivity')
})

test('malformed Live Activity requests are refused before Apple is contacted', async () => {
  const address = await register('bc'.repeat(32), 'production', '198.51.100.4')
  const base = { address, state: 'YQ==', event: 'update', timestamp: 1_767_225_600 }
  sent.length = 0
  const changes = [
    { state: undefined }, { state: 7 }, { state: null }, { state: '' }, { state: 'not base64!' }, { state: 'A'.repeat(3_201) }, { state: 'A'.repeat(9_000) },
    { event: undefined }, { event: 'start' }, { event: 'UPDATE' }, { event: null },
    { timestamp: undefined }, { timestamp: '1767225600' }, { timestamp: 1.5 }, { timestamp: -1 }, { timestamp: null }, { timestamp: 1e30 }, { timestamp: Number.MAX_SAFE_INTEGER },
  ]
  for (const change of changes) assert.equal((await post('/v1/activity', { ...base, ...change })).status, 400)
  for (const body of ['', 'null', '[]', '{', 'A'.repeat(9_000)]) assert.equal((await post('/v1/activity', body)).status, 400)
  assert.equal(sent.length, 0)
  assert.equal((await post('/v1/activity', { ...base, state: 'A'.repeat(3_200) })).status, 200)
  assert.equal((await post('/v1/activity', base)).status, 200)
  assert.equal(sent.length, 2)
})

test('a Live Activity address the relay did not issue is refused', async () => {
  const address = await register('de'.repeat(32), 'production', '198.51.100.5')
  const changed = address.slice(0, -2) + (address.endsWith('AA') ? 'BB' : 'AA')
  sent.length = 0
  for (const bad of [changed, 'de'.repeat(32), `1.${randomBytes(90).toString('base64url')}`, '', null, 7, undefined]) {
    assert.equal((await post('/v1/activity', { address: bad, state: 'YQ==', event: 'update', timestamp: 1 })).status, 403)
  }
  assert.equal(sent.length, 0)
})

test('a Live Activity token that is gone is reported, other refusals are not blamed on it', async () => {
  const address = await register('f0'.repeat(32), 'production', '198.51.100.6')
  const update = { address, state: 'YQ==', event: 'update', timestamp: 1 }
  try {
    answer = () => Response.json({ reason: 'Unregistered' }, { status: 410 })
    assert.equal((await post('/v1/activity', update)).status, 410)
    answer = () => Response.json({ reason: 'BadDeviceToken' }, { status: 400 })
    assert.equal((await post('/v1/activity', update)).status, 410)
    answer = () => Response.json({ reason: 'DeviceTokenNotForTopic' }, { status: 400 })
    assert.equal((await post('/v1/activity', update)).status, 410)
    answer = () => Response.json({ reason: 'InvalidProviderToken' }, { status: 403 })
    assert.equal((await post('/v1/activity', update)).status, 502)
    answer = () => Response.json({ reason: 'TooManyRequests' }, { status: 429 })
    const limited = await post('/v1/activity', update)
    assert.equal(limited.status, 429)
    assert.equal(limited.error, 'slow-down')
  } finally {
    answer = () => new Response(null, { status: 200 })
  }
})

test('a Live Activity flood is slowed down per address and leaves others alone', async () => {
  const address = await register('a1'.repeat(32), 'production', '198.51.100.7')
  const other = await register('b2'.repeat(32), 'production', '198.51.100.7')
  const update = { state: 'YQ==', event: 'update', timestamp: 1_767_225_600 }
  const results = await Promise.all(Array.from({ length: 40 }, () => post('/v1/activity', { address, ...update })))
  assert.ok(results.some((result) => result.status === 429))
  assert.equal((await post('/v1/activity', { address: other, ...update })).status, 200)
  // Alerts and activity updates share one budget for the same address.
  assert.equal((await post('/v1/push', { address, alert: 'YQ==' })).status, 429)
  assert.equal((await post('/v1/push', { address: other, alert: 'YQ==' })).status, 200)
})
