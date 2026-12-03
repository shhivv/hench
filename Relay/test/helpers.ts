import { SELF } from 'cloudflare:test';

import {
  base64urlEncode,
  credentialSignedBytes,
  decodeEnvelope,
  macAuthText,
  utf8,
  type DecodedEnvelope,
} from '../src/wire';

export const ORIGIN = 'https://relay.test';

/** One WebSocket from the test's side, with its messages queued for `next()`. */
export class TestSocket {
  private readonly queue: (string | ArrayBuffer)[] = [];
  private waiting: ((message: string | ArrayBuffer) => void) | null = null;
  closed: { code: number; reason: string } | null = null;
  private closeWaiting: ((value: { code: number; reason: string }) => void) | null = null;

  constructor(readonly ws: WebSocket) {
    ws.binaryType = 'arraybuffer';
    ws.accept();
    ws.addEventListener('message', (event) => {
      const data = event.data as string | ArrayBuffer;
      if (this.waiting) {
        const resolve = this.waiting;
        this.waiting = null;
        resolve(data);
      } else {
        this.queue.push(data);
      }
    });
    ws.addEventListener('close', (event) => {
      this.closed = { code: event.code, reason: event.reason };
      this.closeWaiting?.(this.closed);
    });
  }

  next(timeoutMs = 2000): Promise<string | ArrayBuffer> {
    const queued = this.queue.shift();
    if (queued !== undefined) return Promise.resolve(queued);
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.waiting = null;
        reject(new Error('no message in time'));
      }, timeoutMs);
      this.waiting = (message) => {
        clearTimeout(timer);
        resolve(message);
      };
    });
  }

  async nextJSON(): Promise<Record<string, unknown>> {
    const message = await this.next();
    if (typeof message !== 'string') throw new Error('expected text');
    return JSON.parse(message);
  }

  async nextEnvelope(): Promise<DecodedEnvelope> {
    const message = await this.next();
    if (typeof message === 'string') throw new Error(`expected an envelope, got text ${message}`);
    const envelope = decodeEnvelope(new Uint8Array(message));
    if (!envelope) throw new Error('not an envelope');
    return envelope;
  }

  async nextBytes(): Promise<Uint8Array> {
    const message = await this.next();
    if (typeof message === 'string') throw new Error(`expected bytes, got text ${message}`);
    return new Uint8Array(message);
  }

  /** Resolves once the relay closed this socket. */
  closedWith(timeoutMs = 2000): Promise<{ code: number; reason: string }> {
    if (this.closed) return Promise.resolve(this.closed);
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('not closed in time')), timeoutMs);
      this.closeWaiting = (value) => {
        clearTimeout(timer);
        resolve(value);
      };
    });
  }

  send(data: string | Uint8Array) {
    this.ws.send(data);
  }

  close(code = 1000, reason = '') {
    this.ws.close(code, reason);
  }
}

export async function upgrade(path: string, headers: Record<string, string> = {}): Promise<Response> {
  return SELF.fetch(`${ORIGIN}${path}`, { headers: { Upgrade: 'websocket', ...headers } });
}

export async function open(path: string, headers: Record<string, string> = {}): Promise<TestSocket> {
  const response = await upgrade(path, headers);
  if (response.status !== 101 || !response.webSocket) throw new Error(`expected 101, got ${response.status}: ${await response.text()}`);
  return new TestSocket(response.webSocket);
}

/** A Mac: an Ed25519 key pair and its id. */
export class TestMac {
  private constructor(
    readonly id: string,
    readonly keys: CryptoKeyPair,
    readonly publicKey: string,
  ) {}

  static async make(id = crypto.randomUUID()): Promise<TestMac> {
    const keys = (await crypto.subtle.generateKey({ name: 'Ed25519' }, true, ['sign', 'verify'])) as CryptoKeyPair;
    const raw = new Uint8Array((await crypto.subtle.exportKey('raw', keys.publicKey)) as ArrayBuffer);
    return new TestMac(id, keys, base64urlEncode(raw));
  }

  async sign(data: Uint8Array): Promise<string> {
    return base64urlEncode(new Uint8Array(await crypto.subtle.sign({ name: 'Ed25519' }, this.keys.privateKey, data)));
  }

  /** Connects, answers the challenge, and returns the socket once the relay says `ready`. */
  async connect(): Promise<{ socket: TestSocket; ready: Record<string, unknown> }> {
    const socket = await open(`/v1/mac/${this.id}`);
    const challenge = await socket.nextJSON();
    if (challenge.type !== 'challenge') throw new Error(`expected a challenge, got ${JSON.stringify(challenge)}`);
    const sig = await this.sign(utf8(macAuthText(this.id, challenge.nonce as string)));
    socket.send(JSON.stringify({ type: 'auth', key: this.publicKey, sig }));
    const ready = await socket.nextJSON();
    if (ready.type !== 'ready') throw new Error(`expected ready, got ${JSON.stringify(ready)}`);
    return { socket, ready };
  }

  async credential(device: string, iat = Date.now(), mac = this.id): Promise<string> {
    const payload = utf8(JSON.stringify({ v: 1, mac, dev: device, iat }));
    return `${base64urlEncode(payload)}.${await this.sign(credentialSignedBytes(payload))}`;
  }

  async phone(device: string, iat?: number): Promise<TestSocket> {
    return open(`/v1/phone/${this.id}`, { Authorization: `Aero-Device ${await this.credential(device, iat)}` });
  }

  async phoneResponse(device: string, iat?: number): Promise<Response> {
    return upgrade(`/v1/phone/${this.id}`, { Authorization: `Aero-Device ${await this.credential(device, iat)}` });
  }
}

export function bytes(...values: number[]): Uint8Array {
  return new Uint8Array(values);
}

export function text(data: Uint8Array): string {
  return new TextDecoder().decode(data);
}

export const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
