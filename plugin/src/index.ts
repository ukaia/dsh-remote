/** DSH plug-in entry: starts the phone listener and serves the settings page's requests. */
import { readFileSync } from 'node:fs'
import { createGateway, outsideReload, type HostContext, type RpcHandler } from './host.ts'
import { BridgeServer } from './server.ts'
import { BridgeStore } from './store.ts'
import { watch, watchActivity } from './push.ts'

export const name = 'remote-bridge'
export const inject = ['connection', 'typertGateway']

export interface Config {
  readonly port?: number
  readonly host?: string
}

const CHANNEL = '/remote-bridge'
const VERSION = (JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as { version: string }).version

export function apply(ctx: HostContext, config: Config = {}): void {
  const port = config.port ?? 7878
  if (!Number.isInteger(port) || port < 0 || port > 65_535) throw new Error('remote-bridge: config.port must be 0-65535')
  const { store, gateway, server } = outsideReload(ctx, () => {
    const store = new BridgeStore()
    const gateway = createGateway(ctx)
    const server = new BridgeServer(store, gateway, {
      port, host: config.host ?? '0.0.0.0', version: VERSION,
      log: message => { ctx.logger?.info(`remote-bridge: ${message}`) },
    })
    return { store, gateway, server }
  })
  ctx.effect(() => () => server.close(), 'remote-bridge: phone listener')
  watch(ctx, alert => { void server.alert(alert).catch(() => {}) })
  watchActivity(ctx, gateway, event => { void server.activity(event).catch(() => {}) }, Date.now, () =>
    store.list().some(device => (device.activity?.length ?? 0) > 0))

  const handler: RpcHandler = async (endpoint, payload, _signal, peer) => {
    if (peer.principal.kind !== 'owner') {
      return { ok: false, error: { code: 'bridge/denied', message: 'Only the owner manages paired phones.', details: {} } }
    }
    const id = (payload as { id?: unknown } | null)?.id
    switch (endpoint) {
      case 'status': return { ok: true, value: server.status() }
      case 'invite': return { ok: true, value: server.invite() }
      case 'cancel-invite': server.cancelInvitation(); return { ok: true, value: null }
      case 'revoke': return { ok: true, value: server.revoke(String(id)) }
      case 'approve': return { ok: true, value: server.approve(String(id)) }
      case 'deny': return { ok: true, value: server.deny(String(id)) }
      default: return { ok: false, error: { code: 'gateway/bad-request', message: 'Unknown request.', details: {} } }
    }
  }
  // The settings page needs a page carrier; without one the phone listener still runs.
  // `register` takes the owner explicitly: `rpc.handle` looks up webServer on
  // Connection's own Context in some DSH builds and fails there.
  ctx.inject(['connection', 'webServer'], (web) => {
    web.effect(() => web.connection.register === undefined
      ? web.connection.rpc.handle(CHANNEL, handler)
      : web.connection.register(web, CHANNEL, handler), 'remote-bridge: settings channel')
  })
}
