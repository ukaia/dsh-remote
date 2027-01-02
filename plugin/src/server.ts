/** The bridge's own TLS listener. It serves nothing except the authenticated phone channel. */
import { execFile } from 'node:child_process'
import { createHash, randomBytes, randomUUID } from 'node:crypto'
import { createServer, type Server } from 'node:https'
import { hostname, networkInterfaces } from 'node:os'
import type { Duplex } from 'node:stream'
import { promisify } from 'node:util'
import { encode } from 'uqr'
import { WebSocketServer, type WebSocket } from 'ws'
import { createDirectory, listDirectories, readInstructions, saveInstructions } from './directories.ts'
import { createVersionCheck } from './dsh.ts'
import { HostError, type HostGateway } from './host.ts'
import { computerNoun } from './platform.ts'
import { CostEstimates } from './cost.ts'
import { dshPrices, PriceBook, type PriceSource } from './prices.ts'
import { ProviderAccounts } from './provider-account.ts'
import { activityChat, activityTarget, chatOf, deliver, deliverActivity, followRunningChats, pushTarget, registerActivity, runningChats, unregisterActivity, type ActivityEvent, type Alert } from './push.ts'
import { PhoneSession, sameSecret, type AskingDevice } from './session.ts'
import type { BridgeStore } from './store.ts'

const TICKET_LIFETIME_MS = 5 * 60_000
const AUTH_DEADLINE_MS = 10_000
const HEARTBEAT_MS = 15_000
const RETRY_LISTEN_MS = 10_000
const MAX_UNPROVEN = 8
const MAX_WAITING = 3
const APPROVAL_LIFETIME_MS = 3 * 60_000
const MAX_UNPROVEN_BYTES = 16_384
const MAX_MESSAGE_BYTES = 48 * 1_048_576

export interface BridgeOptions {
  readonly port: number
  readonly host: string
  readonly version: string
  readonly log: (message: string) => void
  /** Host platform; tests may inject one to check non-Darwin hostname fallback. */
  readonly platform?: NodeJS.Platform
  /** Account lookups; tests may inject one with a scripted network. */
  readonly accounts?: ProviderAccounts
  /** DSH's own price list unless a test supplies one. */
  readonly prices?: PriceSource
  /** Activity delivery network and clock; tests may inject scripted ones. */
  readonly post?: typeof fetch
  readonly now?: () => number
  /** Backoff delays for terminal-state retries after transient failures. */
  readonly activityRetryDelays?: readonly number[]
}

interface Invitation {
  readonly ticket: string
  readonly expiresAt: number
}

interface Waiting extends AskingDevice {
  readonly id: string
  readonly code: string
  readonly session: PhoneSession
  readonly timer: NodeJS.Timeout
}

/** Both the new device and whoever approves it show this, so the right one is let in. */
export function approvalCode(publicKey: string): string {
  const digest = createHash('sha256').update(Buffer.from(publicKey, 'base64')).digest()
  return String(digest.readUInt32BE(0) % 1_000_000).padStart(6, '0')
}

export class BridgeServer {
  private readonly server: Server
  private readonly sockets: WebSocketServer
  private readonly sessions = new Map<WebSocket, { session: PhoneSession; alive: boolean }>()
  private readonly connections = new Set<Duplex>()
  private readonly heartbeat: NodeJS.Timeout
  private retry: NodeJS.Timeout | undefined
  private invitation: Invitation | undefined
  private listenError: string | undefined
  private readonly platform: NodeJS.Platform
  private names = { computer: hostname().replace(/\.local$/, ''), local: hostname() }
  private closed = false
  private readonly dshVersion = createVersionCheck()
  private readonly waiting = new Map<string, Waiting>()
  private readonly accounts: ProviderAccounts
  private readonly costs: CostEstimates

  constructor(
    private readonly store: BridgeStore,
    private readonly gateway: HostGateway,
    private readonly options: BridgeOptions,
  ) {
    this.platform = options.platform ?? process.platform
    this.accounts = options.accounts ?? new ProviderAccounts({ gateway })
    this.costs = new CostEstimates({
      gateway, storage: () => gateway.sessions?.(),
      prices: new PriceBook(options.prices ?? dshPrices(), { read: () => store.prices(), write: records => store.savePrices(records) }),
    })
    followRunningChats(store, () => runningChats(gateway))
    const { key, cert } = store.identity
    this.server = createServer({ key, cert, minVersion: 'TLSv1.3' }, (_request, response) => {
      response.writeHead(404).end()
    })
    this.sockets = new WebSocketServer({ noServer: true, perMessageDeflate: false, maxPayload: MAX_MESSAGE_BYTES })
    this.server.on('connection', (socket) => {
      this.connections.add(socket)
      socket.on('close', () => { this.connections.delete(socket) })
    })
    this.server.on('upgrade', (request, socket, head) => {
      // Browsers always send Origin; the app never does. Refusing it keeps web pages out.
      if (request.url !== '/v1' || request.headers.origin !== undefined || this.unproven() >= MAX_UNPROVEN) {
        socket.destroy()
        return
      }
      this.sockets.handleUpgrade(request, socket, head, (websocket) => { this.accept(websocket, socket) })
    })
    this.server.on('listening', () => {
      this.listenError = undefined
      options.log(`listening on ${options.host}:${this.port}`)
    })
    this.server.on('error', (error: NodeJS.ErrnoException) => {
      this.listenError = error.code === 'EADDRINUSE'
        ? `Port ${options.port} is already in use on this ${computerNoun(this.platform)}.`
        : error.message
      options.log(`cannot listen: ${this.listenError}`)
      if (!this.closed) this.retry = setTimeout(() => { this.listen() }, RETRY_LISTEN_MS).unref()
    })
    this.heartbeat = setInterval(() => { this.beat() }, HEARTBEAT_MS).unref()
    void this.readNames()
    this.listen()
  }

  /** The bound port, or the configured one while the listener is down. */
  get port(): number {
    const address = this.server.address()
    return typeof address === 'object' && address !== null ? address.port : this.options.port
  }

  status(): object {
    const online = new Set([...this.sessions.values()].map(({ session }) => session.deviceId))
    return {
      name: this.names.computer,
      port: this.port,
      hosts: this.addresses(),
      listening: this.server.listening,
      error: this.listenError ?? null,
      fingerprint: this.store.fingerprint,
      invited: this.currentInvitation() !== undefined,
      requests: this.requests(),
      devices: this.store.list().map(({ publicKey: _key, push: _push, activity: _activity, ...device }) => ({ ...device, online: online.has(device.id) })),
    }
  }

  /** Replace any outstanding pairing code with a new one-use code. */
  invite(): { url: string; expiresAt: number; qr: boolean[][] } {
    this.invitation = { ticket: randomBytes(32).toString('base64url'), expiresAt: Date.now() + TICKET_LIFETIME_MS }
    const query = new URLSearchParams({
      v: '1', id: this.store.identity.hostId, name: this.names.computer, port: String(this.port),
      hosts: this.addresses().join(','), fp: this.store.fingerprint, ticket: this.invitation.ticket,
    })
    const url = `dshremote://pair?${query.toString().replaceAll('+', '%20')}`
    return { url, expiresAt: this.invitation.expiresAt, qr: encode(url, { ecc: 'L', border: 2 }).data }
  }

  cancelInvitation(): void {
    this.invitation = undefined
  }

  requests(): { id: string; name: string; model: string; code: string }[] {
    return [...this.waiting.values()].map(({ id, name, model, code }) => ({ id, name, model, code }))
  }

  /** Let a waiting device in: it becomes a paired device like any other. */
  approve(id: string): boolean {
    const entry = this.waiting.get(id)
    if (entry === undefined) return false
    this.stopWaiting(id)
    const now = Date.now()
    const deviceId = randomUUID()
    this.store.add({ id: deviceId, publicKey: entry.publicKey, name: entry.name, model: entry.model, pairedAt: now, lastSeenAt: now })
    entry.session.admit(deviceId)
    return true
  }

  deny(id: string): boolean {
    const entry = this.waiting.get(id)
    if (entry === undefined) return false
    this.stopWaiting(id)
    entry.session.end('bridge/denied', 'This device was not approved.')
    return true
  }

  /** Tell phones that asked to hear about this. */
  async alert(alert: Alert): Promise<void> {
    if (!this.store.list().some(device => device.push?.events[alert.kind])) return
    const chat = await chatOf(this.gateway, alert.session)
    // A helper finishing is part of its chat's work; only the chat itself is announced.
    if (chat.isSubagent && alert.kind !== 'input') return
    await deliver(this.store, chat.title, { ...alert, session: chat.id, ...(chat.folder !== undefined && { folder: chat.folder }) })
  }

  /** Send one Live Activity state change to the phones showing this chat. */
  async activity(event: ActivityEvent): Promise<void> {
    await deliverActivity(this.store, event, this.options.post ?? fetch, this.options.now ?? Date.now, this.options.activityRetryDelays)
  }

  /** Remember or forget one phone's Live Activity token for a chat. */
  private activityCall(deviceId: string, args: Record<string, unknown>): { on: boolean } {
    const target = activityTarget(args)
    if (target !== undefined) {
      registerActivity(this.store, deviceId, target, this.options.post ?? fetch, this.options.now ?? Date.now,
        () => chatOf(this.gateway, target.chat).then(chat => chat.title), this.options.activityRetryDelays)
      const saved = this.store.get(deviceId)?.activity?.some(entry =>
        entry.chat === target.chat && entry.address === target.address && entry.startedAt === target.startedAt && entry.activity === target.activity)
      return { on: saved === true }
    }
    const chat = activityChat(args.chat)
    if (chat === undefined) return { on: false }
    if (args.startedAt === undefined && args.activity === undefined) {
      unregisterActivity(this.store, deviceId, chat)
      return { on: false }
    }
    const startedAt = typeof args.startedAt === 'number' && Number.isSafeInteger(args.startedAt) && args.startedAt > 0 ? args.startedAt : undefined
    const activity = args.activity === undefined ? undefined : activityChat(args.activity)
    if ((args.startedAt !== undefined && startedAt === undefined) || (args.activity !== undefined && activity === undefined)) return { on: false }
    // The tile may have moved to another chat without the phone knowing yet.
    const shown = this.store.get(deviceId)?.activity?.filter(entry => activity !== undefined && entry.activity === activity) ?? []
    const moved = shown.some(entry => entry.chat === chat) ? undefined : shown.find(entry => entry.tints !== undefined)
    if (moved !== undefined) {
      unregisterActivity(this.store, deviceId, moved.chat, { activity })
      return { on: false }
    }
    unregisterActivity(this.store, deviceId, chat, {
      ...(startedAt !== undefined && { startedAt }),
      ...(activity !== undefined && { activity }),
    })
    return { on: false }
  }

  private hold(session: PhoneSession, device: AskingDevice): boolean {
    // Asking again replaces the earlier request from the same device.
    for (const entry of this.waiting.values()) {
      if (entry.publicKey === device.publicKey) {
        this.stopWaiting(entry.id)
        entry.session.end('bridge/denied', 'This device asked again.')
      }
    }
    if (this.waiting.size >= MAX_WAITING) return false
    const id = randomUUID()
    const timer = setTimeout(() => {
      this.stopWaiting(id)
      session.end('bridge/denied', 'No one approved this device in time.')
    }, APPROVAL_LIFETIME_MS).unref()
    this.waiting.set(id, { ...device, id, session, timer, code: approvalCode(device.publicKey) })
    this.options.log(`${device.name} is waiting for approval`)
    this.announce()
    return true
  }

  private stopWaiting(id: string): void {
    const entry = this.waiting.get(id)
    if (entry === undefined) return
    clearTimeout(entry.timer)
    this.waiting.delete(id)
    this.announce()
  }

  private announce(): void {
    const requests = this.requests()
    for (const { session } of this.sessions.values()) session.notify(requests)
  }

  /** Forget a device and drop its live connections immediately. */
  revoke(deviceId: string): boolean {
    const removed = this.store.remove(deviceId)
    for (const { session } of this.sessions.values()) {
      if (session.deviceId === deviceId) session.end('bridge/unpaired', `This phone was removed from this ${computerNoun(this.platform)}.`)
    }
    return removed
  }

  async close(): Promise<void> {
    this.closed = true
    clearInterval(this.heartbeat)
    clearTimeout(this.retry)
    this.invitation = undefined
    for (const { timer } of this.waiting.values()) clearTimeout(timer)
    this.waiting.clear()
    for (const socket of this.sessions.keys()) socket.terminate()
    const done = new Promise<void>((resolve) => { this.server.close(() => { resolve() }) })
    for (const socket of this.connections) socket.destroy()
    await done
  }

  private listen(): void {
    if (!this.closed) this.server.listen(this.options.port, this.options.host)
  }

  private accept(websocket: WebSocket, socket: Duplex): void {
    const session = new PhoneSession(websocket, {
      store: this.store,
      gateway: this.gateway,
      redeem: ticket => this.redeem(ticket),
      request: (asking, device) => this.hold(asking, device),
      requests: () => this.requests(),
      hostInfo: () => this.hostInfo(),
      bridgeCall: (endpoint, args, deviceId) => this.bridgeCall(endpoint, args, deviceId),
    })
    const entry = { session, alive: true }
    this.sessions.set(websocket, entry)
    websocket.on('pong', () => { entry.alive = true })
    websocket.on('message', () => { entry.alive = true })
    websocket.on('close', () => {
      this.sessions.delete(websocket)
      for (const entry of this.waiting.values()) if (entry.session === session) this.stopWaiting(entry.id)
    })
    let received = 0
    const meter = (chunk: Buffer): void => {
      received += chunk.length
      if (session.deviceId !== undefined) socket.off('data', meter)
      else if (received > MAX_UNPROVEN_BYTES) websocket.terminate()
    }
    socket.on('data', meter)
    setTimeout(() => { if (session.deviceId === undefined && !session.waiting) websocket.terminate() }, AUTH_DEADLINE_MS).unref()
  }

  private unproven(): number {
    let count = 0
    for (const { session } of this.sessions.values()) if (session.deviceId === undefined) count += 1
    return count
  }

  private beat(): void {
    for (const [socket, entry] of this.sessions) {
      if (!entry.alive) {
        socket.terminate()
        continue
      }
      entry.alive = false
      socket.ping()
    }
  }

  private currentInvitation(): Invitation | undefined {
    if (this.invitation !== undefined && this.invitation.expiresAt <= Date.now()) this.invitation = undefined
    return this.invitation
  }

  private redeem(ticket: string): boolean {
    const invitation = this.currentInvitation()
    if (invitation === undefined || !sameSecret(ticket, invitation.ticket)) return false
    this.invitation = undefined
    return true
  }

  private hostInfo(): object {
    return {
      name: this.names.computer, version: this.options.version, platform: this.platform,
      port: this.port, hosts: this.addresses(),
    }
  }

  private bridgeCall(endpoint: string, args: Record<string, unknown>, deviceId: string): Promise<object> | object {
    switch (endpoint) {
      case 'bridge/status': return { ...this.status(), thisDevice: deviceId }
      case 'bridge/revoke': return { removed: this.revoke(String(args.id)) }
      case 'bridge/approve': return { approved: this.approve(String(args.id)) }
      case 'bridge/deny': return { denied: this.deny(String(args.id)) }
      case 'bridge/directories': return listDirectories(args.path)
      case 'bridge/createDirectory': return createDirectory(args.path, args.name)
      case 'bridge/diff': return this.diff(args)
      case 'bridge/instructions': return readInstructions(args.path)
      case 'bridge/saveInstructions': return saveInstructions(args.path, args.text)
      case 'bridge/dshVersion': return this.dshVersion()
      case 'bridge/providerAccount': return this.accounts.get(args)
      case 'bridge/costEstimate': return this.costs.get(args)
      case 'bridge/setPrice': return this.costs.setPrice(args)
      case 'bridge/push': {
        this.store.setPush(deviceId, pushTarget(args))
        return { on: this.store.get(deviceId)?.push !== undefined }
      }
      case 'bridge/activity': {
        return this.activityCall(deviceId, args)
      }
      default: throw new HostError({ code: 'bridge/unsupported', message: `Unknown bridge call ${endpoint}.` })
    }
  }

  /** What one turn did to one file. */
  private async diff({ session, seq, index }: Record<string, unknown>): Promise<object> {
    const diff = await this.gateway.changes?.()?.diff(String(session), Number(seq), Number(index), AbortSignal.timeout(20_000))
    if (diff === undefined) throw new HostError({ code: 'bridge/gone', message: 'DSH no longer keeps the changes of this turn.' })
    return diff
  }

  /** Every address a phone might reach. The app tries them all at once and keeps the first that answers. */
  private addresses(): string[] {
    if (!['0.0.0.0', '::'].includes(this.options.host)) return [this.options.host]
    const lan: string[] = []
    const tunnel: string[] = []
    for (const entries of Object.values(networkInterfaces())) {
      for (const { address, family, internal } of entries ?? []) {
        if (internal || family !== 'IPv4' || address.startsWith('169.254.')) continue
        const [a, b] = address.split('.').map(Number) as [number, number]
        if (a === 100 && b >= 64 && b < 128) tunnel.push(address)
        else lan.push(address)
      }
    }
    return [...lan, ...tunnel, this.names.local].slice(0, 8)
  }

  private async readNames(): Promise<void> {
    if (this.platform !== 'darwin') return
    const read = async (key: string): Promise<string> =>
      (await promisify(execFile)('/usr/sbin/scutil', ['--get', key])).stdout.trim()
    try {
      this.names = { computer: await read('ComputerName'), local: `${await read('LocalHostName')}.local` }
    } catch {
      // The generic hostname set at construction still works.
    }
  }
}
