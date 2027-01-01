/** The parts of DSH's public Host services this plug-in uses, and the adapter over them. */
import { AsyncLocalStorage } from 'node:async_hooks'
import type { SessionStorage } from './cost.ts'

export interface PeerScope {
  readonly principal: { readonly kind: string }
  readonly signal: AbortSignal
  dispose(): Promise<void>
}

export interface RemoteFailure {
  readonly code: string
  readonly message: string
  readonly details?: unknown
}

type RpcResult = { ok: true; value?: unknown } | { ok: false; error: RemoteFailure }

/** The part of DSH's credential seam needed to resolve one API-key reference. */
export interface HostCredentialService {
  resolve(ref: string): Promise<{ value: string; source?: string } | undefined>
}

export interface HostContext {
  readonly connection: {
    createPeer(options: { principal: { kind: 'owner' }; interactions?: 'answer' | 'none' }): PeerScope
    createSharedFetchHandler(channel: '/api'): { fetch(request: Request, peer: PeerScope): Promise<Response> }
    readonly rpc: { handle(channel: string, handler: RpcHandler): () => Promise<void> }
    register?(owner: HostContext, channel: string, handler: RpcHandler): () => Promise<void>
  }
  readonly typertGateway: {
    readonly wireStream: {
      open(endpoint: string, payload: unknown, uplink: AsyncIterable<unknown>, peer: PeerScope, signal: AbortSignal): Promise<AsyncIterable<unknown>>
      failure(error: unknown): RemoteFailure
    }
  }
  /** Present on builds that mount the credentials service as a context property. */
  readonly credentials?: HostCredentialService
  get?(name: string): unknown
  on?(name: string, listener: (...args: never[]) => unknown, options?: { prepend?: boolean }): unknown
  readonly logger?: { info(...args: unknown[]): void; warn(...args: unknown[]): void }
  inject(services: string[], callback: (ctx: HostContext) => void): void
  effect(callback: () => (() => unknown) | undefined, label?: string): unknown
}

export type RpcHandler = (endpoint: string, payload: unknown, signal: AbortSignal, peer: PeerScope) => Promise<RpcResult>

/** A failure DSH reported with its own stable code. */
export class HostError extends Error {
  constructor(readonly failure: RemoteFailure) {
    super(failure.message)
  }
}

/** DSH's record of the files each turn changed. Absent when that part of DSH is turned off. */
export interface WorkspaceChanges {
  summary(session: string, seq: number): { files: unknown[]; total: number; added: number; deleted: number } | undefined
  diff(session: string, seq: number, index: number, signal: AbortSignal): Promise<object | undefined>
}

export interface HostGateway {
  changes?(): WorkspaceChanges | undefined
  /** DSH's stored chats. Absent when this DSH keeps none. */
  sessions?(): SessionStorage | undefined
  openPeer(): PeerScope
  call(endpoint: string, args: object, peer: PeerScope, signal: AbortSignal): Promise<unknown>
  stream(endpoint: string, args: object, uplink: AsyncIterable<unknown>, peer: PeerScope, signal: AbortSignal): Promise<AsyncIterable<unknown>>
  failure(error: unknown): RemoteFailure
  /**
   * The credentials service in effect right now, looked up per operation so a
   * reloaded or late-mounted service is honoured. Absent when the build has none.
   */
  credentials?(): HostCredentialService | undefined
}

/**
 * Run `start` outside DSH's reload transaction.
 *
 * DSH applies a plug-in that is installed, updated, or switched on while it runs inside such a
 * transaction, and marks it with an AsyncLocalStorage. Sockets and timers made there keep the mark
 * for good, so DSH would refuse every settings change a phone sends: "HMR transactions cannot be nested".
 * DSH leaves the mark the same way for its own file watchers, but offers plug-ins no public call for it.
 */
export function outsideReload<T>(ctx: Pick<HostContext, 'get'>, start: () => T): T {
  const mark = (ctx.get?.('hmr') as { executing?: unknown } | undefined)?.executing
  return mark instanceof AsyncLocalStorage ? mark.exit(start) : start()
}

/**
 * Run calls through the same `/api` handler and stream gateway as the DSH window,
 * so DSH's own argument validation, result encoding, and errors apply unchanged.
 */
export function createGateway(ctx: HostContext): HostGateway {
  const api = ctx.connection.createSharedFetchHandler('/api')
  return {
    openPeer: () => ctx.connection.createPeer({ principal: { kind: 'owner' }, interactions: 'answer' }),
    async call(endpoint, args, peer, signal) {
      const response = await api.fetch(new Request(`http://dsh.invalid/api/${endpoint}`, {
        method: 'POST', signal, headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ type: 'client-request', rpcId: 'remote-bridge', method: endpoint, payload: { args } }),
      }), peer)
      if (!response.ok) {
        throw new HostError(response.status === 404
          ? { code: 'bridge/unsupported', message: `This DSH version does not offer ${endpoint}.` }
          : { code: 'gateway/internal', message: (await response.text()).slice(0, 500) })
      }
      return unwrap(await decode(response))
    },
    stream: (endpoint, args, uplink, peer, signal) =>
      ctx.typertGateway.wireStream.open(endpoint, { args }, uplink, peer, signal),
    sessions: () => ctx.get?.('sessionPersistence') as SessionStorage | undefined,
    changes: () => ctx.get?.('workspaceChanges') as WorkspaceChanges | undefined,
    failure: error => ctx.typertGateway.wireStream.failure(error),
    credentials: () => {
      try {
        const service = (ctx.get?.('credentials') ?? ctx.credentials) as Partial<HostCredentialService> | undefined
        return service !== undefined && typeof service.resolve === 'function'
          ? service as HostCredentialService
          : undefined
      } catch {
        return undefined
      }
    },
  }
}

function unwrap(result: RpcResult): unknown {
  if (!result.ok) throw new HostError(result.error)
  return result.value
}

/** Binary results arrive as multipart; put each byte value back in place as base64. */
async function decode(response: Response): Promise<RpcResult> {
  if (!response.headers.get('content-type')?.startsWith('multipart/')) {
    return (await response.json() as { result: RpcResult }).result
  }
  const form = await response.formData()
  const metadata = JSON.parse(form.get('metadata') as string) as {
    result: RpcResult
    attachments: { path: (string | number)[]; part: string }[]
  }
  for (const { path, part } of metadata.attachments) {
    const data = Buffer.from(await (form.get(part) as Blob).arrayBuffer()).toString('base64')
    let target = metadata.result as unknown as Record<string | number, unknown>
    let key: string | number = 'value'
    for (const next of path) {
      target = target[key] as Record<string | number, unknown>
      key = next
    }
    target[key] = data
  }
  return metadata.result
}
