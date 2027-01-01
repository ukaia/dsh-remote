import { DurableObject } from 'cloudflare:workers'

/**
 * Passes encrypted alerts and Live Activity states from a paired Mac to Apple's push service.
 *
 * It holds the app's push key, which cannot ship in a public plug-in, and nothing about
 * anyone who uses it. A device's push token is sealed into an address that only this relay
 * can open; the Mac keeps the address, so there is no table of devices here. Alerts and
 * activity states arrive encrypted with a key that only the Mac and the iPhone have.
 */

const MAX_BODY = 6_000
const MAX_ALERT = 3_200
const MAX_STATE = 3_200
// Live Activity updates are only useful while they are current.
const ACTIVITY_LIFETIME = 300
const HOSTS = { production: 'https://api.push.apple.com', sandbox: 'https://api.sandbox.push.apple.com' }
const PATHS = { '/v1/register': register, '/v1/push': push, '/v1/activity': activity }

export default {
  async fetch(request, env) {
    const handler = PATHS[new URL(request.url).pathname]
    if (!handler) return reply(404, 'not-found')
    if (request.method !== 'POST') return reply(405, 'method')
    try {
      const body = await readJSON(request)
      return body ? await handler(body, request, env) : reply(400, 'bad-request')
    } catch {
      // Nothing is logged, and the caller learns nothing about why.
      return reply(500, 'internal')
    }
  },
}

/** Turn a push token into an address. The app calls this, then gives the address to its Macs. */
async function register(body, request, env) {
  const { success } = await env.REGISTER_LIMIT.limit({ key: request.headers.get('cf-connecting-ip') ?? 'unknown' })
  if (!success) return reply(429, 'slow-down')
  const { token, environment } = body
  if (typeof token !== 'string' || !/^[0-9a-f]{64,200}$/.test(token) || !Object.hasOwn(HOSTS, environment)) return reply(400, 'bad-request')
  return Response.json({ address: await seal(env, `${environment}:${token}`) })
}

/** Send one encrypted alert to an address this relay issued. */
async function push(body, _request, env) {
  const { address, alert, collapse } = body
  if (!isSealed(alert, MAX_ALERT)) return reply(400, 'bad-request')
  if (collapse !== undefined && (typeof collapse !== 'string' || !/^[A-Za-z0-9_-]{1,64}$/.test(collapse))) return reply(400, 'bad-request')
  return send(env, address, {
    'apns-topic': env.APNS_TOPIC,
    'apns-push-type': 'alert',
    'apns-priority': '10',
    // An alert about a waiting chat is no use a day later.
    'apns-expiration': String(Math.floor(Date.now() / 1000) + 86_400),
    ...(collapse && { 'apns-collapse-id': collapse }),
  }, {
    // The app replaces this text with the decrypted alert before iOS shows it.
    aps: { alert: { 'loc-key': 'PUSH_FALLBACK' }, sound: 'default', 'mutable-content': 1 },
    e: alert,
  })
}

/** Send one encrypted Live Activity state to an address this relay issued. */
async function activity(body, _request, env) {
  const { address, state, event, timestamp } = body
  if (!isSealed(state, MAX_STATE)) return reply(400, 'bad-request')
  if (event !== 'update' && event !== 'end') return reply(400, 'bad-request')
  if (!Number.isSafeInteger(timestamp) || timestamp < 0 || timestamp > Number.MAX_SAFE_INTEGER - ACTIVITY_LIFETIME) return reply(400, 'bad-request')
  return send(env, address, {
    'apns-topic': `${env.APNS_TOPIC}.push-type.liveactivity`,
    'apns-push-type': 'liveactivity',
    'apns-priority': '10',
    'apns-expiration': String(Math.floor(Date.now() / 1000) + ACTIVITY_LIFETIME),
  }, {
    aps: {
      timestamp,
      event,
      'content-state': { sealed: state },
      ...(event === 'end' && { 'dismissal-date': timestamp + ACTIVITY_LIFETIME }),
    },
  })
}

/** Opens an address, charges its own rate limit, and hands one payload to Apple. */
async function send(env, address, headers, payload) {
  const opened = await open(env, address)
  if (!opened) return reply(403, 'bad-address')
  const [environment, token] = opened.split(':')
  // The key is a hash, so the limiter never holds a push token.
  const { success } = await env.PUSH_LIMIT.limit({ key: await digest(token) })
  if (!success) return reply(429, 'slow-down')

  const response = await fetch(`${HOSTS[environment]}/3/device/${token}`, {
    method: 'POST',
    headers: {
      authorization: `bearer ${await env.SIGNER.get(env.SIGNER.idFromName('signer')).token()}`,
      ...headers,
    },
    body: JSON.stringify(payload),
  })
  if (response.ok) return reply(200)
  const { reason } = await response.json().catch(() => ({}))
  // Gone for good: the Mac should forget the address.
  if (response.status === 410 || reason === 'BadDeviceToken' || reason === 'DeviceTokenNotForTopic') return reply(410, 'gone')
  return reply(response.status === 429 ? 429 : 502, response.status === 429 ? 'slow-down' : 'apple')
}

/**
 * Makes the relay's sign-in for Apple. Apple refuses keys whose sign-in changes too often,
 * so one object makes it for every location. It is the only thing this relay ever stores.
 */
export class Signer extends DurableObject {
  async token() {
    const now = Math.floor(Date.now() / 1000)
    this.current ??= await this.ctx.storage.get('token')
    if (this.current && now - this.current.at < 2_700) return this.current.value
    this.making ??= sign(this.env, now).then(async (value) => {
      this.current = { value, at: now }
      await this.ctx.storage.put('token', this.current)
      return value
    }).finally(() => { this.making = undefined })
    return this.making
  }
}

async function sign(env, now) {
  const der = bytes(env.APNS_KEY.replace(/-----[^-]+-----|\s/g, ''))
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign'])
  const text = [{ alg: 'ES256', kid: env.APNS_KEY_ID }, { iss: env.APNS_TEAM_ID, iat: now }]
    .map((part) => url(new TextEncoder().encode(JSON.stringify(part)))).join('.')
  const signature = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, new TextEncoder().encode(text))
  return `${text}.${url(new Uint8Array(signature))}`
}

const addressKey = (env) => crypto.subtle.importKey('raw', bytes(env.ADDRESS_KEY), 'AES-GCM', false, ['encrypt', 'decrypt'])

async function seal(env, text) {
  const iv = crypto.getRandomValues(new Uint8Array(12))
  const sealed = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await addressKey(env), new TextEncoder().encode(text)))
  return `1.${url(new Uint8Array([...iv, ...sealed]))}`
}

async function open(env, address) {
  if (typeof address !== 'string' || address.length > 600 || !/^1\.[A-Za-z0-9_-]+$/.test(address)) return undefined
  try {
    const data = bytes(address.slice(2).replaceAll('-', '+').replaceAll('_', '/'))
    return new TextDecoder().decode(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: data.slice(0, 12) }, await addressKey(env), data.slice(12)))
  } catch { return undefined }
}

async function readJSON(request) {
  if (Number(request.headers.get('content-length') ?? 0) > MAX_BODY) return undefined
  const text = await request.text()
  if (text.length > MAX_BODY) return undefined
  try {
    const value = JSON.parse(text)
    return value && typeof value === 'object' ? value : undefined
  } catch { return undefined }
}

const digest = async (text) => url(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))))
const isSealed = (value, max) => typeof value === 'string' && value.length <= max && /^[A-Za-z0-9+/]+=*$/.test(value)
const bytes = (base64) => Uint8Array.from(atob(base64), (c) => c.charCodeAt(0))
const url = (data) => btoa(String.fromCharCode(...data)).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '')
const reply = (status, error) => Response.json(error ? { error } : { ok: true }, { status })
