import * as SecureStore from 'expo-secure-store';

/** Where Hench for Mac comes from, and what it does with what it's told. */
export const SITE_URL = 'https://hench-eight.vercel.app';
export const PRIVACY_URL = `${SITE_URL}/privacy`;

const KEY = 'hench.claude_consent';
const OPTIONS: SecureStore.SecureStoreOptions = { keychainAccessible: SecureStore.WHEN_UNLOCKED_THIS_DEVICE_ONLY };

/**
 * Whether they agreed that what they text Hench goes to Claude (Anthropic) to answer them: asked once, in Set Up,
 * before this iPhone connects to a computer. Read at launch, so Set Up knows at once.
 */
let agreed: boolean | null = null;
const loading = SecureStore.getItemAsync(KEY, OPTIONS)
  .then((value) => (agreed = value !== null))
  .catch(() => (agreed = false));

/** What's known now: null while it's still being read. */
export function agreedNow(): boolean | null {
  return agreed;
}

export async function hasAgreed(): Promise<boolean> {
  return agreed ?? (await loading);
}

export async function agree(): Promise<void> {
  agreed = true;
  await SecureStore.setItemAsync(KEY, new Date().toISOString(), OPTIONS).catch(() => undefined);
}

/** Takes it back (Forget This iPhone): Set Up asks again before this iPhone connects to a computer. */
export async function withdraw(): Promise<void> {
  agreed = false;
  await SecureStore.deleteItemAsync(KEY, OPTIONS).catch(() => undefined);
}
