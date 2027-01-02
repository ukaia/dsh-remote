/** Bounded outbound reads for provider account APIs: native fetch, strict JSON, one deadline. */
import { TextDecoder } from 'node:util'
import type { PeerScope } from './host.ts'
import { ProviderAccountFailure, type AccountGateway } from './provider-account-types.ts'

export const MAX_RESPONSE_BYTES = 1_048_576
export const DEFAULT_RETRY_SECONDS = 60
const MAX_RETRY_SECONDS = 86_400

class TimeoutFailure extends Error {}

/**
 * Run work under one deadline; an abort reaches fetch/gateway and the race ends
 * even if a substituted implementation ignores the signal.
 */
async function withDeadline<T>(timeoutMs: number, work: (signal: AbortSignal) => Promise<T>): Promise<T> {
  const controller = new AbortController()
  let timedOut = false
  let timer: ReturnType<typeof setTimeout> | undefined
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => {
      timedOut = true
      controller.abort()
      reject(new TimeoutFailure())
    }, timeoutMs)
  })
  const task = Promise.resolve().then(() => work(controller.signal))
  task.catch(() => {})
  try {
    return await Promise.race([task, timeout])
  } catch (error) {
    if (timedOut) throw new TimeoutFailure()
    throw error
  } finally {
    if (timer !== undefined) clearTimeout(timer)
  }
}

/** One DSH gateway call on a fresh owner peer, bounded by the outbound deadline. */
export async function gatewayCall(gateway: AccountGateway, endpoint: string, args: object, timeoutMs: number): Promise<unknown> {
  return withDeadline(timeoutMs, async (signal) => {
    let peer: PeerScope | undefined
    try {
      peer = gateway.openPeer?.()
    } catch {
      peer = undefined
    }
    try {
      return await gateway.call(endpoint, args, peer as PeerScope, signal)
    } finally {
      try {
        await peer?.dispose?.()
      } catch {
        // A failed peer cleanup must not replace the account result.
      }
    }
  })
}

/**
 * Call one account endpoint with a bearer key and parse its JSON body within the byte
 * bound: GET, or POST when there is a `body`. Non-2xx bodies are discarded unread: they
 * never reach a problem string, the phone, or a log. `onHeaders` sees every reply's
 * headers, a refusal's too.
 */
export async function requestJson(
  fetchImpl: typeof fetch, url: string, apiKey: string, timeoutMs: number, now: () => number,
  { body, onHeaders }: { readonly body?: object; readonly onHeaders?: (headers: Headers) => void } = {},
): Promise<unknown> {
  try {
    return await withDeadline(timeoutMs, async (signal) => {
      let response: Response
      try {
        response = await fetchImpl(url, {
          method: body === undefined ? 'GET' : 'POST',
          headers: { Authorization: `Bearer ${apiKey}`, ...(body !== undefined && { 'Content-Type': 'application/json' }) },
          ...(body !== undefined && { body: JSON.stringify(body) }),
          signal,
          redirect: 'error',
        })
      } catch (error) {
        if (error instanceof ProviderAccountFailure) throw error
        throw new ProviderAccountFailure('network')
      }
      if (typeof response?.status !== 'number') throw new ProviderAccountFailure('malformed')
      onHeaders?.(response.headers)
      const ok = typeof response.ok === 'boolean' ? response.ok : response.status >= 200 && response.status < 300
      if (!ok) {
        await discardBody(response)
        if (response.status === 429) {
          const header = typeof response.headers?.get === 'function' ? response.headers.get('retry-after') : null
          throw new ProviderAccountFailure('rate-limit', { status: 429, retryAfterSeconds: retryAfterSeconds(header, now()) })
        }
        throw new ProviderAccountFailure('http', { status: response.status })
      }
      try {
        return await readBoundedJson(response)
      } catch (error) {
        if (error instanceof ProviderAccountFailure) throw error
        throw new ProviderAccountFailure('malformed')
      }
    })
  } catch (error) {
    if (error instanceof TimeoutFailure) throw new ProviderAccountFailure('timeout')
    if (error instanceof ProviderAccountFailure) throw error
    throw new ProviderAccountFailure('network')
  }
}

async function readBoundedJson(response: Response): Promise<unknown> {
  const contentLength = typeof response.headers?.get === 'function' ? response.headers.get('content-length') : null
  if (contentLength !== null && /^\d+$/.test(contentLength.trim())) {
    if (Number(contentLength.trim()) > MAX_RESPONSE_BYTES) {
      await discardBody(response)
      throw new ProviderAccountFailure('oversized')
    }
  }
  if (response.body === null || response.body === undefined) {
    if (typeof response.arrayBuffer !== 'function') throw new ProviderAccountFailure('malformed')
    const buffer = Buffer.from(await response.arrayBuffer())
    if (buffer.byteLength > MAX_RESPONSE_BYTES) throw new ProviderAccountFailure('oversized')
    return parseJson(buffer)
  }
  const reader = response.body.getReader()
  const chunks: Buffer[] = []
  let total = 0
  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      if (value === undefined) continue
      total += value.byteLength
      if (total > MAX_RESPONSE_BYTES) {
        try {
          await reader.cancel()
        } catch {
          // The oversized response is rejected either way.
        }
        throw new ProviderAccountFailure('oversized')
      }
      chunks.push(Buffer.from(value))
    }
  } finally {
    try {
      reader.releaseLock()
    } catch {
      // Already released or cancelled.
    }
  }
  return parseJson(Buffer.concat(chunks))
}

function parseJson(buffer: Buffer): unknown {
  let text: string
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(buffer)
  } catch {
    throw new ProviderAccountFailure('malformed')
  }
  try {
    return JSON.parse(text) as unknown
  } catch {
    throw new ProviderAccountFailure('malformed')
  }
}

async function discardBody(response: Response): Promise<void> {
  try {
    await response.body?.cancel()
  } catch {
    // An error response's body is ignored; it never reaches a problem string.
  }
}

function retryAfterSeconds(header: string | null, now: number): number {
  const text = header?.trim()
  if (text !== undefined && text !== '') {
    if (/^\d+$/.test(text)) {
      const seconds = Number(text)
      if (Number.isFinite(seconds)) return Math.min(Math.max(0, Math.floor(seconds)), MAX_RETRY_SECONDS)
    }
    const date = Date.parse(text)
    if (Number.isFinite(date)) return Math.min(Math.max(0, Math.ceil((date - now) / 1_000)), MAX_RETRY_SECONDS)
  }
  return DEFAULT_RETRY_SECONDS
}

export function rateLimitProblem(service: string, seconds: number): string {
  return `${service} is rate limiting requests (HTTP 429). Try again in ${seconds} ${seconds === 1 ? 'second' : 'seconds'}.`
}

/** Translate one classified failure of an account service into a safe, concise sentence. */
export function accountProblem(service: string, failure: ProviderAccountFailure): string {
  switch (failure.kind) {
    case 'rate-limit': {
      const seconds = Math.max(0, Math.ceil(failure.options.retryAfterSeconds ?? DEFAULT_RETRY_SECONDS))
      return seconds > 0 ? rateLimitProblem(service, seconds) : `${service} is rate limiting requests (HTTP 429). Try again shortly.`
    }
    case 'http': {
      const status = failure.options.status ?? 0
      if (status === 401) return `${service} rejected the API key (HTTP 401). Check the key in Models and Keys.`
      if (status === 403) return `${service} refused access to this account (HTTP 403).`
      if (status === 503) return `${service} is temporarily unavailable (HTTP 503). Try again later.`
      return `${service} returned HTTP ${status}.`
    }
    case 'malformed': return `${service} returned an unexpected response.`
    case 'oversized': return `${service} returned an unexpectedly large response.`
    case 'timeout': return `${service} did not respond in time.`
    case 'network': return `Could not reach ${service}.`
  }
}
