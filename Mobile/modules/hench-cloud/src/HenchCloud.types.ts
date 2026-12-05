/** The iCloud account on this iPhone, as CloudKit reports it. */
export type AccountStatus = 'available' | 'noAccount' | 'restricted' | 'temporarilyUnavailable' | 'couldNotDetermine';

export type SyncedType = 'Mac' | 'Thread' | 'Event' | 'Reply' | 'Frame' | 'Action';

/**
 * A record of the `Hench` zone as JS sees it (docs/hench-cloud.md): plain and decrypted fields together, dates as
 * milliseconds since 1970, JSON fields as text, and a `Frame`'s `image` as base64 JPEG.
 */
export type CloudRecord = {
  type: SyncedType;
  name: string;
  fields: Record<string, string | number | undefined>;
};

export type RecordsChanged = { changed: CloudRecord[]; deleted: { type: SyncedType; name: string }[] };

export type NotificationStatus = 'granted' | 'denied' | 'undetermined';

/** Something shared to Hench from another app, waiting for the app: what to say, and the photos' files. */
export type SharedItem = { id: string; text: string; photos: string[]; at: number };

/** Where a tapped notification belongs. */
export type OpenedNotification = { thread?: string; event?: string };

export type HenchCloudModuleEvents = {
  /** Records fetched (saved or changed) or deleted. */
  onChanges: (event: RecordsChanged) => void;
  /** The copy was emptied: another iCloud account, or the zone was deleted. */
  onReset: (event: { reason: 'account' | 'zone' }) => void;
  /** iCloud refused a command for good (it will never reach the Mac). */
  onCommandFailed: (event: { name: string; message: string }) => void;
  onAccountChange: (event: { status: AccountStatus }) => void;
  onOpenNotification: (event: OpenedNotification) => void;
};
