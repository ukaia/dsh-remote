/** Which DeepSeek Harness this computer runs, and whether DeepSeek has published a newer one. */
import { readFileSync, realpathSync } from 'node:fs'
import { dirname, join } from 'node:path'

/** DSH versions this plug-in has been run against. */
export const TESTED = ['0.4.0-rc.2']

const KEEP_MS = 60 * 60_000

export interface DshVersion {
  readonly installed: string | null
  /** Null when no official feed is published for this platform, or it cannot be read. */
  readonly latest: string | null
  readonly newer: boolean
  readonly installedTested: boolean
  readonly latestTested: boolean
}

/**
 * The official DeepSeek update feed for this platform and architecture, or null when none is
 * verified. Windows and Linux publish one for x64 only, so their other architectures must not
 * read another platform's feed. (Verified against download.deepseek.com on 2027-01-01.)
 */
export function updateFeed(platform: NodeJS.Platform = process.platform, arch: string = process.arch): string | null {
  if (platform === 'darwin') return `https://download.deepseek.com/dsh-desk/feeds/mac-${arch === 'x64' ? 'x64' : 'arm64'}/stable-mac.yml`
  if (platform === 'win32' && arch === 'x64') return 'https://download.deepseek.com/dsh-desk/feeds/win-x64/stable.yml'
  if (platform === 'linux' && arch === 'x64') return 'https://download.deepseek.com/dsh-desk/feeds/linux-x64/stable-linux.yml'
  return null
}

/** DSH's parts share one version, so the nearest DSH package above the running program names it. */
export function installedVersion(entry = process.argv[1]): string | null {
  if (!entry) return null
  try {
    for (let folder = dirname(realpathSync(entry)); folder !== dirname(folder); folder = dirname(folder)) {
      try {
        const { name, version } = JSON.parse(readFileSync(join(folder, 'package.json'), 'utf8')) as { name?: string; version?: string }
        if (name?.startsWith('@deepseek-ai/dsh') && version) return version
      } catch { /* no package file here */ }
    }
  } catch { /* the program's path cannot be resolved */ }
  return null
}

export function feedVersion(text: string): string | null {
  return /^version:\s*['"]?(\d+\.\d+\.\d+[0-9A-Za-z.+-]*)['"]?\s*$/m.exec(text)?.[1] ?? null
}

/** Semantic version order: a release comes after its own pre-releases. */
export function isNewer(candidate: string, than: string): boolean {
  const split = (version: string): [string[], string[]] => {
    const [core = '', ...pre] = version.split('+')[0]!.split('-')
    return [core.split('.'), pre.length === 0 ? [] : pre.join('-').split('.')]
  }
  const order = (a: string[], b: string[]): number => {
    for (let index = 0; index < Math.max(a.length, b.length); index++) {
      const difference = (a[index] ?? '').localeCompare(b[index] ?? '', 'en', { numeric: true })
      if (difference !== 0) return difference
    }
    return 0
  }
  const [core, pre] = split(candidate)
  const [otherCore, otherPre] = split(than)
  const main = order(core, otherCore)
  if (main !== 0) return main > 0
  if (pre.length === 0 || otherPre.length === 0) return pre.length === 0 && otherPre.length > 0
  return order(pre, otherPre) > 0
}

export function createVersionCheck(
  installed = installedVersion(), download: typeof fetch = fetch,
  platform: NodeJS.Platform = process.platform, arch: string = process.arch,
): () => Promise<DshVersion> {
  const feed = updateFeed(platform, arch)
  let latest: string | null = null
  let readAt = 0
  return async () => {
    if (feed !== null && (latest === null || Date.now() - readAt > KEEP_MS)) {
      try {
        const response = await download(feed, { signal: AbortSignal.timeout(8_000) })
        const found = response.ok ? feedVersion((await response.text()).slice(0, 10_000)) : null
        if (found !== null) [latest, readAt] = [found, Date.now()]
      } catch { /* offline: keep what was read before */ }
    }
    return {
      installed,
      latest,
      newer: installed !== null && latest !== null && isNewer(latest, installed),
      installedTested: installed !== null && TESTED.includes(installed),
      latestTested: latest !== null && TESTED.includes(latest),
    }
  }
}
