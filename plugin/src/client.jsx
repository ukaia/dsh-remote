// Settings > iPhone Remote: shows the pairing code and manages paired phones.
import { useCallback, useEffect, useState } from 'react'
import { Button } from '@deepseek-ai/dsh-client-ui-primitives'

const CHANNEL = '/remote-bridge'
const NS = 'settings.remoteBridge'

const en = {
  nav: 'iPhone Remote',
  title: 'iPhone Remote',
  intro: 'Control this DeepSeek Harness from the DSH Remote app. The phone connects straight to this computer over your network or VPN, with no server in between.',
  pair: 'Pair a phone',
  pairHint: 'Open DSH Remote on the phone and scan the code.',
  create: 'Show pairing code',
  renew: 'New code',
  hide: 'Hide',
  copy: 'Copy link',
  copied: 'Copied',
  expires: 'Works once. Expires in {value}.',
  secret: 'Anyone who scans this code gets full control of DSH on this computer. Do not share it.',
  devices: 'Paired phones',
  none: 'No phones are paired yet.',
  online: 'Connected',
  seen: 'Last seen {value}',
  remove: 'Remove',
  asking: 'Waiting for approval',
  askingHint: 'Approve only if this code matches the one on the new device.',
  approve: 'Approve',
  deny: 'Deny',
  confirm: 'Remove {value}? It loses access immediately.',
  listening: 'Ready on port {value}',
  stopped: 'Not reachable: {value}',
  failed: 'Could not reach the plug-in. {value}',
}

const STYLE = `
.drb{display:flex;flex-direction:column;gap:16px;max-width:720px;color:var(--dsw-alias-label-primary);font-size:13px;line-height:20px}
.drb h2,.drb h3,.drb p{margin:0}
.drb h2{font-size:16px;line-height:24px;font-weight:500}
.drb h3{font-size:14px;line-height:22px;font-weight:500}
.drb .muted{color:var(--dsw-alias-label-tertiary)}
.drb .bad{color:var(--dsw-alias-state-error-primary)}
.drb-card{border:1px solid var(--dsw-alias-border-l2);border-radius:12px;background:var(--dsw-alias-bg-layer-1);padding:14px 16px;display:flex;flex-direction:column;gap:12px}
.drb-row{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}
.drb-actions{display:flex;gap:8px;flex-wrap:wrap}
.drb-code{display:flex;gap:20px;align-items:center;flex-wrap:wrap}
.drb-code svg{width:240px;height:240px;border-radius:10px;background:#fff;flex:none}
.drb-side{display:flex;flex-direction:column;gap:10px;flex:1;min-width:200px}
.drb-dot{display:inline-block;width:8px;height:8px;border-radius:50%;margin-inline-end:8px;background:var(--dsw-alias-label-dimmed)}
.drb-dot[data-on=true]{background:var(--dsw-alias-state-success-primary)}
`

const fill = (text, value) => text.replace('{value}', value)

function QrCode({ modules }) {
  const path = modules.flatMap((row, y) => row.map((dark, x) => dark ? `M${x} ${y}h1v1h-1z` : '')).join('')
  return (
    <svg viewBox={`0 0 ${modules.length} ${modules.length}`} shapeRendering="crispEdges" role="img" aria-label="QR">
      <path d={path} fill="#000" />
    </svg>
  )
}

function Section({ rpc, t }) {
  const [status, setStatus] = useState()
  const [invite, setInvite] = useState()
  const [error, setError] = useState()
  const [now, setNow] = useState(Date.now())
  const [copied, setCopied] = useState(false)

  const call = useCallback(async (endpoint, payload = {}) => {
    const result = await rpc.call(CHANNEL, endpoint, payload)
    if (!result.ok) throw new Error(result.error.message)
    return result.value
  }, [rpc])
  const refresh = useCallback(async () => {
    try {
      const next = await call('status')
      setStatus(next)
      setError(undefined)
      // The code disappears by itself once a phone has used it.
      if (!next.invited) setInvite(undefined)
    } catch (cause) {
      setError(String(cause.message ?? cause))
    }
  }, [call])

  useEffect(() => {
    void refresh()
    const timer = setInterval(() => { setNow(Date.now()); void refresh() }, 2000)
    return () => {
      clearInterval(timer)
      void rpc.call(CHANNEL, 'cancel-invite', {})
    }
  }, [refresh, rpc])

  const act = (work) => async () => {
    try { await work() } catch (cause) { setError(String(cause.message ?? cause)) }
    await refresh()
  }
  const create = act(async () => { setCopied(false); setInvite(await call('invite')) })
  const hide = act(async () => { await call('cancel-invite'); setInvite(undefined) })
  const copy = act(async () => { await navigator.clipboard.writeText(invite.url); setCopied(true) })
  const remove = device => act(async () => {
    if (window.confirm(fill(t('confirm'), device.name))) await call('revoke', { id: device.id })
  })
  const left = invite === undefined ? 0 : Math.max(0, Math.round((invite.expiresAt - now) / 1000))

  return (
    <section className="drb">
      <h2>{t('title')}</h2>
      <p className="muted">{t('intro')}</p>
      {status !== undefined && (status.listening
        ? <p><span className="drb-dot" data-on="true" />{fill(t('listening'), status.port)} <span className="muted">{status.hosts.join(', ')}</span></p>
        : <p className="bad" role="alert">{fill(t('stopped'), status.error ?? '')}</p>)}
      {error !== undefined && <p className="bad" role="alert">{fill(t('failed'), error)}</p>}
      <div className="drb-card">
        <div className="drb-row">
          <div><h3>{t('pair')}</h3><p className="muted">{t('pairHint')}</p></div>
          {invite === undefined && <Button type="button" variant="primary" disabled={!status?.listening} onClick={create}>{t('create')}</Button>}
        </div>
        {invite !== undefined && (
          <div className="drb-code">
            <QrCode modules={invite.qr} />
            <div className="drb-side">
              <p>{fill(t('expires'), `${Math.floor(left / 60)}:${String(left % 60).padStart(2, '0')}`)}</p>
              <p className="muted">{t('secret')}</p>
              <div className="drb-actions">
                <Button type="button" variant="outline" onClick={copy}>{copied ? t('copied') : t('copy')}</Button>
                <Button type="button" variant="outline" onClick={create}>{t('renew')}</Button>
                <Button type="button" variant="outline" onClick={hide}>{t('hide')}</Button>
              </div>
            </div>
          </div>
        )}
      </div>
      {status?.requests?.length > 0 && (
        <div className="drb-card">
          <div><h3>{t('asking')}</h3><p className="muted">{t('askingHint')}</p></div>
          {status.requests.map(request => (
            <div className="drb-row" key={request.id}>
              <div>
                <p>{request.name} <strong>{request.code}</strong></p>
                <p className="muted">{request.model}</p>
              </div>
              <div className="drb-actions">
                <Button type="button" variant="primary" onClick={act(() => call('approve', { id: request.id }))}>{t('approve')}</Button>
                <Button type="button" variant="outline" onClick={act(() => call('deny', { id: request.id }))}>{t('deny')}</Button>
              </div>
            </div>
          ))}
        </div>
      )}
      <div className="drb-card">
        <h3>{t('devices')}</h3>
        {status?.devices.length === 0 && <p className="muted">{t('none')}</p>}
        {status?.devices.map(device => (
          <div className="drb-row" key={device.id}>
            <div>
              <p><span className="drb-dot" data-on={device.online} />{device.name}</p>
              <p className="muted">{[device.model, device.online ? t('online') : fill(t('seen'), new Date(device.lastSeenAt).toLocaleString())].filter(Boolean).join(' · ')}</p>
            </div>
            <Button type="button" variant="outline" onClick={remove(device)}>{t('remove')}</Button>
          </div>
        ))}
      </div>
    </section>
  )
}

export const inject = ['slots', 'locale', 'connection']

export function apply(ctx) {
  ctx.effect(() => ctx.locale.register(NS, { en, zh: en }), 'remote-bridge: copy')
  ctx.effect(() => {
    const tag = document.createElement('style')
    tag.dataset.plugin = 'dsh-remote-bridge'
    tag.textContent = STYLE
    document.head.append(tag)
    return () => tag.remove()
  }, 'remote-bridge: style')
  const { rpc } = ctx.get('connection')
  const t = ctx.locale.bind(NS)
  ctx.slots.inject('settings.section', () => ctx.slots.register({
    name: 'settings.section', id: 'remote-bridge', order: 24, locale: NS,
    label: () => t('nav'),
    inject: () => ({ rpc, t }),
  }, Section))
}
