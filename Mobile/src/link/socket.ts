import HenchSocket, { type CloseEvent, type ErrorEvent } from '../../modules/hench-socket';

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
  HenchSocket.addListener('onOpen', ({ id }) => live.get(id)?.onOpen());
  HenchSocket.addListener('onMessage', ({ id, text }) => live.get(id)?.onMessage(text));
  HenchSocket.addListener('onError', (event) => {
    const entry = live.get(event.id);
    if (entry && (!entry.lastError || entry.lastError.kind !== 'pin_mismatch')) entry.lastError = event;
  });
  HenchSocket.addListener('onClose', (event) => {
    const entry = live.get(event.id);
    live.delete(event.id);
    entry?.onClose(event, entry.lastError);
  });
}

/** One pinned WebSocket to the Mac on the local network, backed by the native `HenchSocket` module. */
export class PinnedSocket {
  readonly id = `ws-${Date.now().toString(36)}-${++counter}`;
  private closed = false;

  constructor(url: string, fingerprint: string, handlers: Handlers) {
    listen();
    live.set(this.id, handlers);
    try {
      HenchSocket.connect(this.id, url, fingerprint);
    } catch (error) {
      live.delete(this.id);
      this.closed = true;
      throw error;
    }
  }

  send(text: string): boolean {
    if (this.closed) return false;
    try {
      HenchSocket.send(this.id, text);
      return true;
    } catch {
      return false;
    }
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    HenchSocket.close(this.id);
  }
}
