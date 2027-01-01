import assert from 'node:assert/strict'
import { mkdtemp, readFile, stat } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, before, test } from 'node:test'
import { build } from 'esbuild'
import WebSocket from 'ws'
import { newKey, parseLink, Phone } from './phone.mjs'

const directory = await mkdtemp(join(tmpdir(), 'bridge-test-'))
await build({ stdin: { contents: "export * from './src/server.ts'; export * from './src/store.ts'; export * from './src/slim.ts'; export * from './src/dsh.ts'; export * from './src/push.ts'", resolveDir: '.', loader: 'ts' }, outfile: join(directory, 'b.mjs'), bundle: true, platform: 'node', format: 'esm', banner: { js: "import { createRequire } from 'node:module'; const require = createRequire(import.meta.url);" } })
const { BridgeServer, BridgeStore, createVersionCheck, feedVersion, isNewer, deliver, pushTarget, seal, watch, slimControl, slimFollow, slimList } = await import(join(directory, 'b.mjs'))

const peers = []
let aborted = 0
const gateway = {
  openPeer() { const peer = { disposed: false, dispose: async () => { peer.disposed = true } }; peers.push(peer); return peer },
  async call(endpoint, args) {
    if (endpoint === 'test/echo') return args
    if (endpoint === 'test/slow') { await new Promise(resolve => setTimeout(resolve, 60)); return 'slow' }
    throw Object.assign(new Error('nope'), { code: 'test/failed' })
  },
  async stream(endpoint, args, uplink, _peer, signal) {
    signal.addEventListener('abort', () => { aborted += 1 })
    return (async function* () {
      if (endpoint === 'test/echo') { for await (const item of uplink) yield item; return }
      if (endpoint === 'test/mixed') { for (let i = 0; i < 60; i++) yield { i, pad: 'x'.repeat(i % 3 === 0 ? 5000 : 3) }; return }
      while (!signal.aborted) { yield 'tick'; await new Promise(resolve => setTimeout(resolve, 5)) }
    })()
  },
  failure: error => ({ code: error.code ?? 'x', message: error.message }),
}
const store = new BridgeStore(join(directory, 'state'))
const server = new BridgeServer(store, gateway, { port: 0, host: '127.0.0.1', version: 'test', log() {} })
before(() => new Promise(resolve => setTimeout(resolve, 100)))
after(() => server.close())

const invite = () => parseLink(server.invite().url)
const pair = async () => { const link = invite(); const key = newKey(); return { link, key, phone: await Phone.connect({ ...link, key }) } }

test('changed files join the journal while DSH still has them', () => {
  const event = { type: 'event', event: { type: 'workspace/changes', seq: 9, time: 1, data: { turn: 2 } } }
  const summary = { files: [{ path: 'a', display: 'a', added: 1, deleted: 0 }], total: 1, added: 1, deleted: 0, cwd: '/x' }
  assert.deepEqual(slimFollow(event, seq => seq === 9 ? summary : undefined).event.data, { turn: 2, files: summary.files, total: 1, added: 1, deleted: 0 })
  assert.equal(slimFollow(event, () => undefined), undefined)
  assert.equal(slimFollow(event), undefined)
})
test('state files are private', async () => {
  assert.equal((await stat(join(directory, 'state'))).mode & 0o777, 0o700)
  assert.equal((await stat(join(directory, 'state/identity.json'))).mode & 0o777, 0o600)
})
test('pairs, reconnects with the same key, and stores no secret', async () => {
  const { link, key, phone } = await pair()
  assert.deepEqual(await phone.call('test/echo', { a: 1 }), { a: 1 })
  await phone.close()
  const again = await Phone.connect({ ...link, ticket: undefined, key, device: phone.device })
  assert.equal(again.device, phone.device)
  await again.close()
  assert.ok(!(await readFile(join(directory, 'state/devices.json'), 'utf8')).includes(link.ticket))
})
test('a pairing code works once, and a new code replaces the old one', async () => {
  const { link } = await pair()
  await assert.rejects(Phone.connect({ ...link, key: newKey() }), { code: 'bridge/ticket-invalid' })
  const old = invite(); invite()
  await assert.rejects(Phone.connect({ ...old, key: newKey() }), { code: 'bridge/ticket-invalid' })
  const cancelled = invite(); server.cancelInvitation()
  await assert.rejects(Phone.connect({ ...cancelled, key: newKey() }), { code: 'bridge/ticket-invalid' })
})
test('rejects a wrong key, a replayed nonce, and an unknown device', async () => {
  const { link, key, phone } = await pair()
  const base = { ...link, ticket: undefined }
  await assert.rejects(Phone.connect({ ...base, key: newKey(), device: phone.device }), { code: 'bridge/denied' })
  await assert.rejects(Phone.connect({ ...base, key, device: phone.device, tamper: 'old-nonce' }), { code: 'bridge/denied' })
  await assert.rejects(Phone.connect({ ...base, key, device: 'someone' }), { code: 'bridge/unpaired' })
})
test('a failed proof does not burn the pairing code', async () => {
  const link = invite()
  await assert.rejects(Phone.connect({ ...link, key: newKey(), tamper: 'x' }), { code: 'bridge/denied' })
  await (await Phone.connect({ ...link, key: newKey() })).close()
})
test('the phone refuses a different certificate', async () => {
  await assert.rejects(Phone.connect({ ...invite(), key: newKey(), fp: '0'.repeat(64) }), /fingerprint/)
})
test('commands before authentication are refused', async () => {
  const socket = new WebSocket(`wss://127.0.0.1:${server.port}/v1`, { rejectUnauthorized: false })
  const replies = []
  socket.on('message', data => replies.push(JSON.parse(data)))
  socket.on('open', () => socket.send(JSON.stringify({ t: 'call', id: 1, ep: 'test/echo', args: {} })))
  await new Promise(resolve => socket.on('close', resolve))
  assert.deepEqual(replies.map(reply => reply.t), ['hello', 'denied'])
})
test('oversized data before authentication is cut off', async () => {
  const socket = new WebSocket(`wss://127.0.0.1:${server.port}/v1`, { rejectUnauthorized: false })
  socket.on('error', () => {})
  socket.on('open', () => socket.send('x'.repeat(200_000)))
  await new Promise(resolve => socket.on('close', resolve))
})
test('web pages and plain HTTP get nothing', async () => {
  const socket = new WebSocket(`wss://127.0.0.1:${server.port}/v1`, { rejectUnauthorized: false, origin: 'https://evil.example' })
  await new Promise(resolve => socket.on('error', resolve))
  await assert.rejects(fetch(`http://127.0.0.1:${server.port}/v1`))
})
test('revoking a phone disconnects it and blocks its key', async () => {
  const { link, key, phone } = await pair()
  const { finished } = phone.open('test/forever', {}, () => {})
  finished.catch(() => {})
  assert.equal(server.revoke(phone.device), true)
  assert.equal(await phone.closed, 4001)
  await assert.rejects(Phone.connect({ ...link, ticket: undefined, key, device: phone.device }), { code: 'bridge/unpaired' })
  assert.equal(peers.at(-1).disposed, true)
})
test('streams stay ordered across compressed and plain frames', async () => {
  const { phone } = await pair()
  const seen = []
  await phone.open('test/mixed', {}, item => seen.push(item.i)).finished
  assert.deepEqual(seen, [...Array(60).keys()])
  assert.ok(phone.binaryFrames >= 20)
  await phone.close()
})
test('uplink, concurrent calls, errors, and cancel', async () => {
  const { phone } = await pair()
  const seen = []
  const echo = phone.open('test/echo', {}, item => seen.push(item))
  echo.send('a'); echo.send('b')
  const [slow, quick] = await Promise.all([phone.call('test/slow'), phone.call('test/echo', { q: 1 })])
  assert.equal(slow, 'slow'); assert.deepEqual(quick, { q: 1 }); assert.deepEqual(seen, ['a', 'b'])
  await assert.rejects(phone.call('test/bad'), { code: 'test/failed' })
  const before = aborted
  const forever = phone.open('test/forever', {}, () => {})
  await new Promise(resolve => setTimeout(resolve, 20))
  forever.cancel()
  await new Promise(resolve => setTimeout(resolve, 30))
  assert.equal(aborted, before + 1)
  await phone.close()
})
test('folder browsing lists folders only and validates names', async () => {
  const { phone } = await pair()
  const { path } = await phone.call('bridge/createDirectory', { path: directory, name: 'New project' })
  const listing = await phone.call('bridge/directories', { path: directory })
  assert.ok(listing.entries.some(entry => path.endsWith(entry.name)))
  assert.ok(!listing.entries.some(entry => entry.name === 'b.mjs'))
  await assert.rejects(phone.call('bridge/createDirectory', { path: directory, name: '../x' }), { code: 'bridge/invalid' })
  await assert.rejects(phone.call('bridge/directories', { path: 'relative' }), { code: 'bridge/invalid' })
  await phone.close()
})
test('history trimming keeps the conversation and the paging position', () => {
  const event = (seq, type, data) => ({ type: 'event', event: { type, seq, time: 1, data } })
  const out = slimFollow({ type: 'snapshot', cursor: 5, records: [
    event(1, 'request/header', { huge: 1 }),
    event(2, 'user/message', { id: 'u', source: { kind: 'user' }, content: [{ type: 'text', text: 'hi' }] }),
    event(3, 'user/message', { id: 'r', source: { kind: 'time-context' }, content: [] }),
    event(4, 'assistant/message', { turn: 1, step: 1, stream: [1, 2], message: { id: 'a', content: [{ type: 'text', text: 'y'.repeat(30_000) }] } }),
  ] })
  assert.equal(out.firstSeq, 1)
  assert.deepEqual(out.records.map(record => record.event.seq), [2, 4])
  assert.equal(out.records[1].event.data.stream, undefined)
  assert.equal(out.records[1].event.data.message.content[0].truncated, 30_000)
})

test('chat lists carry a preview instead of every turn', () => {
  const outline = [{ turn: 1, prompt: 'one', response: 'first' }, { turn: 2, prompt: 'two', response: 'second' }, { turn: 3, prompt: '', response: '' }]
  const list = slimList({ total: 1, items: [{ sessionId: 's', projections: { asOfSeq: 1, values: { title: 'T', turnOutline: outline, sessionStats: { turns: 3 } } } }] })
  assert.deepEqual(list, { total: 1, items: [{ sessionId: 's', projections: { asOfSeq: 1, values: { title: 'T', preview: 'second' } } }] })
  assert.equal(slimControl({ type: 'projection', sessionId: 's', seq: 2, changes: [{ key: 'sessionStats', val: {} }] }), undefined)
  assert.deepEqual(slimControl({ type: 'projection', sessionId: 's', seq: 3, changes: [{ key: 'title', val: null }] }).changes, [{ key: 'title', val: null }])
})

test('the DSH version is compared with the newest one DeepSeek publishes', async () => {
  assert.equal(feedVersion('version: 0.4.0-rc.2\nfiles:\n  - url: x\n'), '0.4.0-rc.2')
  assert.equal(feedVersion('<html>'), null)
  assert.ok(isNewer('0.4.0', '0.4.0-rc.2'))
  assert.ok(isNewer('0.4.0-rc.10', '0.4.0-rc.2'))
  assert.ok(isNewer('0.10.0', '0.9.1'))
  assert.ok(!isNewer('0.4.0-rc.2', '0.4.0-rc.2'))
  assert.ok(!isNewer('0.4.0-rc.2', '0.4.0'))
  const offline = await createVersionCheck('0.4.0-rc.2', async () => { throw new Error('offline') })()
  assert.deepEqual(offline, { installed: '0.4.0-rc.2', latest: null, newer: false, installedTested: true, latestTested: false })
  const behind = await createVersionCheck('0.4.0-rc.2', async () => new Response('version: 0.5.0\n'))()
  assert.deepEqual([behind.latest, behind.newer, behind.latestTested], ['0.5.0', true, false])
})

test('a device without a code gets in only after the owner approves it', async () => {
  const owner = newKey()
  const link = parseLink(server.invite().url)
  const paired = await Phone.connect({ ...link, key: owner })
  const key = newKey()
  let waiting
  const asked = new Promise(resolve => { waiting = resolve })
  const joining = Phone.connect({ ...link, ticket: undefined, key, ask: true, onWaiting: waiting })
  await asked
  const [request] = (await paired.call('bridge/status')).requests
  assert.match(request.code, /^\d{6}$/)
  assert.equal(request.name, 'New phone')
  assert.equal(paired.requests[0].id, request.id)
  assert.deepEqual(await paired.call('bridge/approve', { id: request.id }), { approved: true })
  const joined = await joining
  assert.ok(joined.device)
  const again = await Phone.connect({ ...link, ticket: undefined, key, device: joined.device })
  await again.close()
  await joined.close()

  let second
  const askedAgain = new Promise(resolve => { second = resolve })
  const refused = Phone.connect({ ...link, ticket: undefined, key: newKey(), ask: true, onWaiting: second })
  refused.catch(() => {})
  await askedAgain
  const [next] = (await paired.call('bridge/status')).requests
  await paired.call('bridge/deny', { id: next.id })
  await assert.rejects(refused, { code: 'bridge/denied' })
  assert.deepEqual((await paired.call('bridge/status')).requests, [])
  await paired.close()
})

test('alerts follow what a phone asked for and arrive unreadable to the relay', async () => {
  const key = Buffer.alloc(32, 7).toString('base64')
  assert.equal(pushTarget({}), undefined)
  assert.equal(pushTarget({ relay: 'http://x.example', address: '1.a', key }), undefined)
  const push = pushTarget({ relay: 'https://relay.example', address: '1.a', key, events: {} })
  assert.deepEqual(push.events, { input: true, finished: false, schedule: true })
  const { createDecipheriv } = await import('node:crypto')
  const open = (text) => {
    const data = Buffer.from(text, 'base64')
    const cipher = createDecipheriv('aes-256-gcm', Buffer.from(key, 'base64'), data.subarray(0, 12))
    cipher.setAuthTag(data.subarray(-16))
    return Buffer.concat([cipher.update(data.subarray(12, -16)), cipher.final()]).toString()
  }
  assert.equal(open(seal('hello', key)), 'hello')
  const sent = []
  const removed = []
  const store = { identity: { hostId: 'host' }, list: () => [{ id: 'a', push }, { id: 'b' }], setPush: id => removed.push(id) }
  await deliver(store, 'Title', { kind: 'finished', session: 's1', body: 'Finished.' }, async () => new Response(''))
  await deliver(store, 'Title', { kind: 'input', session: 's1', body: 'Needs you.' }, async (url, init) => {
    sent.push([String(url), JSON.parse(init.body)])
    return new Response('', { status: 410 })
  })
  assert.equal(sent.length, 1)
  assert.equal(sent[0][0], 'https://relay.example/v1/push')
  assert.deepEqual(JSON.parse(open(sent[0][1].alert)), { t: 'Title', b: 'Needs you.', c: 's1', h: 'host' })
  assert.deepEqual(removed, ['a'])

  const listeners = {}
  const alerts = []
  let clock = 0
  watch({ on: (name, listener) => { listeners[name] = listener } }, alert => alerts.push(alert), () => clock)
  const session = { id: 's2' }
  assert.equal(listeners['approval/request']({ agent: { session }, toolName: 'bash' }, () => 'passed on'), 'passed on')
  listeners['session/event'](session, { type: 'turn/start' })
  listeners['session/event'](session, { type: 'turn/end', data: { reason: { kind: 'done' } } })
  listeners['session/event'](session, { type: 'turn/start' })
  clock = 60_000
  listeners['session/event'](session, { type: 'turn/end', data: {} })
  listeners['session/event'](session, { type: 'user/message', data: { source: { kind: 'schedule' } } })
  listeners['session/event'](session, { type: 'turn/end', data: {} })
  assert.deepEqual(alerts.map(alert => alert.kind), ['input', 'finished', 'schedule'])
})

test('a finished alert carries the turn\'s last text answer, never its reasoning', () => {
  const listeners = {}
  const alerts = []
  let clock = 0
  watch({ on: (name, listener) => { listeners[name] = listener } }, alert => alerts.push(alert), () => clock)
  const session = { id: 's1' }
  listeners['session/event'](session, { type: 'turn/start' })
  listeners['session/event'](session, { type: 'assistant/message', data: { message: { content: [{ type: 'text', text: 'An earlier answer.' }] } } })
  listeners['session/event'](session, { type: 'assistant/message', data: { message: { content: [
    { type: 'reasoning', text: 'Reasoning is not notification text.' },
    { type: 'text', text: '  The final answer\n\nwith useful details.  ' },
  ] } } })
  clock = 60_000
  listeners['session/event'](session, { type: 'turn/end', data: {} })
  assert.equal(alerts[0].body, 'The final answer with useful details.')

  listeners['session/event'](session, { type: 'turn/start' })
  listeners['session/event'](session, { type: 'assistant/message', data: { message: { content: [{ type: 'reasoning', text: 'Do not send this.' }] } } })
  clock = 120_000
  listeners['session/event'](session, { type: 'turn/end', data: {} })
  assert.equal(alerts[1].body, 'Finished.')
})

test('a project folder\'s instructions can be read and saved', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'proj-'))
  const phone = await Phone.connect({ ...invite(), key: newKey() })
  assert.deepEqual(await phone.call('bridge/instructions', { path: folder }), { file: 'AGENTS.md', text: '' })
  await phone.call('bridge/saveInstructions', { path: folder, text: '' })
  await assert.rejects(readFile(join(folder, 'AGENTS.md')))
  await phone.call('bridge/saveInstructions', { path: folder, text: 'Be brief.' })
  assert.equal(await readFile(join(folder, 'AGENTS.md'), 'utf8'), 'Be brief.')
  await assert.rejects(phone.call('bridge/instructions', { path: 'relative' }), { code: 'bridge/invalid' })
  await phone.close()
})
