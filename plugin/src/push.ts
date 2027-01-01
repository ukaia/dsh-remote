/** Alerts for paired phones, encrypted here and carried by the relay to Apple's push service. */
import { createCipheriv, randomBytes } from 'node:crypto'
import type { HostContext, HostGateway } from './host.ts'
import type { BridgeStore, PushTarget } from './store.ts'

export type AlertKind = keyof PushTarget['events']

export interface Alert {
  readonly kind: AlertKind
  readonly session: string
  readonly body: string
  /** The chat's folder, so a phone can keep one project quiet. */
  readonly folder?: string
}

/** Turns shorter than this do not count as something worth saying is finished. */
const WORTH_TELLING_MS = 20_000

/** The relay address and key a phone gave, or undefined when they are not usable. */
export function pushTarget(args: Record<string, unknown>): PushTarget | undefined {
  const { relay, address, key, events } = args as { relay?: unknown; address?: unknown; key?: unknown; events?: Record<string, unknown> }
  if (typeof relay !== 'string' || relay.length > 200 || !relay.startsWith('https://')) return undefined
  if (typeof address !== 'string' || address.length > 600) return undefined
  if (typeof key !== 'string' || Buffer.from(key, 'base64').length !== 32) return undefined
  const muted = Array.isArray(args.muted) ? args.muted.filter((path): path is string => typeof path === 'string' && path.length <= 1_024).slice(0, 200) : []
  return { relay, address, key, muted, events: { input: events?.input !== false, finished: events?.finished === true, schedule: events?.schedule !== false } }
}

/** AES-256-GCM as CryptoKit reads it: nonce, ciphertext, then tag. */
export function seal(text: string, key: string): string {
  const nonce = randomBytes(12)
  const cipher = createCipheriv('aes-256-gcm', Buffer.from(key, 'base64'), nonce)
  return Buffer.concat([nonce, cipher.update(text, 'utf8'), cipher.final(), cipher.getAuthTag()]).toString('base64')
}

export async function deliver(store: BridgeStore, title: string, alert: Alert, post: typeof fetch = fetch): Promise<void> {
  await Promise.all(store.list().map(async (device) => {
    const push = device.push
    if (push === undefined || !push.events[alert.kind]) return
    if (alert.folder !== undefined && push.muted?.includes(alert.folder)) return
    const text = JSON.stringify({ t: title.slice(0, 120), b: alert.body.slice(0, 400), c: alert.session, h: store.identity.hostId })
    try {
      const response = await post(new URL('/v1/push', push.relay), {
        method: 'POST', signal: AbortSignal.timeout(10_000), headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ address: push.address, alert: seal(text, push.key), collapse: alert.session.replace(/[^A-Za-z0-9_-]/g, '').slice(0, 64) || undefined }),
      })
      // Apple says this phone's address is gone for good.
      if (response.status === 410 || response.status === 403) store.setPush(device.id, undefined)
    } catch { /* offline: the chat still waits */ }
  }))
}

/** The chat an alert is about: its title, and the main chat when a helper raised it. */
export async function chatOf(gateway: HostGateway, session: string): Promise<{ id: string; title: string; isSubagent: boolean; folder?: string }> {
  const peer = gateway.openPeer()
  try {
    const list = await gateway.call('session/list', { _request: {} }, peer, AbortSignal.timeout(10_000)) as {
      items?: { sessionId?: string; parentSessionId?: string; origin?: string; cwd?: string; projections?: { values?: { title?: unknown } } }[]
    }
    const item = list.items?.find(entry => entry.sessionId === session)
    const isSubagent = item?.origin === 'subagent' && item.parentSessionId !== undefined
    const owner = isSubagent ? list.items?.find(entry => entry.sessionId === item.parentSessionId) : item
    const title = owner?.projections?.values?.title
    return { id: owner?.sessionId ?? session, title: typeof title === 'string' && title !== '' ? title : 'DeepSeek Harness', isSubagent, ...(owner?.cwd !== undefined && { folder: owner.cwd }) }
  } catch {
    return { id: session, title: 'DeepSeek Harness', isSubagent: false }
  } finally {
    void peer.dispose().catch(() => {})
  }
}

interface SessionLike { readonly id?: unknown }
interface EventLike {
  readonly type?: string
  readonly data?: {
    readonly source?: { kind?: string }
    readonly reason?: { kind?: string }
    readonly message?: { content?: { type?: string; text?: unknown }[] }
  }
}
interface RequestLike {
  readonly agent?: { session?: SessionLike }
  readonly toolName?: string
  readonly questions?: { question?: string }[]
}

/**
 * Watch DSH for moments worth an alert. Each listener passes on what it sees unchanged,
 * so DSH answers requests exactly as it would without this plug-in.
 */
export function watch(ctx: Pick<HostContext, 'on'>, notify: (alert: Alert) => void, now: () => number = Date.now): void {
  if (ctx.on === undefined) return
  const started = new Map<string, number>()
  const answers = new Map<string, string>()
  const scheduled = new Set<string>()
  const waiting = (request: RequestLike, body: string): void => {
    const session = request.agent?.session?.id
    if (typeof session === 'string') notify({ kind: 'input', session, body })
  }
  ctx.on('approval/request', (request: RequestLike, next: () => unknown) => {
    waiting(request, `Needs your approval to use ${request.toolName ?? 'a tool'}.`)
    return next()
  }, { prepend: true })
  ctx.on('user-questions/request', (request: RequestLike, next: () => unknown) => {
    waiting(request, request.questions?.[0]?.question ?? 'Has a question for you.')
    return next()
  }, { prepend: true })
  ctx.on('session/event', (session: SessionLike, event: EventLike) => {
    const id = session.id
    if (typeof id !== 'string') return
    if (event.type === 'turn/start') {
      started.set(id, now())
      answers.delete(id)
    }
    if (event.type === 'assistant/message') {
      const text = event.data?.message?.content?.filter(part => part.type === 'text' && typeof part.text === 'string')
        .map(part => part.text).join('\n').replace(/\s+/g, ' ').trim()
      if (text) answers.set(id, text)
    }
    if (event.type === 'user/message' && event.data?.source?.kind === 'schedule') scheduled.add(id)
    if (event.type !== 'turn/end') return
    const since = started.get(id)
    started.delete(id)
    const answer = answers.get(id)
    answers.delete(id)
    const failed = event.data?.reason?.kind === 'error'
    if (scheduled.delete(id)) notify({ kind: 'schedule', session: id, body: failed ? 'A scheduled task failed.' : 'A scheduled task finished.' })
    else if (since !== undefined && now() - since >= WORTH_TELLING_MS) {
      notify({ kind: 'finished', session: id, body: failed ? 'Stopped with an error.' : answer ?? 'Finished.' })
    }
  })
}
