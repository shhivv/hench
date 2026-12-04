import { cloud, type CloudAccount, type CloudMac } from './cloud';

/**
 * Setting up without a QR code (docs/hench-cloud.md): the Apple ID is the pairing, so the Macs with Hench on the person's
 * Apple ID are already in their iCloud. One: Hench just connects. More: the person picks. None, iCloud off, or another
 * Apple ID: the QR code, as before.
 */
export type CloudSetup =
  /** This build has no iCloud. */
  | { kind: 'unavailable' }
  /** Signed out of iCloud (`noAccount`), or it can't be used now. */
  | { kind: 'signedOut'; account: CloudAccount }
  /** No Mac with Hench on this Apple ID. */
  | { kind: 'none' }
  | { kind: 'one'; mac: CloudMac }
  | { kind: 'choose'; macs: CloudMac[] }
  /** Macs that have turned off "Allow iPhones on my Apple ID". */
  | { kind: 'notAllowed'; macs: CloudMac[] };

/** A Mac not seen for this long isn't offered (Hench was most likely removed from it). */
export const STALE_MAC_MS = 30 * 24 * 60 * 60_000;
/** How long looking waits for iCloud before saying what it has. */
const LOOK_MS = 10_000;

/** What Set Up offers, from the iCloud account and the Macs found there. */
export function cloudSetup(account: CloudAccount, macs: readonly CloudMac[], now = Date.now()): CloudSetup {
  if (account === 'unsupported') return { kind: 'unavailable' };
  if (account !== 'available') return { kind: 'signedOut', account };
  const recent = macs.filter((mac) => now - mac.seenAt < STALE_MAC_MS).sort((a, b) => b.seenAt - a.seenAt);
  const allowed = recent.filter((mac) => mac.allowsPhones);
  if (allowed.length === 1) return { kind: 'one', mac: allowed[0] };
  if (allowed.length > 1) return { kind: 'choose', macs: allowed };
  return recent.length > 0 ? { kind: 'notAllowed', macs: recent } : { kind: 'none' };
}

/** Whether Set Up connects without asking: one Mac, and the person didn't just tell this iPhone to forget one. */
export function connectsAtOnce(setup: CloudSetup, forgotten: boolean): setup is { kind: 'one'; mac: CloudMac } {
  return setup.kind === 'one' && !forgotten;
}

/** Looks in the person's iCloud for the Macs with Hench. */
export async function findCloudMacs(): Promise<CloudSetup> {
  const account = await cloud.account();
  if (account !== 'available') return cloudSetup(account, []);
  if (!(await cloud.start())) return { kind: 'unavailable' };
  await new Promise<void>((resolve) => {
    const timer = setTimeout(resolve, LOOK_MS);
    cloud
      .fetchNow()
      .catch(() => undefined)
      .finally(() => {
        clearTimeout(timer);
        resolve();
      });
  });
  return cloudSetup(account, cloud.macs());
}
