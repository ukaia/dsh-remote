/** Durable bridge identity and paired devices, readable only by the current user. */
import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import type { PriceRecords } from './prices.ts'
import { createTlsIdentity, fingerprint, type TlsIdentity } from './x509.ts'

/** Where one phone's alerts go, and the key only it and this Mac have. */
export interface PushTarget {
  readonly relay: string
  readonly address: string
  readonly key: string
  readonly muted?: readonly string[]
  readonly events: { readonly input: boolean; readonly finished: boolean; readonly schedule: boolean }
}

/** Where one phone's Live Activity updates for one chat go, and the key only it and this Mac have. */
export interface ActivityTarget {
  readonly chat: string
  readonly relay: string
  readonly address: string
  readonly key: string
  /** Unix seconds when the phone started the activity. */
  readonly startedAt: number
  /** ActivityKit's unique activity.id, when the phone supplied it. */
  readonly activity?: string
  /** The color of the chat's project on this phone, as an index the app understands. */
  readonly tint?: number
  /** The same for each project folder. Only apps whose tile can move to another chat send it. */
  readonly tints?: Readonly<Record<string, number>>
}

export interface PairedDevice {
  readonly id: string
  /** Base64 SPKI of the phone's P-256 signing key. The private half never leaves the phone. */
  readonly publicKey: string
  name: string
  model: string
  readonly pairedAt: number
  lastSeenAt: number
  push?: PushTarget
  /** Live Activity registrations, one per chat. Never shown in bridge/status. */
  activity?: ActivityTarget[]
}

interface Identity extends TlsIdentity {
  readonly hostId: string
}

export class BridgeStore {
  readonly identity: Identity
  readonly fingerprint: string
  private readonly devices: Map<string, PairedDevice>

  constructor(private readonly directory = join(process.env.DSH_HOME || join(homedir(), '.dsh'), 'remote-bridge')) {
    mkdirSync(directory, { recursive: true, mode: 0o700 })
    if (process.platform === 'win32') restrictWindowsAcl(directory)
    else chmodSync(directory, 0o700)
    let identity = this.read<Identity>('identity.json')
    if (identity === undefined) {
      identity = { hostId: randomUUID(), ...createTlsIdentity('DSH Remote Bridge') }
      this.write('identity.json', identity)
    }
    this.identity = identity
    this.fingerprint = fingerprint(identity.cert)
    this.devices = new Map((this.read<PairedDevice[]>('devices.json') ?? []).map(device => [device.id, device]))
  }

  list(): PairedDevice[] {
    return [...this.devices.values()].sort((a, b) => b.lastSeenAt - a.lastSeenAt)
  }

  get(id: string): PairedDevice | undefined {
    return this.devices.get(id)
  }

  /** Save one device. Pairing the same key again replaces its earlier record. */
  add(device: PairedDevice): void {
    for (const other of this.devices.values()) {
      if (other.publicKey === device.publicKey) this.devices.delete(other.id)
    }
    this.devices.set(device.id, device)
    this.save()
  }

  touch(id: string, changes: Partial<Pick<PairedDevice, 'name' | 'model'>> = {}): void {
    const device = this.devices.get(id)
    if (device === undefined) return
    Object.assign(device, changes, { lastSeenAt: Date.now() })
    this.save()
  }

  setPush(id: string, push: PushTarget | undefined): void {
    const device = this.devices.get(id)
    if (device === undefined) return
    if (push === undefined) delete device.push
    else device.push = push
    this.save()
  }

  /** Remember or replace this phone's activity token for one chat. */
  setActivity(id: string, target: ActivityTarget): void {
    const device = this.devices.get(id)
    if (device === undefined) return
    device.activity = [...(device.activity ?? []).filter(entry => entry.chat !== target.chat), target]
    this.save()
  }

  /**
   * Forget this phone's activity token for one chat. With `match`, only the exact target
   * snapshot (or activity generation) is forgotten, never a newer replacement.
   */
  removeActivity(id: string, chat: string, match?: { readonly address?: string; readonly startedAt?: number; readonly activity?: string }): boolean {
    const device = this.devices.get(id)
    if (device === undefined || device.activity === undefined) return false
    const kept = device.activity.filter(entry => {
      if (entry.chat !== chat) return true
      if (match?.address !== undefined && entry.address !== match.address) return true
      if (match?.startedAt !== undefined && entry.startedAt !== match.startedAt) return true
      if (match?.activity !== undefined && entry.activity !== match.activity) return true
      return false
    })
    if (kept.length === device.activity.length) return false
    if (kept.length === 0) delete device.activity
    else device.activity = kept
    this.save()
    return true
  }

  remove(id: string): boolean {
    const removed = this.devices.delete(id)
    if (removed) this.save()
    return removed
  }

  /** Prices the person set, and how DSH's own changed. A file nobody can read starts over. */
  prices(): PriceRecords | undefined {
    try { return this.read<PriceRecords>('prices.json') } catch { return undefined }
  }

  savePrices(records: PriceRecords): void {
    this.write('prices.json', records)
  }

  private save(): void {
    this.write('devices.json', [...this.devices.values()])
  }

  /** A missing file means "first run". A damaged one throws, so pairings are never silently reset. */
  private read<T>(name: string): T | undefined {
    try {
      return JSON.parse(readFileSync(join(this.directory, name), 'utf8')) as T
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === 'ENOENT') return undefined
      throw new Error(`remote-bridge: cannot read ${join(this.directory, name)}`, { cause: error })
    }
  }

  private write(name: string, value: unknown): void {
    const target = join(this.directory, name)
    const temporary = `${target}.${process.pid}.tmp`
    // NTFS ignores POSIX modes; new files inherit the folder ACL set in the constructor.
    writeFileSync(temporary, `${JSON.stringify(value, null, 2)}\n`, { mode: 0o600 })
    try {
      renameSync(temporary, target)
    } catch (error) {
      if (process.platform !== 'win32' || !existsSync(target)) throw error
      replaceWindowsFile(temporary, target)
    }
  }
}

/**
 * chmod does not set NTFS ACLs. Disable inheritance, remove explicit entries too, and leave
 * exactly the current user, so new files inherit the same private ACL.
 */
function restrictWindowsAcl(directory: string): void {
  const powershell = join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
  const script = [
    '$current = [System.Security.Principal.WindowsIdentity]::GetCurrent().User',
    '$directory = $env:DSH_REMOTE_STATE_DIR',
    '$acl = [IO.Directory]::GetAccessControl($directory)',
    '$acl.SetAccessRuleProtection($true, $false)',
    'foreach ($existing in @($acl.Access)) { $acl.RemoveAccessRuleAll($existing) }',
    "$rule = [System.Security.AccessControl.FileSystemAccessRule]::new($current, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')",
    '$acl.SetAccessRule($rule)',
    '[IO.Directory]::SetAccessControl($directory, $acl)',
    'foreach ($file in [IO.Directory]::GetFiles($directory)) {',
    '$fileAcl = [IO.File]::GetAccessControl($file)',
    '$fileAcl.SetAccessRuleProtection($true, $false)',
    'foreach ($existing in @($fileAcl.Access)) { $fileAcl.RemoveAccessRuleAll($existing) }',
    "$fileRule = [System.Security.AccessControl.FileSystemAccessRule]::new($current, 'FullControl', 'Allow')",
    '$fileAcl.SetAccessRule($fileRule)',
    '[IO.File]::SetAccessControl($file, $fileAcl)',
    '}',
  ].join('; ')
  try {
    execFileSync(powershell, ['-NoProfile', '-NonInteractive', '-Command', script], {
      env: { ...process.env, DSH_REMOTE_STATE_DIR: directory }, stdio: 'ignore', windowsHide: true,
    })
  } catch (error) {
    throw new Error(`remote-bridge: cannot restrict access to ${directory}`, { cause: error })
  }
}

/**
 * Windows refuses to rename over a file another program has open; Replace keeps the update atomic.
 * It starts PowerShell, which holds DSH up for about 0.2 s, so it is only the second choice.
 */
function replaceWindowsFile(source: string, target: string): void {
  const backup = `${target}.${process.pid}.bak`
  const powershell = join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
  rmSync(backup, { force: true })
  try {
    execFileSync(powershell, ['-NoProfile', '-NonInteractive', '-Command', '[IO.File]::Replace($env:DSH_REMOTE_SOURCE, $env:DSH_REMOTE_TARGET, $env:DSH_REMOTE_BACKUP)'], {
      env: { ...process.env, DSH_REMOTE_SOURCE: source, DSH_REMOTE_TARGET: target, DSH_REMOTE_BACKUP: backup },
      stdio: 'ignore', windowsHide: true,
    })
  } finally {
    rmSync(backup, { force: true })
  }
}
