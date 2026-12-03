// The relay's wire formats, as docs/aero-relay.md defines them. Pure functions only, so tests can check them
// directly.

/** The kinds of envelope on the Mac's connection. */
export const Envelope = {
  /** Relay → Mac: a phone connected. Body: UTF-8 JSON `{"device_id": string | null, "via": "device" | "pairing"}`. */
  open: 0x01,
  /** Either way: bytes for or from one phone, passed through untouched. */
  data: 0x02,
  /** Either way: one phone's connection ended, or should end. Body: u16 close code, then a UTF-8 reason. */
  close: 0x03,
} as const;

export type EnvelopeKind = (typeof Envelope)[keyof typeof Envelope];

/** Kind byte and a 4-byte connection id: what an envelope adds to a phone's bytes. */
export const ENVELOPE_HEADER = 5;

export type DecodedEnvelope = { kind: number; conn: number; body: Uint8Array };

export function encodeEnvelope(kind: EnvelopeKind, conn: number, body: Uint8Array = new Uint8Array()): Uint8Array {
  const out = new Uint8Array(ENVELOPE_HEADER + body.byteLength);
  out[0] = kind;
  new DataView(out.buffer).setUint32(1, conn >>> 0, false);
  out.set(body, ENVELOPE_HEADER);
  return out;
}

export function decodeEnvelope(bytes: Uint8Array): DecodedEnvelope | null {
  if (bytes.byteLength < ENVELOPE_HEADER) return null;
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  return { kind: bytes[0], conn: view.getUint32(1, false), body: bytes.subarray(ENVELOPE_HEADER) };
}

/** A close notice's body: the code, big-endian, then the reason (cut to fit a WebSocket close frame). */
export function encodeClose(code: number, reason: string): Uint8Array {
  const text = utf8(truncateReason(reason));
  const out = new Uint8Array(2 + text.byteLength);
  new DataView(out.buffer).setUint16(0, code, false);
  out.set(text, 2);
  return out;
}

export function decodeClose(body: Uint8Array): { code: number; reason: string } {
  if (body.byteLength < 2) return { code: 1000, reason: '' };
  const view = new DataView(body.buffer, body.byteOffset, body.byteLength);
  return { code: view.getUint16(0, false), reason: new TextDecoder().decode(body.subarray(2)) };
}

/** A WebSocket close reason may be at most 123 bytes of UTF-8. */
export function truncateReason(reason: string): string {
  let text = reason;
  while (utf8(text).byteLength > 123) text = text.slice(0, -1);
  return text;
}

/** Codes a peer may ask the relay to close a phone with: normal, or the application range. Anything else becomes 1000. */
export function closeCodeForPhone(code: number): number {
  return code === 1000 || (code >= 4000 && code <= 4999) ? code : 1000;
}

// MARK: Close codes the relay uses

export const Close = {
  normal: 1000,
  tooBig: 1009,
  badFrame: 4400,
  unauthorized: 4401,
  revoked: 4403,
  timeout: 4408,
  replaced: 4409,
  rateLimited: 4429,
  macGone: 4502,
} as const;

// MARK: What gets signed

/** The text the Mac signs to answer the relay's challenge. */
export function macAuthText(macId: string, nonce: string): string {
  return `aero-relay/1 mac-auth\n${macId}\n${nonce}`;
}

/** What a device credential's signature covers: this prefix, then the payload's bytes exactly as sent. */
export const CREDENTIAL_PREFIX = 'aero-relay/1 device-credential\n';

export type CredentialPayload = { v: 1; mac: string; dev: string; iat: number };

/** Splits `<payload>.<signature>` (both base64url) and parses the payload. Does not check the signature. */
export function parseCredential(text: string): { payload: CredentialPayload; payloadBytes: Uint8Array; signature: Uint8Array } | null {
  const parts = text.split('.');
  if (parts.length !== 2) return null;
  const payloadBytes = base64urlDecode(parts[0]);
  const signature = base64urlDecode(parts[1]);
  if (!payloadBytes || !signature || signature.byteLength !== 64 || payloadBytes.byteLength > 1024) return null;
  let payload: unknown;
  try {
    payload = JSON.parse(new TextDecoder('utf-8', { fatal: true, ignoreBOM: false }).decode(payloadBytes));
  } catch {
    return null;
  }
  if (!isCredentialPayload(payload)) return null;
  return { payload, payloadBytes, signature };
}

function isCredentialPayload(value: unknown): value is CredentialPayload {
  if (typeof value !== 'object' || value === null) return false;
  const record = value as Record<string, unknown>;
  return (
    record.v === 1 &&
    typeof record.mac === 'string' &&
    typeof record.dev === 'string' &&
    record.dev.length > 0 &&
    record.dev.length <= 100 &&
    typeof record.iat === 'number' &&
    Number.isSafeInteger(record.iat)
  );
}

/** The bytes a credential's signature covers. */
export function credentialSignedBytes(payloadBytes: Uint8Array): Uint8Array {
  return concat(utf8(CREDENTIAL_PREFIX), payloadBytes);
}

/** `Authorization` header forms a phone may present. */
export type PhoneAuthorization = { kind: 'device'; credential: string } | { kind: 'pairing'; ticket: string };

export function parseAuthorization(header: string | null): PhoneAuthorization | null {
  if (!header) return null;
  const match = /^(Aero-Device|Aero-Pairing) ([A-Za-z0-9_.-]{1,2048})$/.exec(header.trim());
  if (!match) return null;
  return match[1] === 'Aero-Device' ? { kind: 'device', credential: match[2] } : { kind: 'pairing', ticket: match[2] };
}

// MARK: Ed25519

export async function importMacKey(raw: Uint8Array): Promise<CryptoKey> {
  return crypto.subtle.importKey('raw', raw, { name: 'Ed25519' }, false, ['verify']);
}

export async function verifyEd25519(key: CryptoKey, signature: Uint8Array, data: Uint8Array): Promise<boolean> {
  try {
    return await crypto.subtle.verify({ name: 'Ed25519' }, key, signature, data);
  } catch {
    return false;
  }
}

// MARK: Bytes

const encoder = new TextEncoder();

export function utf8(text: string): Uint8Array {
  return encoder.encode(text);
}

export function concat(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.byteLength, 0));
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.byteLength;
  }
  return out;
}

export function base64urlEncode(bytes: Uint8Array): string {
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

/** Decodes base64url without padding; null for anything else. */
export function base64urlDecode(text: string): Uint8Array | null {
  if (!/^[A-Za-z0-9_-]*$/.test(text) || text.length % 4 === 1) return null;
  const padded = text.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (text.length % 4)) % 4);
  try {
    const binary = atob(padded);
    const out = new Uint8Array(binary.length);
    for (let index = 0; index < binary.length; index++) out[index] = binary.charCodeAt(index);
    return out;
  } catch {
    return null;
  }
}

export function randomBase64url(bytes: number): string {
  return base64urlEncode(crypto.getRandomValues(new Uint8Array(bytes)));
}

/** Equal strings, compared in time that does not depend on where they differ. */
export function constantTimeEqual(a: string, b: string): boolean {
  const x = utf8(a);
  const y = utf8(b);
  if (x.byteLength !== y.byteLength) return false;
  let difference = 0;
  for (let index = 0; index < x.byteLength; index++) difference |= x[index] ^ y[index];
  return difference === 0;
}

/** Byte length of a WebSocket message as received. */
export function messageSize(message: string | ArrayBuffer): number {
  return typeof message === 'string' ? utf8(message).byteLength : message.byteLength;
}
