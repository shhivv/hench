import { useEffect, useMemo, useState } from 'react';

import { foldThread, type ThreadItem } from './fold';
import { selectPendingApprovals, useLink, type PendingApproval } from './store';

const NO_EVENTS: readonly never[] = [];

export function useThreadItems(threadId: string): ThreadItem[] {
  const events = useLink((state) => state.events[threadId] ?? NO_EVENTS);
  return useMemo(() => foldThread(events), [events]);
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

/** Something on the Mac needs the user: the first of disconnected, planner unavailable, or a missing permission. */
export type Attention =
  | { kind: 'offline'; message: string }
  | { kind: 'revoked'; message: string }
  | { kind: 'planner'; message: string }
  | { kind: 'permission'; message: string; missing: string[] };

const PERMISSION_NAMES = {
  accessibility: 'Accessibility',
  screen_recording: 'Screen Recording',
  input_monitoring: 'Input Monitoring',
} as const;

export function useAttention(): Attention | null {
  const phase = useLink((state) => state.phase);
  const lastError = useLink((state) => state.lastError);
  const status = useLink((state) => state.status);
  const macName = useLink((state) => state.mac?.name ?? 'your Mac');

  if (phase === 'revoked') {
    return { kind: 'revoked', message: `${macName} no longer accepts this iPhone. Pair again to keep using Aero.` };
  }
  if (phase === 'offline') {
    return { kind: 'offline', message: lastError ?? `Can’t reach ${macName}.` };
  }
  if (phase !== 'online' || !status) return null;
  if (!status.planner.available || !status.planner.signed_in) {
    return {
      kind: 'planner',
      message:
        status.planner.detail ??
        (status.planner.available
          ? 'Claude Code is signed out on your Mac. Sign in to it there to run tasks.'
          : 'Claude Code isn’t set up on your Mac, so Aero can’t plan tasks.'),
    };
  }
  const missing = (Object.keys(PERMISSION_NAMES) as (keyof typeof PERMISSION_NAMES)[])
    .filter((key) => !status.permissions[key])
    .map((key) => PERMISSION_NAMES[key]);
  if (missing.length > 0) {
    const list = missing.length === 1 ? missing[0] : `${missing.slice(0, -1).join(', ')} and ${missing.at(-1)}`;
    return {
      kind: 'permission',
      missing,
      message: `Aero needs ${list} on your Mac. Allow it in System Settings › Privacy & Security.`,
    };
  }
  return null;
}
