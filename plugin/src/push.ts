/** Alerts and Live Activities for paired phones, encrypted here and carried by the relay to Apple. */
import { createCipheriv, randomBytes, randomUUID } from 'node:crypto'
import type { HostContext, HostGateway } from './host.ts'
import type { ActivityTarget, BridgeStore, PushTarget } from './store.ts'

export type AlertKind = keyof PushTarget['events']

export interface Alert {
  readonly kind: AlertKind
  readonly session: string
  readonly body: string
  /** The chat's folder, so a phone can keep one project quiet. */
  readonly folder?: string
  /** Opaque ID matching the approval request DSH forwards to the phone. */
  readonly approval?: string
}

export type ActivityStatus = 'working' | 'waiting' | 'finished' | 'failed'

/** The approval a waiting chat's activity offers to answer. Questions have none. */
export interface ActivityAsk {
  /** The same opaque ID as the alert's and the forwarded request's. */
  readonly approval: string
  readonly tool: string
}

export interface ActivityEvent {
  /** The main chat the activity belongs to. */
  readonly chat: string
  readonly title: string
  readonly status: ActivityStatus
  /** Unix seconds when this state happened. */
  readonly timestamp?: number
  /** What is being waited for, while `status` is `waiting`. */
  readonly ask?: ActivityAsk
  /** How long the turn took, once it is over. Measured here, since a phone's clock can differ. */
  readonly seconds?: number
  /** Host turn identity, when supplied directly instead of through the watcher metadata. */
  readonly turn?: number
  readonly turnStart?: boolean
}

export interface ChatInfo {
  readonly id: string
  readonly title: string
  readonly isSubagent: boolean
  readonly folder?: string
}

/** Title used until DSH's session list gives the chat's own title. */
const DEFAULT_TITLE = 'DeepSeek Harness'

interface EventMeta {
  readonly seq: number
  /** Host turn identity: the sequence of the turn/start this state belongs to. */
  readonly turn?: number
  readonly turnStart?: boolean
}

interface TargetMeta {
  readonly seq: number
  syncedSeq?: number
  /** Host turn identity known to be current when this generation registered. */
  turnAtRegistration?: number
  /** Host turn identity last associated with this activity generation. */
  turn?: number
  /** Generation that was current on this phone just before this target was stored. */
  readonly previousActivity?: string
  /** Host turn identity of that previous generation. */
  readonly previousTurn?: number
  /** Whether that previous generation had already ended when it was replaced or retired. */
  readonly previousEnded?: boolean
  readonly replaced?: boolean
  readonly previousRetiredSeq?: number
}

/** Occurrence order lets older events be ignored by registrations created after them. */
const eventMeta = new WeakMap<ActivityEvent, EventMeta>()
const targetMeta = new WeakMap<ActivityTarget, TargetMeta>()
let activitySequence = 0
const nextSequence = (): number => {
  activitySequence += 1
  return activitySequence
}
const terminalStatus = (status: ActivityStatus): boolean => status === 'finished' || status === 'failed'

/** Turns shorter than this do not count as something worth saying is finished. */
const WORTH_TELLING_MS = 20_000

/** A Live Activity chat id, or undefined when it is empty or too long. */
export function activityChat(value: unknown): string | undefined {
  return typeof value === 'string' && value.length > 0 && value.length <= 200 && value.trim() !== '' ? value : undefined
}

/** One phone's Live Activity registration for a chat, or undefined when anything is unusable. */
export function activityTarget(args: Record<string, unknown>): ActivityTarget | undefined {
  const { chat, relay, address, key, startedAt, activity } = (args ?? {}) as {
    chat?: unknown; relay?: unknown; address?: unknown; key?: unknown; startedAt?: unknown; activity?: unknown
  }
  const owner = activityChat(chat)
  if (owner === undefined) return undefined
  if (typeof relay !== 'string' || relay.length > 200 || !relay.startsWith('https://')) return undefined
  if (typeof address !== 'string' || address.length > 600) return undefined
  if (typeof key !== 'string' || Buffer.from(key, 'base64').length !== 32) return undefined
  if (typeof startedAt !== 'number' || !Number.isSafeInteger(startedAt) || startedAt <= 0) return undefined
  if (activity !== undefined && activityChat(activity) === undefined) return undefined
  return { chat: owner, relay, address, key, startedAt, ...(activity !== undefined && { activity: activity as string }) }
}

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
    // The request ID is only ever carried inside this ciphertext, never beside it.
    const text = JSON.stringify({
      t: title.slice(0, 120),
      b: alert.body.slice(0, 400),
      c: alert.session,
      h: store.identity.hostId,
      ...(alert.approval !== undefined && { k: 'approval', r: alert.approval }),
    })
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

interface ActivityState {
  readonly chat: string
  readonly status: ActivityStatus
  readonly title: string
  readonly seq: number
  readonly ask?: ActivityAsk
  readonly seconds?: number
  /** Host turn identity this state belongs to, when the event came from the host watcher. */
  readonly turn?: number
}

interface ActivityRecord {
  state?: ActivityState
  queue: Promise<void>
  lastTimestamp: number
  /** The host turn currently running for this chat. */
  currentTurn?: number
  /** The last removed generation per phone, so an old queued event cannot retire a successor. */
  retired: Map<string, { readonly activity?: string; readonly seq: number; readonly turn?: number; readonly ended?: boolean }>
  retryTimer?: NodeJS.Timeout
  retryAttempt: number
  retryDeliveries?: ActivityDelivery[]
  retryPost?: typeof fetch
  retryNow?: () => number
  retryDelays?: readonly number[]
}

interface ActivityDelivery {
  readonly deviceId: string
  readonly target: ActivityTarget
}

/** Automatic retries for a terminal state after transient network, 429, or 5xx failures. */
const RETRY_DELAYS_MS: readonly number[] = [200, 1_000, 3_000]

/**
 * Keeps the latest state of each chat, replays it when a phone's token arrives, and sends one
 * serialized stream per chat with strictly increasing APNs timestamps.
 */
class ActivityHub {
  private readonly chats = new Map<string, ActivityRecord>()

  constructor(private readonly store: BridgeStore) {}

  /** Remember or replace one phone's token, then replay the chat's current state to it. */
  register(deviceId: string, target: ActivityTarget, post: typeof fetch = fetch, now: () => number = Date.now, titleOf?: () => Promise<string>, retryDelays: readonly number[] = RETRY_DELAYS_MS): boolean {
    const record = this.record(target.chat)
    const previous = this.store.get(deviceId)?.activity?.find(entry => entry.chat === target.chat)
    const retired = record.retired.get(deviceId)
    const previousActivity = previous?.activity ?? retired?.activity
    const previousTurn = previous !== undefined ? (targetMeta.get(previous)?.turn ?? record.currentTurn) : retired?.turn
    const previousEnded = previous !== undefined
      ? (record.state !== undefined && terminalStatus(record.state.status) && (record.state.turn === undefined || record.state.turn === previousTurn))
      : retired?.ended
    const previousRetiredSeq = previous === undefined ? retired?.seq : undefined
    const meta: TargetMeta = {
      seq: nextSequence(),
      ...(record.currentTurn !== undefined && { turnAtRegistration: record.currentTurn, turn: record.currentTurn }),
      ...(previousActivity !== undefined && { previousActivity }),
      ...(previousTurn !== undefined && { previousTurn }),
      ...(previousEnded !== undefined && { previousEnded }),
      ...(previous !== undefined && { replaced: true }),
      ...(previousRetiredSeq !== undefined && { previousRetiredSeq }),
    }
    targetMeta.set(target, meta)
    this.store.setActivity(deviceId, target)
    const state = record.state
    if (state === undefined || this.staleGeneration(record, state, target, meta)) return true
    const timestamp = this.nextTimestamp(record, Math.floor(now() / 1000))
    meta.syncedSeq = state.seq
    const snapshot: ActivityState = { ...state }
    void this.enqueue(record, async () => {
      let title = snapshot.title
      if (title === DEFAULT_TITLE && titleOf !== undefined) {
        try {
          const found = await titleOf()
          if (found !== '') title = found.slice(0, 120)
        } catch { /* keep the generic title */ }
        if (record.state?.seq === snapshot.seq && record.state.title === DEFAULT_TITLE) record.state = { ...record.state, title }
      }
      const failed = await this.deliver(target.chat, [{ deviceId, target }], { ...snapshot, title }, timestamp, post)
      if (failed.length > 0) {
        this.scheduleRetry(target.chat, record, snapshot.seq, failed, post, now, retryDelays)
      } else if (!this.store.list().some(device => device.activity?.some(entry => entry.chat === target.chat))) {
        // Accepted or gone and no other activity remains for this chat: nothing left to retry.
        this.clearRetry(record)
      }
    })
    return true
  }

  /** Forget one phone's token for a chat; supplied startedAt/activity must match that generation. */
  unregister(deviceId: string, chat: string, match?: { readonly startedAt?: number; readonly activity?: string }): boolean {
    const current = this.store.get(deviceId)?.activity?.find(entry => entry.chat === chat)
    const keep = match !== undefined && (match.startedAt !== undefined || match.activity !== undefined)
    const removed = this.store.removeActivity(deviceId, chat, keep ? match : undefined)
    if (removed && current !== undefined) {
      const record = this.record(chat)
      const state = record.state
      const info = targetMeta.get(current)
      const turn = info === undefined ? (state?.turn ?? record.currentTurn) : info.turn
      const ended = state !== undefined && terminalStatus(state.status)
        && (turn === undefined || state.turn === undefined || state.turn === turn)
      this.retire(chat, deviceId, current, turn, ended)
      if (!this.store.list().some(device => device.activity?.some(entry => entry.chat === chat))) this.clearRetry(record)
    }
    return removed
  }

  /** Record a chat's latest state and queue its delivery to the phones currently showing it. */
  publish(event: ActivityEvent, post: typeof fetch = fetch, now: () => number = Date.now, retryDelays: readonly number[] = RETRY_DELAYS_MS): Promise<void> {
    const record = this.record(event.chat)
    const meta = eventMeta.get(event)
    const seq = meta?.seq ?? nextSequence()
    const turn = meta?.turn ?? event.turn
    const turnStart = meta?.turnStart ?? event.turnStart ?? false
    const previous = record.state
    if (previous !== undefined && seq < previous.seq) return Promise.resolve()
    if (turn !== undefined) {
      const current = record.currentTurn
      if (current === undefined) {
        record.currentTurn = turn
      } else if (turn !== current) {
        if (terminalStatus(event.status)) {
          // A newer turn's end without an observed start is current; an older turn's late end is not.
          if (turn < current) return Promise.resolve()
          record.currentTurn = turn
        } else if (!turnStart && turn < current) {
          // A late state from a prior turn must not replace the current turn.
          return Promise.resolve()
        } else {
          record.currentTurn = turn
        }
      }
    }
    const title = event.title === DEFAULT_TITLE && previous !== undefined && previous.title !== DEFAULT_TITLE ? previous.title : event.title
    const state: ActivityState = {
      chat: event.chat, status: event.status, title, seq, ...(turn !== undefined && { turn }),
      ...(event.status === 'waiting' && event.ask !== undefined && { ask: event.ask }),
      ...(terminalStatus(event.status) && event.seconds !== undefined && { seconds: event.seconds }),
    }
    record.state = state
    // A newer state (terminal or nonterminal) replaces any pending retry for the previous one.
    this.clearRetry(record)
    const deliveries: ActivityDelivery[] = []
    for (const device of this.store.list()) {
      const target = device.activity?.find(entry => entry.chat === event.chat)
      if (target === undefined) continue
      const metaOfTarget = targetMeta.get(target)
      const targetSeq = metaOfTarget?.seq ?? 0
      if (targetSeq <= seq) {
        deliveries.push({ deviceId: device.id, target })
      } else if (metaOfTarget !== undefined
        && this.turnMatches(metaOfTarget, state)
        && !this.staleGeneration(record, state, target, metaOfTarget)
        && (metaOfTarget.syncedSeq ?? -1) < seq) {
        // The state was recorded after this phone registered (for example a helper lookup finished
        // late), and the phone has not received it yet.
        metaOfTarget.syncedSeq = seq
        deliveries.push({ deviceId: device.id, target })
      }
    }
    if (deliveries.length === 0) return Promise.resolve()
    const base = event.timestamp ?? Math.floor(now() / 1000)
    const timestamp = this.nextTimestamp(record, base)
    return this.enqueue(record, async () => {
      const failed = await this.deliver(event.chat, deliveries, state, timestamp, post)
      if (record.state?.seq !== state.seq) return
      if (failed.length === 0) this.clearRetry(record)
      else this.scheduleRetry(event.chat, record, state.seq, failed, post, now, retryDelays)
    })
  }

  /** A terminal state may only replay when it belongs to the record's current host turn. */
  private staleGeneration(record: ActivityRecord, state: ActivityState, target: ActivityTarget, meta: TargetMeta): boolean {
    if (!terminalStatus(state.status)) return false
    if (state.turn !== undefined) {
      if (record.currentTurn !== undefined && state.turn !== record.currentTurn) return true
      if (target.activity === undefined) return false
      if (meta.previousActivity === undefined || meta.previousActivity === target.activity) return false
      // The replacement may replay a terminal state only from a later turn than the generation it replaced.
      if (meta.previousTurn === undefined) {
        // No turn was recorded for the prior generation: a turn started after its retirement is newer.
        return meta.previousRetiredSeq === undefined || state.turn <= meta.previousRetiredSeq
      }
      if (state.turn < meta.previousTurn) return true
      if (state.turn > meta.previousTurn) return false
      // Same turn: allowed only when the prior generation was retired mid-turn, not ended.
      return meta.previousEnded !== false
    }
    // Events without host turn identity fall back to activity-generation protection.
    if (target.activity === undefined) return false
    if (meta.previousActivity === target.activity) return false
    return meta.replaced === true || meta.previousRetiredSeq !== undefined
  }

  /** Whether a late state (recorded before this phone registered) belongs to the phone's turn. */
  private turnMatches(meta: TargetMeta, state: ActivityState): boolean {
    if (state.turn === undefined) return true
    if (meta.turnAtRegistration === state.turn) return true
    // A running state from a newer turn can arrive after a phone registered while the previous
    // turn was still the last one recorded; terminal states never cross that boundary here.
    return !terminalStatus(state.status) && (meta.turnAtRegistration === undefined || state.turn > meta.turnAtRegistration)
  }

  private record(chat: string): ActivityRecord {
    let record = this.chats.get(chat)
    if (record === undefined) {
      record = { queue: Promise.resolve(), lastTimestamp: -1, retired: new Map(), retryAttempt: 0 }
      this.chats.set(chat, record)
    }
    return record
  }

  private retire(chat: string, deviceId: string, target: ActivityTarget, turn?: number, ended = false): void {
    this.record(chat).retired.set(deviceId, {
      ...(target.activity !== undefined && { activity: target.activity }),
      seq: nextSequence(),
      ...(turn !== undefined && { turn }),
      ended,
    })
  }

  private clearRetry(record: ActivityRecord): void {
    if (record.retryTimer !== undefined) clearTimeout(record.retryTimer)
    record.retryTimer = undefined
    record.retryAttempt = 0
    record.retryDeliveries = undefined
    record.retryPost = undefined
    record.retryNow = undefined
    record.retryDelays = undefined
  }

  private scheduleRetry(chat: string, record: ActivityRecord, seq: number, failed: readonly ActivityDelivery[], post: typeof fetch, now: () => number, delays: readonly number[]): void {
    if (failed.length === 0) return
    const state = record.state
    if (state === undefined || state.seq !== seq || !terminalStatus(state.status)) return
    if (record.retryTimer !== undefined) return
    const attempt = record.retryAttempt
    if (attempt >= delays.length) return
    const delay = delays[attempt] ?? 0
    record.retryAttempt = attempt + 1
    record.retryDeliveries = [...failed]
    record.retryPost = post
    record.retryNow = now
    record.retryDelays = delays
    const timer = setTimeout(() => {
      record.retryTimer = undefined
      this.runRetry(chat, seq)
    }, delay)
    timer.unref()
    record.retryTimer = timer
  }

  private runRetry(chat: string, seq: number): void {
    const record = this.chats.get(chat)
    if (record === undefined) return
    const state = record.state
    if (state === undefined || state.seq !== seq || !terminalStatus(state.status)) return
    const deliveries = record.retryDeliveries
    const post = record.retryPost ?? fetch
    const now = record.retryNow ?? Date.now
    const delays = record.retryDelays ?? RETRY_DELAYS_MS
    if (deliveries === undefined || deliveries.length === 0) return
    void this.enqueue(record, async () => {
      const current = record.state
      if (current === undefined || current.seq !== seq || !terminalStatus(current.status)) {
        this.clearRetry(record)
        return
      }
      const timestamp = this.nextTimestamp(record, Math.floor(now() / 1000))
      const failed = await this.deliver(chat, deliveries, current, timestamp, post)
      if (record.state?.seq !== seq || !terminalStatus(record.state.status)) return
      if (failed.length === 0) this.clearRetry(record)
      else this.scheduleRetry(chat, record, seq, failed, post, now, delays)
    })
  }

  private nextTimestamp(record: ActivityRecord, base: number): number {
    const timestamp = Math.max(base, record.lastTimestamp + 1)
    record.lastTimestamp = timestamp
    return timestamp
  }

  private enqueue(record: ActivityRecord, task: () => Promise<void>): Promise<void> {
    const run = record.queue.then(task).catch(() => {})
    record.queue = run
    return run
  }

  private async deliver(chat: string, deliveries: readonly ActivityDelivery[], state: ActivityState, timestamp: number, post: typeof fetch): Promise<ActivityDelivery[]> {
    const ending = terminalStatus(state.status)
    const retryable: ActivityDelivery[] = []
    await Promise.all(deliveries.map(async (delivery) => {
      const { deviceId, target } = delivery
      // The target may have been replaced or unregistered while this delivery was queued.
      const current = this.store.get(deviceId)?.activity?.find(entry => entry.chat === chat)
      if (current === undefined || current.address !== target.address || current.startedAt !== target.startedAt || current.activity !== target.activity) return
      const info = targetMeta.get(target)
      // A target registered before the first turn event adopts that first delivered turn only.
      if (info !== undefined && info.turn === undefined && state.turn !== undefined) info.turn = state.turn
      try {
        const text = JSON.stringify({
          t: state.title.slice(0, 120), s: state.status, b: target.startedAt, c: chat, h: this.store.identity.hostId,
          ...(state.ask !== undefined && { r: state.ask.approval, n: state.ask.tool.slice(0, 80) }),
          ...(state.seconds !== undefined && { d: state.seconds }),
        })
        const response = await post(new URL('/v1/activity', target.relay), {
          method: 'POST', signal: AbortSignal.timeout(10_000), headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ address: target.address, state: seal(text, target.key), event: ending ? 'end' : 'update', timestamp }),
        })
        const gone = response.status === 410 || response.status === 403
        // A transient failure keeps the registration so a registration, replay, or bounded retry succeeds.
        if (ending ? (response.ok || gone) : gone) {
          const removed = this.store.removeActivity(deviceId, chat, {
            address: target.address, startedAt: target.startedAt, ...(target.activity !== undefined && { activity: target.activity }),
          })
          if (removed) this.retire(chat, deviceId, target, info === undefined ? state.turn : info.turn, ending)
        } else if (ending && (response.status === 429 || response.status >= 500)) {
          retryable.push(delivery)
        }
      } catch {
        if (ending) retryable.push(delivery)
      }
    }))
    return retryable
  }
}

const hubs = new WeakMap<BridgeStore, ActivityHub>()
const hubFor = (store: BridgeStore): ActivityHub => {
  let hub = hubs.get(store)
  if (hub === undefined) {
    hub = new ActivityHub(store)
    hubs.set(store, hub)
  }
  return hub
}

/** Send one Live Activity state change to every phone showing this chat. */
export async function deliverActivity(store: BridgeStore, event: ActivityEvent, post: typeof fetch = fetch, now: () => number = Date.now, retryDelays: readonly number[] = RETRY_DELAYS_MS): Promise<void> {
  await hubFor(store).publish(event, post, now, retryDelays)
}

/** Remember one phone's activity token and replay the chat's latest state to it. */
export function registerActivity(store: BridgeStore, deviceId: string, target: ActivityTarget, post: typeof fetch = fetch, now: () => number = Date.now, titleOf?: () => Promise<string>, retryDelays: readonly number[] = RETRY_DELAYS_MS): boolean {
  return hubFor(store).register(deviceId, target, post, now, titleOf, retryDelays)
}

/** Forget one phone's activity token, optionally only for one activity generation. */
export function unregisterActivity(store: BridgeStore, deviceId: string, chat: string, match?: { readonly startedAt?: number; readonly activity?: string }): boolean {
  return hubFor(store).unregister(deviceId, chat, match)
}

/** The chat an alert is about: its title, and the main chat when a helper raised it. */
export async function chatOf(gateway: HostGateway, session: string): Promise<ChatInfo> {
  const peer = gateway.openPeer()
  try {
    const list = await gateway.call('session/list', { _request: {} }, peer, AbortSignal.timeout(10_000)) as {
      items?: { sessionId?: string; parentSessionId?: string; origin?: string; cwd?: string; projections?: { values?: { title?: unknown } } }[]
    }
    type Item = { sessionId?: string; parentSessionId?: string; origin?: string; cwd?: string; projections?: { values?: { title?: unknown } } }
    const byId = new Map<string, Item>()
    for (const entry of list.items ?? []) if (typeof entry.sessionId === 'string') byId.set(entry.sessionId, entry)
    const item = byId.get(session)
    let isSubagent = false
    let owner = item
    if (item?.origin === 'subagent' && item.parentSessionId !== undefined) {
      isSubagent = true
      const seen = new Set<string>([session])
      let parentId: string | undefined = item.parentSessionId
      let resolved: Item | undefined
      while (parentId !== undefined && !seen.has(parentId)) {
        seen.add(parentId)
        const parent = byId.get(parentId)
        if (parent === undefined) break
        resolved = parent
        if (parent.origin !== 'subagent' || parent.parentSessionId === undefined) break
        parentId = parent.parentSessionId
      }
      // A cycle or a missing ancestor has no main chat; fall back to the original session.
      owner = resolved !== undefined && (resolved.origin !== 'subagent' || resolved.parentSessionId === undefined) ? resolved : undefined
    }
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
  /** Copied by DSH into the remote approval request; assigned by the approval watcher. */
  dshRemoteApprovalId?: string
}

/**
 * One ID per approval, shared by its alert, its Live Activity, and the request DSH forwards to the phone,
 * so an answer can only reach the request it was given for. Whichever listener runs first assigns it.
 */
const approvalID = (request: RequestLike): string => request.dshRemoteApprovalId ??= randomUUID()

/**
 * Watch DSH for moments worth an alert. Each listener passes on what it sees unchanged,
 * so DSH answers requests exactly as it would without this plug-in.
 */
export function watch(ctx: Pick<HostContext, 'on'>, notify: (alert: Alert) => void, now: () => number = Date.now): void {
  if (ctx.on === undefined) return
  const started = new Map<string, number>()
  const answers = new Map<string, string>()
  const scheduled = new Set<string>()
  const waiting = (request: RequestLike, body: string, approval?: string): void => {
    const session = request.agent?.session?.id
    if (typeof session === 'string') notify({ kind: 'input', session, body, ...(approval !== undefined && { approval }) })
  }
  ctx.on('approval/request', (request: RequestLike, next: () => unknown) => {
    // DSH's forwarding listener copies every enumerable request field, so the ID must be on
    // the request before it runs; prepend makes this listener run ahead of that one.
    waiting(request, `Needs your approval to use ${request.toolName ?? 'a tool'}.`, approvalID(request))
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

function thenable(value: unknown): value is PromiseLike<unknown> {
  return (typeof value === 'object' || typeof value === 'function') && value !== null && typeof (value as { then?: unknown }).then === 'function'
}

/**
 * Follow turns and waiting requests for phones showing a Live Activity. Alerts stay in `watch`;
 * this listener passes `next()` through with the same sync or async result it had before.
 *
 * The latest state is tracked even when no phone has registered yet. Turn boundaries avoid an
 * expensive chat lookup while nothing is registered; requests always map through `chatOf` because
 * a helper's request belongs to its parent's activity.
 */
export function watchActivity(
  ctx: Pick<HostContext, 'on'>,
  gateway: HostGateway,
  notify: (event: ActivityEvent) => void,
  now: () => number = Date.now,
  wanted: () => boolean = () => true,
): void {
  if (ctx.on === undefined) return
  // An outstanding request proves work was active even after a plug-in reload. Only an observed
  // turn/end for the request's session or mapped parent means work is no longer running.
  const ended = new Set<string>()
  /** Open requests per chat, oldest first. The activity shows the oldest, as the app does. */
  const pending = new Map<string, Map<symbol, ActivityAsk | undefined>>()
  const titles = new Map<string, string>()
  /** Host turn identity currently running for each session/parent chat. */
  const turns = new Map<string, number>()
  const began = new Map<string, number>()
  let chain: Promise<void> = Promise.resolve()
  const later = (task: () => Promise<void>): void => {
    chain = chain.then(task).catch(() => {})
  }
  const chatFor = async (session: string): Promise<ChatInfo> => {
    const chat = await chatOf(gateway, session).catch(() => ({ id: session, title: DEFAULT_TITLE, isSubagent: false }))
    if (chat.title !== DEFAULT_TITLE) titles.set(chat.id, chat.title)
    else if (!titles.has(chat.id)) titles.set(chat.id, chat.title)
    return chat
  }
  const emit = (chat: string, title: string, status: ActivityStatus, seq: number, at: number, turn?: number, turnStart = false, details: Pick<ActivityEvent, 'ask' | 'seconds'> = {}): void => {
    const event: ActivityEvent = { chat, title, status, timestamp: Math.floor(at / 1000), ...details }
    eventMeta.set(event, { seq, ...(turn !== undefined && { turn }), ...(turnStart && { turnStart: true }) })
    notify(event)
  }
  const turnFor = (session: string, chat: string): number => {
    let turn = turns.get(chat) ?? turns.get(session)
    if (turn === undefined) {
      turn = nextSequence()
      turns.set(chat, turn)
      turns.set(session, turn)
    } else if (!turns.has(chat)) {
      turns.set(chat, turn)
    }
    return turn
  }
  const oldest = (chat: string): Pick<ActivityEvent, 'ask'> => {
    const ask = pending.get(chat)?.values().next().value
    return ask === undefined ? {} : { ask }
  }
  const request = (req: RequestLike, next: () => unknown, ask?: ActivityAsk): unknown => {
    const session = req.agent?.session?.id
    if (typeof session !== 'string') return next()
    const token = Symbol('request')
    const askedSeq = nextSequence()
    const askedAt = now()
    const mapping = chatFor(session)
    later(async () => {
      const chat = await mapping
      const open = pending.get(chat.id) ?? new Map<symbol, ActivityAsk | undefined>()
      open.set(token, ask)
      pending.set(chat.id, open)
      emit(chat.id, chat.title, 'waiting', askedSeq, askedAt, turnFor(session, chat.id), false, oldest(chat.id))
    })
    const settled = (resume: boolean): void => {
      const doneSeq = nextSequence()
      const doneAt = now()
      const endedThen = new Set(ended)
      later(async () => {
        const chat = await mapping
        const open = pending.get(chat.id)
        const had = open?.delete(token) ?? false
        if (open !== undefined && open.size === 0) pending.delete(chat.id)
        // An observed turn/end for the original session or mapped parent suppresses the update.
        if (!had || endedThen.has(session) || endedThen.has(chat.id)) return
        // Another request may still be waiting on the same chat. Its activity must not keep offering the one just answered.
        if (pending.has(chat.id)) emit(chat.id, chat.title, 'waiting', doneSeq, doneAt, turnFor(session, chat.id), false, oldest(chat.id))
        else if (resume) emit(chat.id, chat.title, 'working', doneSeq, doneAt, turnFor(session, chat.id))
      })
    }
    let result: unknown
    try {
      result = next()
    } catch (error) {
      settled(false)
      throw error
    }
    if (thenable(result)) {
      result.then(() => { settled(true) }, () => { settled(false) })
      return result
    }
    settled(true)
    return result
  }
  ctx.on('approval/request', (req: RequestLike, next: () => unknown) =>
    request(req, next, { approval: approvalID(req), tool: req.toolName ?? 'tool' }), { prepend: true })
  ctx.on('user-questions/request', (req: RequestLike, next: () => unknown) => request(req, next), { prepend: true })
  ctx.on('session/event', (session: SessionLike, event: EventLike) => {
    const id = session.id
    if (typeof id !== 'string') return
    if (event.type !== 'turn/start' && event.type !== 'turn/end') return
    const starting = event.type === 'turn/start'
    if (starting) ended.delete(id)
    else ended.add(id)
    const status: ActivityStatus = starting ? 'working' : event.data?.reason?.kind === 'error' ? 'failed' : 'finished'
    const seq = nextSequence()
    const at = now()
    const since = began.get(id)
    if (starting) began.set(id, at)
    else began.delete(id)
    const length = starting || since === undefined ? {} : { seconds: Math.max(0, Math.round((at - since) / 1000)) }
    let turn: number
    if (starting) {
      turn = seq
      turns.set(id, turn)
    } else {
      turn = turns.get(id) ?? seq
      turns.delete(id)
    }
    if (!wanted()) {
      // Nothing is showing this chat yet; record state locally without a session/list RPC.
      // Main sessions use their session id as the chat id; helper ids are never registered.
      pending.delete(id)
      emit(id, titles.get(id) ?? DEFAULT_TITLE, status, seq, at, turn, starting, length)
      return
    }
    later(async () => {
      const chat = await chatFor(id)
      // A helper's turn is part of its parent's activity; the parent ends it.
      if (chat.isSubagent) return
      if (starting) {
        ended.delete(chat.id)
        turns.set(chat.id, turn)
      } else {
        ended.add(chat.id)
        turns.delete(chat.id)
      }
      pending.delete(chat.id)
      emit(chat.id, chat.title, status, seq, at, turn, starting, length)
    })
  })
}
