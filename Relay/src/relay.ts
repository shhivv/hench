// One Mac's relay: a Durable Object named by the Mac's id. The Mac keeps one WebSocket to it; each phone has its own.
// The object passes a phone's bytes to the Mac in an envelope (kind, connection id, bytes) and the Mac's enveloped
// bytes back to that phone. It never reads them: they are end-to-end encrypted between the phone and the Mac.
//
// WebSockets use the hibernation API, so an idle Mac costs nothing while it waits: pings are answered by the runtime
// without waking the object, and everything the object must remember about a connection lives in the connection's
// attachment, which survives hibernation.

import { DurableObject } from 'cloudflare:workers';

import { mayRegisterMac } from './accounts';
import type { Env } from './env';
import { ConnectionLimiter, limitsFrom, type Limits } from './limits';
import { refuse, routeOf } from './routes';
import {
  base64urlDecode,
  base64urlEncode,
  Close,
  closeCodeForPhone,
  constantTimeEqual,
  credentialSignedBytes,
  decodeClose,
  decodeEnvelope,
  encodeClose,
  encodeEnvelope,
  ENVELOPE_HEADER,
  Envelope,
  importMacKey,
  macAuthText,
  messageSize,
  parseAuthorization,
  parseCredential,
  randomBase64url,
  truncateReason,
  utf8,
  verifyEd25519,
} from './wire';

/** Names the relay's protocol in its challenge. */
export const RELAY_PROTOCOL = 'aero-relay/1';

/** The Mac's connection. `session` names one signed-in connection; the phones it carries remember it. */
type MacAttachment = {
  role: 'mac';
  mac: string;
  nonce: string;
  authed: boolean;
  /** Closed by the relay (replaced, silent): its close must not end the next connection's phones. */
  retired?: boolean;
  session: number;
  since: number;
  authedAt?: number;
};

/** A phone's connection. */
type PhoneAttachment = {
  role: 'phone';
  mac: string;
  conn: number;
  device: string | null;
  via: 'device' | 'pairing';
  /** The credential's issue time (0 for a pairing ticket): revocation compares against it. */
  iat: number;
  session: number;
  since: number;
  /** Last message either way, saved at most every SEEN_SAVE_MS (the exact time is kept in memory). */
  seen: number;
  /** The relay or the Mac already ended it: nothing more is sent either way. */
  ended?: boolean;
};

type Attachment = MacAttachment | PhoneAttachment;

type Ticket = { ticket: string; expires: number; uses: number };

/** How often a phone's last-seen time is written to its attachment. */
const SEEN_SAVE_MS = 30_000;
/** The longest a pairing ticket may live, whatever the Mac asks. */
const MAX_TICKET_TTL_MS = 10 * 60_000;

export class MacRelay extends DurableObject<Env> {
  private readonly limits: Limits;
  private readonly limiters = new Map<WebSocket, ConnectionLimiter>();
  /** Phone connection id → last message either way. */
  private readonly seen = new Map<number, number>();
  /** Last message from the Mac. */
  private macSeen = 0;
  /** Failed phone attempts by address, for the minute's limit. */
  private readonly failures = new Map<string, number[]>();
  private macKey: { text: string; key: CryptoKey } | null = null;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.limits = limitsFrom(env);
    // Keepalives from the Mac and phones are answered without waking the object.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair('ping', 'pong'));
  }

  // MARK: New connections

  async fetch(request: Request): Promise<Response> {
    const route = routeOf(request.url);
    if (!route) return refuse(404, 'not_found', 'No such path.');
    if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
      return refuse(426, 'upgrade_required', 'Connect with a WebSocket.');
    }
    return route.role === 'mac' ? this.acceptMac(route.macId) : this.acceptPhone(request, route.macId);
  }

  /** A Mac connecting: it is sent a challenge, which it must answer within AUTH_TIMEOUT_MS. */
  private async acceptMac(macId: string): Promise<Response> {
    const waiting = this.macs().filter(({ attachment }) => !attachment.authed && !attachment.retired);
    if (waiting.length >= this.limits.MAX_PENDING_MACS) {
      return refuse(429, 'busy', 'Too many connections are waiting to sign in as this Mac.');
    }
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server, ['mac']);
    const now = Date.now();
    const nonce = randomBase64url(32);
    const attachment: MacAttachment = { role: 'mac', mac: macId, nonce, authed: false, session: 0, since: now };
    server.serializeAttachment(attachment);
    server.send(JSON.stringify({ type: 'challenge', nonce, relay: RELAY_PROTOCOL }));
    await this.ensureAlarm(now + this.limits.AUTH_TIMEOUT_MS);
    return new Response(null, { status: 101, webSocket: client });
  }

  /** A phone connecting: only with a credential its Mac signed, or the Mac's open pairing ticket, and only while the Mac is here. */
  private async acceptPhone(request: Request, macId: string): Promise<Response> {
    const address = request.headers.get('CF-Connecting-IP') ?? 'unknown';
    if (this.tooManyFailures(address)) {
      return refuse(429, 'rate_limited', 'Too many failed attempts. Wait a minute, then try again.');
    }
    const macKey = await this.loadMacKey();
    if (!macKey) return refuse(404, 'unknown_mac', 'No Mac has connected to the relay with this id.');

    const authorization = parseAuthorization(request.headers.get('Authorization'));
    let device: string | null = null;
    let iat = 0;
    let ticket: Ticket | null = null;
    if (authorization?.kind === 'device') {
      const credential = parseCredential(authorization.credential);
      const valid =
        credential !== null &&
        credential.payload.mac === macId &&
        (await verifyEd25519(macKey.key, credential.signature, credentialSignedBytes(credential.payloadBytes)));
      if (!valid) {
        this.recordFailure(address);
        return refuse(401, 'unauthorized', 'This iPhone has no valid credential for this Mac. Pair it again.');
      }
      const revokedBefore = await this.ctx.storage.get<number>(`revoked:${credential.payload.dev}`);
      if (revokedBefore !== undefined && credential.payload.iat <= revokedBefore) {
        return refuse(403, 'revoked', 'This iPhone was removed from the Mac. Pair it again.');
      }
      device = credential.payload.dev;
      iat = credential.payload.iat;
    } else if (authorization?.kind === 'pairing') {
      ticket = (await this.ctx.storage.get<Ticket>('ticket')) ?? null;
      const valid =
        ticket !== null &&
        ticket.expires > Date.now() &&
        ticket.uses < this.limits.MAX_TICKET_USES &&
        constantTimeEqual(ticket.ticket, authorization.ticket);
      if (!valid) {
        this.recordFailure(address);
        return refuse(401, 'unauthorized', 'This pairing code has expired. Show a new one on the Mac.');
      }
    } else {
      this.recordFailure(address);
      return refuse(401, 'unauthorized', 'Connect with a credential from the Mac.');
    }

    const mac = this.liveMac();
    if (!mac) return refuse(503, 'mac_offline', 'The Mac is not connected to the relay. It may be asleep or offline.');
    if (this.phones().length >= this.limits.MAX_PHONES) {
      return refuse(429, 'too_many_phones', 'Too many iPhones are connected to this Mac.');
    }
    if (device !== null && this.phones(`d:${device}`).length >= this.limits.MAX_PHONES_PER_DEVICE) {
      return refuse(429, 'too_many_connections', 'This iPhone has too many connections open to the Mac.');
    }
    if (ticket) {
      ticket.uses += 1;
      await this.ctx.storage.put('ticket', ticket);
    }

    const conn = this.newConnectionId();
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server, ['phone', `c:${conn}`, device !== null ? `d:${device}` : 'pairing']);
    const now = Date.now();
    const attachment: PhoneAttachment = {
      role: 'phone',
      mac: macId,
      conn,
      device,
      via: authorization.kind,
      iat,
      session: mac.attachment.session,
      since: now,
      seen: now,
    };
    server.serializeAttachment(attachment);
    this.seen.set(conn, now);
    mac.ws.send(encodeEnvelope(Envelope.open, conn, utf8(JSON.stringify({ device_id: device, via: authorization.kind }))));
    await this.ensureAlarm(now + this.limits.PHONE_IDLE_MS);
    return new Response(null, { status: 101, webSocket: client });
  }

  // MARK: Messages

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    const attachment = ws.deserializeAttachment() as Attachment | null;
    if (!attachment) {
      this.closeQuietly(ws, Close.badFrame, 'unknown connection');
      return;
    }
    if (attachment.role === 'mac') await this.fromMac(ws, attachment, message);
    else this.fromPhone(ws, attachment, message);
  }

  private async fromMac(ws: WebSocket, mac: MacAttachment, message: string | ArrayBuffer) {
    if (mac.retired) return;
    const size = messageSize(message);
    if (size > this.limits.MAX_FRAME_BYTES) {
      this.retireMac(ws, mac, Close.tooBig, 'frame too big');
      return;
    }
    if (!this.limiter(ws, 'mac').allow(size)) {
      this.retireMac(ws, mac, Close.rateLimited, 'rate limited');
      return;
    }
    this.macSeen = Date.now();
    if (typeof message === 'string') {
      await this.control(ws, mac, message);
      return;
    }
    if (!mac.authed) {
      this.retireMac(ws, mac, Close.unauthorized, 'not signed in');
      return;
    }
    const envelope = decodeEnvelope(new Uint8Array(message));
    if (!envelope) {
      this.sendError(ws, 'bad_envelope', 'An envelope is at least 5 bytes.');
      return;
    }
    const phone = this.phone(envelope.conn, mac.session);
    if (!phone) return; // Already gone: the Mac has, or will get, its close notice.
    switch (envelope.kind) {
      case Envelope.data:
        sendQuietly(phone.ws, envelope.body.slice());
        this.touch(phone.ws, phone.attachment);
        return;
      case Envelope.close: {
        const { code, reason } = decodeClose(envelope.body);
        this.endPhone(phone.ws, phone.attachment, closeCodeForPhone(code), reason, false);
        return;
      }
      default:
        this.sendError(ws, 'bad_envelope', `A Mac cannot send envelopes of kind ${envelope.kind}.`);
    }
  }

  private fromPhone(ws: WebSocket, phone: PhoneAttachment, message: string | ArrayBuffer) {
    if (phone.ended) return;
    const size = messageSize(message);
    if (typeof message === 'string') {
      this.endPhone(ws, phone, Close.badFrame, 'binary frames only', true);
      return;
    }
    if (size > this.limits.MAX_FRAME_BYTES - ENVELOPE_HEADER) {
      this.endPhone(ws, phone, Close.tooBig, 'frame too big', true);
      return;
    }
    if (!this.limiter(ws, 'phone').allow(size)) {
      this.endPhone(ws, phone, Close.rateLimited, 'rate limited', true);
      return;
    }
    const mac = this.currentMac(phone.session);
    if (!mac) {
      this.endPhone(ws, phone, Close.macGone, 'mac disconnected', false);
      return;
    }
    sendQuietly(mac.ws, encodeEnvelope(Envelope.data, phone.conn, new Uint8Array(message)));
    this.touch(ws, phone);
  }

  // MARK: The Mac's control messages (text)

  private async control(ws: WebSocket, mac: MacAttachment, text: string) {
    let message: Record<string, unknown>;
    try {
      message = JSON.parse(text);
    } catch {
      this.sendError(ws, 'bad_json', 'A text message is one JSON object.');
      return;
    }
    if (typeof message !== 'object' || message === null) return;
    if (message.type === 'auth') {
      await this.authenticateMac(ws, mac, message);
      return;
    }
    if (!mac.authed) {
      this.retireMac(ws, mac, Close.unauthorized, 'not signed in');
      return;
    }
    switch (message.type) {
      case 'revoke':
        await this.revoke(ws, message);
        return;
      case 'pairing':
        await this.setTicket(ws, message);
        return;
      default:
        this.sendError(ws, 'unknown_type', `Unknown message type ${String(message.type)}.`);
    }
  }

  /** The Mac's answer to the challenge: its key and a signature. The first key for a Mac id is kept (trust on first use). */
  private async authenticateMac(ws: WebSocket, mac: MacAttachment, message: Record<string, unknown>) {
    if (mac.authed) {
      this.sendError(ws, 'already_signed_in', 'This connection is already signed in.');
      return;
    }
    const keyBytes = typeof message.key === 'string' ? base64urlDecode(message.key) : null;
    const signature = typeof message.sig === 'string' ? base64urlDecode(message.sig) : null;
    if (!keyBytes || keyBytes.byteLength !== 32 || !signature || signature.byteLength !== 64) {
      this.refuseMac(ws, mac, 'bad_auth', 'auth needs a 32-byte key and a 64-byte signature, base64url.');
      return;
    }
    const keyText = base64urlEncode(keyBytes);
    const stored = await this.ctx.storage.get<string>('mac_key');
    if (stored !== undefined && stored !== keyText) {
      this.refuseMac(ws, mac, 'key_mismatch', 'This Mac id is registered to another key.');
      return;
    }
    let key: CryptoKey;
    try {
      key = await importMacKey(keyBytes);
    } catch {
      this.refuseMac(ws, mac, 'bad_auth', 'The key is not an Ed25519 public key.');
      return;
    }
    if (!(await verifyEd25519(key, signature, utf8(macAuthText(mac.mac, mac.nonce))))) {
      this.refuseMac(ws, mac, 'bad_signature', 'The signature does not match the challenge.');
      return;
    }
    let registered = false;
    if (stored === undefined) {
      if (!(await mayRegisterMac(this.env, mac.mac, keyText))) {
        this.refuseMac(ws, mac, 'not_allowed', 'This Mac may not use the relay.');
        return;
      }
      await this.ctx.storage.put({ mac_key: keyText, mac_id: mac.mac, registered_at: Date.now() });
      registered = true;
    }
    this.macKey = { text: keyText, key };

    // The same Mac again (its old connection is likely dead): the new connection replaces the old one and its phones.
    for (const other of this.macs()) {
      if (other.ws !== ws && other.attachment.authed && !other.attachment.retired) {
        this.retireMac(other.ws, other.attachment, Close.replaced, 'replaced by a newer connection');
      }
    }
    const now = Date.now();
    mac.authed = true;
    mac.authedAt = now;
    mac.session = this.newSession();
    ws.serializeAttachment(mac);
    this.macSeen = now;
    ws.send(
      JSON.stringify({
        type: 'ready',
        registered,
        limits: { max_frame_bytes: this.limits.MAX_FRAME_BYTES, phone_idle_ms: this.limits.PHONE_IDLE_MS },
      }),
    );
  }

  /** Revokes a device: credentials issued at or before `before` stop working, and its connections close. */
  private async revoke(ws: WebSocket, message: Record<string, unknown>) {
    const device = message.device_id;
    const before = message.before;
    if (typeof device !== 'string' || device.length === 0 || device.length > 100 || typeof before !== 'number' || !Number.isSafeInteger(before)) {
      this.sendError(ws, 'bad_revoke', 'revoke needs device_id and before (milliseconds).');
      return;
    }
    const key = `revoked:${device}`;
    const existing = await this.ctx.storage.get<number>(key);
    const cutoff = existing === undefined ? before : Math.max(existing, before);
    if (cutoff !== existing) await this.ctx.storage.put(key, cutoff);
    for (const phone of this.phones(`d:${device}`)) {
      if (phone.attachment.iat <= cutoff) this.endPhone(phone.ws, phone.attachment, Close.revoked, 'revoked', true);
    }
    ws.send(JSON.stringify({ type: 'revoked', device_id: device, before: cutoff }));
  }

  /** The Mac's open pairing ticket (derived from its pairing code), or none. */
  private async setTicket(ws: WebSocket, message: Record<string, unknown>) {
    if (message.ticket === null) {
      await this.ctx.storage.delete('ticket');
      return;
    }
    const ticket = message.ticket;
    const ttl = message.ttl_ms;
    if (typeof ticket !== 'string' || base64urlDecode(ticket)?.byteLength !== 32 || typeof ttl !== 'number' || ttl <= 0) {
      this.sendError(ws, 'bad_pairing', 'pairing needs a 32-byte ticket (base64url) and ttl_ms, or ticket null.');
      return;
    }
    const value: Ticket = { ticket, expires: Date.now() + Math.min(ttl, MAX_TICKET_TTL_MS), uses: 0 };
    await this.ctx.storage.put('ticket', value);
  }

  // MARK: Closing

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    this.ended(ws, code, reason);
    this.closeQuietly(ws, Close.normal, 'closed');
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    this.ended(ws, 1006, 'connection failed');
  }

  /** A connection ended from the other side: a phone's end is told to the Mac; the Mac's end ends its phones. */
  private ended(ws: WebSocket, code: number, reason: string) {
    this.limiters.delete(ws);
    const attachment = ws.deserializeAttachment() as Attachment | null;
    if (!attachment) return;
    if (attachment.role === 'phone') {
      this.seen.delete(attachment.conn);
      if (attachment.ended) return;
      attachment.ended = true;
      ws.serializeAttachment(attachment);
      const mac = this.currentMac(attachment.session);
      if (mac) sendQuietly(mac.ws, encodeEnvelope(Envelope.close, attachment.conn, encodeClose(code, reason)));
      return;
    }
    if (attachment.authed && !attachment.retired) {
      attachment.retired = true;
      ws.serializeAttachment(attachment);
      this.endPhonesOf(attachment.session, Close.macGone, 'mac disconnected');
    }
  }

  /** Ends a phone from the relay or at the Mac's request. `tellMac`: send the Mac a close notice too. */
  private endPhone(ws: WebSocket, phone: PhoneAttachment, code: number, reason: string, tellMac: boolean) {
    if (phone.ended) return;
    phone.ended = true;
    ws.serializeAttachment(phone);
    this.limiters.delete(ws);
    this.seen.delete(phone.conn);
    this.closeQuietly(ws, code, reason);
    const mac = tellMac ? this.currentMac(phone.session) : null;
    if (mac) sendQuietly(mac.ws, encodeEnvelope(Envelope.close, phone.conn, encodeClose(code, reason)));
  }

  private endPhonesOf(session: number, code: number, reason: string) {
    for (const phone of this.phones()) {
      if (phone.attachment.session === session) this.endPhone(phone.ws, phone.attachment, code, reason, false);
    }
  }

  /** Closes a Mac connection from the relay, and the phones it carried. */
  private retireMac(ws: WebSocket, mac: MacAttachment, code: number, reason: string) {
    if (mac.retired) return;
    const carried = mac.authed;
    mac.retired = true;
    ws.serializeAttachment(mac);
    this.limiters.delete(ws);
    this.closeQuietly(ws, code, reason);
    if (carried) this.endPhonesOf(mac.session, Close.macGone, 'mac disconnected');
  }

  private refuseMac(ws: WebSocket, mac: MacAttachment, code: string, message: string) {
    this.sendError(ws, code, message);
    this.retireMac(ws, mac, Close.unauthorized, code);
  }

  private closeQuietly(ws: WebSocket, code: number, reason: string) {
    try {
      ws.close(code, truncateReason(reason));
    } catch {
      // Already closed.
    }
  }

  // MARK: Timeouts

  /** Ends Macs that did not sign in in time and phones idle too long; then wakes again for the next deadline. */
  async alarm(): Promise<void> {
    const now = Date.now();
    let next = Number.POSITIVE_INFINITY;
    for (const { ws, attachment } of this.macs()) {
      if (attachment.authed || attachment.retired) continue;
      const deadline = attachment.since + this.limits.AUTH_TIMEOUT_MS;
      if (now >= deadline) this.retireMac(ws, attachment, Close.timeout, 'sign-in timed out');
      else next = Math.min(next, deadline);
    }
    for (const { ws, attachment } of this.phones()) {
      const deadline = this.lastSeen(ws, attachment) + this.limits.PHONE_IDLE_MS;
      if (now >= deadline) this.endPhone(ws, attachment, Close.timeout, 'idle', true);
      else next = Math.min(next, deadline);
    }
    const ticket = await this.ctx.storage.get<Ticket>('ticket');
    if (ticket && ticket.expires <= now) await this.ctx.storage.delete('ticket');
    if (Number.isFinite(next)) await this.ctx.storage.setAlarm(next);
  }

  private async ensureAlarm(at: number) {
    const current = await this.ctx.storage.getAlarm();
    if (current === null || current > at) await this.ctx.storage.setAlarm(at);
  }

  private touch(ws: WebSocket, phone: PhoneAttachment) {
    const now = Date.now();
    this.seen.set(phone.conn, now);
    if (now - phone.seen >= SEEN_SAVE_MS) {
      phone.seen = now;
      ws.serializeAttachment(phone);
    }
  }

  private lastSeen(ws: WebSocket, phone: PhoneAttachment): number {
    const pinged = this.ctx.getWebSocketAutoResponseTimestamp(ws)?.getTime() ?? 0;
    return Math.max(phone.seen, this.seen.get(phone.conn) ?? 0, pinged);
  }

  // MARK: Looking things up

  private macs(): { ws: WebSocket; attachment: MacAttachment }[] {
    return this.ctx
      .getWebSockets('mac')
      .map((ws) => ({ ws, attachment: ws.deserializeAttachment() as MacAttachment }))
      .filter(({ attachment }) => attachment?.role === 'mac');
  }

  /** Open phone connections, optionally with a tag. */
  private phones(tag = 'phone'): { ws: WebSocket; attachment: PhoneAttachment }[] {
    return this.ctx
      .getWebSockets(tag)
      .map((ws) => ({ ws, attachment: ws.deserializeAttachment() as PhoneAttachment }))
      .filter(({ attachment }) => attachment?.role === 'phone' && !attachment.ended);
  }

  private phone(conn: number, session: number) {
    return this.phones(`c:${conn}`).find(({ attachment }) => attachment.session === session) ?? null;
  }

  /** The signed-in Mac connection, if it is the one that carried `session`. */
  private currentMac(session: number) {
    const mac = this.macs().find(({ attachment }) => attachment.authed && !attachment.retired);
    return mac && mac.attachment.session === session ? mac : null;
  }

  /** The signed-in Mac connection, unless it has gone silent (then it is closed: its network likely died). */
  private liveMac() {
    for (const mac of this.macs()) {
      if (!mac.attachment.authed || mac.attachment.retired) continue;
      const pinged = this.ctx.getWebSocketAutoResponseTimestamp(mac.ws)?.getTime() ?? 0;
      const last = Math.max(mac.attachment.authedAt ?? 0, pinged, this.macSeen);
      if (Date.now() - last > this.limits.MAC_SILENCE_MS) {
        this.retireMac(mac.ws, mac.attachment, Close.timeout, 'silent');
        continue;
      }
      return mac;
    }
    return null;
  }

  private async loadMacKey() {
    if (this.macKey) return this.macKey;
    const text = await this.ctx.storage.get<string>('mac_key');
    const bytes = text ? base64urlDecode(text) : null;
    if (!text || !bytes) return null;
    this.macKey = { text, key: await importMacKey(bytes) };
    return this.macKey;
  }

  private limiter(ws: WebSocket, role: 'mac' | 'phone'): ConnectionLimiter {
    let limiter = this.limiters.get(ws);
    if (!limiter) {
      const l = this.limits;
      limiter =
        role === 'mac'
          ? new ConnectionLimiter(l.MAC_MESSAGES_PER_SECOND, l.MAC_MESSAGE_BURST, l.MAC_BYTES_PER_SECOND, l.MAC_BYTE_BURST)
          : new ConnectionLimiter(l.PHONE_MESSAGES_PER_SECOND, l.PHONE_MESSAGE_BURST, l.PHONE_BYTES_PER_SECOND, l.PHONE_BYTE_BURST);
      this.limiters.set(ws, limiter);
    }
    return limiter;
  }

  private newConnectionId(): number {
    for (;;) {
      const id = crypto.getRandomValues(new Uint32Array(1))[0];
      if (id !== 0 && this.ctx.getWebSockets(`c:${id}`).length === 0) return id;
    }
  }

  private newSession(): number {
    return crypto.getRandomValues(new Uint32Array(1))[0] || 1;
  }

  private tooManyFailures(address: string): boolean {
    const recent = (this.failures.get(address) ?? []).filter((at) => Date.now() - at < 60_000);
    this.failures.set(address, recent);
    return recent.length >= this.limits.MAX_FAILURES_PER_MINUTE;
  }

  private recordFailure(address: string) {
    const list = this.failures.get(address) ?? [];
    list.push(Date.now());
    this.failures.set(address, list);
  }

  private sendError(ws: WebSocket, code: string, message: string) {
    sendQuietly(ws, JSON.stringify({ type: 'error', code, message }));
  }
}

/** Sends, ignoring a connection that closed a moment ago (its close event follows). */
function sendQuietly(ws: WebSocket, data: string | Uint8Array) {
  try {
    ws.send(data);
  } catch {
    // Closed.
  }
}
