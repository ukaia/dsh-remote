/** Minimal self-signed EC P-256 certificate, so the plug-in needs no openssl binary. */
import { createHash, generateKeyPairSync, randomBytes, sign, X509Certificate } from 'node:crypto'

function der(tag: number, ...parts: Uint8Array[]): Buffer {
  const body = Buffer.concat(parts)
  if (body.length < 0x80) return Buffer.concat([Buffer.from([tag, body.length]), body])
  const size: number[] = []
  for (let n = body.length; n > 0; n >>= 8) size.unshift(n & 0xff)
  return Buffer.concat([Buffer.from([tag, 0x80 | size.length, ...size]), body])
}

const seq = (...parts: Uint8Array[]): Buffer => der(0x30, ...parts)
const oid = (hex: string): Buffer => der(0x06, Buffer.from(hex, 'hex'))
/** UTCTime covers years up to 2049; later dates need GeneralizedTime. */
function time(date: Date): Buffer {
  const digits = date.toISOString().replace(/[-:T]/g, '').slice(0, 14)
  return date.getUTCFullYear() < 2050
    ? der(0x17, Buffer.from(`${digits.slice(2)}Z`))
    : der(0x18, Buffer.from(`${digits}Z`))
}

export interface TlsIdentity {
  readonly key: string
  readonly cert: string
}

/** Create a private key and a matching certificate valid for twenty years. */
export function createTlsIdentity(commonName: string): TlsIdentity {
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
  const ecdsaSha256 = seq(oid('2a8648ce3d040302'))
  const name = seq(der(0x31, seq(oid('550403'), der(0x0c, Buffer.from(commonName)))))
  const serial = randomBytes(16)
  serial[0] = (serial[0]! & 0x7f) | 0x40
  const from = new Date(Date.now() - 86_400_000)
  const to = new Date(from)
  to.setUTCFullYear(to.getUTCFullYear() + 20)
  const tbs = seq(
    der(0xa0, der(0x02, Buffer.from([2]))),
    der(0x02, serial),
    ecdsaSha256,
    name,
    seq(time(from), time(to)),
    name,
    publicKey.export({ type: 'spki', format: 'der' }),
  )
  const certificate = seq(tbs, ecdsaSha256, der(0x03, Buffer.from([0]), sign('sha256', tbs, privateKey)))
  const body = certificate.toString('base64').match(/.{1,64}/g)!.join('\n')
  return {
    key: privateKey.export({ type: 'pkcs8', format: 'pem' }) as string,
    cert: `-----BEGIN CERTIFICATE-----\n${body}\n-----END CERTIFICATE-----\n`,
  }
}

/** SHA-256 of the DER certificate as lowercase hex: the value a phone pins. */
export function fingerprint(cert: string): string {
  return createHash('sha256').update(new X509Certificate(cert).raw).digest('hex')
}
