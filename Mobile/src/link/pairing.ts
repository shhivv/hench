import { DEFAULT_PORT, LINK_PATH, PROTOCOL_VERSION } from './protocol';

/** What the Mac's QR code offers: `aero://pair?v=1&id=…&n=…&h=…&p=…&fp=…&c=…[&k=…&r=…]`. */
export type PairingOffer = {
  version: number;
  macId: string;
  macName: string;
  /** Addresses worth trying, best first. */
  hosts: string[];
  port: number;
  fingerprint: string;
  code: string;
  /** `k`: the Mac's X25519 public key, base64url (32 bytes), pinned for the end-to-end encryption through the relay. */
  macKey?: string;
  /** `r`: the relay's base URL (`wss://…`), for reaching the Mac away from its network. Present only with `macKey`. */
  relay?: string;
};

export type PairingParseResult =
  | { ok: true; offer: PairingOffer }
  | { ok: false; reason: 'not_pairing' | 'unsupported_version' | 'invalid'; message: string };

const BASE64URL = /^[A-Za-z0-9_-]+$/;
/** SHA-256 is 32 bytes: 43 base64url characters without padding. */
const FINGERPRINT_LENGTH = 43;

/** True when `text` looks like an Aero pairing link at all (so scanning another QR code can be ignored quietly). */
export function isPairingLink(text: string): boolean {
  return /^aero:\/{0,3}pair(\?|$)/i.test(text.trim());
}

/**
 * Parses a pairing link. Values are percent-decoded as RFC 3986 says (a `+` stays a plus sign). `h` is split on commas
 * after decoding, so it may arrive with its commas encoded (`%2C`) or not.
 */
export function parsePairingLink(text: string): PairingParseResult {
  const trimmed = text.trim();
  if (!isPairingLink(trimmed)) {
    return { ok: false, reason: 'not_pairing', message: 'That isn’t a code from Aero on a Mac.' };
  }
  const queryStart = trimmed.indexOf('?');
  const params = parseQuery(queryStart >= 0 ? trimmed.slice(queryStart + 1) : '');
  if (!params) return invalid();

  const version = Number(params.get('v'));
  if (!Number.isInteger(version) || version < 1) return invalid();
  if (version > PROTOCOL_VERSION) {
    return {
      ok: false,
      reason: 'unsupported_version',
      message: 'This Mac needs a newer version of Aero on this iPhone.',
    };
  }

  const macId = params.get('id') ?? '';
  const macName = (params.get('n') ?? '').trim();
  const hosts = (params.get('h') ?? '')
    .split(',')
    .map((host) => host.trim())
    .filter((host) => host.length > 0 && isPlausibleHost(host));
  const portText = params.get('p');
  const port = portText == null || portText === '' ? DEFAULT_PORT : Number(portText);
  const fingerprint = params.get('fp') ?? '';
  const code = params.get('c') ?? '';

  if (!macId || hosts.length === 0) return invalid();
  if (!Number.isInteger(port) || port < 1 || port > 65535) return invalid();
  if (fingerprint.length !== FINGERPRINT_LENGTH || !BASE64URL.test(fingerprint)) return invalid();
  if (!code || !BASE64URL.test(code)) return invalid();

  // The relay is optional: a Mac without one leaves `k` and `r` out, and a malformed pair is ignored (the local network
  // still works), never half-used.
  const macKey = params.get('k') ?? '';
  const relay = (params.get('r') ?? '').trim();
  const relayOffered = macKey.length === KEY_LENGTH && BASE64URL.test(macKey) && isRelayURL(relay);

  return {
    ok: true,
    offer: {
      version,
      macId,
      macName: macName || 'your Mac',
      hosts: unique(hosts),
      port,
      fingerprint,
      code,
      ...(relayOffered ? { macKey, relay } : {}),
    },
  };
}

/** An X25519 public key is 32 bytes: 43 base64url characters without padding. */
const KEY_LENGTH = 43;

/** wss://host[:port][/path]; ws:// too, for a relay running on a developer's machine. */
function isRelayURL(text: string): boolean {
  return /^wss?:\/\/[A-Za-z0-9.\-:[\]_]+(\/[A-Za-z0-9._~\-/]*)?$/.test(text);
}

/** The WebSocket URL for one host of a pairing. IPv6 literals are bracketed. */
export function socketURL(host: string, port: number): string {
  const bare = host.replace(/^\[|\]$/g, '');
  const formatted = bare.includes(':') ? `[${bare}]` : bare;
  return `wss://${formatted}:${port}${LINK_PATH}`;
}

/** Hosts in the order to try: the one that worked last, then the pairing's own order. */
export function hostOrder(hosts: string[], lastHost?: string | null): string[] {
  if (!lastHost || !hosts.includes(lastHost)) return hosts.slice();
  return [lastHost, ...hosts.filter((host) => host !== lastHost)];
}

function parseQuery(query: string): Map<string, string> | null {
  const params = new Map<string, string>();
  for (const part of query.split('&')) {
    if (!part) continue;
    const equals = part.indexOf('=');
    const rawKey = equals >= 0 ? part.slice(0, equals) : part;
    const rawValue = equals >= 0 ? part.slice(equals + 1) : '';
    try {
      const key = decodeURIComponent(rawKey);
      if (!params.has(key)) params.set(key, decodeURIComponent(rawValue));
    } catch {
      return null;
    }
  }
  return params;
}

function isPlausibleHost(host: string): boolean {
  return /^[A-Za-z0-9.\-:%[\]_]+$/.test(host);
}

function unique(values: string[]): string[] {
  return values.filter((value, index) => values.indexOf(value) === index);
}

function invalid(): PairingParseResult {
  return {
    ok: false,
    reason: 'invalid',
    message: 'This code is incomplete. Show a new one on your Mac and scan it again.',
  };
}
