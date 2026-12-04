import { CLIENT_ERRORS, Connection, connectToMac as connectOnLocalNetwork, LinkError } from './client';
import { openCloudConnection, type CloudTarget } from './cloudSocket';

/**
 * How a phone reaches its Mac: on the local network (TLS pinned to the Mac's certificate) or, away from it, through the
 * person's iCloud (docs/hench-cloud.md). Either way the result is the same `Connection`, speaking the same protocol.
 */

/** How long the local network has before iCloud is tried as well. */
export const LOCAL_HEAD_START_MS = 1_500;

export type MacTarget = {
  hosts: string[];
  port: number;
  fingerprint: string;
  lastHost?: string | null;
  /** Reaching the Mac through iCloud, when the local network doesn't. */
  cloud?: CloudTarget | null;
};

/**
 * Connects to the Mac. The local network goes first (each host in turn); iCloud starts too once the local network has
 * had `LOCAL_HEAD_START_MS`. iCloud always waits its turn, even when the last connection went through it: it opens at
 * once from the synced copy and would otherwise always win. With no hosts to try (a Mac found through iCloud that
 * hasn't given this iPhone a local-network credential yet) it is iCloud alone. The first to open wins and the other is
 * closed.
 */
export async function connectToMac(target: MacTarget, isCancelled: () => boolean = () => false): Promise<Connection> {
  const cloud = target.cloud ?? null;
  if (!cloud) return connectOnLocalNetwork(target, isCancelled);
  if (target.hosts.length === 0) return openCloudConnection(cloud, isCancelled);

  return new Promise<Connection>((resolve, reject) => {
    let settled = false;
    let cloudStarted = false;
    let localError: LinkError | null = null;
    let cloudError: LinkError | null = null;
    let pending = 2;
    const over = () => settled || isCancelled();

    const win = (connection: Connection) => {
      if (over()) {
        connection.close('cancelled');
        lose();
        return;
      }
      settled = true;
      clearTimeout(timer);
      resolve(connection);
    };
    const lose = () => {
      pending -= 1;
      if (pending > 0 || settled) return;
      settled = true;
      clearTimeout(timer);
      reject(isCancelled() ? new LinkError('cancelled', 'Cancelled.') : chooseError(localError, cloudError));
    };
    const startCloud = () => {
      if (cloudStarted || over()) return;
      cloudStarted = true;
      openCloudConnection(cloud, over).then(win, (error) => {
        cloudError = asLinkError(error);
        lose();
      });
    };

    const timer = setTimeout(startCloud, LOCAL_HEAD_START_MS);
    connectOnLocalNetwork(target, over).then(win, (error) => {
      localError = asLinkError(error);
      // Nothing on the local network: no need to wait out the head start.
      if (!cloudStarted) {
        clearTimeout(timer);
        startCloud();
        if (!cloudStarted) pending -= 1; // Cancelled before it could start.
      }
      lose();
    });
  });
}

/** A wrong certificate on the local network matters most; then iCloud's reason (it knows more about the Mac). */
function chooseError(local: LinkError | null, cloud: LinkError | null): LinkError {
  if (local?.code === CLIENT_ERRORS.pinMismatch) return local;
  return cloud ?? local ?? new LinkError(CLIENT_ERRORS.unreachable, 'Your computer isn’t reachable.');
}

function asLinkError(error: unknown): LinkError {
  return error instanceof LinkError ? error : new LinkError(CLIENT_ERRORS.unreachable, String(error));
}
