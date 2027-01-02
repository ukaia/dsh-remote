/** Platform-aware wording for messages shown in DSH or on the phone. */

/** What the host computer is called in a sentence; Windows users are not told to use a Mac. */
export function computerNoun(platform: NodeJS.Platform = process.platform): string {
  return platform === 'darwin' ? 'Mac' : platform === 'win32' ? 'PC' : 'computer'
}

/** The most addresses a pairing code carries; more would make it hard to scan. */
const MAX_ADDRESSES = 8

/**
 * Bridges that Docker, Podman and libvirt make for their own containers. A phone can never reach
 * them, and a server has one per app. A bridge made for a network card, such as `br0`, is not one.
 */
const CONTAINER_NETWORK = /^(?:docker\d+|br-[0-9a-f]{12}|podman\d+|virbr\d+(?:-nic)?|veth.*)$/

type Interfaces = Readonly<Record<string, readonly { address: string; family: string; internal: boolean }[] | undefined>>

/** Every address a phone might reach: the local network, then VPN addresses, then names. */
export function phoneAddresses(interfaces: Interfaces, names: readonly string[]): string[] {
  const lan: string[] = []
  const tunnel: string[] = []
  for (const [name, entries] of Object.entries(interfaces)) {
    if (CONTAINER_NETWORK.test(name)) continue
    for (const { address, family, internal } of entries ?? []) {
      if (internal || family !== 'IPv4' || address.startsWith('169.254.')) continue
      const [a, b] = address.split('.').map(Number) as [number, number]
      if (a === 100 && b >= 64 && b < 128) tunnel.push(address)
      else lan.push(address)
    }
  }
  // The VPN and the names are what still work away from home or after the address changed.
  const keep = [...tunnel, ...names]
  return [...lan.slice(0, Math.max(1, MAX_ADDRESSES - keep.length)), ...keep].slice(0, MAX_ADDRESSES)
}

/** Windows and Linux report a bare name. A VPN's DNS may know it; the local network knows it as `.local`. */
export function localNames(host: string): string[] {
  return host.includes('.') ? [host] : [host, `${host}.local`]
}
