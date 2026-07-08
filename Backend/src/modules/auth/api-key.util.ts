import { randomBytes } from 'crypto';

export interface GeneratedApiKey {
  /** Full plaintext key, shown to the caller exactly once. */
  plaintext: string;
  /** Public, non-secret lookup token. */
  prefix: string;
  /** Secret portion, argon2-hashed for storage. */
  secret: string;
}

const KEY_PREFIX = 'wor';

/** Format: wor_<prefix>_<secret>. prefix is a public lookup id; secret is verified against argon2. */
export function generateApiKey(): GeneratedApiKey {
  const prefix = randomBytes(6).toString('hex'); // 12 chars
  const secret = randomBytes(24).toString('hex'); // 48 chars
  return { prefix, secret, plaintext: `${KEY_PREFIX}_${prefix}_${secret}` };
}

/** Split an inbound key into {prefix, secret}. Returns null on malformed input. */
export function parseApiKey(key: string): { prefix: string; secret: string } | null {
  const parts = key.split('_');
  if (parts.length !== 3 || parts[0] !== KEY_PREFIX) return null;
  if (!parts[1] || !parts[2]) return null;
  return { prefix: parts[1], secret: parts[2] };
}
