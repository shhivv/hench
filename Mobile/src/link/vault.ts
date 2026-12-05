import * as Application from 'expo-application';
import * as Crypto from 'expo-crypto';
import * as Device from 'expo-device';
import * as SecureStore from 'expo-secure-store';

import type { DeviceInfo } from './protocol';

/** The paired Mac, as kept in the iOS Keychain. */
export type MacRecord = {
  id: string;
  name: string;
  hosts: string[];
  port: number;
  fingerprint: string;
  /** The host that last completed a connection; tried first next time. */
  last_host?: string;
  paired_at: number;
  /**
   * Found in the person's iCloud (docs/hench-cloud.md) rather than by a QR code: reachable through iCloud, and on the
   * local network once `device.link` gave this iPhone a credential there (until then, no token and no hosts).
   */
  icloud?: boolean;
  /** The id the Mac knows this iPhone by on the local network, when `device.link` gave one other than `deviceId()`. */
  device_id?: string;
  /** The demo's computer, inside the app (`demo.ts`): never saved, so the app opens to Set Up again. */
  demo?: boolean;
};

const KEYS = {
  deviceId: 'hench.device_id',
  mac: 'hench.mac',
  token: 'hench.device_token',
} as const;

/** The app's name before Hench: earlier versions kept the same keys under it (`aero.mac`). */
const EARLIER = 'aero';

const OPTIONS: SecureStore.SecureStoreOptions = {
  keychainAccessible: SecureStore.WHEN_UNLOCKED_THIS_DEVICE_ONLY,
};

let cachedDeviceId: string | null = null;

/** A UUID made once per install and kept in the Keychain. */
export async function deviceId(): Promise<string> {
  if (cachedDeviceId) return cachedDeviceId;
  let id = await SecureStore.getItemAsync(KEYS.deviceId, OPTIONS);
  if (!id) {
    id = Crypto.randomUUID();
    await SecureStore.setItemAsync(KEYS.deviceId, id, OPTIONS);
  }
  cachedDeviceId = id;
  return id;
}

export function appVersion(): string {
  return Application.nativeApplicationVersion ?? '1.0.0';
}

export async function deviceInfo(): Promise<DeviceInfo> {
  return {
    id: await deviceId(),
    name: Device.deviceName ?? Device.modelName ?? 'iPhone',
    model: Device.modelId ?? Device.modelName ?? 'iPhone',
    os: `${Device.osName ?? 'iOS'} ${Device.osVersion ?? ''}`.trim(),
    app_version: appVersion(),
  };
}

/** The Mac and this iPhone's token for it; no token for a Mac found through iCloud that hasn't given one yet. */
export async function loadPairing(): Promise<{ mac: MacRecord; token: string | null } | null> {
  const [macText, token] = await Promise.all([
    SecureStore.getItemAsync(KEYS.mac, OPTIONS),
    SecureStore.getItemAsync(KEYS.token, OPTIONS),
  ]);
  if (!macText) return null;
  try {
    const mac = JSON.parse(macText) as MacRecord;
    if (!mac.id || !Array.isArray(mac.hosts)) return null;
    if (token && mac.fingerprint) return { mac, token };
    return mac.icloud ? { mac, token: null } : null;
  } catch {
    return null;
  }
}

export async function savePairing(mac: MacRecord, token: string) {
  await SecureStore.setItemAsync(KEYS.token, token, OPTIONS);
  await SecureStore.setItemAsync(KEYS.mac, JSON.stringify(mac), OPTIONS);
}

export async function saveMac(mac: MacRecord) {
  await SecureStore.setItemAsync(KEYS.mac, JSON.stringify(mac), OPTIONS);
}

/** A Mac found through iCloud, without a local-network credential (yet, or any more). */
export async function saveCloudMac(mac: MacRecord) {
  await SecureStore.deleteItemAsync(KEYS.token, OPTIONS);
  await SecureStore.setItemAsync(KEYS.mac, JSON.stringify(mac), OPTIONS);
}

/**
 * Moves what earlier versions kept under the app's earlier name to Hench's keys, once, so this install's id and the
 * pairing carry over; a key Hench already has is kept. Deletes what nothing reads now: the retired relay's key and
 * address. Run it before anything reads the vault.
 */
export async function adoptEarlierKeys() {
  await Promise.all(
    Object.values(KEYS).map(async (key) => {
      const earlier = key.replace(/^hench\./, `${EARLIER}.`);
      const value = await SecureStore.getItemAsync(earlier, OPTIONS);
      if (value === null) return;
      if ((await SecureStore.getItemAsync(key, OPTIONS)) === null) await SecureStore.setItemAsync(key, value, OPTIONS);
      await SecureStore.deleteItemAsync(earlier, OPTIONS);
    }),
  );
  await SecureStore.deleteItemAsync(`${EARLIER}.relay`, OPTIONS).catch(() => undefined);
}

/** Forgets the Mac and the token. The device id stays: it belongs to this install. */
export async function forgetPairing() {
  await Promise.all([
    SecureStore.deleteItemAsync(KEYS.token, OPTIONS),
    SecureStore.deleteItemAsync(KEYS.mac, OPTIONS),
  ]);
}
