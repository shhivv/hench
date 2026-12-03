import { CLIENT_ERRORS, Connection, connectToMac as connectOnLocalNetwork, LinkError } from './client';
import { openCloudConnection, type CloudTarget } from './cloudSocket';
import type { PairingOffer } from './pairing';
import type { HelloResult, PairResult } from './protocol';
import { RelaySocket, type RelayTarget } from './socket';
import { loadRelay, saveRelay } from './vault';

export type { RelayTarget } from './socket';

/**
 * How a phone reaches its Mac: on the local network (TLS pinned to the Mac's certificate) or, away from it, through the
 * person's iCloud (docs/aero-cloud.md), or through the relay when one is saved (end-to-end encrypted to the Mac's
 * pinned key; docs/aero-relay.md). Either way the result is the same `Connection`, speaking the same protocol.
 */

/** `Connection.host` for a connection through the relay. */
export const RELAY_HOST = 'relay';
/** How long the local network has before the relay (or iCloud) is tried as well. */
export const RELAY_HEAD_START_MS = 1_500;
const RELAY_OPEN_TIMEOUT_MS = 12_000;

export type MacTarget = {
  hosts: string[];
  port: number;
  fingerprint: string;
  lastHost?: string | null;
  /** The relay, when the Mac has one: `relayForOffer` to pair, `savedRelay` afterwards. */
  relay?: RelayTarget | null;
  /** Reaching the Mac through iCloud, in place of the relay when there's none. */
  cloud?: CloudTarget | null;
};

/** The relay part of a pairing offer, so pairing also works when the Mac isn't on this network. */
export function relayForOffer(offer: PairingOffer): RelayTarget | null {
  if (!offer.relay || !offer.macKey) return null;
  return { url: offer.relay, macId: offer.macId, macKey: offer.macKey, pairingCode: offer.code };
}

/** The relay details saved for a paired Mac (from its last pair or hello result), or null. */
export async function savedRelay(macId: string): Promise<RelayTarget | null> {
  const record = await loadRelay(macId).catch(() => null);
  if (!record) return null;
  return { url: record.url, macId, macKey: record.key, credential: record.credential };
}

/**
 * Connects to the Mac. The local network goes first, as before (each host in turn); the relay, or iCloud when there's
 * no relay, starts too once the local network has had `RELAY_HEAD_START_MS`. The relay starts at once when the last
 * connection went through it; iCloud always waits its turn, since it opens at once from the synced copy and would
 * otherwise always win. With no hosts to try (a Mac found through iCloud that hasn't given this iPhone a local-network
 * credential yet) it is iCloud alone. The first to open wins and the other is closed. Pair and hello results through
 * the connection keep the saved relay details current.
 */
export async function connectToMac(target: MacTarget, isCancelled: () => boolean = () => false): Promise<Connection> {
  const relay = target.relay ?? null;
  const cloud = relay ? null : (target.cloud ?? null);
  const openRemote = relay
    ? (over: () => boolean) => openRelayConnection(relay, over)
    : cloud
      ? (over: () => boolean) => openCloudConnection(cloud, over)
      : null;
  if (!openRemote) return remembering(await connectOnLocalNetwork(target, isCancelled));
  if (target.hosts.length === 0) return remembering(await openRemote(isCancelled));
  const headStart = relay && target.lastHost === RELAY_HOST ? 0 : RELAY_HEAD_START_MS;

  return new Promise<Connection>((resolve, reject) => {
    let settled = false;
    let remoteStarted = false;
    let localError: LinkError | null = null;
    let remoteError: LinkError | null = null;
    let pending = 2;
    const over = () => settled || isCancelled();

    const win = (connection: Connection) => {
      if (over()) {
        connection.close('cancelled');
        lose(null);
        return;
      }
      settled = true;
      clearTimeout(timer);
      resolve(remembering(connection));
    };
    const lose = (error: LinkError | null) => {
      pending -= 1;
      if (pending > 0 || settled) return;
      settled = true;
      clearTimeout(timer);
      reject(isCancelled() ? new LinkError('cancelled', 'Cancelled.') : chooseError(localError, remoteError));
    };
    const startRemote = () => {
      if (remoteStarted || over()) return;
      remoteStarted = true;
      openRemote(over).then(win, (error) => {
        remoteError = asLinkError(error);
        lose(remoteError);
      });
    };

    const timer = setTimeout(startRemote, headStart);
    connectOnLocalNetwork(target, over).then(win, (error) => {
      localError = asLinkError(error);
      // Nothing on the local network: no need to wait out the head start.
      if (!remoteStarted) {
        clearTimeout(timer);
        startRemote();
        if (!remoteStarted) pending -= 1; // Cancelled before it could start.
      }
      lose(localError);
    });
  });
}

/** Opens one connection through the relay; resolves once the end-to-end encrypted session is up. */
export function openRelayConnection(relay: RelayTarget, isCancelled: () => boolean = () => false): Promise<Connection> {
  return new Promise<Connection>((resolve, reject) => {
    let settled = false;
    let connection: Connection | null = null;
    const fail = (error: LinkError) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      reject(error);
    };
    let socket: RelaySocket;
    try {
      socket = new RelaySocket(relay, {
        onOpen: () => {
          if (settled) return;
          if (isCancelled()) {
            socket.close();
            fail(new LinkError('cancelled', 'Cancelled.'));
            return;
          }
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
                : new LinkError(CLIENT_ERRORS.unreachable, lastError?.message || event.reason || 'The relay is unreachable.'),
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
    connection = new Connection(socket, RELAY_HOST);
    const timer = setTimeout(() => {
      socket.close();
      fail(new LinkError(CLIENT_ERRORS.unreachable, 'Your Mac didn’t answer through the relay.'));
    }, RELAY_OPEN_TIMEOUT_MS);
  });
}

/** A wrong key from either path matters most; then the relay's or iCloud's reason (it knows more about the Mac). */
function chooseError(local: LinkError | null, remote: LinkError | null): LinkError {
  if (local?.code === CLIENT_ERRORS.pinMismatch) return local;
  if (remote?.code === CLIENT_ERRORS.pinMismatch) return remote;
  return remote ?? local ?? new LinkError(CLIENT_ERRORS.unreachable, 'Your Mac isn’t reachable.');
}

function asLinkError(error: unknown): LinkError {
  return error instanceof LinkError ? error : new LinkError(CLIENT_ERRORS.unreachable, String(error));
}

/** Saves the relay details that come with every pair and hello result (a fresh credential, the relay, the Mac's key). */
function remembering(connection: Connection): Connection {
  const pair = connection.pair.bind(connection);
  const hello = connection.hello.bind(connection);
  connection.pair = async (...args) => remember(await pair(...args));
  connection.hello = async (...args) => remember(await hello(...args));
  return connection;
}

async function remember<T extends PairResult | HelloResult>(result: T): Promise<T> {
  const relay = (result as { relay?: { url?: unknown; key?: unknown; credential?: unknown } }).relay;
  const macId = result.mac?.id;
  if (macId && relay && typeof relay.url === 'string' && typeof relay.key === 'string' && typeof relay.credential === 'string') {
    await saveRelay({ mac_id: macId, url: relay.url, key: relay.key, credential: relay.credential }).catch(() => undefined);
  }
  return result;
}
