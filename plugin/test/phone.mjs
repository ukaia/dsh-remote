// A minimal phone: the reference implementation of the client half of the protocol.
import { createHash, generateKeyPairSync, sign } from 'node:crypto'
import { inflateRawSync } from 'node:zlib'
import WebSocket from 'ws'

export function parseLink(link) {
  const query = new URL(link).searchParams
  return { hostId: query.get('id'), name: query.get('name'), port: Number(query.get('port')), hosts: query.get('hosts').split(','), fp: query.get('fp'), ticket: query.get('ticket') }
}

export function newKey() {
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
  return { privateKey, spki: publicKey.export({ type: 'spki', format: 'der' }).toString('base64') }
}

export class Phone {
  #next = 1
  #open = new Map()
  static async connect({ host = '127.0.0.1', port, fp, hostId, key, ticket, device, ask, onWaiting, tamper }) {
    const phone = new Phone()
    const socket = phone.socket = new WebSocket(`wss://${host}:${port}/v1`, { rejectUnauthorized: false, perMessageDeflate: false })
    phone.closed = new Promise(resolve => socket.on('close', resolve))
    await new Promise((resolve, reject) => {
      socket.on('error', reject)
      socket.on('upgrade', (response) => {
        const seen = createHash('sha256').update(response.socket.getPeerCertificate(true).raw).digest('hex')
        if (seen !== fp) { socket.terminate(); reject(new Error('fingerprint mismatch')) }
      })
      socket.on('message', (data, binary) => {
        const message = JSON.parse(binary ? inflateRawSync(data) : data)
        if (message.t === 'hello') {
          const subject = ask ? key.spki : ticket ?? device
          const text = ['dsh-remote-bridge/1', hostId, fp, tamper ?? message.nonce, subject].join('\n')
          const sig = sign('sha256', Buffer.from(text), { key: key.privateKey, dsaEncoding: 'ieee-p1363' }).toString('base64')
          socket.send(JSON.stringify(ask ? { t: 'ask', key: key.spki, name: 'New phone', model: 'Node', sig } : ticket ? { t: 'pair', ticket, key: key.spki, name: 'Test phone', model: 'Node', sig } : { t: 'auth', device, sig }))
        } else if (message.t === 'ready') { phone.device = message.device; phone.info = message.info; resolve() }
        else if (message.t === 'denied') { phone.denied = message; reject(Object.assign(new Error(message.message), { code: message.code })) }
        else if (message.t === 'waiting') onWaiting?.()
        else if (message.t === 'requests') phone.requests = message.v
        else phone.#receive(message, binary)
      })
    })
    return phone
  }
  binaryFrames = 0
  #receive(message, binary) {
    if (binary) this.binaryFrames += 1
    const sink = this.#open.get(message.id)
    if (sink === undefined) return
    if (message.t === 'item') { sink.item(message.v); return }
    this.#open.delete(message.id)
    if (message.t === 'err') sink.fail(Object.assign(new Error(message.e.message), message.e))
    else sink.done(message.v)
  }
  call(ep, args = {}) {
    const id = this.#next++
    return new Promise((done, fail) => {
      this.#open.set(id, { done, fail, item() {} })
      this.socket.send(JSON.stringify({ t: 'call', id, ep, args }))
    })
  }
  open(ep, args, item) {
    const id = this.#next++
    const finished = new Promise((done, fail) => { this.#open.set(id, { done, fail, item }) })
    finished.catch(() => {})
    this.socket.send(JSON.stringify({ t: 'open', id, ep, args }))
    return {
      finished,
      send: v => this.socket.send(JSON.stringify({ t: 'up', id, v })),
      cancel: () => { this.#open.delete(id); this.socket.send(JSON.stringify({ t: 'cancel', id })) },
    }
  }
  close() { this.socket.close(); return this.closed }
}
