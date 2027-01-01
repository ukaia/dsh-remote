/** One phone connection: proves the device's identity, then multiplexes calls and streams. */
import { createPublicKey, randomBytes, randomUUID, timingSafeEqual, verify } from 'node:crypto'
import { promisify } from 'node:util'
import { constants, deflateRaw } from 'node:zlib'
import type { WebSocket } from 'ws'
import { HostError, type HostGateway, type PeerScope, type RemoteFailure } from './host.ts'
import { computerNoun } from './platform.ts'
import { slimControl, slimFollow, slimList, slimPage, type ChangesLookup } from './slim.ts'
import type { BridgeStore } from './store.ts'

const compress = promisify(deflateRaw)
const COMPRESS_FROM = 1_400
const PAUSE_ABOVE_BYTES = 1_048_576
const MAX_OPEN_REQUESTS = 128
const UPLINK_LIMIT = 1_024

export const PROTOCOL = 1

/** Bridge-owned endpoints and pairing state shared by all sessions. */
export interface SessionServices {
  readonly store: BridgeStore
  readonly gateway: HostGateway
  /** Consume a pairing ticket; true only once, for the ticket currently on screen. */
  redeem(ticket: string): boolean
  /** Hold a new device until the owner answers. False when too many are waiting. */
  request(session: PhoneSession, device: AskingDevice): boolean
  /** Devices waiting to be let in, for a phone that just connected. */
  requests(): object[]
  hostInfo(): object
  bridgeCall(endpoint: string, args: Record<string, unknown>, deviceId: string): Promise<unknown> | unknown
}

export interface AskingDevice {
  readonly publicKey: string
  readonly name: string
  readonly model: string
}

type Message = Record<string, unknown> & { t?: unknown; id?: unknown }

interface OpenRequest {
  readonly abort: AbortController
  readonly uplink?: Uplink
}

/** Text both sides sign: it binds the proof to this Mac, its certificate, and this connection. */
export function proofText(hostId: string, fingerprint: string, nonce: string, subject: string): string {
  return ['dsh-remote-bridge/1', hostId, fingerprint, nonce, subject].join('\n')
}

export class PhoneSession {
  deviceId: string | undefined
  readonly connectedAt = Date.now()
  private readonly nonce = randomBytes(32).toString('base64url')
  private readonly open = new Map<number, OpenRequest>()
  private peer: PeerScope | undefined
  private tail: Promise<void> | undefined
  private closed = false
  private ended = false
  /** True while the owner has yet to approve this device. */
  waiting = false

  constructor(private readonly socket: WebSocket, private readonly services: SessionServices) {
    socket.on('message', (data, binary) => { this.receive(data as Buffer, binary) })
    socket.on('close', () => { this.dispose() })
    socket.on('error', () => { socket.terminate() })
    this.send({ t: 'hello', v: PROTOCOL, host: services.store.identity.hostId, nonce: this.nonce })
  }

  /** Close with a reason the app can show. */
  end(code: string, message: string): void {
    if (this.ended) return
    this.send({ t: 'denied', code, message })
    this.ended = true
    for (const { abort } of this.open.values()) abort.abort()
    void (this.tail ?? Promise.resolve()).then(() => { this.socket.close(4001, code) })
    // A peer that ignores the close handshake is cut off anyway.
    setTimeout(() => { this.socket.terminate() }, 1_000).unref()
  }

  private receive(data: Buffer, binary: boolean): void {
    if (this.ended) return
    let message: Message
    try {
      if (binary) throw new Error('binary')
      message = JSON.parse(data.toString('utf8')) as Message
      if (typeof message !== 'object' || message === null) throw new Error('shape')
    } catch {
      this.end('bridge/protocol', 'Malformed message.')
      return
    }
    if (this.deviceId === undefined) {
      if (!this.waiting) this.authenticate(message)
      return
    }
    if (typeof message.id !== 'number') return
    const id = message.id
    switch (message.t) {
      case 'call': case 'open': void this.run(message, id); break
      case 'up': this.open.get(id)?.uplink?.push(message.v); break
      case 'upend': this.open.get(id)?.uplink?.finish(); break
      case 'cancel': this.open.get(id)?.abort.abort(); break
    }
  }

  private authenticate(message: Message): void {
    const { store } = this.services
    if (message.t === 'pair') {
      const ticket = text(message.ticket, 200)
      const publicKey = text(message.key, 400)
      // The key is proved before the ticket is spent, so a malformed request cannot burn it.
      if (!this.proves(publicKey, ticket, message.sig)) {
        this.end('bridge/denied', 'This phone could not prove its identity.')
        return
      }
      if (!this.services.redeem(ticket)) {
        this.end('bridge/ticket-invalid', 'This pairing code has expired or was already used. Create a new one in DSH.')
        return
      }
      const now = Date.now()
      const id = randomUUID()
      store.add({ id, publicKey, name: text(message.name, 80) || 'iPhone', model: text(message.model, 80), pairedAt: now, lastSeenAt: now })
      this.admit(id)
      return
    }
    if (message.t === 'ask') {
      // A device that knows this Mac from an iCloud backup. It gets nothing until the owner approves it.
      const publicKey = text(message.key, 400)
      if (!this.proves(publicKey, publicKey, message.sig)) {
        this.end('bridge/denied', 'This phone could not prove its identity.')
        return
      }
      this.waiting = true
      if (this.services.request(this, { publicKey, name: text(message.name, 80) || 'iPhone', model: text(message.model, 80) })) {
        this.send({ t: 'waiting' })
      } else {
        this.end('bridge/busy', 'Too many devices are waiting to be approved. Try again in a few minutes.')
      }
      return
    }
    if (message.t === 'auth') {
      const device = store.get(text(message.device, 80))
      if (device === undefined) {
        this.end('bridge/unpaired', `This phone is no longer paired with this ${computerNoun()}.`)
        return
      }
      if (!this.proves(device.publicKey, device.id, message.sig)) {
        this.end('bridge/denied', 'This phone could not prove its identity.')
        return
      }
      const name = text(message.name, 80)
      store.touch(device.id, name === '' ? {} : { name })
      this.admit(device.id)
      return
    }
    this.end('bridge/protocol', 'Expected authentication.')
  }

  admit(deviceId: string): void {
    if (this.closed || this.ended) return
    this.waiting = false
    this.peer = this.services.gateway.openPeer()
    this.deviceId = deviceId
    this.send({ t: 'ready', device: deviceId, info: this.services.hostInfo() })
    const requests = this.services.requests()
    if (requests.length > 0) this.notify(requests)
  }

  /** Tell a connected phone which devices are waiting. Older apps ignore this. */
  notify(requests: object[]): void {
    if (this.deviceId !== undefined) this.send({ t: 'requests', v: requests })
  }

  private proves(publicKey: string, subject: string, signature: unknown): boolean {
    try {
      const { identity, fingerprint } = this.services.store
      const key = createPublicKey({ key: Buffer.from(publicKey, 'base64'), format: 'der', type: 'spki' })
      if (key.asymmetricKeyType !== 'ec' || key.asymmetricKeyDetails?.namedCurve !== 'prime256v1') return false
      return verify('sha256', Buffer.from(proofText(identity.hostId, fingerprint, this.nonce, subject)),
        { key, dsaEncoding: 'ieee-p1363' }, Buffer.from(text(signature, 200), 'base64'))
    } catch {
      return false
    }
  }

  private async run(message: Message, id: number): Promise<void> {
    const { gateway } = this.services
    const endpoint = text(message.ep, 200)
    const args = typeof message.args === 'object' && message.args !== null ? message.args as Record<string, unknown> : {}
    if (this.open.has(id)) return
    if (this.open.size >= MAX_OPEN_REQUESTS) {
      this.send({ t: 'err', id, e: { code: 'bridge/busy', message: 'Too many requests are open.' } })
      return
    }
    const abort = new AbortController()
    const uplink = message.t === 'open' ? new Uplink() : undefined
    this.open.set(id, uplink === undefined ? { abort } : { abort, uplink })
    try {
      if (message.t === 'call') {
        const raw = endpoint.startsWith('bridge/')
          ? await this.services.bridgeCall(endpoint, args, this.deviceId!)
          : await gateway.call(endpoint, args, this.peer!, abort.signal)
        const value = endpoint === 'session/events' ? slimPage(raw, this.changes(args)) : endpoint === 'session/list' ? slimList(raw) : raw
        if (!abort.signal.aborted) this.send({ t: 'ok', id, v: value })
      } else {
        const changes = this.changes(args)
        const items = await gateway.stream(endpoint, args, uplink!, this.peer!, abort.signal)
        for await (const item of items) {
          if (abort.signal.aborted) break
          const value = endpoint === 'session/follow' ? slimFollow(item, changes) : endpoint === 'session/control' ? slimControl(item) : item
          if (value === undefined) continue
          this.send({ t: 'item', id, v: value })
          await this.drained(abort.signal)
        }
        if (!abort.signal.aborted) this.send({ t: 'end', id })
      }
    } catch (error) {
      if (!abort.signal.aborted) this.send({ t: 'err', id, e: this.describe(error) })
    } finally {
      uplink?.finish()
      this.open.delete(id)
    }
  }

  /** Changed files live in DSH's memory, not in the journal, so they are added while the journal passes. */
  private changes(args: Record<string, unknown>): ChangesLookup {
    const session = (args.request as { address?: { sessionId?: unknown } } | undefined)?.address?.sessionId
    return seq => typeof session === 'string' ? this.services.gateway.changes?.()?.summary(session, seq) : undefined
  }

  private describe(error: unknown): RemoteFailure {
    if (error instanceof HostError) return error.failure
    try {
      return this.services.gateway.failure(error)
    } catch {
      return { code: 'gateway/internal', message: String(error) }
    }
  }

  /** Stop reading a source while the phone is behind, instead of buffering without bound. */
  private async drained(signal: AbortSignal): Promise<void> {
    await this.tail
    while (!this.closed && !signal.aborted && this.socket.bufferedAmount > PAUSE_ABOVE_BYTES) {
      await new Promise(resolve => setTimeout(resolve, 20))
    }
  }

  /** Large messages go out as raw-deflate binary frames. A queue keeps every message in order. */
  private send(message: object): void {
    if (this.closed || this.ended) return
    const json = JSON.stringify(message)
    if (json.length < COMPRESS_FROM && this.tail === undefined) {
      this.socket.send(json)
      return
    }
    const packed = json.length < COMPRESS_FROM ? undefined : compress(json, { level: constants.Z_BEST_SPEED })
    const step = (this.tail ?? Promise.resolve()).then(async () => {
      const frame = await packed
      if (!this.closed) this.socket.send(frame ?? json)
    }).catch(() => { this.socket.terminate() }).then(() => {
      if (this.tail === step) this.tail = undefined
    })
    this.tail = step
  }

  private dispose(): void {
    if (this.closed) return
    this.closed = true
    for (const { abort } of this.open.values()) abort.abort()
    void this.peer?.dispose().catch(() => {})
    if (this.deviceId !== undefined) this.services.store.touch(this.deviceId)
  }
}

/** Phone-to-DSH items of one stream, such as terminal keystrokes. */
class Uplink implements AsyncIterable<unknown> {
  private readonly items: unknown[] = []
  private wake: (() => void) | undefined
  private done = false

  push(item: unknown): void {
    if (this.done) return
    // The phone waits for acknowledgements, so a queue this long means a broken client.
    if (this.items.length >= UPLINK_LIMIT) { this.finish(); return }
    this.items.push(item)
    this.wake?.()
  }

  finish(): void {
    this.done = true
    this.wake?.()
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<unknown> {
    while (true) {
      while (this.items.length > 0) yield this.items.shift()
      if (this.done) return
      await new Promise<void>((resolve) => { this.wake = resolve })
      this.wake = undefined
    }
  }
}

function text(value: unknown, limit: number): string {
  return typeof value === 'string' && value.length <= limit ? value.trim() : ''
}

/** Compare two secrets without revealing where they differ. */
export function sameSecret(a: string, b: string): boolean {
  const left = Buffer.from(a)
  const right = Buffer.from(b)
  return left.length === right.length && timingSafeEqual(left, right)
}
