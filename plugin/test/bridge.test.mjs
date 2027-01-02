import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createDecipheriv } from 'node:crypto'
import { mkdtemp, open, readFile, stat } from 'node:fs/promises'
import { hostname, tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, before, test } from 'node:test'
import { pathToFileURL } from 'node:url'
import { build } from 'esbuild'
import WebSocket from 'ws'
import { newKey, parseLink, Phone } from './phone.mjs'

const directory = await mkdtemp(join(tmpdir(), 'bridge-test-'))
await build({ stdin: { contents: "export * from './src/server.ts'; export * from './src/store.ts'; export * from './src/slim.ts'; export * from './src/dsh.ts'; export * from './src/push.ts'; export * from './src/directories.ts'; export * from './src/platform.ts'", resolveDir: '.', loader: 'ts' }, outfile: join(directory, 'b.mjs'), bundle: true, platform: 'node', format: 'esm', banner: { js: "import { createRequire } from 'node:module'; const require = createRequire(import.meta.url);" } })
const { BridgeServer, BridgeStore, createVersionCheck, feedVersion, isNewer, deliver, deliverActivity, registerActivity, unregisterActivity, chatOf, pushTarget, activityChat, activityTarget, seal, watch, watchActivity, slimControl, slimFollow, slimList, updateFeed, folderLocation, folderNameAllowed, absoluteFolderPath, directoryFailureMessage, computerNoun, phoneAddresses, localNames, isHiddenFolder } = await import(pathToFileURL(join(directory, 'b.mjs')).href)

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
const settle = async () => { for (let i = 0; i < 4; i += 1) await new Promise(resolve => setImmediate(resolve)) }
const waitFor = async (predicate, timeout = 1_000) => {
  const start = Date.now()
  while (!predicate()) {
    if (Date.now() - start > timeout) throw new Error('timed out waiting')
    await new Promise(resolve => setTimeout(resolve, 5))
  }
}
const deferred = () => {
  let resolve
  let reject
  const promise = new Promise((res, rej) => { resolve = res; reject = rej })
  return { promise, resolve, reject }
}
const unseal = (text, key) => {
  const data = Buffer.from(text, 'base64')
  const cipher = createDecipheriv('aes-256-gcm', Buffer.from(key, 'base64'), data.subarray(0, 12))
  cipher.setAuthTag(data.subarray(-16))
  return Buffer.concat([cipher.update(data.subarray(12, -16)), cipher.final()]).toString()
}

/** Activity events without what is waited for and for how long it ran, which have their own tests. */
const plain = events => events.map(({ ask: _ask, seconds: _seconds, ...event }) => event)

/** A minimal cordis-like event bus with waterfall and emit, plus a scripted session list. */
function activityWorld(items = []) {
  const listeners = new Map()
  const on = (name, listener, options) => {
    const list = listeners.get(name) ?? []
    if (options?.prepend) list.unshift(listener)
    else list.push(listener)
    listeners.set(name, list)
  }
  const emit = (name, ...args) => {
    for (const listener of [...(listeners.get(name) ?? [])]) listener(...args)
  }
  const waterfall = (name, ...args) => {
    const list = [...(listeners.get(name) ?? [])]
    const inner = args.pop()
    let index = 0
    const dispatch = () => {
      while (index < list.length) {
        const listener = list[index++]
        let called = false
        const next = () => {
          if (called) throw new Error('next() called multiple times')
          called = true
          return dispatch()
        }
        return listener(...args, next)
      }
      return inner()
    }
    return dispatch()
  }
  const gateway = {
    openPeer: () => ({ dispose: async () => {} }),
    async call(endpoint) {
      if (endpoint === 'session/list') return { items }
      throw new Error('nope')
    },
    failure: error => ({ code: error.code ?? 'x', message: error.message }),
  }
  return { ctx: { on }, gateway, emit, waterfall, listeners, items }
}

/** Effective DACL trustee SIDs of one NTFS path, read through .NET so it is not locale-dependent. */
function windowsAcl(target) {
  const escaped = target.replaceAll("'", "''")
  const powershell = join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
  const script = [
    `$target = '${escaped}'`,
    'if ([IO.Directory]::Exists($target)) { $acl = [IO.Directory]::GetAccessControl($target) } else { $acl = [IO.File]::GetAccessControl($target) }',
    '$current = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value',
    '$sids = @($acl.Access | ForEach-Object { try { $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { $_.IdentityReference.Value } })',
    'ConvertTo-Json -Compress @{ current = $current; sids = $sids }',
  ].join('; ')
  const output = execFileSync(powershell, ['-NoProfile', '-NonInteractive', '-Command', script], { encoding: 'utf8' })
  const parsed = JSON.parse(output.trim())
  return { current: parsed.current, sids: [].concat(parsed.sids ?? []) }
}

test('changed files join the journal while DSH still has them', () => {
  const event = { type: 'event', event: { type: 'workspace/changes', seq: 9, time: 1, data: { turn: 2 } } }
  const summary = { files: [{ path: 'a', display: 'a', added: 1, deleted: 0 }], total: 1, added: 1, deleted: 0, cwd: '/x' }
  assert.deepEqual(slimFollow(event, seq => seq === 9 ? summary : undefined).event.data, { turn: 2, files: summary.files, total: 1, added: 1, deleted: 0 })
  assert.equal(slimFollow(event, () => undefined), undefined)
  assert.equal(slimFollow(event), undefined)
})
test('state files are private on POSIX', { skip: process.platform === 'win32' }, async () => {
  assert.equal((await stat(join(directory, 'state'))).mode & 0o777, 0o700)
  assert.equal((await stat(join(directory, 'state/identity.json'))).mode & 0o777, 0o600)
})
test('Windows state files are restricted to the current user by an NTFS ACL', { skip: process.platform !== 'win32' }, async () => {
  const aclDirectory = join(directory, 'acl-state')
  const aclStore = new BridgeStore(aclDirectory)
  aclStore.add({ id: 'acl-device', publicKey: 'acl-test-key', name: 'ACL test', model: 'Node', pairedAt: 1, lastSeenAt: 1 })
  aclStore.touch('acl-device', { name: 'ACL test replaced' })
  assert.equal(new BridgeStore(aclDirectory).get('acl-device').name, 'ACL test replaced')
  for (const target of [aclDirectory, join(aclDirectory, 'identity.json'), join(aclDirectory, 'devices.json')]) {
    const { current, sids } = windowsAcl(target)
    assert.ok(sids.length > 0, `${target} has no ACL entries`)
    assert.deepEqual([...new Set(sids)], [current], `${target} is accessible to someone other than the current user`)
  }
})
test('Windows state files can be replaced while another program reads them', { skip: process.platform !== 'win32' }, async () => {
  const busyDirectory = join(directory, 'busy-state')
  const busyStore = new BridgeStore(busyDirectory)
  busyStore.add({ id: 'busy', publicKey: 'busy-key', name: 'before', model: 'Node', pairedAt: 1, lastSeenAt: 1 })
  const reader = await open(join(busyDirectory, 'devices.json'), 'r')
  try { busyStore.touch('busy', { name: 'after' }) } finally { await reader.close() }
  assert.equal(new BridgeStore(busyDirectory).get('busy').name, 'after')
})
test('pairs, reconnects with the same key, and stores no secret', async () => {
  const { link, key, phone } = await pair()
  assert.deepEqual(await phone.call('test/echo', { a: 1 }), { a: 1 })
  await phone.close()
  const again = await Phone.connect({ ...link, ticket: undefined, key, device: phone.device })
  assert.equal(again.device, phone.device)
  await again.close()
  assert.ok(!(await readFile(join(directory, 'state/devices.json'), 'utf8')).includes(link.ticket))
  if (process.platform !== 'win32') assert.equal((await stat(join(directory, 'state/devices.json'))).mode & 0o777, 0o600)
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
  await assert.rejects(Phone.connect({ ...base, key, device: 'someone' }), { code: 'bridge/unpaired', message: `This phone is no longer paired with this ${computerNoun()}.` })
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
  assert.equal(phone.denied?.message, `This phone was removed from this ${computerNoun()}.`)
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
test('Windows drive roots and UNC paths get sensible folder names and parents', () => {
  assert.deepEqual(folderLocation('C:\\', 'win32'), { name: 'C:\\', parent: null })
  assert.deepEqual(folderLocation('D:\\', 'win32'), { name: 'D:\\', parent: null })
  assert.deepEqual(folderLocation('C:\\Users\\me', 'win32'), { name: 'me', parent: 'C:\\Users' })
  assert.deepEqual(folderLocation('\\\\server\\share', 'win32'), { name: 'share', parent: null })
  assert.deepEqual(folderLocation('\\\\server\\share\\', 'win32'), { name: 'share', parent: null })
  assert.deepEqual(folderLocation('\\\\server\\share\\folder', 'win32'), { name: 'folder', parent: '\\\\server\\share\\' })
  assert.deepEqual(folderLocation('/', 'linux'), { name: '/', parent: null })
  assert.deepEqual(folderLocation('/Users/me', 'darwin'), { name: 'me', parent: '/Users' })
})
test('folder browsing leaves out what the computer itself hides', () => {
  for (const name of ['AppData', '$RECYCLE.BIN', '$Recycle.Bin', 'System Volume Information']) assert.ok(isHiddenFolder(name, false, 'win32'), name)
  // Old Windows folder names are links that refuse to open. A real folder with the same name is the person's own.
  for (const name of ['Application Data', 'Cookies', 'My Documents', 'Templates', 'Documents and Settings']) {
    assert.ok(isHiddenFolder(name, true, 'win32'), name)
    assert.ok(!isHiddenFolder(name, false, 'win32'), name)
  }
  for (const name of ['Documents', 'Projects']) assert.ok(!isHiddenFolder(name, true, 'win32'), name)
  for (const platform of ['win32', 'linux', 'darwin']) assert.ok(isHiddenFolder('.git', false, platform), platform)
  for (const name of ['AppData', '$RECYCLE.BIN', 'Cookies']) assert.ok(!isHiddenFolder(name, true, 'linux'), name)
})
test('folder names reject what Windows cannot store while POSIX names stay as they were', () => {
  for (const good of ['New project', 'café', 'a.b', 'CONsole', 'COM10']) assert.ok(folderNameAllowed(good, 'win32'), good)
  for (const bad of ['CON', 'con.txt', 'NUL', 'aux', 'COM1', 'LPT9', 'COM¹', 'CONIN$', 'bad:name', 'what?', 'a<b', 'a|b', 'a"b', 'a*b', 'trail.', 'tab\tname']) {
    assert.equal(folderNameAllowed(bad, 'win32'), false, bad)
  }
  for (const bad of ['', ' ', '.', '..', ' .. ', 'a/b', 'a\\b', 'a\0b', null]) {
    assert.equal(folderNameAllowed(bad, 'darwin'), false, JSON.stringify(bad))
  }
  assert.equal(folderNameAllowed('a:b', 'darwin'), true)
  assert.equal(folderNameAllowed('CON', 'darwin'), true)
})
test('absolute folder paths accept Windows drive and UNC roots and reject drive-relative paths', () => {
  assert.equal(absoluteFolderPath('C:\\', 'win32'), 'C:\\')
  assert.equal(absoluteFolderPath('C:\\Users\\me', 'win32'), 'C:\\Users\\me')
  assert.equal(absoluteFolderPath('\\\\server\\share', 'win32'), '\\\\server\\share')
  for (const bad of ['C:', 'C:foo', 'relative', '', undefined, 7]) {
    assert.throws(() => absoluteFolderPath(bad, 'win32'), error => error.failure.code === 'bridge/invalid', String(bad))
  }
  assert.equal(absoluteFolderPath('/Users/me', 'darwin'), '/Users/me')
  assert.throws(() => absoluteFolderPath('C:\\Users', 'darwin'), error => error.failure.code === 'bridge/invalid')
})
test('folder errors and computer wording follow the host platform', () => {
  assert.equal(directoryFailureMessage('EPERM', 'C:\\Users', 'win32'), "Windows does not let DSH read C:\\Users. Check the folder's permissions in Windows.")
  assert.equal(directoryFailureMessage('EACCES', '/Users/me', 'darwin'), 'macOS does not let DSH read /Users/me. Allow it under Privacy & Security on the Mac.')
  assert.equal(directoryFailureMessage('EPERM', '/home/me', 'linux'), "This computer does not let DSH read /home/me. Check the folder's permissions.")
  assert.equal(directoryFailureMessage('ENOENT', 'C:\\missing', 'win32'), 'C:\\missing does not exist.')
  assert.equal(directoryFailureMessage('EEXIST', 'C:\\there', 'win32'), 'C:\\there already exists.')
  assert.equal(directoryFailureMessage('EIO', 'x', 'win32'), 'Could not open x.')
  assert.equal(computerNoun('darwin'), 'Mac')
  assert.equal(computerNoun('win32'), 'PC')
  assert.equal(computerNoun('linux'), 'computer')
})
test('a server full of container networks still offers the phone its LAN, VPN and name', () => {
  const on = (address, more = {}) => [{ address, family: 'IPv4', internal: false, ...more }]
  // The shape of a real ZimaOS server: one network card, Tailscale, and a bridge per Docker app.
  const interfaces = { lo: on('127.0.0.1', { internal: true }), eth0: on('192.168.1.20'), virbr0: on('192.168.122.1'), docker0: on('172.17.0.1') }
  for (let index = 0; index < 22; index += 1) interfaces[`br-${(0xb2e9b7157800 + index).toString(16)}`] = on(`172.${18 + index}.0.1`)
  interfaces.veth12ab34c = on('169.254.3.4')
  interfaces.tailscale0 = on('100.100.1.2')
  assert.deepEqual(phoneAddresses(interfaces, ['nas', 'nas.local']), ['192.168.1.20', '100.100.1.2', 'nas', 'nas.local'])
  // A bridge someone made for the network card carries the LAN address, as on Proxmox and Unraid.
  assert.deepEqual(phoneAddresses({ br0: on('192.168.1.5'), 'br-lan': on('10.0.0.5') }, ['nas']), ['192.168.1.5', '10.0.0.5', 'nas'])
  // Many LAN addresses never push out the VPN address or the names.
  const many = Object.fromEntries(Array.from({ length: 12 }, (_, index) => [`eth${index}`, on(`10.0.${index}.1`)]))
  const offered = phoneAddresses({ ...many, tailscale0: on('100.100.1.2') }, ['nas', 'nas.local'])
  assert.equal(offered.length, 8)
  assert.deepEqual(offered.slice(-3), ['100.100.1.2', 'nas', 'nas.local'])
})
test('a computer is offered by its plain name and its name on the local network', () => {
  assert.deepEqual(localNames('GHOST'), ['GHOST', 'GHOST.local'])
  assert.deepEqual(localNames('nas.local'), ['nas.local'])
  assert.deepEqual(localNames('nas.example.org'), ['nas.example.org'])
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
  const offline = await createVersionCheck('0.4.0-rc.2', async () => { throw new Error('offline') }, 'darwin', 'arm64')()
  assert.deepEqual(offline, { installed: '0.4.0-rc.2', latest: null, newer: false, installedTested: true, latestTested: false })
  const behind = await createVersionCheck('0.4.0-rc.2', async () => new Response('version: 0.5.0\n'), 'darwin', 'arm64')()
  assert.deepEqual([behind.latest, behind.newer, behind.latestTested], ['0.5.0', true, false])
})

test('update checks read only the verified official feed for the host platform', async () => {
  assert.equal(updateFeed('darwin', 'arm64'), 'https://download.deepseek.com/dsh-desk/feeds/mac-arm64/stable-mac.yml')
  assert.equal(updateFeed('darwin', 'x64'), 'https://download.deepseek.com/dsh-desk/feeds/mac-x64/stable-mac.yml')
  assert.equal(updateFeed('win32', 'x64'), 'https://download.deepseek.com/dsh-desk/feeds/win-x64/stable.yml')
  assert.equal(updateFeed('linux', 'x64'), 'https://download.deepseek.com/dsh-desk/feeds/linux-x64/stable-linux.yml')
  for (const [platform, arch] of [['win32', 'arm64'], ['win32', 'ia32'], ['linux', 'arm64'], ['freebsd', 'x64']]) {
    assert.equal(updateFeed(platform, arch), null, `${platform}/${arch}`)
  }
  const calls = []
  const download = async (url) => { calls.push(String(url)); return new Response('version: 0.5.0\n') }
  const windows = await createVersionCheck('0.4.0-rc.2', download, 'win32', 'x64')()
  assert.deepEqual([windows.latest, windows.newer], ['0.5.0', true])
  assert.deepEqual(calls, ['https://download.deepseek.com/dsh-desk/feeds/win-x64/stable.yml'])
  calls.length = 0
  for (const [platform, arch] of [['win32', 'arm64'], ['win32', 'ia32'], ['linux', 'arm64']]) {
    const none = await createVersionCheck('0.4.0-rc.2', download, platform, arch)()
    assert.deepEqual([none.latest, none.newer], [null, false], `${platform}/${arch}`)
  }
  assert.deepEqual(calls, [])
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

test('a prepended approval watcher tags DSH\'s request before forwarding and gives each alert the same unique ID', async () => {
  const world = activityWorld([])
  const alerts = []
  const forwarded = []
  // A plain listener registered first stands in for DSH's own approval forwarding:
  // only a prepended watcher runs ahead of it and can add the ID it forwards.
  world.ctx.on('approval/request', (request, next) => {
    forwarded.push(request)
    return next()
  })
  watch(world.ctx, alert => alerts.push(alert), () => 0)

  const request = { agent: { session: { id: 's1' } }, toolName: 'bash', extra: { keep: true } }
  assert.equal(world.waterfall('approval/request', request, () => 'allowed-once'), 'allowed-once')
  const id = request.dshRemoteApprovalId
  assert.equal(typeof id, 'string')
  assert.match(id, /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/)
  assert.ok(Object.keys(request).includes('dshRemoteApprovalId'))
  assert.equal(JSON.parse(JSON.stringify(request)).dshRemoteApprovalId, id)
  assert.equal(forwarded.length, 1)
  assert.equal(forwarded[0], request)
  assert.equal(forwarded[0].dshRemoteApprovalId, id)
  assert.equal(forwarded[0].toolName, 'bash')
  assert.deepEqual(forwarded[0].extra, { keep: true })
  assert.equal(alerts.length, 1)
  assert.equal(alerts[0].kind, 'input')
  assert.equal(alerts[0].approval, id)
  assert.equal(alerts[0].body, 'Needs your approval to use bash.')

  // Async and rejected outcomes reach the caller unchanged.
  const outcome = { approved: true }
  let release
  const pending = world.waterfall('approval/request', { agent: { session: { id: 's1' } }, toolName: 'edit' }, () => new Promise(resolve => { release = () => resolve(outcome) }))
  assert.ok(pending instanceof Promise)
  release()
  assert.equal(await pending, outcome)
  const reason = new Error('denied')
  await assert.rejects(world.waterfall('approval/request', { agent: { session: { id: 's1' } }, toolName: 'write' }, () => Promise.reject(reason)), error => error === reason)

  // Each approval request gets a fresh ID, and its alert carries that exact ID.
  assert.equal(forwarded.length, 3)
  assert.equal(alerts.length, 3)
  const ids = alerts.map(alert => alert.approval)
  assert.equal(new Set(ids).size, 3)
  assert.equal(new Set([...forwarded.map(entry => entry.dshRemoteApprovalId), ...ids]).size, 3)
  for (let index = 0; index < 3; index += 1) assert.equal(alerts[index].approval, forwarded[index].dshRemoteApprovalId)

  // User questions keep their request and alert untouched.
  const question = { agent: { session: { id: 's1' } }, questions: [{ question: 'Proceed?' }] }
  let answer
  const asked = world.waterfall('user-questions/request', question, () => new Promise(resolve => { answer = () => resolve('yes') }))
  answer()
  assert.equal(await asked, 'yes')
  assert.equal('dshRemoteApprovalId' in question, false)
  assert.equal(alerts.length, 4)
  assert.equal(alerts[3].kind, 'input')
  assert.equal(alerts[3].body, 'Proceed?')
  assert.equal('approval' in alerts[3], false)
})

test('only encrypted approval pushes add k/r; question and ordinary alerts keep the legacy schema', async () => {
  const key = Buffer.alloc(32, 21).toString('base64')
  const world = activityWorld([])
  const alerts = []
  let clock = 0
  watch(world.ctx, alert => alerts.push(alert), () => clock)

  const approvalRequest = { agent: { session: { id: 's9' } }, toolName: 'bash' }
  assert.equal(world.waterfall('approval/request', approvalRequest, () => 'allowed-once'), 'allowed-once')
  let release
  const asked = world.waterfall('user-questions/request', { agent: { session: { id: 's9' } }, questions: [{ question: 'Which color?' }] }, () => new Promise(resolve => { release = () => resolve('blue') }))
  release()
  assert.equal(await asked, 'blue')
  const session = { id: 's9' }
  world.emit('session/event', session, { type: 'turn/start' })
  clock = 60_000
  world.emit('session/event', session, { type: 'turn/end', data: {} })
  assert.deepEqual(alerts.map(alert => alert.kind), ['input', 'input', 'finished'])

  const approvalId = approvalRequest.dshRemoteApprovalId
  assert.equal(alerts[0].approval, approvalId)
  assert.equal('approval' in alerts[1], false)
  assert.equal('approval' in alerts[2], false)

  const push = pushTarget({ relay: 'https://relay.example', address: '1.a', key, events: { finished: true } })
  const sent = []
  const store = { identity: { hostId: 'host' }, list: () => [{ id: 'a', push }], setPush: () => {} }
  const post = async (url, init) => {
    sent.push({ url: String(url), raw: init.body, body: JSON.parse(init.body) })
    return new Response('')
  }
  await deliver(store, 'Title', alerts[0], post)
  await deliver(store, 'Title', alerts[1], post)
  await deliver(store, 'Title', alerts[2], post)

  assert.equal(sent.length, 3)
  assert.deepEqual(JSON.parse(unseal(sent[0].body.alert, key)), {
    t: 'Title', b: 'Needs your approval to use bash.', c: 's9', h: 'host', k: 'approval', r: approvalId,
  })
  assert.deepEqual(JSON.parse(unseal(sent[1].body.alert, key)), { t: 'Title', b: 'Which color?', c: 's9', h: 'host' })
  assert.deepEqual(JSON.parse(unseal(sent[2].body.alert, key)), { t: 'Title', b: 'Finished.', c: 's9', h: 'host' })
  for (const entry of sent) {
    assert.deepEqual(Object.keys(entry.body).sort(), ['address', 'alert', 'collapse'])
    assert.ok(!entry.raw.includes(approvalId), 'approval ID must only appear inside ciphertext')
  }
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

test('activity registrations accept only usable relays, tokens, chats, and start times', () => {
  const key = Buffer.alloc(32, 9).toString('base64')
  const good = { chat: 'chat-1', relay: 'https://relay.example', address: '1.a', key, startedAt: 1_700_000_000 }
  assert.deepEqual(activityTarget(good), good)
  assert.equal(activityChat('  '), undefined)
  for (const chat of ['', '   ', 'c'.repeat(201), 7, null, undefined]) assert.equal(activityTarget({ ...good, chat }), undefined, String(chat))
  assert.equal(activityTarget({ ...good, chat: 'c'.repeat(200) }).chat, 'c'.repeat(200))
  for (const relay of ['http://relay.example', `https://${'r'.repeat(193)}`, 7, undefined]) assert.equal(activityTarget({ ...good, relay }), undefined, String(relay))
  assert.equal(activityTarget({ ...good, relay: `https://${'r'.repeat(192)}` }).relay.length, 200)
  for (const address of ['a'.repeat(601), 7, undefined]) assert.equal(activityTarget({ ...good, address }), undefined, String(address))
  assert.equal(activityTarget({ ...good, address: 'a'.repeat(600) }).address.length, 600)
  for (const credential of [Buffer.alloc(31, 1).toString('base64'), Buffer.alloc(33, 1).toString('base64'), 'not-base64', 7, undefined]) assert.equal(activityTarget({ ...good, key: credential }), undefined, String(credential))
  for (const startedAt of [0, -1, 1.5, Number.MAX_SAFE_INTEGER + 1, '1700000000', null, undefined, NaN]) assert.equal(activityTarget({ ...good, startedAt }), undefined, String(startedAt))
  assert.equal(activityTarget({ ...good, startedAt: 1 }).startedAt, 1)
  const withActivity = { ...good, activity: 'activity-1' }
  assert.deepEqual(activityTarget(withActivity), withActivity)
  for (const activity of ['', '   ', 'a'.repeat(201), 7, null]) assert.equal(activityTarget({ ...good, activity }), undefined, String(activity))
  assert.equal(activityTarget({ ...good, activity: 'a'.repeat(200) }).activity.length, 200)
  assert.equal(activityTarget(good).activity, undefined)
  assert.equal(pushTarget({ relay: 'http://x.example', address: '1.a', key }), undefined)
})

test('activity pushes are sealed per phone and use update for working/waiting and end for finished/failed', async () => {
  const key = Buffer.alloc(32, 5).toString('base64')
  const otherKey = Buffer.alloc(32, 6).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-deliver'))
  for (const id of ['phone-a', 'phone-b', 'phone-c']) activityStore.add({ id, publicKey: `pk-${id}`, name: id, model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const target = (chat, address, secret, startedAt) => ({ chat, relay: 'https://activity-relay.example', address, key: secret, startedAt })
  activityStore.setActivity('phone-a', target('chat-1', 'addr-a', key, 1_700_000_000))
  activityStore.setActivity('phone-b', target('chat-1', 'addr-b', otherKey, 1_700_000_050))
  activityStore.setActivity('phone-a', target('chat-2', 'addr-2', key, 1_700_000_100))
  const sent = []
  const respond = status => async (url, init) => {
    sent.push({ url: String(url), init, body: JSON.parse(init.body) })
    return new Response('', { status })
  }
  const take = () => sent.splice(0)
  const now = () => 1_700_000_123_456
  const secretFor = address => address === 'addr-b' ? otherKey : key

  await deliverActivity(activityStore, { chat: 'chat-1', title: 'T'.repeat(150), status: 'working' }, respond(200), now)
  const working = take()
  assert.equal(working.length, 2)
  for (const { url, init, body } of working) {
    assert.equal(url, 'https://activity-relay.example/v1/activity')
    assert.equal(init.method, 'POST')
    assert.equal(init.headers['content-type'], 'application/json')
    assert.deepEqual(Object.keys(body).sort(), ['address', 'event', 'state', 'timestamp'])
    assert.equal(body.event, 'update')
    assert.equal(body.timestamp, 1_700_000_123)
  }
  const first = working.find(entry => entry.body.address === 'addr-a')
  const second = working.find(entry => entry.body.address === 'addr-b')
  assert.deepEqual(JSON.parse(unseal(first.body.state, key)), { t: 'T'.repeat(120), s: 'working', b: 1_700_000_000, c: 'chat-1', h: activityStore.identity.hostId })
  assert.deepEqual(JSON.parse(unseal(second.body.state, otherKey)), { t: 'T'.repeat(120), s: 'working', b: 1_700_000_050, c: 'chat-1', h: activityStore.identity.hostId })
  assert.ok(!JSON.stringify(working).includes('TTTT'))
  assert.ok(!JSON.stringify(working).includes(activityStore.identity.hostId))

  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'waiting' }, respond(200), now)
  const waiting = take()
  assert.equal(waiting.length, 2)
  assert.ok(waiting.every(entry => entry.body.event === 'update'))
  assert.ok(waiting.every(entry => JSON.parse(unseal(entry.body.state, secretFor(entry.body.address))).s === 'waiting'))
  assert.ok(waiting.every(entry => entry.body.timestamp === 1_700_000_124))
  assert.equal(activityStore.get('phone-a').activity.length, 2)

  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'finished' }, respond(200), now)
  const finished = take()
  assert.equal(finished.length, 2)
  assert.ok(finished.every(entry => entry.body.event === 'end'))
  assert.ok(finished.every(entry => JSON.parse(unseal(entry.body.state, secretFor(entry.body.address))).s === 'finished'))
  assert.ok(finished.every(entry => entry.body.timestamp === 1_700_000_125))
  assert.deepEqual(activityStore.get('phone-a').activity.map(entry => entry.chat), ['chat-2'])
  assert.equal(activityStore.get('phone-b').activity, undefined)

  // A failed end is kept across network/429/5xx failures so a later replay can retry it.
  const failed = []
  let mode = 'offline'
  activityStore.setActivity('phone-b', target('chat-2', 'addr-b', otherKey, 1_700_000_200))
  const flaky = async (_url, init) => {
    failed.push(JSON.parse(init.body))
    if (mode === 'offline') throw new Error('offline')
    if (mode === '429') return new Response('', { status: 429 })
    if (mode === '500') return new Response('', { status: 500 })
    return new Response('')
  }
  const failedEvent = { chat: 'chat-2', title: 'Chat', status: 'failed' }
  for (const next of ['offline', '429', '500']) {
    mode = next
    await deliverActivity(activityStore, failedEvent, flaky, now, [60_000])
    assert.equal(activityStore.get('phone-a').activity?.length, 1, next)
    assert.equal(activityStore.get('phone-b').activity?.length, 1, next)
  }
  assert.deepEqual(failed.map(entry => entry.timestamp), [1_700_000_123, 1_700_000_123, 1_700_000_124, 1_700_000_124, 1_700_000_125, 1_700_000_125])
  assert.ok(failed.every(entry => entry.event === 'end'))
  assert.ok(failed.every(entry => JSON.parse(unseal(entry.state, secretFor(entry.address))).s === 'failed'))
  mode = 'accepted'
  await deliverActivity(activityStore, failedEvent, flaky, now, [60_000])
  assert.equal(failed.length, 8)
  assert.deepEqual(failed.slice(6).map(entry => entry.timestamp), [1_700_000_126, 1_700_000_126])
  assert.equal(activityStore.get('phone-a').activity, undefined)
  assert.equal(activityStore.get('phone-b').activity, undefined)
})

test('activity tokens the relay says are gone or forbidden are forgotten while transient failures keep them', async () => {
  const key = Buffer.alloc(32, 2).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-invalid'))
  activityStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  activityStore.add({ id: 'phone-b', publicKey: 'pk-b', name: 'B', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const make = (address, chat = 'chat-1') => ({ chat, relay: 'https://relay.example', address, key, startedAt: 1_700_000_000 })
  activityStore.setActivity('phone-a', make('addr-a'))
  activityStore.setActivity('phone-b', make('addr-b'))
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'waiting' }, async (_url, init) => new Response('', { status: JSON.parse(init.body).address === 'addr-a' ? 410 : 403 }))
  assert.equal(activityStore.get('phone-a').activity, undefined)
  assert.equal(activityStore.get('phone-b').activity, undefined)

  activityStore.setActivity('phone-a', make('addr-a'))
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'working' }, async () => new Response('', { status: 500 }))
  assert.equal(activityStore.get('phone-a').activity?.length, 1)
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'working' }, async () => { throw new Error('offline') })
  assert.equal(activityStore.get('phone-a').activity?.length, 1)
  await deliverActivity(activityStore, { chat: 'other', title: 'Other', status: 'working' }, async () => { throw new Error('should not send') })
  assert.equal(activityStore.get('phone-a').activity?.length, 1)

  // A definitive 410/403 retires an ended registration too.
  for (const status of [410, 403]) {
    const chat = `chat-${status}`
    activityStore.setActivity('phone-a', make('addr-a', chat))
    await deliverActivity(activityStore, { chat, title: 'Chat', status: 'finished' }, async () => new Response('', { status }))
    assert.equal(activityStore.get('phone-a').activity?.some(entry => entry.chat === chat), false, String(status))
  }
})

test('activity delivery is serialized per chat with monotonic timestamps and snapshot removals', async () => {
  const key = Buffer.alloc(32, 3).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-order'))
  activityStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const target = (address, startedAt, activity) => ({ chat: 'chat-1', relay: 'https://relay.example', address, key, startedAt, ...(activity !== undefined && { activity }) })
  activityStore.setActivity('phone-a', target('addr-a', 1_800_000_000, 'act-a'))
  const calls = []
  const gate = deferred()
  const post = async (_url, init) => {
    calls.push(JSON.parse(init.body))
    if (calls.length === 1) {
      await gate.promise
      return new Response('')
    }
    return new Response('')
  }
  const now = () => 1_800_000_000_000
  const deliveries = [
    deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'working' }, post, now),
    deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'waiting' }, post, now),
    deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'finished' }, post, now),
  ]
  await settle()
  assert.equal(calls.length, 1)
  assert.equal(calls[0].event, 'update')
  gate.resolve()
  await Promise.all(deliveries)
  assert.equal(calls.length, 3)
  assert.deepEqual(calls.map(call => call.event), ['update', 'update', 'end'])
  assert.deepEqual(calls.map(call => call.timestamp), [1_800_000_000, 1_800_000_001, 1_800_000_002])
  assert.deepEqual(calls.map(call => JSON.parse(unseal(call.state, key)).s), ['working', 'waiting', 'finished'])
  assert.equal(activityStore.get('phone-a').activity, undefined)

  // An old end completing after a same-second same-address replacement must not remove it;
  // the ActivityKit activity id distinguishes the two generations.
  activityStore.setActivity('phone-a', target('addr-old', 1_800_000_000, 'act-old'))
  const endGate = deferred()
  const endCalls = []
  const endPost = async (_url, init) => {
    endCalls.push(JSON.parse(init.body))
    await endGate.promise
    return new Response('')
  }
  const ending = deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'finished', timestamp: 1_800_000_050 }, endPost)
  await settle()
  assert.equal(endCalls.length, 1)
  const replacement = target('addr-old', 1_800_000_000, 'act-new')
  activityStore.setActivity('phone-a', replacement)
  endGate.resolve()
  await ending
  assert.deepEqual(activityStore.get('phone-a').activity, [replacement])

  // The same holds for a definite 410/403 that was already in flight.
  for (const status of [410, 403]) {
    const old = target(`addr-${status}-old`, 1_800_000_000, `act-${status}-old`)
    const fresh = target(`addr-${status}-new`, 1_800_000_000, `act-${status}-new`)
    activityStore.setActivity('phone-a', old)
    const goneGate = deferred()
    const updating = deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'waiting', timestamp: 1_800_000_060 }, async () => {
      await goneGate.promise
      return new Response('', { status })
    })
    await settle()
    activityStore.setActivity('phone-a', fresh)
    goneGate.resolve()
    await updating
    assert.deepEqual(activityStore.get('phone-a').activity, [fresh], String(status))
  }
})

test('a terminal state retries automatically with bounded backoff and cancels on acceptance or a newer state', async () => {
  const key = Buffer.alloc(32, 8).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-retry'))
  activityStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const target = chat => ({ chat, relay: 'https://relay.example', address: 'addr-a', key, startedAt: 1_800_000_000, activity: 'act-a' })
  const now = () => 1_800_000_000_000

  // Two transient failures followed by acceptance: retries are serialized and monotonic.
  activityStore.setActivity('phone-a', target('chat-1'))
  const calls = []
  const statuses = [500, 429, 200]
  const post = async (_url, init) => {
    calls.push(JSON.parse(init.body))
    return new Response('', { status: statuses.shift() ?? 200 })
  }
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'finished' }, post, now, [5, 10])
  assert.equal(calls.length, 1)
  await waitFor(() => calls.length === 3)
  await waitFor(() => activityStore.get('phone-a').activity === undefined)
  assert.deepEqual(calls.map(call => call.event), ['end', 'end', 'end'])
  assert.deepEqual(calls.map(call => call.timestamp), [1_800_000_000, 1_800_000_001, 1_800_000_002])

  // Bounded: an always-failing terminal state stops after the configured retries.
  activityStore.setActivity('phone-a', target('chat-2'))
  let failures = 0
  await deliverActivity(activityStore, { chat: 'chat-2', title: 'Chat', status: 'failed' }, async () => {
    failures += 1
    return new Response('', { status: 503 })
  }, now, [5, 5])
  await waitFor(() => failures === 3)
  await new Promise(resolve => setTimeout(resolve, 40))
  assert.equal(failures, 3)
  assert.equal(activityStore.get('phone-a').activity?.some(entry => entry.chat === 'chat-2'), true)

  // A newer nonterminal state cancels the pending terminal retry.
  activityStore.setActivity('phone-a', target('chat-3'))
  let attempts = 0
  await deliverActivity(activityStore, { chat: 'chat-3', title: 'Chat', status: 'finished' }, async () => {
    attempts += 1
    return new Response('', { status: 500 })
  }, now, [40])
  assert.equal(attempts, 1)
  await deliverActivity(activityStore, { chat: 'chat-3', title: 'Chat', status: 'working' }, async () => new Response(''), now)
  await new Promise(resolve => setTimeout(resolve, 70))
  assert.equal(attempts, 1)
  assert.equal(activityStore.get('phone-a').activity?.some(entry => entry.chat === 'chat-3'), true)

  // Acceptance before the timer fires cancels the pending automatic retry too.
  activityStore.setActivity('phone-a', target('chat-4'))
  const accepted = []
  let transient = true
  const recover = async () => {
    accepted.push(transient)
    if (transient) {
      transient = false
      return new Response('', { status: 500 })
    }
    return new Response('')
  }
  await deliverActivity(activityStore, { chat: 'chat-4', title: 'Chat', status: 'finished' }, recover, now, [40])
  assert.equal(accepted.length, 1)
  await deliverActivity(activityStore, { chat: 'chat-4', title: 'Chat', status: 'finished' }, recover, now, [40])
  assert.equal(accepted.length, 2)
  assert.equal(activityStore.get('phone-a').activity?.some(entry => entry.chat === 'chat-4'), false)
  await new Promise(resolve => setTimeout(resolve, 70))
  assert.equal(accepted.length, 2)
})

test('an accepted old end is not replayed to a same-second new activity generation', async () => {
  const key = Buffer.alloc(32, 4).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-retired'))
  activityStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const sent = []
  const post = async (_url, init) => {
    sent.push(JSON.parse(init.body))
    return new Response('')
  }
  const old = { chat: 'chat-1', relay: 'https://relay.example', address: 'addr-old', key, startedAt: 1_800_000_000, activity: 'act-old' }
  registerActivity(activityStore, 'phone-a', old, post, () => 1_800_000_000_000)
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Old chat', status: 'finished', timestamp: 1_800_000_002 }, post)
  assert.equal(sent.length, 1)
  assert.equal(activityStore.get('phone-a').activity, undefined)

  const fresh = { ...old, address: 'addr-new', activity: 'act-new' }
  registerActivity(activityStore, 'phone-a', fresh, post, () => 1_800_000_003_000)
  await settle()
  assert.equal(sent.length, 1)
  assert.deepEqual(activityStore.get('phone-a').activity, [fresh])
})

test('a terminal state from a retired generation is rejected even when it is newer than the retirement', async () => {
  const key = Buffer.alloc(32, 4).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-retired-late'))
  activityStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const sent = []
  const post = async (_url, init) => {
    sent.push(JSON.parse(init.body))
    return new Response('')
  }
  const old = { chat: 'chat-1', relay: 'https://relay.example', address: 'addr-old', key, startedAt: 1_800_000_000, activity: 'act-old' }
  const fresh = { ...old, address: 'addr-new', activity: 'act-new' }
  registerActivity(activityStore, 'phone-a', old, post, () => 1_800_000_000_000)
  assert.equal(unregisterActivity(activityStore, 'phone-a', 'chat-1', { startedAt: old.startedAt, activity: old.activity }), true)
  // The old turn's terminal state is observed after the old activity was already retired.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Old chat', status: 'finished', timestamp: 1_800_000_002 }, post)
  assert.equal(sent.length, 0)
  registerActivity(activityStore, 'phone-a', fresh, post, () => 1_800_000_003_000)
  await settle()
  assert.equal(sent.length, 0)
  assert.deepEqual(activityStore.get('phone-a').activity, [fresh])
})

test('a new activity replays its own turn terminal state after an older generation retired', async () => {
  const world = activityWorld([{ sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } }])
  const activityStore = new BridgeStore(join(directory, 'activity-turn-replay'))
  const sent = []
  let clock = 1_800_000_000_000
  const activityServer = new BridgeServer(activityStore, world.gateway, {
    port: 0, host: '127.0.0.1', version: 'test', log() {},
    post: async (url, init) => { sent.push({ url: String(url), body: JSON.parse(init.body) }); return new Response('') },
    now: () => clock,
  })
  let phone
  try {
    while (!activityServer.status().listening) await new Promise(resolve => setTimeout(resolve, 10))
    phone = await Phone.connect({ ...parseLink(activityServer.invite().url), key: newKey() })
    watchActivity(world.ctx, world.gateway, event => { void activityServer.activity(event).catch(() => {}) }, () => clock, () =>
      activityStore.list().some(device => (device.activity?.length ?? 0) > 0))
    const key = Buffer.alloc(32, 7).toString('base64')
    const make = (address, activity) => ({ chat: 'main-1', relay: 'https://activity-relay.example', address, key, startedAt: 1_800_000_000, activity })

    // Turn A runs on activity A, then ends and retires A.
    assert.deepEqual(await phone.call('bridge/activity', make('addr-a', 'act-a')), { on: true })
    clock = 1_800_000_001_000
    world.emit('session/event', { id: 'main-1' }, { type: 'turn/start' })
    await settle()
    clock = 1_800_000_002_000
    world.emit('session/event', { id: 'main-1' }, { type: 'turn/end', data: { reason: { kind: 'done' } } })
    await settle()
    assert.equal(activityStore.get(phone.device).activity, undefined)
    assert.ok(sent.some(entry => entry.body.address === 'addr-a' && entry.body.event === 'end'))
    sent.length = 0

    // Turn B starts and ends before its ActivityKit token arrives, in the same startedAt second.
    clock = 1_800_000_003_000
    world.emit('session/event', { id: 'main-1' }, { type: 'turn/start' })
    clock = 1_800_000_004_000
    world.emit('session/event', { id: 'main-1' }, { type: 'turn/end', data: { reason: { kind: 'done' } } })
    await settle()
    assert.equal(sent.length, 0)

    // Registering activity B replays B's own terminal state and retires the fresh registration.
    clock = 1_800_000_005_000
    assert.deepEqual(await phone.call('bridge/activity', make('addr-b', 'act-b')), { on: true })
    await waitFor(() => sent.length === 1)
    assert.equal(sent[0].body.address, 'addr-b')
    assert.equal(sent[0].body.event, 'end')
    assert.deepEqual(JSON.parse(unseal(sent[0].body.state, key)), { t: 'Main chat', s: 'finished', b: 1_800_000_000, c: 'main-1', h: activityStore.identity.hostId, d: 1 })
    await waitFor(() => activityStore.get(phone.device).activity === undefined)
  } finally {
    await phone?.close()
    await activityServer.close()
  }
})

test('an old turn terminal arriving after a newer turn start cannot end the replacement activity', async () => {
  const key = Buffer.alloc(32, 9).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-turn-order'))
  activityStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const sent = []
  const post = async (_url, init) => {
    sent.push(JSON.parse(init.body))
    return new Response('')
  }
  const now = () => 1_800_000_000_000
  const target = (address, activity) => ({ chat: 'chat-1', relay: 'https://relay.example', address, key, startedAt: 1_800_000_000, activity })
  const old = target('addr-old', 'act-old')
  registerActivity(activityStore, 'phone-a', old, post, now)

  // Turn 1 runs and ends on activity A, which retires.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'working', turn: 1, turnStart: true }, post, now)
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'finished', turn: 1 }, post, now)
  assert.equal(activityStore.get('phone-a').activity, undefined)
  assert.equal(sent.filter(entry => entry.event === 'end').length, 1)
  sent.length = 0

  // Turn 2 starts and activity B registers.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'working', turn: 2, turnStart: true }, post, now)
  const fresh = target('addr-new', 'act-new')
  registerActivity(activityStore, 'phone-a', fresh, post, now)
  await settle()
  assert.equal(sent.length, 1)
  assert.equal(sent[0].address, 'addr-new')
  assert.equal(sent[0].event, 'update')

  // Old turn 1 terminal arrives late: it must not overwrite working turn 2 or end B.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'failed', turn: 1 }, post, now)
  await settle()
  assert.equal(sent.length, 1)
  assert.deepEqual(activityStore.get('phone-a').activity, [fresh])
})

test('a replacement activity in the same running turn receives that turn terminal state', async () => {
  const key = Buffer.alloc(32, 10).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-turn-same'))
  activityStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const sent = []
  const post = async (_url, init) => {
    sent.push(JSON.parse(init.body))
    return new Response('')
  }
  const now = () => 1_800_000_000_000
  const target = (address, activity) => ({ chat: 'chat-1', relay: 'https://relay.example', address, key, startedAt: 1_800_000_000, activity })
  const old = target('addr-old', 'act-old')
  registerActivity(activityStore, 'phone-a', old, post, now)
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'working', turn: 1, turnStart: true }, post, now)
  assert.equal(unregisterActivity(activityStore, 'phone-a', 'chat-1', { startedAt: old.startedAt, activity: old.activity }), true)
  sent.length = 0

  // Turn 1 ends while no token is registered, then a replacement activity arrives for the same turn.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'finished', turn: 1 }, post, now)
  const fresh = target('addr-new', 'act-new')
  registerActivity(activityStore, 'phone-a', fresh, post, now)
  await settle()
  assert.equal(sent.length, 1)
  assert.equal(sent[0].address, 'addr-new')
  assert.equal(sent[0].event, 'end')
  assert.equal(activityStore.get('phone-a').activity, undefined)
})

test('a leftover turn-one registration retired by turn two does not block the new activity turn-two end', async () => {
  const key = Buffer.alloc(32, 11).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-leftover'))
  activityStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const sent = []
  let failTurnOneEnd = true
  const post = async (_url, init) => {
    const body = JSON.parse(init.body)
    sent.push(body)
    if (failTurnOneEnd && body.address === 'addr-a' && body.event === 'end') {
      failTurnOneEnd = false
      return new Response('', { status: 500 })
    }
    return new Response('')
  }
  const now = () => 1_800_000_000_000
  const target = (address, activity) => ({ chat: 'chat-1', relay: 'https://relay.example', address, key, startedAt: 1_800_000_000, activity })

  // A registers before any turn event, then adopts turn 1 on its first actual delivery.
  const old = target('addr-a', 'act-a')
  registerActivity(activityStore, 'phone-a', old, post, now)
  await settle()
  assert.equal(sent.length, 0)
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'working', turn: 1, turnStart: true }, post, now)
  assert.deepEqual(sent.map(entry => [entry.address, entry.event]), [['addr-a', 'update']])

  // Turn 1 ends but A's end fails transiently, leaving A registered into turn 2.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'finished', turn: 1 }, post, now, [60_000])
  assert.deepEqual(activityStore.get('phone-a').activity, [old])

  // Turn 2 starts and ends while leftover A is still registered; turn 2's end removes A.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'working', turn: 2, turnStart: true }, post, now)
  assert.deepEqual(activityStore.get('phone-a').activity, [old])
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'finished', turn: 2 }, post, now)
  assert.equal(activityStore.get('phone-a').activity, undefined)

  // A new activity for turn 2 registers after that turn ended and must replay turn 2's end.
  sent.length = 0
  const fresh = target('addr-b', 'act-b')
  registerActivity(activityStore, 'phone-a', fresh, post, now)
  await settle()
  assert.equal(sent.length, 1)
  assert.equal(sent[0].address, 'addr-b')
  assert.equal(sent[0].event, 'end')
  assert.equal(JSON.parse(unseal(sent[0].state, key)).s, 'finished')
  assert.equal(activityStore.get('phone-a').activity, undefined)
})

test('a same-turn replacement receives end after the prior activity was removed by a nonterminal 410', async () => {
  const key = Buffer.alloc(32, 12).toString('base64')
  const activityStore = new BridgeStore(join(directory, 'activity-same-turn-410'))
  activityStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const sent = []
  const post = async (_url, init) => {
    const body = JSON.parse(init.body)
    sent.push(body)
    const payload = JSON.parse(unseal(body.state, key))
    if (body.address === 'addr-a' && body.event === 'update' && payload.s === 'waiting') return new Response('', { status: 410 })
    return new Response('')
  }
  const now = () => 1_800_000_000_000
  const target = (address, activity) => ({ chat: 'chat-1', relay: 'https://relay.example', address, key, startedAt: 1_800_000_000, activity })

  // Turn 1 is already running before A registers, so A belongs to turn 1.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'working', turn: 1, turnStart: true }, post, now)
  const old = target('addr-a', 'act-a')
  registerActivity(activityStore, 'phone-a', old, post, now)
  await settle()
  assert.equal(sent.length, 1)
  assert.equal(sent[0].address, 'addr-a')
  assert.equal(sent[0].event, 'update')

  // A nonterminal waiting update gets 410: A is retired mid-turn, not ended.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'waiting', turn: 1 }, post, now)
  assert.equal(activityStore.get('phone-a').activity, undefined)

  // The turn ends with no target; a replacement activity for the same turn must receive its end.
  await deliverActivity(activityStore, { chat: 'chat-1', title: 'Chat', status: 'finished', turn: 1 }, post, now)
  sent.length = 0
  const fresh = target('addr-b', 'act-b')
  registerActivity(activityStore, 'phone-a', fresh, post, now)
  await settle()
  assert.equal(sent.length, 1)
  assert.equal(sent[0].address, 'addr-b')
  assert.equal(sent[0].event, 'end')
  assert.equal(JSON.parse(unseal(sent[0].state, key)).s, 'finished')
  assert.equal(activityStore.get('phone-a').activity, undefined)
})

test('bridge/activity persists one registration per phone and chat without exposing tokens in status', async () => {
  const { phone } = await pair()
  const key = Buffer.alloc(32, 11).toString('base64')
  const relay = 'https://activity-bridge.example'
  const address = '1.activity-address'
  const args = { chat: 'activity-chat-1', relay, address, key, startedAt: 1_700_000_000, activity: 'activity-1' }
  const pushed = []
  const originalFetch = globalThis.fetch
  globalThis.fetch = async (url, init) => {
    pushed.push({ url: String(url), body: JSON.parse(init.body) })
    return new Response('')
  }
  try {
    assert.deepEqual(await phone.call('bridge/activity', args), { on: true })
    assert.deepEqual(store.get(phone.device).activity, [args])
    const status = await phone.call('bridge/status')
    const self = status.devices.find(device => device.id === phone.device)
    assert.equal('activity' in self, false)
    const shown = JSON.stringify(status)
    for (const secret of [relay, address, key, args.activity]) assert.ok(!shown.includes(secret))

    // The server's push path seals the same payload the iOS activity decodes.
    await server.activity({ chat: args.chat, title: 'Pushed', status: 'working', timestamp: 1_700_000_123 })
    assert.equal(pushed.length, 1)
    assert.equal(pushed[0].url, 'https://activity-bridge.example/v1/activity')
    assert.equal(pushed[0].body.event, 'update')
    assert.equal(pushed[0].body.timestamp, 1_700_000_123)
    assert.deepEqual(JSON.parse(unseal(pushed[0].body.state, key)), { t: 'Pushed', s: 'working', b: args.startedAt, c: args.chat, h: store.identity.hostId })
    pushed.length = 0

    assert.deepEqual(await phone.call('bridge/activity', { ...args, chat: 'activity-chat-2', address: '1.second', activity: 'activity-2' }), { on: true })
    // Same-second replacement with a new ActivityKit generation replays the running state.
    const replacement = { ...args, address: '1.replaced', activity: 'activity-2' }
    assert.deepEqual(await phone.call('bridge/activity', replacement), { on: true })
    await settle()
    assert.equal(pushed.length, 1)
    assert.equal(pushed[0].body.address, '1.replaced')
    assert.equal(JSON.parse(unseal(pushed[0].body.state, key)).s, 'working')
    pushed.length = 0
    assert.deepEqual(store.get(phone.device).activity, [
      { ...args, chat: 'activity-chat-2', address: '1.second', activity: 'activity-2' },
      replacement,
    ])

    // An old activity generation or a generation-less invalid call cannot remove the replacement.
    assert.deepEqual(await phone.call('bridge/activity', { ...args, relay: 'http://insecure.example' }), { on: false })
    assert.deepEqual(await phone.call('bridge/activity', { chat: args.chat, startedAt: args.startedAt, activity: args.activity }), { on: false })
    assert.deepEqual(await phone.call('bridge/activity', { chat: args.chat, startedAt: args.startedAt, activity: 'wrong' }), { on: false })
    assert.deepEqual(await phone.call('bridge/activity', { ...args, chat: '   ' }), { on: false })
    assert.deepEqual(store.get(phone.device).activity, [
      { ...args, chat: 'activity-chat-2', address: '1.second', activity: 'activity-2' },
      replacement,
    ])

    // The matching generation unregisters only itself.
    assert.deepEqual(await phone.call('bridge/activity', { chat: args.chat, startedAt: replacement.startedAt, activity: replacement.activity }), { on: false })
    assert.deepEqual(store.get(phone.device).activity, [{ ...args, chat: 'activity-chat-2', address: '1.second', activity: 'activity-2' }])
    assert.deepEqual(await phone.call('bridge/activity', { chat: 'activity-chat-2' }), { on: false })
    assert.equal(store.get(phone.device).activity, undefined)

    assert.deepEqual(await phone.call('bridge/activity', args), { on: true })
    await settle()
    assert.ok(pushed.every(entry => entry.body.address === address))
    const reopened = new BridgeStore(join(directory, 'state'))
    assert.deepEqual(reopened.get(phone.device).activity, [args])
    const resumed = []
    await deliverActivity(reopened, { chat: args.chat, title: 'After restart', status: 'working' }, async (url, init) => {
      resumed.push({ url: String(url), body: JSON.parse(init.body) })
      return new Response('')
    })
    assert.equal(resumed.length, 1)
    assert.equal(resumed[0].url, 'https://activity-bridge.example/v1/activity')
    assert.equal(resumed[0].body.address, address)
    assert.equal(JSON.parse(unseal(resumed[0].body.state, key)).t, 'After restart')
    assert.deepEqual(await phone.call('bridge/activity', { chat: args.chat, startedAt: args.startedAt, activity: args.activity }), { on: false })
  } finally {
    globalThis.fetch = originalFetch
  }
  await phone.close()
})

/** A server with one phone, whose tile can move between the scripted chats. */
async function movingTile(name, items, { post: respond = () => new Response(''), delays = [5, 5] } = {}) {
  const world = activityWorld(items)
  const tileStore = new BridgeStore(join(directory, name))
  tileStore.add({ id: 'phone-a', publicKey: 'pk-a', name: 'A', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  const key = Buffer.alloc(32, 12).toString('base64')
  const sent = []
  const post = async (_url, init) => {
    const { state, ...body } = JSON.parse(init.body)
    sent.push({ ...body, state: JSON.parse(unseal(state, key)) })
    return respond(sent.length)
  }
  const tileServer = new BridgeServer(tileStore, world.gateway, {
    port: 0, host: '127.0.0.1', version: 'test', log() {}, post, now: () => 1_800_000_100_000, activityRetryDelays: delays,
  })
  const register = args => tileServer.bridgeCall('bridge/activity', {
    relay: 'https://relay.example', address: 'addr-x', key, startedAt: 1_800_000_000, activity: 'act-x', tints: { '/work/site': 3, '/work': 1 }, ...args,
  }, 'phone-a')
  const registered = () => tileStore.get('phone-a').activity ?? []
  return { server: tileServer, register, registered, sent, world }
}
const chatItem = (sessionId, title, more = {}) => ({ sessionId, origin: 'agent', running: true, updatedAt: 1, cwd: '/elsewhere', projections: { values: { title } }, ...more })

test('when its chat ends, a tile moves to the chat that still works instead of staying on the finished one', async () => {
  const tile = await movingTile('tile-moves', [
    chatItem('a', 'First'),
    chatItem('idle', 'Idle', { running: false, updatedAt: 90 }),
    chatItem('helper', 'Helper', { origin: 'subagent', parentSessionId: 'b', updatedAt: 80 }),
    chatItem('older', 'Older', { updatedAt: 10 }),
    chatItem('b', 'Second', { updatedAt: 20, cwd: '/work/site/.agents/worktrees/x' }),
  ])
  try {
    await tile.server.activity({ chat: 'b', title: 'Second', status: 'working', timestamp: 1_800_000_050, turn: 1, turnStart: true })
    tile.register({ chat: 'a', tint: 5 })
    await tile.server.activity({ chat: 'a', title: 'First', status: 'working', timestamp: 1_800_000_101, turn: 2, turnStart: true })
    assert.equal(tile.sent.at(-1).state.p, 5)
    await tile.server.activity({ chat: 'a', title: 'First', status: 'finished', timestamp: 1_800_000_110, turn: 2 })
    await settle()
    const moved = tile.sent.at(-1)
    assert.equal(moved.event, 'update')
    assert.equal(moved.address, 'addr-x')
    // Its own start, and the color of the project its folder is in.
    assert.deepEqual(moved.state, { t: 'Second', s: 'working', b: 1_800_000_050, c: 'b', h: tile.server.store.identity.hostId, p: 3 })
    assert.ok(moved.timestamp > tile.sent.at(-2).timestamp)
    assert.deepEqual(tile.registered().map(entry => [entry.chat, entry.activity]), [['b', 'act-x']])

    // Later states of that chat reach it, always with a newer timestamp, and its own end is the end.
    for (const item of tile.world.items) item.running = false
    await tile.server.activity({ chat: 'b', title: 'Second', status: 'finished', timestamp: 1_800_000_110, turn: 1, seconds: 60 })
    assert.equal(tile.sent.at(-1).event, 'end')
    assert.equal(tile.sent.at(-1).state.c, 'b')
    assert.ok(tile.sent.at(-1).timestamp > moved.timestamp)
    assert.deepEqual(tile.registered(), [])
  } finally { await tile.server.close() }
})

test('a tile moves first to the chat that waits for an answer, with that request', async () => {
  const tile = await movingTile('tile-waiting', [chatItem('a', 'First'), chatItem('new', 'New', { updatedAt: 50 }), chatItem('b', 'Second')])
  try {
    await tile.server.activity({ chat: 'b', title: 'Second', status: 'waiting', turn: 1, ask: { approval: 'request-1', tool: 'bash' } })
    tile.register({ chat: 'a' })
    await tile.server.activity({ chat: 'a', title: 'First', status: 'failed', turn: 2 })
    await settle()
    const { state } = tile.sent.at(-1)
    assert.deepEqual([state.c, state.s, state.r, state.n, 'p' in state], ['b', 'waiting', 'request-1', 'bash', false])
  } finally { await tile.server.close() }
})

test('a tile ends with its chat when nothing else works, when the app cannot move it, or when the chats cannot be read', async () => {
  const cases = [
    ['alone', [chatItem('a', 'First'), chatItem('b', 'Second', { running: false })], {}],
    ['older-app', [chatItem('a', 'First'), chatItem('b', 'Second')], { tints: undefined }],
    ['no-list', undefined, {}],
  ]
  for (const [name, items, args] of cases) {
    const tile = await movingTile(`tile-${name}`, items)
    try {
      tile.register({ chat: 'a', ...args })
      await tile.server.activity({ chat: 'a', title: 'First', status: 'finished', turn: 1 })
      await settle()
      assert.deepEqual(tile.sent.map(entry => [entry.event, entry.state.c]), [['end', 'a']], name)
      assert.deepEqual(tile.registered(), [], name)
    } finally { await tile.server.close() }
  }
})

test('a move is tried again after a failure, and is not made to a chat that already ended', async () => {
  const retried = await movingTile('tile-retry', [chatItem('a', 'First'), chatItem('b', 'Second')], { post: count => new Response('', { status: count < 3 ? 500 : 200 }) })
  try {
    retried.register({ chat: 'a' })
    await retried.server.activity({ chat: 'a', title: 'First', status: 'finished', turn: 1 })
    await waitFor(() => retried.sent.length === 3)
    assert.ok(retried.sent.every(entry => entry.event === 'update' && entry.state.c === 'b'))
    assert.deepEqual(retried.registered().map(entry => entry.chat), ['b'])
  } finally { await retried.server.close() }

  // DSH can list a chat as running for a moment after its turn ended. Its end would never come again.
  const ended = await movingTile('tile-ended', [chatItem('a', 'First'), chatItem('b', 'Second')])
  try {
    await ended.server.activity({ chat: 'b', title: 'Second', status: 'finished', turn: 1 })
    ended.register({ chat: 'a' })
    await ended.server.activity({ chat: 'a', title: 'First', status: 'finished', turn: 2 })
    await settle()
    assert.deepEqual(ended.sent.map(entry => [entry.event, entry.state.c]), [['end', 'a']])
  } finally { await ended.server.close() }
})

test('a chat that ends while a tile is moving to it still ends the tile', async () => {
  const gate = deferred()
  const tile = await movingTile('tile-race', [chatItem('a', 'First'), chatItem('b', 'Second')], { post: count => count === 1 ? gate.promise.then(() => new Response('')) : new Response('') })
  try {
    await tile.server.activity({ chat: 'b', title: 'Second', status: 'working', turn: 1, turnStart: true })
    tile.register({ chat: 'a' })
    const moving = tile.server.activity({ chat: 'a', title: 'First', status: 'finished', turn: 2 })
    await waitFor(() => tile.sent.length === 1)
    for (const item of tile.world.items) item.running = false
    const ending = tile.server.activity({ chat: 'b', title: 'Second', status: 'finished', turn: 1 })
    gate.resolve()
    await moving
    await ending
    assert.deepEqual(tile.sent.map(entry => [entry.event, entry.state.c]), [['update', 'b'], ['end', 'b']])
  } finally { await tile.server.close() }
})

test('the phone can register or remove a tile that moved, whichever chat it thinks it shows', async () => {
  const tile = await movingTile('tile-phone', [chatItem('a', 'First'), chatItem('b', 'Second')])
  try {
    tile.register({ chat: 'a' })
    await tile.server.activity({ chat: 'a', title: 'First', status: 'finished', turn: 1 })
    await settle()
    assert.deepEqual(tile.registered().map(entry => entry.chat), ['b'])
    tile.register({ chat: 'c' })
    assert.deepEqual(tile.registered().map(entry => entry.chat), ['c'])
    tile.server.bridgeCall('bridge/activity', { chat: 'a', activity: 'act-x' }, 'phone-a')
    assert.deepEqual(tile.registered(), [])
  } finally { await tile.server.close() }
})

test('project colors are kept only when usable', () => {
  const good = { chat: 'chat-1', relay: 'https://relay.example', address: '1.a', key: Buffer.alloc(32, 9).toString('base64'), startedAt: 1_700_000_000 }
  assert.deepEqual(activityTarget({ ...good, tint: 2, tints: { '/a': 0 } }), { ...good, tint: 2, tints: { '/a': 0 } })
  assert.deepEqual(activityTarget({ ...good, tint: -1, tints: { '/a': 1.5, '/b': '2', ['c'.repeat(1_025)]: 1, '/d': 4 } }), { ...good, tints: { '/d': 4 } })
  for (const tints of [null, [], 'x', 7]) assert.deepEqual(activityTarget({ ...good, tints }), good)
})

test('activity middleware passes sync and async answers through and resumes working only for an active turn', async () => {
  const items = [{ sessionId: 'main-1', origin: 'agent', cwd: '/work', projections: { values: { title: 'Main chat' } } }]
  const world = activityWorld(items)
  let clock = 1_800_000_000_000
  const events = []
  watchActivity(world.ctx, world.gateway, event => events.push(event), () => clock)
  const session = { id: 'main-1' }
  const take = () => plain(events.splice(0))

  world.emit('session/event', session, { type: 'turn/start' })
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_000 }])

  let calls = 0
  const syncResult = world.waterfall('approval/request', { agent: { session }, toolName: 'bash' }, () => { calls += 1; return 'allowed-once' })
  assert.equal(syncResult, 'allowed-once')
  assert.equal(calls, 1)
  await settle()
  assert.deepEqual(take(), [
    { chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_000 },
    { chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_000 },
  ])

  let release
  const pending = world.waterfall('user-questions/request', { agent: { session }, questions: [{ question: 'Color?' }] }, () => new Promise(resolve => { release = () => resolve('blue') }))
  assert.ok(pending instanceof Promise)
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_000 }])
  release()
  assert.equal(await pending, 'blue')
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_000 }])

  clock = 1_800_000_060_000
  world.emit('session/event', session, { type: 'turn/end', data: { reason: { kind: 'done' } } })
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'finished', timestamp: 1_800_000_060 }])

  // Outside a turn a request still shows waiting, but completing it does not resume work.
  const idle = world.waterfall('approval/request', { agent: { session }, toolName: 'bash' }, () => Promise.resolve('rejected'))
  assert.equal(await idle, 'rejected')
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_060 }])

  // A rejected answer passes through unchanged and does not send working.
  clock = 1_800_000_120_000
  world.emit('session/event', session, { type: 'turn/start' })
  await settle(); take()
  const reason = new Error('no answer')
  let rejectNext
  const failing = world.waterfall('approval/request', { agent: { session } }, () => new Promise((_, reject) => { rejectNext = reject }))
  rejectNext(reason)
  await assert.rejects(failing, error => error === reason)
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_120 }])

  // A turn ending before the answer completes sends finished and no late working update.
  clock = 1_800_000_150_000
  world.emit('session/event', session, { type: 'turn/end', data: { reason: { kind: 'done' } } })
  await settle(); take()
  clock = 1_800_000_160_000
  world.emit('session/event', session, { type: 'turn/start' })
  await settle(); take()
  let finishRequest
  const cancelled = world.waterfall('approval/request', { agent: { session } }, () => new Promise(resolve => { finishRequest = resolve }))
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_160 }])
  clock = 1_800_000_170_000
  world.emit('session/event', session, { type: 'turn/end', data: { reason: { kind: 'error' } } })
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'failed', timestamp: 1_800_000_170 }])
  finishRequest('cancelled')
  assert.equal(await cancelled, 'cancelled')
  await settle()
  assert.deepEqual(take(), [])
})

test('activity requests map helpers to the main chat and helper turn boundaries do not end the parent', async () => {
  const items = [
    { sessionId: 'main-1', origin: 'agent', cwd: '/work', projections: { values: { title: 'Main chat' } } },
    { sessionId: 'helper-1', origin: 'subagent', parentSessionId: 'main-1', projections: { values: { title: 'Helper' } } },
  ]
  const world = activityWorld(items)
  const events = []
  watchActivity(world.ctx, world.gateway, event => events.push(event), () => 1_800_000_000_000)
  const take = () => plain(events.splice(0))
  const main = { id: 'main-1' }
  const helper = { id: 'helper-1' }

  world.emit('session/event', main, { type: 'turn/start' })
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_000 }])

  // Helper turn events are ignored, even when the helper fails.
  world.emit('session/event', helper, { type: 'turn/start' })
  world.emit('session/event', helper, { type: 'turn/end', data: { reason: { kind: 'error' } } })
  await settle()
  assert.deepEqual(take(), [])
  // A fresh helper turn starts before its request, clearing the earlier helper turn end.
  world.emit('session/event', helper, { type: 'turn/start' })

  // A helper's request is the main chat's wait, and its answer resumes the main activity.
  let release
  const asked = world.waterfall('user-questions/request', { agent: { session: helper }, questions: [{ question: 'Proceed?' }] }, () => new Promise(resolve => { release = () => resolve('yes') }))
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_000 }])
  release()
  assert.equal(await asked, 'yes')
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_000 }])

  world.emit('session/event', main, { type: 'turn/end', data: {} })
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'finished', timestamp: 1_800_000_000 }])
})

test('a helper waiting request resumes working when only the helper session is active', async () => {
  const items = [
    { sessionId: 'main-1', origin: 'agent', cwd: '/work', projections: { values: { title: 'Main chat' } } },
    { sessionId: 'helper-1', origin: 'subagent', parentSessionId: 'main-1', projections: { values: { title: 'Helper' } } },
  ]
  const world = activityWorld(items)
  const events = []
  watchActivity(world.ctx, world.gateway, event => events.push(event), () => 1_800_000_000_000)
  const helper = { id: 'helper-1' }

  // Only the helper's own turn/start is observed; no parent turn/end was observed.
  world.emit('session/event', helper, { type: 'turn/start' })
  await settle()
  assert.deepEqual(events, [])

  let release
  const asked = world.waterfall('approval/request', { agent: { session: helper }, toolName: 'bash' }, () => new Promise(resolve => { release = () => resolve('allowed-once') }))
  await settle()
  assert.deepEqual(plain(events.splice(0)), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_000 }])
  release()
  assert.equal(await asked, 'allowed-once')
  await settle()
  assert.deepEqual(plain(events), [{ chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_000 }])
})

test('a waiting request resumes working after a watcher reload unless a turn end was observed', async () => {
  const items = [
    { sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } },
    { sessionId: 'helper-1', origin: 'subagent', parentSessionId: 'main-1', projections: { values: { title: 'Helper' } } },
  ]

  // Fresh watcher: no turn/start was observed because the plug-in reloaded mid-turn.
  const reloaded = activityWorld(items)
  const resumed = []
  watchActivity(reloaded.ctx, reloaded.gateway, event => resumed.push(event), () => 1_800_000_000_000)
  let releaseMain
  const mainAsked = reloaded.waterfall('approval/request', { agent: { session: { id: 'main-1' } }, toolName: 'bash' }, () => new Promise(resolve => { releaseMain = () => resolve('allowed-once') }))
  await settle()
  assert.deepEqual(plain(resumed.splice(0)), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_000 }])
  releaseMain()
  assert.equal(await mainAsked, 'allowed-once')
  await settle()
  assert.deepEqual(plain(resumed), [{ chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_000 }])

  // A turn/end observed for the original helper session suppresses its late working update.
  const helperEnded = activityWorld(items)
  const helperEvents = []
  watchActivity(helperEnded.ctx, helperEnded.gateway, event => helperEvents.push(event), () => 1_800_000_000_000)
  let releaseHelper
  const helperAsked = helperEnded.waterfall('user-questions/request', { agent: { session: { id: 'helper-1' } }, questions: [{ question: 'Proceed?' }] }, () => new Promise(resolve => { releaseHelper = () => resolve('yes') }))
  await settle()
  helperEvents.splice(0)
  helperEnded.emit('session/event', { id: 'helper-1' }, { type: 'turn/end', data: {} })
  releaseHelper()
  assert.equal(await helperAsked, 'yes')
  await settle()
  assert.deepEqual(helperEvents, [])

  // A turn/end observed for the mapped parent also suppresses working.
  const parentEnded = activityWorld(items)
  const parentEvents = []
  watchActivity(parentEnded.ctx, parentEnded.gateway, event => parentEvents.push(event), () => 1_800_000_000_000)
  let releaseParent
  const parentAsked = parentEnded.waterfall('approval/request', { agent: { session: { id: 'helper-1' } }, toolName: 'bash' }, () => new Promise(resolve => { releaseParent = () => resolve('allowed-once') }))
  await settle()
  parentEvents.splice(0)
  parentEnded.emit('session/event', { id: 'main-1' }, { type: 'turn/end', data: {} })
  await settle()
  assert.deepEqual(plain(parentEvents.splice(0)), [{ chat: 'main-1', title: 'Main chat', status: 'finished', timestamp: 1_800_000_000 }])
  releaseParent()
  assert.equal(await parentAsked, 'allowed-once')
  await settle()
  assert.deepEqual(parentEvents, [])
})

test('chatOf follows nested subagent parents to the main chat and stops on cycles', async () => {
  const world = activityWorld([
    { sessionId: 'main-1', origin: 'agent', cwd: '/work', projections: { values: { title: 'Main chat' } } },
    { sessionId: 'helper-1', origin: 'subagent', parentSessionId: 'main-1', projections: { values: { title: 'Helper one' } } },
    { sessionId: 'helper-2', origin: 'subagent', parentSessionId: 'helper-1', projections: { values: { title: 'Helper two' } } },
  ])
  assert.deepEqual(await chatOf(world.gateway, 'helper-2'), { id: 'main-1', title: 'Main chat', isSubagent: true, folder: '/work' })
  const cycle = activityWorld([
    { sessionId: 'a', origin: 'subagent', parentSessionId: 'b', projections: { values: { title: 'A' } } },
    { sessionId: 'b', origin: 'subagent', parentSessionId: 'a', projections: { values: { title: 'B' } } },
  ])
  assert.deepEqual(await chatOf(cycle.gateway, 'a'), { id: 'a', title: 'DeepSeek Harness', isSubagent: true })
})

test('answering one helper request waits for every other pending request mapped to the same parent', async () => {
  const items = [
    { sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } },
    { sessionId: 'helper-1', origin: 'subagent', parentSessionId: 'main-1', projections: { values: { title: 'Helper one' } } },
    { sessionId: 'helper-2', origin: 'subagent', parentSessionId: 'helper-1', projections: { values: { title: 'Helper two' } } },
  ]
  const world = activityWorld(items)
  const events = []
  const take = () => plain(events.splice(0))
  watchActivity(world.ctx, world.gateway, event => events.push(event), () => 1_800_000_000_000)
  world.emit('session/event', { id: 'main-1' }, { type: 'turn/start' })
  await settle()
  take()

  let releaseOne, releaseTwo
  const one = world.waterfall('approval/request', { agent: { session: { id: 'helper-1' } }, toolName: 'bash' }, () => new Promise(resolve => { releaseOne = () => resolve('allowed-once') }))
  const two = world.waterfall('user-questions/request', { agent: { session: { id: 'helper-2' } }, questions: [{ question: 'Ready?' }] }, () => new Promise(resolve => { releaseTwo = () => resolve('yes') }))
  await settle()
  assert.deepEqual(take(), [
    { chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_000 },
    { chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_000 },
  ])
  releaseOne()
  assert.equal(await one, 'allowed-once')
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_000 }])
  releaseTwo()
  assert.equal(await two, 'yes')
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_000 }])

  // A rejected request leaves the pending set too, so the remaining answer still resumes work.
  let rejectThree, releaseFour
  const three = world.waterfall('approval/request', { agent: { session: { id: 'helper-1' } }, toolName: 'bash' }, () => new Promise((_, reject) => { rejectThree = reject }))
  const four = world.waterfall('approval/request', { agent: { session: { id: 'helper-2' } }, toolName: 'bash' }, () => new Promise(resolve => { releaseFour = () => resolve('allowed-once') }))
  await settle()
  take()
  const reason = new Error('cancelled')
  rejectThree(reason)
  await assert.rejects(three, error => error === reason)
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_000 }])
  releaseFour()
  assert.equal(await four, 'allowed-once')
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_000 }])
})

test('a waiting activity names the oldest approval exactly and moves on when it is answered', async () => {
  const items = [
    { sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } },
    { sessionId: 'helper-1', origin: 'subagent', parentSessionId: 'main-1', projections: { values: { title: 'Helper' } } },
  ]
  const world = activityWorld(items)
  const events = []
  const alerts = []
  const asks = () => events.splice(0).map(event => [event.status, event.ask])
  // The same order as the plug-in's entry, where the activity listener runs before the alert one.
  watch(world.ctx, alert => alerts.push(alert))
  watchActivity(world.ctx, world.gateway, event => events.push(event), () => 1_800_000_000_000)
  world.emit('session/event', { id: 'main-1' }, { type: 'turn/start' })
  await settle()
  asks()

  const ask = (event, session, extra) => {
    const request = { agent: { session: { id: session } }, ...extra }
    const answer = deferred()
    const result = world.waterfall(event, request, () => answer.promise)
    return { request, answer, result }
  }
  const one = ask('approval/request', 'main-1', { toolName: 'bash' })
  const two = ask('approval/request', 'helper-1', { toolName: 'write' })
  const three = ask('user-questions/request', 'main-1', { questions: [{ question: 'Color?' }] })
  await settle()
  const first = { approval: one.request.dshRemoteApprovalId, tool: 'bash' }
  const second = { approval: two.request.dshRemoteApprovalId, tool: 'write' }
  assert.match(first.approval, /^[0-9a-f-]{36}$/)
  assert.notEqual(first.approval, second.approval)
  // The alert, the tile, and the request DSH forwards all carry the same ID.
  assert.deepEqual(alerts.map(alert => alert.approval), [first.approval, second.approval, undefined])
  assert.deepEqual(asks(), [['waiting', first], ['waiting', first], ['waiting', first]])

  one.answer.resolve('allowed-once')
  await one.result; await settle()
  assert.deepEqual(asks(), [['waiting', second]])
  two.answer.reject(new Error('cancelled'))
  await assert.rejects(two.result); await settle()
  // A question has nothing to allow.
  assert.deepEqual(asks(), [['waiting', undefined]])
  three.answer.resolve('blue')
  await three.result; await settle()
  assert.deepEqual(asks(), [['working', undefined]])
})

test('a waiting activity says what would run and why, as does the request the phone gets', async () => {
  const world = activityWorld([{ sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } }])
  const events = []
  watchActivity(world.ctx, world.gateway, event => events.push(event), () => 1_800_000_000_000)
  const call = (id, name, input) => ({ type: 'tool-call', id, name, arguments: typeof input === 'string' ? input : JSON.stringify(input) })
  const cases = [
    [call('1', 'bash', { command: 'npm ci\n  npm test', description: 'Run tests', sandbox_permissions: 'danger-full-access', justification: 'The tests need the network.' }),
      'npm ci npm test', 'Full access: The tests need the network.'],
    [call('2', 'write', { content: 'secret text', file_path: '/work/notes.md', sandbox_permissions: 'workspace-write', justification: 'You asked for notes.' }),
      '/work/notes.md', 'Edit project: You asked for notes.'],
    [call('3', 'apply_patch', { input: '*** Begin Patch\n*** Update File: src/a.ts\n@@\n-x\n*** Delete File: src/b.ts\n*** End Patch' }), 'src/a.ts, src/b.ts', 'DSH says why.'],
    [call('4', 'mcp__mail__send', { to: 'me', count: 2 }), 'to: me, count: 2', 'DSH says why.'],
    [call('5', 'bash', { command: 'x'.repeat(900), justification: 'y'.repeat(900) }), `${'x'.repeat(159)}…`, `${'y'.repeat(199)}…`],
    [call('6', 'bash', 'not json'), undefined, 'DSH says why.'],
  ]
  world.emit('session/event', { id: 'main-1' }, { type: 'turn/start' })
  world.emit('session/event', { id: 'main-1' }, { type: 'assistant/message', data: { message: { content: cases.map(([part]) => part) } } })
  for (const [{ id, name }, what, why] of [...cases, [{ id: 'unknown', name: 'bash' }, undefined, 'DSH says why.']]) {
    events.length = 0
    const request = { agent: { session: { id: 'main-1' } }, toolName: name, callId: id, reason: 'audit text', displayReason: { en: 'DSH says why.' } }
    let forwarded
    await world.waterfall('approval/request', request, async () => { forwarded = { ...request }; return 'allowed-once' })
    await settle()
    const { ask } = events.find(event => event.status === 'waiting')
    assert.deepEqual([ask.what, ask.why], [what, why], id)
    assert.deepEqual([forwarded.dshRemoteApprovalWhat, forwarded.dshRemoteApprovalWhy], [what, why], id)
  }
})

test('the sealed activity state carries an approval only while waiting, and the turn length once over', async () => {
  const activityStore = new BridgeStore(join(directory, 'activity-ask'))
  const key = Buffer.alloc(32, 7).toString('base64')
  activityStore.add({ id: 'phone', publicKey: 'x', name: 'Phone', model: 'iPhone', pairedAt: 1, lastSeenAt: 1 })
  activityStore.setActivity('phone', { chat: 'c', relay: 'https://relay.test', address: 'a', key, startedAt: 1_800_000_000 })
  const sent = []
  const post = async (_url, init) => { const body = JSON.parse(init.body); sent.push({ body, state: JSON.parse(unseal(body.state, key)) }); return new Response('{}', { status: 200 }) }
  const ask = { approval: 'request-1', tool: 'bash', what: 'npm ci', why: 'To test.' }
  for (const [status, timestamp] of [['waiting', 1_800_000_010], ['working', 1_800_000_020], ['finished', 1_800_000_090]]) {
    await deliverActivity(activityStore, { chat: 'c', title: 'Chat', status, timestamp, ask, seconds: 80 }, post)
  }
  const base = { t: 'Chat', b: 1_800_000_000, c: 'c', h: activityStore.identity.hostId }
  assert.deepEqual(sent.map(item => item.state), [
    { ...base, s: 'waiting', r: 'request-1', n: 'bash', w: 'npm ci', y: 'To test.' },
    { ...base, s: 'working' },
    { ...base, s: 'finished', d: 80 },
  ])
  assert.ok(sent.every(item => !JSON.stringify(item.body).includes('request-1')))
})

test('activity tracks turn state without registrations and avoids chat lookups until a request needs mapping', async () => {
  const items = [
    { sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } },
    { sessionId: 'helper-1', origin: 'subagent', parentSessionId: 'main-1', projections: { values: { title: 'Helper' } } },
  ]
  const quiet = activityWorld(items)
  let calls = 0
  const originalCall = quiet.gateway.call.bind(quiet.gateway)
  quiet.gateway.call = async (...args) => { calls += 1; return originalCall(...args) }
  const events = []
  let clock = 1_800_000_000_000
  watchActivity(quiet.ctx, quiet.gateway, event => events.push(event), () => clock, () => false)
  const take = () => plain(events.splice(0))

  quiet.emit('session/event', { id: 'main-1' }, { type: 'turn/start' })
  assert.equal(calls, 0)
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'DeepSeek Harness', status: 'working', timestamp: 1_800_000_000 }])

  // A helper's request still maps to its parent so an early waiting state is not lost.
  clock = 1_800_000_010_000
  let release
  const asked = quiet.waterfall('approval/request', { agent: { session: { id: 'helper-1' } }, toolName: 'bash' }, () => new Promise(resolve => { release = () => resolve('allowed-once') }))
  await settle()
  assert.equal(calls, 1)
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'waiting', timestamp: 1_800_000_010 }])
  release()
  assert.equal(await asked, 'allowed-once')
  await settle()
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'working', timestamp: 1_800_000_010 }])

  clock = 1_800_000_020_000
  quiet.emit('session/event', { id: 'main-1' }, { type: 'turn/end', data: {} })
  assert.equal(calls, 1)
  assert.deepEqual(take(), [{ chat: 'main-1', title: 'Main chat', status: 'finished', timestamp: 1_800_000_020 }])
})

test('activity events fall back to the generic title when chat lookup fails', async () => {
  const world = activityWorld()
  world.gateway.call = async () => { throw new Error('offline') }
  const events = []
  watchActivity(world.ctx, world.gateway, event => events.push(event), () => 1_800_000_000_000)
  world.emit('session/event', { id: 'solo' }, { type: 'turn/start' })
  await settle()
  assert.deepEqual(plain(events), [{ chat: 'solo', title: 'DeepSeek Harness', status: 'working', timestamp: 1_800_000_000 }])
})

test('alerts and activity share request middleware without changing sync or async answers', async () => {
  const items = [{ sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } }]
  const world = activityWorld(items)
  const alerts = []
  const activity = []
  watch(world.ctx, alert => alerts.push(alert), () => 0)
  watchActivity(world.ctx, world.gateway, event => activity.push(event), () => 0)
  const session = { id: 'main-1' }
  assert.equal(world.waterfall('approval/request', { agent: { session }, toolName: 'bash' }, () => 'allowed-once'), 'allowed-once')
  await settle()
  assert.deepEqual(alerts.map(alert => alert.kind), ['input'])
  assert.equal(alerts[0].body, 'Needs your approval to use bash.')
  // The resolved request proves work is active even though no turn/start was observed.
  assert.deepEqual(activity.map(event => event.status), ['waiting', 'working'])

  let release
  const answer = world.waterfall('user-questions/request', { agent: { session }, questions: [{ question: 'Which?' }] }, () => new Promise(resolve => { release = () => resolve('b') }))
  await settle()
  assert.deepEqual(alerts.map(alert => alert.kind), ['input', 'input'])
  assert.equal(alerts[1].body, 'Which?')
  assert.deepEqual(activity.map(event => event.status), ['waiting', 'working', 'waiting'])
  release()
  assert.equal(await answer, 'b')
  await settle()
  assert.deepEqual(activity.map(event => event.status), ['waiting', 'working', 'waiting', 'working'])

  const reason = new Error('denied')
  const failed = world.waterfall('approval/request', { agent: { session } }, () => Promise.reject(reason))
  await assert.rejects(failed, error => error === reason)
  await settle()
  assert.deepEqual(alerts.map(alert => alert.kind), ['input', 'input', 'input'])
  assert.deepEqual(activity.map(event => event.status), ['waiting', 'working', 'waiting', 'working', 'waiting'])
  assert.equal(activity.length, 5)
})

test('an early waiting state survives without a token and is replayed when a phone registers', async () => {
  const items = [
    { sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } },
    { sessionId: 'helper-1', origin: 'subagent', parentSessionId: 'main-1', projections: { values: { title: 'Helper' } } },
  ]
  const world = activityWorld(items)
  const activityStore = new BridgeStore(join(directory, 'activity-early-wait'))
  const sent = []
  let clock = 1_800_000_000_000
  const activityServer = new BridgeServer(activityStore, world.gateway, {
    port: 0, host: '127.0.0.1', version: 'test', log() {},
    post: async (url, init) => { sent.push({ url: String(url), body: JSON.parse(init.body) }); return new Response('') },
    now: () => clock,
  })
  let phone
  try {
    while (!activityServer.status().listening) await new Promise(resolve => setTimeout(resolve, 10))
    phone = await Phone.connect({ ...parseLink(activityServer.invite().url), key: newKey() })
    watchActivity(world.ctx, world.gateway, event => { void activityServer.activity(event).catch(() => {}) }, () => clock, () =>
      activityStore.list().some(device => (device.activity?.length ?? 0) > 0))
    const key = Buffer.alloc(32, 7).toString('base64')
    // The phone's clock is ahead of the Mac's; replay must not depend on synced clocks.
    const registration = { chat: 'main-1', relay: 'https://activity-relay.example', address: 'addr-1', key, startedAt: 1_900_000_000, activity: 'act-1' }

    // No token yet: the turn starts and a helper asks a question.
    world.emit('session/event', { id: 'main-1' }, { type: 'turn/start' })
    clock = 1_800_000_010_000
    let release
    const asked = world.waterfall('approval/request', { agent: { session: { id: 'helper-1' } }, toolName: 'bash' }, () => new Promise(resolve => { release = () => resolve('allowed-once') }))
    await settle()
    assert.equal(sent.length, 0)

    // The token arrives while waiting: replay the running state instead of losing it.
    assert.deepEqual(await phone.call('bridge/activity', registration), { on: true })
    await settle()
    assert.equal(sent.length, 1)
    assert.equal(sent[0].url, 'https://activity-relay.example/v1/activity')
    assert.equal(sent[0].body.address, 'addr-1')
    assert.equal(sent[0].body.event, 'update')
    assert.equal(sent[0].body.timestamp, 1_800_000_010)
    const { r: approval, ...waiting } = JSON.parse(unseal(sent[0].body.state, key))
    assert.match(approval, /^[0-9a-f-]{36}$/)
    assert.deepEqual(waiting, { t: 'Main chat', s: 'waiting', b: 1_900_000_000, c: 'main-1', h: activityStore.identity.hostId, n: 'bash' })

    // Answering resumes work for the registered activity with a later timestamp.
    clock = 1_800_000_020_000
    release()
    assert.equal(await asked, 'allowed-once')
    await settle()
    assert.equal(sent.length, 2)
    assert.equal(sent[1].body.event, 'update')
    assert.ok(sent[1].body.timestamp > sent[0].body.timestamp)
    assert.equal(JSON.parse(unseal(sent[1].body.state, key)).s, 'working')
    assert.equal(activityStore.get(phone.device).activity?.length, 1)
  } finally {
    await phone?.close()
    await activityServer.close()
  }
})

test('an early failed state is replayed on registration, retried after a transient failure, and removed once accepted', async () => {
  const items = [{ sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } }]
  const world = activityWorld(items)
  const activityStore = new BridgeStore(join(directory, 'activity-early-end'))
  const sent = []
  let clock = 1_800_000_000_000
  let relayStatus = 500
  const activityServer = new BridgeServer(activityStore, world.gateway, {
    port: 0, host: '127.0.0.1', version: 'test', log() {},
    post: async (url, init) => { sent.push({ url: String(url), body: JSON.parse(init.body) }); return new Response('', { status: relayStatus }) },
    now: () => clock,
    activityRetryDelays: [60_000],
  })
  let phone
  try {
    while (!activityServer.status().listening) await new Promise(resolve => setTimeout(resolve, 10))
    phone = await Phone.connect({ ...parseLink(activityServer.invite().url), key: newKey() })
    watchActivity(world.ctx, world.gateway, event => { void activityServer.activity(event).catch(() => {}) }, () => clock, () =>
      activityStore.list().some(device => (device.activity?.length ?? 0) > 0))
    const key = Buffer.alloc(32, 7).toString('base64')
    const registration = { chat: 'main-1', relay: 'https://activity-relay.example', address: 'addr-1', key, startedAt: 1_900_000_000, activity: 'act-1' }

    world.emit('session/event', { id: 'main-1' }, { type: 'turn/start' })
    clock = 1_800_000_005_000
    world.emit('session/event', { id: 'main-1' }, { type: 'turn/end', data: { reason: { kind: 'error' } } })
    assert.equal(sent.length, 0)

    // The first replay gets a 5xx: the registration is kept for a retry.
    assert.deepEqual(await phone.call('bridge/activity', registration), { on: true })
    await settle()
    assert.equal(sent.length, 1)
    assert.equal(sent[0].body.event, 'end')
    assert.equal(sent[0].body.timestamp, 1_800_000_005)
    assert.deepEqual(JSON.parse(unseal(sent[0].body.state, key)), { t: 'Main chat', s: 'failed', b: 1_900_000_000, c: 'main-1', h: activityStore.identity.hostId, d: 5 })
    assert.equal(activityStore.get(phone.device).activity?.length, 1)

    // Registering again replays the latest terminal state; an accepted end retires it.
    relayStatus = 200
    assert.deepEqual(await phone.call('bridge/activity', registration), { on: true })
    await settle()
    assert.equal(sent.length, 2)
    assert.equal(sent[1].body.event, 'end')
    assert.equal(sent[1].body.timestamp, 1_800_000_006)
    assert.deepEqual(JSON.parse(unseal(sent[1].body.state, key)), { t: 'Main chat', s: 'failed', b: 1_900_000_000, c: 'main-1', h: activityStore.identity.hostId, d: 5 })
    assert.equal(activityStore.get(phone.device).activity, undefined)
  } finally {
    await phone?.close()
    await activityServer.close()
  }
})

test('a queued old turn end cannot end a same-second replacement activity', async () => {
  const items = [{ sessionId: 'main-1', origin: 'agent', projections: { values: { title: 'Main chat' } } }]
  const world = activityWorld(items)
  const baseCall = world.gateway.call.bind(world.gateway)
  let hold = false
  let releaseHold
  world.gateway.call = async (...args) => {
    if (hold && args[0] === 'session/list') await new Promise(resolve => { releaseHold = resolve })
    return baseCall(...args)
  }
  const activityStore = new BridgeStore(join(directory, 'activity-queued-end'))
  const sent = []
  let clock = 1_800_000_000_000
  const activityServer = new BridgeServer(activityStore, world.gateway, {
    port: 0, host: '127.0.0.1', version: 'test', log() {},
    post: async (url, init) => { sent.push({ url: String(url), body: JSON.parse(init.body) }); return new Response('') },
    now: () => clock,
  })
  let phone
  try {
    while (!activityServer.status().listening) await new Promise(resolve => setTimeout(resolve, 10))
    phone = await Phone.connect({ ...parseLink(activityServer.invite().url), key: newKey() })
    watchActivity(world.ctx, world.gateway, event => { void activityServer.activity(event).catch(() => {}) }, () => clock, () =>
      activityStore.list().some(device => (device.activity?.length ?? 0) > 0))
    const key = Buffer.alloc(32, 7).toString('base64')
    const make = (address, activity) => ({ chat: 'main-1', relay: 'https://activity-relay.example', address, key, startedAt: 1_800_000_000, activity })
    assert.deepEqual(await phone.call('bridge/activity', make('addr-old', 'act-old')), { on: true })

    // The old turn ends while the chat lookup that maps its title is held back.
    clock = 1_800_000_005_000
    hold = true
    world.emit('session/event', { id: 'main-1' }, { type: 'turn/end', data: { reason: { kind: 'done' } } })
    await settle()
    assert.equal(typeof releaseHold, 'function')

    // A replacement activity starts in the same second with a new ActivityKit id.
    clock = 1_800_000_006_000
    assert.deepEqual(await phone.call('bridge/activity', make('addr-new', 'act-new')), { on: true })
    assert.deepEqual(activityStore.get(phone.device).activity.map(entry => entry.activity), ['act-new'])

    hold = false
    releaseHold()
    await settle()
    // The old end was superseded by the new registration and must not reach the replacement.
    assert.deepEqual(sent, [])
    assert.deepEqual(activityStore.get(phone.device).activity.map(entry => entry.activity), ['act-new'])

    // The replacement's own turn still updates and ends it.
    clock = 1_800_000_010_000
    world.emit('session/event', { id: 'main-1' }, { type: 'turn/start' })
    await settle()
    assert.equal(sent.length, 1)
    assert.equal(sent[0].body.address, 'addr-new')
    assert.equal(sent[0].body.event, 'update')
    assert.equal(JSON.parse(unseal(sent[0].body.state, key)).s, 'working')
    clock = 1_800_000_020_000
    world.emit('session/event', { id: 'main-1' }, { type: 'turn/end', data: {} })
    await settle()
    assert.equal(sent.length, 2)
    assert.equal(sent[1].body.event, 'end')
    assert.equal(activityStore.get(phone.device).activity, undefined)
  } finally {
    await phone?.close()
    await activityServer.close()
  }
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

test('non-Darwin hosts keep the generic hostname fallback', async () => {
  const other = new BridgeServer(store, gateway, { port: 0, host: '127.0.0.1', version: 'test', log() {}, platform: 'win32' })
  try {
    while (!other.status().listening) await new Promise(resolve => setTimeout(resolve, 10))
    const expected = hostname().replace(/\.local$/, '')
    assert.equal(other.status().name, expected)
    const link = parseLink(other.invite().url)
    assert.equal(link.name, expected)
    const phone = await Phone.connect({ ...link, key: newKey() })
    assert.equal(phone.info.platform, 'win32')
    assert.equal(phone.info.name, expected)
    await phone.close()
  } finally {
    await other.close()
  }
})
