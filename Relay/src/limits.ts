// The relay's limits. Each can be changed with a variable of the same name in wrangler.jsonc (`vars`), which the
// tests use to make timeouts short.

export type Limits = {
  /** Largest WebSocket message the relay accepts on any connection, in bytes. */
  MAX_FRAME_BYTES: number;
  /** A Mac must answer the challenge within this long. */
  AUTH_TIMEOUT_MS: number;
  /** A phone connection with no message either way for this long is closed. */
  PHONE_IDLE_MS: number;
  /** A Mac connection silent this long (no message, no ping) is treated as gone when a phone arrives. */
  MAC_SILENCE_MS: number;
  /** Phone connections one Mac may have at once, and per device. */
  MAX_PHONES: number;
  MAX_PHONES_PER_DEVICE: number;
  /** Mac connections not yet authenticated, at once. */
  MAX_PENDING_MACS: number;
  /** Per phone connection: messages a second (sustained) and burst; bytes a second and burst. */
  PHONE_MESSAGES_PER_SECOND: number;
  PHONE_MESSAGE_BURST: number;
  PHONE_BYTES_PER_SECOND: number;
  PHONE_BYTE_BURST: number;
  /** The same for the Mac's one connection, which carries every phone's traffic. */
  MAC_MESSAGES_PER_SECOND: number;
  MAC_MESSAGE_BURST: number;
  MAC_BYTES_PER_SECOND: number;
  MAC_BYTE_BURST: number;
  /** Failed phone credentials or tickets from one address in a minute, before it is refused for that minute. */
  MAX_FAILURES_PER_MINUTE: number;
  /** Connections one pairing ticket may open (the Mac still accepts its code only once). */
  MAX_TICKET_USES: number;
};

export const DEFAULT_LIMITS: Limits = {
  MAX_FRAME_BYTES: 1024 * 1024,
  AUTH_TIMEOUT_MS: 10_000,
  PHONE_IDLE_MS: 120_000,
  MAC_SILENCE_MS: 90_000,
  MAX_PHONES: 16,
  MAX_PHONES_PER_DEVICE: 4,
  MAX_PENDING_MACS: 4,
  PHONE_MESSAGES_PER_SECOND: 30,
  PHONE_MESSAGE_BURST: 120,
  PHONE_BYTES_PER_SECOND: 1024 * 1024,
  PHONE_BYTE_BURST: 4 * 1024 * 1024,
  MAC_MESSAGES_PER_SECOND: 300,
  MAC_MESSAGE_BURST: 600,
  MAC_BYTES_PER_SECOND: 8 * 1024 * 1024,
  MAC_BYTE_BURST: 16 * 1024 * 1024,
  MAX_FAILURES_PER_MINUTE: 10,
  MAX_TICKET_USES: 5,
};

/** The limits, with any set in the environment. */
export function limitsFrom(env: Record<string, unknown>): Limits {
  const limits = { ...DEFAULT_LIMITS };
  for (const name of Object.keys(limits) as (keyof Limits)[]) {
    const value = Number(env[name]);
    if (env[name] !== undefined && env[name] !== '' && Number.isFinite(value) && value > 0) limits[name] = value;
  }
  return limits;
}

/** A token bucket: `rate` tokens a second, holding at most `burst`. */
export class Bucket {
  private tokens: number;
  private updated: number;

  constructor(
    private readonly rate: number,
    private readonly burst: number,
    now = Date.now(),
  ) {
    this.tokens = burst;
    this.updated = now;
  }

  /** Takes `amount` tokens if there are that many; false (taking none) if not. */
  take(amount: number, now = Date.now()): boolean {
    this.tokens = Math.min(this.burst, this.tokens + ((now - this.updated) / 1000) * this.rate);
    this.updated = now;
    if (amount > this.tokens) return false;
    this.tokens -= amount;
    return true;
  }
}

/** Messages and bytes for one connection. */
export class ConnectionLimiter {
  private readonly messages: Bucket;
  private readonly bytes: Bucket;

  constructor(messagesPerSecond: number, messageBurst: number, bytesPerSecond: number, byteBurst: number) {
    this.messages = new Bucket(messagesPerSecond, messageBurst);
    this.bytes = new Bucket(bytesPerSecond, byteBurst);
  }

  allow(size: number, now = Date.now()): boolean {
    return this.messages.take(1, now) && this.bytes.take(size, now);
  }
}
