import HenchCloud, { type OpenedNotification } from '../../modules/hench-cloud';

export type { OpenedNotification } from '../../modules/hench-cloud';

/**
 * Notifications from Hench (docs/hench-cloud.md): the Mac writes an `Alert` when the person should hear from Hench, and
 * iCloud pushes it here through a subscription. Permission is asked after the first conversation, not at launch.
 */

let asked = false;

/** After the person's first exchange with Hench: asks to show notifications (iOS asks once), then subscribes. */
export async function askForNotifications() {
  if (!HenchCloud || asked) return;
  asked = true;
  try {
    const status = await HenchCloud.notificationStatus();
    if (status === 'denied') return;
    const now = status === 'granted' ? status : await HenchCloud.requestNotifications();
    if (now === 'granted') await HenchCloud.subscribeToAlerts();
  } catch {
    // Not signed in to iCloud, or offline: asked again next launch.
    asked = false;
  }
}

/** At launch: when notifications are allowed, makes sure the subscription is there (a new iCloud account, say). */
export async function keepNotificationsCurrent() {
  if (!HenchCloud) return;
  try {
    if ((await HenchCloud.notificationStatus()) !== 'granted') return;
    asked = true;
    await HenchCloud.subscribeToAlerts();
  } catch {
    // Tried again next launch.
  }
}

let visible: string | null = null;

/** A screen shows `threadId`: its notifications don't show while the app is in front. Returns the matching `hide`. */
export function showingThread(threadId: string): () => void {
  visible = threadId;
  HenchCloud?.setVisibleThread(threadId);
  return () => {
    if (visible !== threadId) return;
    visible = null;
    HenchCloud?.setVisibleThread(null);
  };
}

/** Calls `handler` for each tapped notification, the one that launched the app included. */
export function onNotificationOpened(handler: (opened: OpenedNotification) => void): () => void {
  if (!HenchCloud) return () => {};
  const subscription = HenchCloud.addListener('onOpenNotification', handler);
  const launched = HenchCloud.takeOpenedNotification();
  if (launched) handler(launched);
  return () => subscription.remove();
}
