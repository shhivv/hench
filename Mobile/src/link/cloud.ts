import HenchCloud, {
  type AccountStatus,
  type CloudRecord,
  type RecordsChanged,
  type SharedItem,
  type SyncedType,
} from '../../modules/hench-cloud';
import type { CloudMacInfo, Event } from './protocol';

export type { CloudRecord } from '../../modules/hench-cloud';

/**
 * Hench Cloud (docs/hench-cloud.md): the phone's copy of the person's `Hench` zone in their private iCloud database,
 * mirrored here from the native side (which syncs it and keeps it on disk), and the records the phone writes. Everything
 * through iCloud reads from this copy, so it works offline and while the Mac sleeps.
 */

/** `Connection.host` for a connection through iCloud. */
export const CLOUD_HOST = 'icloud';
/** A Mac renews its record every 5 minutes while Hench runs; older than this, it is asleep or offline. */
export const MAC_AWAY_AFTER_MS = 12 * 60_000;

/** The iCloud account, or `unsupported` where this build has no iCloud. */
export type CloudAccount = AccountStatus | 'unsupported';

/** A Mac in the person's iCloud: its record's info and when it was last seen. */
export type CloudMac = CloudMacInfo & { seenAt: number };

export type CloudChange =
  | ({ kind: 'records' } & RecordsChanged)
  | { kind: 'reset' }
  | { kind: 'account'; status: AccountStatus }
  | { kind: 'commandFailed'; name: string; message: string };

export function parseJSON<T>(value: unknown): T | null {
  if (typeof value !== 'string') return null;
  try {
    return JSON.parse(value) as T;
  } catch {
    return null;
  }
}

/** The Mac a `Mac` record describes, or null when its info can't be read. */
export function cloudMacFrom(record: CloudRecord): CloudMac | null {
  if (record.type !== 'Mac') return null;
  const info = parseJSON<CloudMacInfo>(record.fields.info);
  if (!info || typeof info.id !== 'string' || !info.id) return null;
  const seenAt = record.fields.seenAt;
  return {
    ...info,
    name: typeof info.name === 'string' && info.name.trim() ? info.name : 'Mac',
    allowsPhones: info.allowsPhones !== false,
    seenAt: typeof seenAt === 'number' ? seenAt : 0,
  };
}

/** True when the Mac hasn't renewed its record for a while: asleep, offline, or Hench isn't open on it. */
export function isAway(mac: Pick<CloudMac, 'seenAt'>, now = Date.now()): boolean {
  return now - mac.seenAt > MAC_AWAY_AFTER_MS;
}

class CloudCopy {
  private records = new Map<string, CloudRecord>();
  private listeners = new Set<(change: CloudChange) => void>();
  private listening = false;
  private starting: Promise<boolean> | null = null;
  private fetching: Promise<void> | null = null;

  /** False where this build has no iCloud (then nothing here does anything). */
  get supported(): boolean {
    return HenchCloud !== null;
  }

  async account(): Promise<CloudAccount> {
    if (!HenchCloud) return 'unsupported';
    try {
      return await HenchCloud.accountStatus();
    } catch {
      return 'couldNotDetermine';
    }
  }

  /** Starts syncing and loads the copy kept on the phone (once). False when iCloud can't be used in this build. */
  start(): Promise<boolean> {
    if (!this.starting) {
      this.starting = this.load().catch(() => {
        this.starting = null;
        return false;
      });
    }
    return this.starting;
  }

  /** Fetches from iCloud now; a fetch on its way is joined. */
  fetchNow(): Promise<void> {
    if (!HenchCloud) return Promise.resolve();
    if (!this.fetching) {
      this.fetching = HenchCloud.fetchNow().finally(() => {
        this.fetching = null;
      });
    }
    return this.fetching;
  }

  subscribe(listener: (change: CloudChange) => void): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  /** Every Mac in the person's iCloud, most recently seen first. */
  macs(): CloudMac[] {
    const out: CloudMac[] = [];
    for (const record of this.records.values()) {
      const mac = cloudMacFrom(record);
      if (mac) out.push(mac);
    }
    return out.sort((a, b) => b.seenAt - a.seenAt);
  }

  mac(id: string): CloudMac | null {
    const record = this.records.get(`mac.${id}`);
    return record ? cloudMacFrom(record) : null;
  }

  /** One Mac's records of one type. */
  recordsOf(macId: string, type: SyncedType): CloudRecord[] {
    const prefix = `${type.toLowerCase()}.${macId}.`;
    const out: CloudRecord[] = [];
    for (const record of this.records.values()) {
      if (record.type === type && (record.fields.mac === macId || record.name.startsWith(prefix))) out.push(record);
    }
    return out;
  }

  record(name: string): CloudRecord | undefined {
    return this.records.get(name);
  }

  saveCommand(macId: string, deviceId: string, uuid: string, json: string): Promise<void> {
    if (!HenchCloud) return Promise.reject(new Error('iCloud isn’t available.'));
    return HenchCloud.saveCommand(macId, deviceId, uuid, json);
  }

  /** A `sign_in.respond` command: held in memory only until it's sent, never on this phone's disk. */
  sendSignIn(macId: string, deviceId: string, uuid: string, json: string): Promise<void> {
    if (!HenchCloud) return Promise.reject(new Error('iCloud isn’t available.'));
    return HenchCloud.sendSignIn(macId, deviceId, uuid, json);
  }

  cancelCommand(name: string): Promise<void> {
    return HenchCloud ? HenchCloud.cancelCommand(name) : Promise.resolve();
  }

  /** A reply this phone has read: gone from the copy at once, and from iCloud soon after. */
  deleteReply(name: string): Promise<void> {
    this.records.delete(name);
    return HenchCloud ? HenchCloud.deleteReply(name) : Promise.resolve();
  }

  /** A record this phone is done with that someone else deletes (an `Action`): gone from the copy, kept in iCloud. */
  forget(name: string): Promise<void> {
    this.records.delete(name);
    return HenchCloud ? HenchCloud.forget(name) : Promise.resolve();
  }

  saveDevice(id: string, info: object): Promise<void> {
    return HenchCloud ? HenchCloud.saveDevice(id, JSON.stringify(info)) : Promise.resolve();
  }

  /**
   * Tells the share extension which Mac to send to (none: null), and whether iCloud reaches it, so it sends at once
   * (docs/hench-cloud.md, "Sharing to Hench").
   */
  setShareTarget(target: { mac: string; device: string; name: string; cloud: boolean } | null) {
    try {
      HenchCloud?.setShareTarget(target?.mac ?? null, target?.device ?? null, target?.name ?? null, target?.cloud ?? false);
    } catch {
      // A build without the share extension.
    }
  }

  /** What was shared to Hench that the extension couldn't send itself, oldest first. */
  sharedItems(): SharedItem[] {
    try {
      return HenchCloud?.sharedItems() ?? [];
    } catch {
      return [];
    }
  }

  /**
   * Main-thread events for the Live Activity showing work on the computer (docs/hench-cloud.md, "Live Activity"):
   * pushed now with the app in front (`live`: only then does one start), or the thread read again.
   */
  liveEvents(macId: string, events: Event[], live: boolean) {
    if (events.length === 0) return;
    try {
      HenchCloud?.liveEvents(macId, JSON.stringify(events), live);
    } catch {
      // A build without Live Activities.
    }
  }

  endLiveWork() {
    try {
      HenchCloud?.endLiveWork();
    } catch {
      // Nothing showing.
    }
  }

  /** What the computer runs now, from its status: a Live Activity for any other task is over. */
  settleLiveWork(running: string | null) {
    try {
      HenchCloud?.settleLiveWork(running);
    } catch {
      // A build without Live Activities.
    }
  }

  removeShared(id: string) {
    try {
      HenchCloud?.removeShared(id);
    } catch {
      // Gone already.
    }
  }

  private async load(): Promise<boolean> {
    const native = HenchCloud;
    if (!native) return false;
    if (!this.listening) {
      this.listening = true;
      native.addListener('onChanges', (change) => this.apply(change));
      native.addListener('onReset', () => {
        this.records.clear();
        this.emit({ kind: 'reset' });
      });
      native.addListener('onAccountChange', ({ status }) => this.emit({ kind: 'account', status }));
      native.addListener('onCommandFailed', ({ name, message }) => this.emit({ kind: 'commandFailed', name, message }));
    }
    await native.start();
    for (const record of await native.records(null)) {
      // A change that arrived while the copy loaded is newer.
      if (!this.records.has(record.name)) this.records.set(record.name, record);
    }
    return true;
  }

  private apply(change: RecordsChanged) {
    for (const record of change.changed) this.records.set(record.name, record);
    for (const { name } of change.deleted) this.records.delete(name);
    this.emit({ kind: 'records', ...change });
  }

  private emit(change: CloudChange) {
    for (const listener of [...this.listeners]) listener(change);
  }
}

export const cloud = new CloudCopy();
