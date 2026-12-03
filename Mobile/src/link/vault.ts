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
   * Found in the person's iCloud (docs/aero-cloud.md) rather than by a QR code: reachable through iCloud, and on the
   * local network once `device.link` gave this iPhone a credential there (until then, no token and no hosts).
   */
  icloud?: boolean;
  /** The id the Mac knows this iPhone by on the local network, when `device.link` gave one other than `deviceId()`. */
  device_id?: string;
};

const KEYS = {
  deviceId: 'aero.device_id',
  mac: 'aero.mac',
  token: 'aero.device_token',
  relay: 'aero.relay',
} as const;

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

/** Forgets the Mac, the token and the relay details. The device id stays: it belongs to this install. */
export async function forgetPairing() {
  await Promise.all([
    SecureStore.deleteItemAsync(KEYS.token, OPTIONS),
    SecureStore.deleteItemAsync(KEYS.mac, OPTIONS),
    SecureStore.deleteItemAsync(KEYS.relay, OPTIONS),
  ]);
}

/**
 * How to reach the paired Mac through the relay: its URL, the Mac's end-to-end key (pinned), and the credential the Mac
 * issued this iPhone for the relay. Every `pair` and `hello` result refreshes it.
 */
export type RelayRecord = { mac_id: string; url: string; key: string; credential: string };

export async function loadRelay(macId: string): Promise<RelayRecord | null> {
  const text = await SecureStore.getItemAsync(KEYS.relay, OPTIONS);
  if (!text) return null;
  try {
    const record = JSON.parse(text) as RelayRecord;
    return record.mac_id === macId && record.url && record.key && record.credential ? record : null;
  } catch {
    return null;
  }
}

export async function saveRelay(record: RelayRecord) {
  await SecureStore.setItemAsync(KEYS.relay, JSON.stringify(record), OPTIONS);
}
