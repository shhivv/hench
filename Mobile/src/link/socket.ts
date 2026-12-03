import AeroSocket, { type CloseEvent, type ErrorEvent } from '../../modules/aero-socket';

type Handlers = {
  onOpen: () => void;
  onMessage: (text: string) => void;
  onClose: (event: CloseEvent, lastError?: ErrorEvent) => void;
};

const live = new Map<string, Handlers & { lastError?: ErrorEvent }>();
let listening = false;
let counter = 0;

function listen() {
  if (listening) return;
  listening = true;
  AeroSocket.addListener('onOpen', ({ id }) => live.get(id)?.onOpen());
  AeroSocket.addListener('onMessage', ({ id, text }) => live.get(id)?.onMessage(text));
  AeroSocket.addListener('onError', (event) => {
    const entry = live.get(event.id);
    if (entry && (!entry.lastError || entry.lastError.kind !== 'pin_mismatch')) entry.lastError = event;
  });
  AeroSocket.addListener('onClose', (event) => {
    const entry = live.get(event.id);
    live.delete(event.id);
    entry?.onClose(event, entry.lastError);
  });
}

/** One connection backed by the native `AeroSocket` module: pinned on the local network, or through the relay. */
abstract class NativeSocket {
  readonly id = `ws-${Date.now().toString(36)}-${++counter}`;
  private closed = false;

  protected constructor(handlers: Handlers, open: (id: string) => void) {
    listen();
    live.set(this.id, handlers);
    try {
      open(this.id);
    } catch (error) {
      live.delete(this.id);
      this.closed = true;
      throw error;
    }
  }

  send(text: string): boolean {
    if (this.closed) return false;
    try {
      AeroSocket.send(this.id, text);
      return true;
    } catch {
      return false;
    }
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    AeroSocket.close(this.id);
  }
}

/** One pinned WebSocket to the Mac on the local network. */
export class PinnedSocket extends NativeSocket {
  constructor(url: string, fingerprint: string, handlers: Handlers) {
    super(handlers, (id) => AeroSocket.connect(id, url, fingerprint));
  }
}

/** How to reach a Mac through the relay. `credential` once paired; `pairingCode` (from the QR code) to pair. */
export type RelayTarget = { url: string; macId: string; macKey: string; credential?: string; pairingCode?: string };

/** One connection to the Mac through the relay, end-to-end encrypted; `onOpen` once the encrypted session is up. */
export class RelaySocket extends NativeSocket {
  constructor(target: RelayTarget, handlers: Handlers) {
    super(handlers, (id) =>
      AeroSocket.connectRelay(id, target.url, target.macId, target.macKey, target.credential ?? null, target.pairingCode ?? null),
    );
  }
}
