import { useEffect, useMemo, useState } from 'react';

import { CLOUD_HOST, isAway } from '@/link/cloud';

import { foldThread, holdDelivered, type ChatItem } from './fold';
import { selectPendingApprovals, useLink, type OutboxMessage, type PendingApproval } from './store';

const NO_EVENTS: readonly never[] = [];
const NO_MESSAGES: readonly OutboxMessage[] = [];

/**
 * What a thread's chat shows. Items that didn't change keep their identity from one fold to the next, so only the
 * bubble that is streaming (or the work that moved) renders again.
 */
export function useChatItems(threadId: string): ChatItem[] {
  const events = useLink((state) => state.events[threadId] ?? NO_EVENTS);
  const outbox = useLink((state) => state.outbox[threadId] ?? NO_MESSAGES);
  const [stabilize] = useState(stabilizer);
  const folded = useMemo(() => stabilize(foldThread(events, outbox)), [events, outbox, stabilize]);
  return useDeliveredBeat(folded);
}

/** "Delivered", then "Read": holds a just-sent message's receipt at "Delivered" for a beat (`holdDelivered`). */
function useDeliveredBeat(items: ChatItem[]): ChatItem[] {
  const deliveredAt = useLink((state) => state.deliveredAt);
  const [released, setReleased] = useState<ReadonlySet<string>>(() => new Set());
  const shown = useMemo(() => holdDelivered(items, deliveredAt, released), [items, deliveredAt, released]);
  const key = shown.held?.key;
  const until = shown.held?.until;
  useEffect(() => {
    if (key === undefined || until === undefined) return;
    const timer = setTimeout(() => setReleased((before) => new Set(before).add(key)), Math.max(0, until - Date.now()));
    return () => clearTimeout(timer);
  }, [key, until]);
  return shown.items;
}

/** Keeps the identity of items that didn't change since the last fold. */
function stabilizer(): (items: ChatItem[]) => ChatItem[] {
  let previous = new Map<string, ChatItem>();
  return (items) => {
    const stable = items.map((item) => {
      const before = previous.get(item.key);
      return before && sameItem(before, item) ? before : item;
    });
    previous = new Map(stable.map((item) => [item.key, item]));
    return stable;
  };
}

function sameItem(a: ChatItem, b: ChatItem): boolean {
  if (a.type !== b.type) return false;
  if (a.type === 'work' && b.type === 'work') return a.version === b.version && a.position === b.position;
  if (a.type === 'web' && b.type === 'web') return a.version === b.version;
  if (a.type === 'memory' && b.type === 'memory') {
    return a.state === b.state && a.at === b.at && a.files.join('\n') === b.files.join('\n');
  }
  const keys = Object.keys(a) as (keyof ChatItem)[];
  if (keys.length !== Object.keys(b).length) return false;
  return keys.every((key) => a[key] === b[key]);
}

export function usePendingApprovals(): PendingApproval[] {
  const events = useLink((state) => state.events);
  const answered = useLink((state) => state.answered);
  return useMemo(() => selectPendingApprovals({ events, answered }), [events, answered]);
}

/** The current time, re-read every `intervalMs` while `active`. */
export function useNow(intervalMs = 1000, active = true): number {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (!active) return;
    const tick = () => setNow(Date.now());
    const first = setTimeout(tick, 0);
    const timer = setInterval(tick, intervalMs);
    return () => {
      clearTimeout(first);
      clearInterval(timer);
    };
  }, [intervalMs, active]);
  return now;
}

/**
 * Something keeps Hench from answering: this iPhone was removed, Hench is offline, or it can't think. (A permission Hench
 * lacks on the Mac only matters when it uses the computer: the computer's screen shows it, and the chat when it's needed.)
 */
export type Attention =
  | { kind: 'offline'; message: string }
  | { kind: 'revoked'; message: string }
  | { kind: 'planner'; message: string };

/** Why the chat is offline, and what still works. */
export const OFFLINE_NOTE = 'You can type, and send once it’s back.';

export function useAttention(): Attention | null {
  const phase = useLink((state) => state.phase);
  const lastError = useLink((state) => state.lastError);
  const status = useLink((state) => state.status);
  const macName = useLink((state) => state.mac?.name ?? 'your computer');
  const away = useMacAway();

  if (phase === 'revoked') {
    return {
      kind: 'revoked',
      message: `${macName} no longer accepts this iPhone. Set up Hench again to keep texting it.`,
    };
  }
  if (phase === 'offline') {
    return { kind: 'offline', message: `${lastError ?? `Hench can’t reach ${macName}.`} ${OFFLINE_NOTE}` };
  }
  if (phase === 'online' && away) {
    return { kind: 'offline', message: `${macName} seems to be asleep or offline. Hench gets your messages once it’s back.` };
  }
  if (phase !== 'online' || !status) return null;
  if (!status.planner.available || !status.planner.signed_in) {
    return {
      kind: 'planner',
      message:
        status.planner.detail ??
        (status.planner.available
          ? 'Claude Code is signed out on your computer. Sign in to it there so Hench can answer.'
          : 'Claude Code isn’t set up on your computer, so Hench can’t answer yet.'),
    };
  }
  return null;
}

/**
 * Through iCloud, the Mac hasn't renewed its record for a while: asleep, offline, or Hench isn't open on it. (On the
 * local network a Mac that's away is simply not connected.)
 */
export function useMacAway(): boolean {
  const seenAt = useLink((state) => state.seenAt);
  const now = useNow(60_000, seenAt !== null);
  return seenAt !== null && isAway({ seenAt }, now);
}

/** The picture of the window being worked in is live on the local network; through iCloud, a screenshot every few seconds. */
export function useLivePicture(): boolean {
  return useLink((state) => state.host !== CLOUD_HOST);
}

export const PERMISSION_NAMES = {
  accessibility: 'Accessibility',
  screen_recording: 'Screen Recording',
  input_monitoring: 'Input Monitoring',
} as const;

/** The permissions Hench lacks on the Mac to use it, by name; empty when it has them all (or isn't connected). */
export function useMissingPermissions(): string[] {
  const permissions = useLink((state) => state.status?.permissions);
  return useMemo(
    () =>
      permissions
        ? (Object.keys(PERMISSION_NAMES) as (keyof typeof PERMISSION_NAMES)[])
            .filter((key) => !permissions[key])
            .map((key) => PERMISSION_NAMES[key])
        : [],
    [permissions],
  );
}
