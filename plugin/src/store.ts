/** Durable bridge identity and paired devices, readable only by the current user. */
import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { createTlsIdentity, fingerprint, type TlsIdentity } from './x509.ts'

/** Where one phone's alerts go, and the key only it and this Mac have. */
export interface PushTarget {
  readonly relay: string
  readonly address: string
  readonly key: string
  readonly muted?: readonly string[]
  readonly events: { readonly input: boolean; readonly finished: boolean; readonly schedule: boolean }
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

  remove(id: string): boolean {
    const removed = this.devices.delete(id)
    if (removed) this.save()
    return removed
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
    if (process.platform === 'win32' && existsSync(target)) replaceWindowsFile(temporary, target)
    else renameSync(temporary, target)
  }
}

/**
 * chmod does not set NTFS ACLs. Restrict the state folder and any state files already in it
 * to the current user with Windows' own icacls, so new files inherit the same private ACL.
 */
function restrictWindowsAcl(directory: string): void {
  const systemRoot = process.env.SystemRoot ?? 'C:\\Windows'
  const icacls = join(systemRoot, 'System32', 'icacls.exe')
  const whoami = join(systemRoot, 'System32', 'whoami.exe')
  let user: string
  const restrict = (target: string, inheritance: string): void => {
    execFileSync(icacls, [target, '/inheritance:r', '/grant:r', `${user}:${inheritance}`, '/Q'], { stdio: 'ignore', windowsHide: true })
  }
  try {
    user = execFileSync(whoami, [], { encoding: 'utf8', windowsHide: true }).trim()
    restrict(directory, '(OI)(CI)F')
    for (const entry of readdirSync(directory, { withFileTypes: true })) {
      if (entry.isFile()) restrict(join(directory, entry.name), 'F')
    }
  } catch (error) {
    throw new Error(`remote-bridge: cannot restrict access to ${directory}`, { cause: error })
  }
}

/** Windows can refuse rename over an existing file; Replace keeps the update atomic. */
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
