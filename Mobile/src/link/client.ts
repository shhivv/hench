import { hostOrder, socketURL } from './pairing';
import {
  parseIncoming,
  PROTOCOL_VERSION,
  type ActionResult,
  type DeviceInfo,
  type HelloResult,
  type PairResult,
  type Push,
  type Requests,
  type RequestType,
} from './protocol';
import { PinnedSocket } from './socket';

/** A failed request or connection. `code` is a protocol error code, or one of this client's own below. */
export class LinkError extends Error {
  constructor(
    readonly code: string,
    message: string,
  ) {
    super(message);
    this.name = 'LinkError';
  }
}

/** Client-side codes, alongside the protocol's: */
export const CLIENT_ERRORS = {
  /** No listed host completed TLS in time. */
  unreachable: 'unreachable',
  /** A host answered with another certificate. */
  pinMismatch: 'pin_mismatch',
  /** The connection closed before the answer came. */
  disconnected: 'disconnected',
  timeout: 'timeout',
} as const;

const OPEN_TIMEOUT_MS = 6_000;
const REQUEST_TIMEOUT_MS = 15_000;

type Pending = { resolve: (data: unknown) => void; reject: (error: Error) => void; timer: ReturnType<typeof setTimeout> };

export type ConnectionListeners = {
  onPush: (push: Push) => void;
  onClose: (reason: string) => void;
};

/** An open connection to the Mac: request/response by `id`, and the Mac's pushes. */
export class Connection {
  private pending = new Map<string, Pending>();
  private nextId = 1;
  private closedReason: string | null = null;
  private listeners: ConnectionListeners | null = null;

  constructor(
    private readonly socket: Pick<PinnedSocket, 'send' | 'close'>,
    readonly host: string,
    /** How long a request waits for its result unless it says otherwise. */
    private readonly timeoutMs = REQUEST_TIMEOUT_MS,
  ) {}

  get isOpen() {
    return this.closedReason === null;
  }

  attach(listeners: ConnectionListeners) {
    this.listeners = listeners;
  }

  /** Sends a request and resolves with its result's `data`, or rejects with a `LinkError`. */
  request<K extends RequestType>(
    type: K,
    fields: Requests[K]['fields'],
    timeoutMs = this.timeoutMs,
  ): Promise<Requests[K]['data']> {
    return this.send({ type, ...fields }, timeoutMs) as Promise<Requests[K]['data']>;
  }

  /** `pair`: the first message on a new pairing. */
  pair(code: string, device: DeviceInfo): Promise<PairResult> {
    return this.send({ type: 'pair', code, protocol: PROTOCOL_VERSION, device }) as Promise<PairResult>;
  }

  /** `hello`: the first message on every later connection. */
  hello(deviceId: string, token: string, appVersion: string): Promise<HelloResult> {
    return this.send({
      type: 'hello',
      protocol: PROTOCOL_VERSION,
      device_id: deviceId,
      token,
      app_version: appVersion,
    }) as Promise<HelloResult>;
  }

  /**
   * `action.result`: the answer to the Mac's `action`, a request carrying the action's own `id` (docs/hench-device.md).
   * Resolves when the Mac has it.
   */
  answer(result: ActionResult, timeoutMs = this.timeoutMs): Promise<unknown> {
    const { id, ...fields } = result;
    return this.sendAs(id, fields, timeoutMs);
  }

  close(reason = 'closed') {
    if (this.closedReason !== null) return;
    this.socket.close();
    this.finish(reason);
  }

  /** Called by the socket's handlers. */
  receive(text: string) {
    const message = parseIncoming(text);
    if (!message) return;
    if (message.type === 'result') {
      const entry = this.pending.get(message.id);
      if (!entry) return;
      this.pending.delete(message.id);
      clearTimeout(entry.timer);
      if (message.ok) entry.resolve(message.data ?? {});
      else entry.reject(new LinkError(message.error?.code ?? 'internal', message.error?.message ?? 'Something went wrong on the computer.'));
      return;
    }
    this.listeners?.onPush(message);
  }

  /** Called by the socket's handlers when the native side closed. */
  finish(reason: string) {
    if (this.closedReason !== null) return;
    this.closedReason = reason;
    const error =
      reason === 'unauthorized'
        ? new LinkError('unauthorized', 'Your computer no longer accepts this iPhone.')
        : new LinkError(CLIENT_ERRORS.disconnected, 'The connection to your computer closed.');
    for (const entry of this.pending.values()) {
      clearTimeout(entry.timer);
      entry.reject(error);
    }
    this.pending.clear();
    this.listeners?.onClose(reason);
  }

  private send(message: Record<string, unknown>, timeoutMs = this.timeoutMs): Promise<unknown> {
    return this.sendAs(String(this.nextId++), message, timeoutMs);
  }

  private sendAs(id: string, message: Record<string, unknown>, timeoutMs: number): Promise<unknown> {
    if (this.closedReason !== null) {
      return Promise.reject(new LinkError(CLIENT_ERRORS.disconnected, 'Not connected to your computer.'));
    }
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new LinkError(CLIENT_ERRORS.timeout, 'Your computer didn’t answer in time.'));
      }, timeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      if (!this.socket.send(JSON.stringify({ ...message, id }))) {
        clearTimeout(timer);
        this.pending.delete(id);
        reject(new LinkError(CLIENT_ERRORS.disconnected, 'Not connected to your computer.'));
      }
    });
  }
}

/** Opens a pinned connection to one host; resolves once TLS and the WebSocket handshake are done. */
export function openConnection(host: string, port: number, fingerprint: string, timeoutMs = OPEN_TIMEOUT_MS) {
  return new Promise<Connection>((resolve, reject) => {
    let settled = false;
    let connection: Connection | null = null;
    const fail = (error: LinkError) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      reject(error);
    };
    let socket: PinnedSocket;
    try {
      socket = new PinnedSocket(socketURL(host, port), fingerprint, {
        onOpen: () => {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          resolve(connection!);
        },
        onMessage: (text) => connection?.receive(text),
        onClose: (event, lastError) => {
          if (!settled) {
            fail(
              lastError?.kind === 'pin_mismatch'
                ? new LinkError(CLIENT_ERRORS.pinMismatch, lastError.message)
                : new LinkError(CLIENT_ERRORS.unreachable, lastError?.message ?? event.reason ?? 'Unreachable'),
            );
            return;
          }
          connection?.finish(event.reason || `closed (${event.code})`);
        },
      });
    } catch (error) {
      reject(new LinkError(CLIENT_ERRORS.unreachable, String(error)));
      return;
    }
    connection = new Connection(socket, host);
    const timer = setTimeout(() => {
      socket.close();
      fail(new LinkError(CLIENT_ERRORS.unreachable, `No answer from ${host}.`));
    }, timeoutMs);
  });
}

/**
 * Tries each host in turn (the one that worked last first) and returns the first connection that completes TLS with
 * the pinned fingerprint. When none does, the error says whether a host answered with the wrong certificate.
 */
export async function connectToMac(
  target: { hosts: string[]; port: number; fingerprint: string; lastHost?: string | null },
  isCancelled: () => boolean = () => false,
): Promise<Connection> {
  let pinError: LinkError | null = null;
  let lastError: LinkError | null = null;
  for (const host of hostOrder(target.hosts, target.lastHost)) {
    if (isCancelled()) break;
    try {
      const connection = await openConnection(host, target.port, target.fingerprint);
      if (isCancelled()) {
        connection.close('cancelled');
        break;
      }
      return connection;
    } catch (error) {
      const linkError = error instanceof LinkError ? error : new LinkError(CLIENT_ERRORS.unreachable, String(error));
      if (linkError.code === CLIENT_ERRORS.pinMismatch) pinError = linkError;
      lastError = linkError;
    }
  }
  if (isCancelled()) throw new LinkError('cancelled', 'Cancelled.');
  throw pinError ?? lastError ?? new LinkError(CLIENT_ERRORS.unreachable, 'Your computer isn’t reachable.');
}
