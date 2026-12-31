// DSH applies a plug-in installed while it runs inside a reload transaction, marked by an AsyncLocalStorage.
import assert from 'node:assert/strict'
import { AsyncLocalStorage } from 'node:async_hooks'
import { mkdtemp } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { newKey, parseLink, Phone } from './phone.mjs'

process.env.DSH_HOME = await mkdtemp(join(tmpdir(), 'bridge-reload-'))
const { apply } = await import('../lib/index.js')

/** The parts of DSH the plug-in needs; `hmr.runExclusive` refuses nested work as DSH's does. */
function fakeHost(hmr) {
  const stops = []
  let settings
  const ctx = {
    connection: {
      createPeer: () => ({ dispose: async () => {} }),
      createSharedFetchHandler: () => ({
        async fetch(request) {
          const { payload } = await request.json()
          const value = await hmr.runExclusive(async () => payload.args)
          return Response.json({ result: { ok: true, value } })
        },
      }),
      register: (_owner, _channel, handler) => { settings = handler; return async () => {} },
    },
    typertGateway: { wireStream: { failure: error => ({ code: 'gateway/internal', message: error.message }) } },
    get: name => name === 'hmr' ? hmr : undefined,
    inject: (_services, callback) => callback(ctx),
    effect: (callback) => { stops.push(callback()) },
  }
  return { ctx, ask: async endpoint => (await settings(endpoint, {}, undefined, { principal: { kind: 'owner' } })).value, stop: () => Promise.all(stops.map(stop => stop?.())) }
}

class Hmr {
  executing = new AsyncLocalStorage()
  runExclusive(operation) {
    if (this.executing.getStore()) return Promise.reject(new Error('HMR transactions cannot be nested'))
    return this.executing.run(true, operation)
  }
}

test('a phone can change settings when the plug-in was installed while DSH runs', async () => {
  const hmr = new Hmr()
  const host = fakeHost(hmr)
  await hmr.runExclusive(async () => { apply(host.ctx, { port: 0, host: '127.0.0.1' }) })
  try {
    while (!(await host.ask('status')).listening) await new Promise(resolve => setTimeout(resolve, 10))
    const phone = await Phone.connect({ ...parseLink((await host.ask('invite')).url), key: newKey() })
    const patch = { ns: 'agent-default-model', patch: { model: 'a' } }
    assert.deepEqual(await phone.call('settings/update', patch), patch)
    await phone.close()
  } finally {
    await host.stop()
  }
})
