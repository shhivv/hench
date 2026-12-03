import { describe, expect, it } from 'vitest';

import { Bucket } from '../src/limits';
import {
  base64urlDecode,
  base64urlEncode,
  closeCodeForPhone,
  decodeClose,
  decodeEnvelope,
  encodeClose,
  encodeEnvelope,
  Envelope,
  parseAuthorization,
  parseCredential,
  truncateReason,
} from '../src/wire';

describe('envelopes', () => {
  it('match the bytes in docs/aero-relay.md', () => {
    const data = encodeEnvelope(Envelope.data, 0x01020304, new Uint8Array([0xaa, 0xbb]));
    expect([...data]).toEqual([0x02, 0x01, 0x02, 0x03, 0x04, 0xaa, 0xbb]);
    const close = encodeEnvelope(Envelope.close, 7, encodeClose(4403, 'revoked'));
    expect([...close]).toEqual([0x03, 0, 0, 0, 7, 0x11, 0x33, ...new TextEncoder().encode('revoked')]);
  });

  it('round-trip, and refuse anything shorter than the header', () => {
    const decoded = decodeEnvelope(encodeEnvelope(Envelope.open, 0xffffffff, new Uint8Array([1])));
    expect(decoded?.kind).toBe(Envelope.open);
    expect(decoded?.conn).toBe(0xffffffff);
    expect([...(decoded?.body ?? [])]).toEqual([1]);
    expect(decodeEnvelope(new Uint8Array([2, 0, 0, 0]))).toBeNull();
    expect(decodeClose(encodeClose(1000, ''))).toEqual({ code: 1000, reason: '' });
  });

  it('cut close reasons to 123 bytes and pass only normal and application codes to phones', () => {
    expect(new TextEncoder().encode(truncateReason('é'.repeat(100))).byteLength).toBeLessThanOrEqual(123);
    expect(closeCodeForPhone(4403)).toBe(4403);
    expect(closeCodeForPhone(1000)).toBe(1000);
    expect(closeCodeForPhone(1006)).toBe(1000);
    expect(closeCodeForPhone(3000)).toBe(1000);
  });
});

describe('base64url', () => {
  it('round-trips without padding and refuses other alphabets', () => {
    const bytes = new Uint8Array([0xfb, 0xff, 0xbf, 0x00, 0x01]);
    expect(base64urlEncode(bytes)).toBe('-_-_AAE');
    expect([...(base64urlDecode('-_-_AAE') ?? [])]).toEqual([...bytes]);
    expect(base64urlDecode('+/+/AAE=')).toBeNull();
    expect(base64urlDecode('A')).toBeNull();
  });
});

describe('credentials and authorization headers', () => {
  it('parse only well-formed values', () => {
    expect(parseAuthorization('Aero-Device abc.def')).toEqual({ kind: 'device', credential: 'abc.def' });
    expect(parseAuthorization('Aero-Pairing abc')).toEqual({ kind: 'pairing', ticket: 'abc' });
    expect(parseAuthorization('Bearer abc')).toBeNull();
    expect(parseAuthorization(null)).toBeNull();
    const payload = base64urlEncode(new TextEncoder().encode(JSON.stringify({ v: 1, mac: 'm', dev: 'd', iat: 5 })));
    const signature = base64urlEncode(new Uint8Array(64));
    expect(parseCredential(`${payload}.${signature}`)?.payload).toEqual({ v: 1, mac: 'm', dev: 'd', iat: 5 });
    expect(parseCredential(`${payload}.${base64urlEncode(new Uint8Array(63))}`)).toBeNull();
    const wrongVersion = base64urlEncode(new TextEncoder().encode(JSON.stringify({ v: 2, mac: 'm', dev: 'd', iat: 5 })));
    expect(parseCredential(`${wrongVersion}.${signature}`)).toBeNull();
  });
});

describe('token buckets', () => {
  it('allow a burst, then the rate', () => {
    const bucket = new Bucket(2, 4, 0);
    expect([1, 2, 3, 4, 5].map(() => bucket.take(1, 0))).toEqual([true, true, true, true, false]);
    expect(bucket.take(1, 500)).toBe(true);
    expect(bucket.take(1, 500)).toBe(false);
  });
});
