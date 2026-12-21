// The pairing secret: 32 random bytes the app makes, keeps, and sends with
// every collect. The server stores only its hash.
//
// Randomness comes from expo-crypto (the platform's CSPRNG), or from a
// runtime crypto.getRandomValues when one exists. There is NO Math.random
// fallback: a binary that has neither cannot pair, and says so. The native
// require sits inside the try for the same reason src/state/secrets.ts does:
// a binary built before the module was added gets a clear refusal, not a
// crash. jest-expo's auto-mock answers undefined, which the length check
// refuses too.

export const SECRET_BYTES = 32

export class NoSecureRandomError extends Error {
  constructor() {
    super('no secure random source on this build')
    this.name = 'NoSecureRandomError'
  }
}

export type RandomBytes = (n: number) => Uint8Array

function platformRandomBytes(n: number): Uint8Array {
  try {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const ExpoCrypto = require('expo-crypto') as typeof import('expo-crypto')
    const bytes: unknown = ExpoCrypto.getRandomBytes(n)
    if (bytes instanceof Uint8Array && bytes.length === n) return bytes
  } catch {
    // fall through to the runtime's own source
  }
  const c = (globalThis as { crypto?: { getRandomValues?: (a: Uint8Array) => Uint8Array } }).crypto
  if (typeof c?.getRandomValues === 'function') {
    const bytes = new Uint8Array(n)
    c.getRandomValues(bytes)
    return bytes
  }
  throw new NoSecureRandomError()
}

const B64URL = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'

/** base64url, no padding. 32 bytes → 43 characters (43 bytes on the wire). */
export function base64Url(bytes: Uint8Array): string {
  let out = ''
  for (let i = 0; i < bytes.length; i += 3) {
    const a = bytes[i] ?? 0
    const b = bytes[i + 1] ?? 0
    const c = bytes[i + 2] ?? 0
    const n = (a << 16) | (b << 8) | c
    out += B64URL[(n >> 18) & 63]
    out += B64URL[(n >> 12) & 63]
    if (i + 1 < bytes.length) out += B64URL[(n >> 6) & 63]
    if (i + 2 < bytes.length) out += B64URL[n & 63]
  }
  return out
}

/** A fresh pairing secret. Throws NoSecureRandomError rather than weaken it. */
export function newPairingSecret(random: RandomBytes = platformRandomBytes): string {
  const bytes = random(SECRET_BYTES)
  if (!(bytes instanceof Uint8Array) || bytes.length !== SECRET_BYTES) throw new NoSecureRandomError()
  // An all-zero buffer is what a stubbed source hands back; refuse it.
  if (bytes.every((x) => x === 0)) throw new NoSecureRandomError()
  return base64Url(bytes)
}
