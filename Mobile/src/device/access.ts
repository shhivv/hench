import { useMemo } from 'react';
import { create } from 'zustand';

import HenchDevice, { type Authorization } from '../../modules/hench-device';

export type { Authorization } from '../../modules/hench-device';

/**
 * What Hench may use on this iPhone (docs/hench-device.md): timers and alarms, and the location. Each is asked with
 * Apple's own prompt the first time Hench needs it while the app is in front. Needed while it isn't (Hench can't ask then),
 * it's "wanted": the app offers a one-tap Allow the next time it opens.
 */
export type Capability = 'alarms' | 'location';
export const CAPABILITIES: readonly Capability[] = ['alarms', 'location'];

export type AccessState = {
  alarms: Authorization;
  location: Authorization;
  /** Needed while Hench couldn't ask, oldest first: offered next time the app is in front. */
  wanted: Capability[];
  /** Whether the native side has said yet. */
  loaded: boolean;
};

export const useAccess = create<AccessState>(() => ({
  alarms: 'notDetermined',
  location: 'notDetermined',
  wanted: [],
  loaded: false,
}));

/** Whether Hench may use `capability` now, read from the system each time. */
export async function accessFor(capability: Capability): Promise<Authorization> {
  if (!HenchDevice) return 'unsupported';
  try {
    const status =
      capability === 'alarms' ? await HenchDevice.alarmsAuthorization() : await HenchDevice.locationAuthorization();
    useAccess.setState({ [capability]: status });
    return status;
  } catch {
    return 'unsupported';
  }
}

/** Reads both, and drops anything wanted that's been answered since (in Settings, say). */
export async function refreshAccess(): Promise<AccessState> {
  const [alarms, location] = await Promise.all(CAPABILITIES.map(accessFor));
  const wanted = readWanted().filter((capability) => ({ alarms, location })[capability] === 'notDetermined');
  saveWanted(wanted);
  useAccess.setState({ alarms, location, wanted, loaded: true });
  return useAccess.getState();
}

/** Apple's prompt (iOS asks once; after that the answer is in Settings). Only while the app is in front. */
export async function requestAccess(capability: Capability): Promise<Authorization> {
  if (!HenchDevice) return 'unsupported';
  let status: Authorization;
  try {
    status = capability === 'alarms' ? await HenchDevice.requestAlarms() : await HenchDevice.requestLocation();
  } catch {
    status = await accessFor(capability);
  }
  const wanted = useAccess.getState().wanted.filter((other) => other !== capability);
  saveWanted(wanted);
  useAccess.setState({ [capability]: status, wanted });
  return status;
}

/** Hench needed `capability` but couldn't ask: the app offers Allow next time it's in front. */
export function wantAccess(capability: Capability) {
  const wanted = readWanted();
  if (wanted.includes(capability)) return;
  const next = [...wanted, capability];
  saveWanted(next);
  useAccess.setState({ wanted: next });
}

/** "Not Now" on the offer: it isn't offered again until Hench needs it again. */
export function dismissWanted() {
  saveWanted([]);
  useAccess.setState({ wanted: [] });
}

/** Hench's page in Settings, where what it may use is turned on and off once iOS has asked. */
export function openSettings(): Promise<boolean> {
  return HenchDevice ? HenchDevice.openSettings().catch(() => false) : Promise.resolve(false);
}

function readWanted(): Capability[] {
  try {
    const list = HenchDevice?.wanted() ?? [];
    return CAPABILITIES.filter((capability) => list.includes(capability));
  } catch {
    return useAccess.getState().wanted;
  }
}

function saveWanted(list: Capability[]) {
  try {
    HenchDevice?.setWanted(list);
  } catch {
    // Kept in memory for this launch.
  }
}

// MARK: What the app shows

export type AccessRow = {
  capability: Capability;
  label: string;
  /** How it is, in a word or two. */
  detail: string;
  tone: 'ok' | 'ask' | 'off' | 'none';
  /** What a tap does: Apple's prompt, or Hench's page in Settings. */
  action?: { kind: 'allow' | 'settings'; label: string };
};

const LABELS: Record<Capability, string> = { alarms: 'Timers & Alarms', location: 'Location' };

/** The rows in Hench's details under Access, for this iPhone. */
export function accessRows(state: Pick<AccessState, Capability>, supported = HenchDevice !== null): AccessRow[] {
  return CAPABILITIES.map((capability): AccessRow => {
    const label = LABELS[capability];
    if (!supported) return { capability, label, detail: 'Needs a newer Hench', tone: 'none' };
    switch (state[capability]) {
      case 'authorized':
        return { capability, label, detail: 'Allowed on this iPhone', tone: 'ok' };
      case 'denied':
        return {
          capability,
          label,
          detail: 'Off in Settings',
          tone: 'off',
          action: { kind: 'settings', label: 'Settings' },
        };
      case 'unsupported':
        return { capability, label, detail: 'Needs iOS 26', tone: 'none' };
      default:
        return {
          capability,
          label,
          detail: 'Asks when needed',
          tone: 'ask',
          // Not "Allow": the button before Apple's own question only goes on to it (App Review, 5.1.1).
          action: { kind: 'allow', label: 'Set Up' },
        };
    }
  });
}

export type AllowOffer = { capabilities: Capability[]; title: string; message: string };

/** The one-tap offer in the conversation for what Hench needed while it couldn't ask, or null. */
export function allowOffer(state: Pick<AccessState, Capability | 'wanted'>): AllowOffer | null {
  const capabilities = state.wanted.filter((capability) => state[capability] === 'notDetermined');
  if (capabilities.length === 0) return null;
  const both = capabilities.length > 1;
  const alarms = capabilities.includes('alarms');
  return {
    capabilities,
    title: both
      ? 'Let Hench set timers and use your location?'
      : alarms
        ? 'Let Hench set timers and alarms?'
        : 'Let Hench use your location?',
    message: both
      ? 'Hench needed them while the app was closed, and iOS asks you first. It asks only once.'
      : alarms
        ? 'Hench tried to set one for you while the app was closed, and iOS asks you first. It asks only once.'
        : 'Hench needed to know where you are while the app was closed, and iOS asks you first. It asks only once.',
  };
}

export function useAllowOffer(): AllowOffer | null {
  const alarms = useAccess((state) => state.alarms);
  const location = useAccess((state) => state.location);
  const wanted = useAccess((state) => state.wanted);
  return useMemo(() => allowOffer({ alarms, location, wanted }), [alarms, location, wanted]);
}

/** Allow on the offer: Apple's prompt for each, in turn. */
export async function allowAll(capabilities: readonly Capability[]) {
  for (const capability of capabilities) await requestAccess(capability);
}
