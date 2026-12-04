import { cloud, parseJSON, type CloudRecord } from '@/link/cloud';
import { parseAction } from '@/link/protocol';
import { deviceId } from '@/link/vault';
import { useLink } from '@/state/store';

import { firstTime, isInFront, runAction, withTimeout } from './actions';

/**
 * The Mac's actions for this iPhone through iCloud (docs/hench-device.md): `Action` records (`action.<mac>.<uuid>`,
 * plain `device` and `at`, encrypted `json` = the `action` push), answered with an `action.result` `Command`. They're
 * taken whenever the app runs, connected or not: iCloud wakes it for them in the background too.
 */

/** The Mac stops waiting after 20 seconds (the record stays until its cleanup): an older action isn’t done late. */
export const ACTION_FRESH_MS = 20_000;
/** How long the answer has to reach iCloud before something is opened (the app leaves the front then). */
const SAVE_WAIT_MS = 3_000;

let started: Promise<boolean> | null = null;

/** Starts taking the Mac's actions through iCloud (once), with any already in the copy. False without iCloud. */
export function startCloudActions(): Promise<boolean> {
  if (!started) {
    started = start().then((ok) => {
      if (!ok) started = null;
      return ok;
    });
  }
  return started;
}

async function start(): Promise<boolean> {
  if (!cloud.supported || (await cloud.account()) !== 'available' || !(await cloud.start())) return false;
  cloud.subscribe((change) => {
    if (change.kind !== 'records') return;
    for (const record of change.changed) if (record.type === 'Action') void takeAction(record);
  });
  const mac = useLink.getState().mac;
  if (mac) for (const record of cloud.recordsOf(mac.id, 'Action')) void takeAction(record);
  return true;
}

/**
 * Runs an `Action` meant for this iPhone from its Mac, once, and answers it. It leaves the copy at once, so a relaunch
 * doesn't run it again; the Mac deletes it in iCloud.
 */
export async function takeAction(record: CloudRecord, now = Date.now()): Promise<void> {
  const mac = useLink.getState().mac;
  const prefix = mac ? `action.${mac.id}.` : null;
  if (!mac || !prefix || record.type !== 'Action' || !record.name.startsWith(prefix)) return;
  const device = record.fields.device;
  const mine = [await deviceId().catch(() => null), mac.device_id];
  if (typeof device !== 'string' || !mine.includes(device)) return;
  const action = parseAction(parseJSON(record.fields.json));
  const at = record.fields.at;
  if (!action || (typeof at === 'number' && now - at > ACTION_FRESH_MS)) {
    void cloud.forget(record.name).catch(() => undefined);
    return;
  }
  if (!firstTime(action.id)) return;
  void cloud.forget(record.name).catch(() => undefined);
  const { result, after } = await runAction(action, isInFront());
  await withTimeout(
    cloud.saveCommand(mac.id, device, action.id.toLowerCase(), JSON.stringify(result)),
    SAVE_WAIT_MS,
  ).catch(() => undefined);
  await after?.();
}
