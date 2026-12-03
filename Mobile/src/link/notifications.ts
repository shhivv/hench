import AeroCloud, { type OpenedNotification } from '../../modules/aero-cloud';

export type { OpenedNotification } from '../../modules/aero-cloud';

/**
 * Notifications from Aero (docs/aero-cloud.md): the Mac writes an `Alert` when the person should hear from Aero, and
 * iCloud pushes it here through a subscription. Permission is asked after the first conversation, not at launch.
 */

let asked = false;

/** After the person's first exchange with Aero: asks to show notifications (iOS asks once), then subscribes. */
export async function askForNotifications() {
  if (!AeroCloud || asked) return;
  asked = true;
  try {
    const status = await AeroCloud.notificationStatus();
    if (status === 'denied') return;
    const now = status === 'granted' ? status : await AeroCloud.requestNotifications();
    if (now === 'granted') await AeroCloud.subscribeToAlerts();
  } catch {
    // Not signed in to iCloud, or offline: asked again next launch.
    asked = false;
  }
}

/** At launch: when notifications are allowed, makes sure the subscription is there (a new iCloud account, say). */
export async function keepNotificationsCurrent() {
  if (!AeroCloud) return;
  try {
    if ((await AeroCloud.notificationStatus()) !== 'granted') return;
    asked = true;
    await AeroCloud.subscribeToAlerts();
  } catch {
    // Tried again next launch.
  }
}

let visible: string | null = null;

/** A screen shows `threadId`: its notifications don't show while the app is in front. Returns the matching `hide`. */
export function showingThread(threadId: string): () => void {
  visible = threadId;
  AeroCloud?.setVisibleThread(threadId);
  return () => {
    if (visible !== threadId) return;
    visible = null;
    AeroCloud?.setVisibleThread(null);
  };
}

/** Calls `handler` for each tapped notification, the one that launched the app included. */
export function onNotificationOpened(handler: (opened: OpenedNotification) => void): () => void {
  if (!AeroCloud) return () => {};
  const subscription = AeroCloud.addListener('onOpenNotification', handler);
  const launched = AeroCloud.takeOpenedNotification();
  if (launched) handler(launched);
  return () => subscription.remove();
}
