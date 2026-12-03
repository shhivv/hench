import { hostOrder, isPairingLink, parsePairingLink, socketURL } from '../pairing';

const FP = 'q3Xh0d0vYb8m4l1j7k2p9s5t6u0w3x8y1z4a7b2c5d0';
const CODE = 'Zm9vYmFyYmF6cXV4MTIzNA';

function link(overrides: Record<string, string | null> = {}) {
  const values: Record<string, string | null> = {
    v: '1',
    id: '6F1C8B0E-3A4D-4F5B-9C2E-7D8A1B2C3D4E',
    n: encodeURIComponent('Sam’s MacBook Pro'),
    h: ['sams-mbp.local', '192.168.1.20', '100.101.102.103'].map(encodeURIComponent).join(','),
    p: '47800',
    fp: FP,
    c: CODE,
    ...overrides,
  };
  const query = Object.entries(values)
    .filter(([, value]) => value !== null)
    .map(([key, value]) => `${key}=${value}`)
    .join('&');
  return `aero://pair?${query}`;
}

describe('parsePairingLink', () => {
  it('reads every field of a well-formed link', () => {
    const result = parsePairingLink(link());
    expect(result).toEqual({
      ok: true,
      offer: {
        version: 1,
        macId: '6F1C8B0E-3A4D-4F5B-9C2E-7D8A1B2C3D4E',
        macName: 'Sam’s MacBook Pro',
        hosts: ['sams-mbp.local', '192.168.1.20', '100.101.102.103'],
        port: 47800,
        fingerprint: FP,
        code: CODE,
      },
    });
  });

  it('accepts a host list whose commas are percent-encoded', () => {
    const result = parsePairingLink(link({ h: encodeURIComponent('mac.local,10.0.0.4') }));
    expect(result.ok && result.offer.hosts).toEqual(['mac.local', '10.0.0.4']);
  });

  it('keeps a plus sign literal, as RFC 3986 does', () => {
    const result = parsePairingLink(link({ n: 'Studio+Mac' }));
    expect(result.ok && result.offer.macName).toBe('Studio+Mac');
  });

  it('reads IPv6 hosts and a non-default port', () => {
    const result = parsePairingLink(link({ h: encodeURIComponent('fe80::1%en0,127.0.0.1'), p: '47803' }));
    expect(result.ok && result.offer.hosts).toEqual(['fe80::1%en0', '127.0.0.1']);
    expect(result.ok && result.offer.port).toBe(47803);
  });

  it('defaults the port to 47800 when it is missing', () => {
    const result = parsePairingLink(link({ p: null }));
    expect(result.ok && result.offer.port).toBe(47800);
  });

  it('rejects a link that is not an Aero pairing link', () => {
    expect(parsePairingLink('https://example.com/pair?c=1')).toMatchObject({ ok: false, reason: 'not_pairing' });
    expect(isPairingLink('aero://thread/1')).toBe(false);
    expect(isPairingLink('AERO://pair?v=1')).toBe(true);
  });

  it('rejects a newer protocol version with its own message', () => {
    expect(parsePairingLink(link({ v: '2' }))).toMatchObject({ ok: false, reason: 'unsupported_version' });
  });

  it.each([
    ['a missing fingerprint', { fp: null }],
    ['a short fingerprint', { fp: 'abc' }],
    ['a fingerprint in standard base64', { fp: FP.slice(0, 42) + '+' }],
    ['a missing code', { c: null }],
    ['no hosts', { h: '' }],
    ['a port out of range', { p: '70000' }],
    ['a missing Mac id', { id: null }],
    ['broken percent-encoding', { n: '%E0%A4%A' }],
  ])('rejects %s', (_label, overrides) => {
    expect(parsePairingLink(link(overrides))).toMatchObject({ ok: false, reason: 'invalid' });
  });
});

describe('parsePairingLink: the relay', () => {
  const KEY = 'Xm3Rb9Qo0a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5p6q7';
  const RELAY = 'wss://relay.example.com';

  it('reads the Mac’s key and the relay when both are there', () => {
    const result = parsePairingLink(link({ k: KEY, r: encodeURIComponent(RELAY) }));
    expect(result.ok && result.offer.macKey).toBe(KEY);
    expect(result.ok && result.offer.relay).toBe(RELAY);
  });

  it('accepts the relay unencoded, and a ws:// relay on a developer’s machine', () => {
    expect(parsePairingLink(link({ k: KEY, r: RELAY })).ok).toBe(true);
    const local = parsePairingLink(link({ k: KEY, r: 'ws://127.0.0.1:8787' }));
    expect(local.ok && local.offer.relay).toBe('ws://127.0.0.1:8787');
  });

  it.each([
    ['only a key', { k: KEY }],
    ['only a relay', { r: RELAY }],
    ['a short key', { k: KEY.slice(1), r: RELAY }],
    ['a key in standard base64', { k: KEY.slice(0, 42) + '+', r: RELAY }],
    ['a relay that is not a WebSocket URL', { k: KEY, r: 'https://relay.example.com' }],
  ])('ignores %s, keeping the local network', (_label, overrides) => {
    const result = parsePairingLink(link(overrides));
    expect(result.ok).toBe(true);
    expect(result.ok && 'relay' in result.offer).toBe(false);
    expect(result.ok && 'macKey' in result.offer).toBe(false);
  });
});

describe('socketURL', () => {
  it('builds the /v1 URL and brackets IPv6 literals', () => {
    expect(socketURL('mac.local', 47800)).toBe('wss://mac.local:47800/v1');
    expect(socketURL('fe80::1', 47801)).toBe('wss://[fe80::1]:47801/v1');
  });
});

describe('hostOrder', () => {
  it('tries the host that worked last first, then the rest in order', () => {
    expect(hostOrder(['a.local', '10.0.0.2', '100.64.0.9'], '100.64.0.9')).toEqual([
      '100.64.0.9',
      'a.local',
      '10.0.0.2',
    ]);
    expect(hostOrder(['a.local', '10.0.0.2'], 'gone')).toEqual(['a.local', '10.0.0.2']);
  });
});
