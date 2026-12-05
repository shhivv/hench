import { NativeModule, requireOptionalNativeModule } from 'expo';

import type {
  AccountStatus,
  HenchCloudModuleEvents,
  CloudRecord,
  NotificationStatus,
  OpenedNotification,
  SharedItem,
} from './HenchCloud.types';

declare class HenchCloudModule extends NativeModule<HenchCloudModuleEvents> {
  accountStatus(): Promise<AccountStatus>;
  /** Starts syncing the private database's `Hench` zone (once): it fetches at once, and on every push. */
  start(): Promise<void>;
  stop(): void;
  /** The `Mac` records in the copy. */
  macs(): Promise<CloudRecord[]>;
  /** The copy of one Mac (with every `Mac` record), or of every Mac with `null`. */
  records(mac: string | null): Promise<CloudRecord[]>;
  fetchNow(): Promise<void>;
  /** The Mac the share extension sends to (`mac` null: none), and whether iCloud reaches it. */
  setShareTarget(mac: string | null, device: string | null, name: string | null, cloud: boolean): void;
  /** Shares waiting for the app to send them (the share extension couldn't), oldest first. */
  sharedItems(): SharedItem[];
  /** Forgets a share once it's taken. */
  removeShared(id: string): void;
  /** Main-thread events (a JSON array) for the Live Activity; `live`: pushed now, with the app in front. */
  liveEvents(mac: string, json: string, live: boolean): void;
  /** Ends every Live Activity. */
  endLiveWork(): void;
  /** The task running on the computer now (`null`: none): other tasks' Live Activities end. */
  settleLiveWork(running: string | null): void;
  /** Saves `command.<mac>.<uuid>` with `json` (encrypted) and sends it at once. */
  saveCommand(mac: string, device: string, uuid: string, json: string): Promise<void>;
  /**
   * Sends `command.<mac>.<uuid>` carrying what the person entered to sign in: `json` encrypted, held in memory only
   * (never on disk) until it's sent, and dropped after 2 minutes. Rejects when it can't be sent now.
   */
  sendSignIn(mac: string, device: string, uuid: string, json: string): Promise<void>;
  /** Takes back a command the Mac hasn't handled: dropped when unsent, deleted otherwise. */
  cancelCommand(name: string): Promise<void>;
  deleteReply(name: string): Promise<void>;
  /** Drops a record from the copy only (an `Action` this phone has taken; the Mac deletes it in iCloud). */
  forget(name: string): Promise<void>;
  /** Saves `device.<id>` with `info` (encrypted JSON) and `seenAt` now. */
  saveDevice(id: string, info: string): Promise<void>;
  notificationStatus(): Promise<NotificationStatus>;
  /** Asks to show notifications (iOS asks once) and registers for them when allowed. */
  requestNotifications(): Promise<NotificationStatus>;
  /** Saves the `Alert` subscription (fires on creation; the extension puts the words in). */
  subscribeToAlerts(): Promise<void>;
  /** The thread on screen, whose notifications don't show while the app is in front. */
  setVisibleThread(thread: string | null): void;
  /** The notification whose tap opened the app, once. */
  takeOpenedNotification(): OpenedNotification | null;
}

/** Null where the native side isn't built in (an older build, tests): iCloud is then unavailable. */
export default requireOptionalNativeModule<HenchCloudModule>('HenchCloud');
