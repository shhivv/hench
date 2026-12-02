import { create } from 'zustand';

import type { PairingParseResult } from '@/link/pairing';
import type { ApprovalEvent, Event, FramePush, Status, ThreadSummary } from '@/link/protocol';
import type { MacRecord } from '@/link/vault';

/**
 * - `booting`: reading the Keychain.
 * - `unpaired`: no Mac yet.
 * - `connecting`: trying the Mac's hosts (first attempt after launch, or right after a drop).
 * - `online`: authenticated.
 * - `offline`: an attempt failed; retrying with backoff.
 * - `revoked`: the Mac refused this iPhone's token (it was removed on the Mac).
 */
export type Phase = 'booting' | 'unpaired' | 'connecting' | 'online' | 'offline' | 'revoked';

export type LinkState = {
  phase: Phase;
  mac: MacRecord | null;
  /** The host of the open connection. */
  host: string | null;
  /** Why the last attempt failed, fit to show. */
  lastError: string | null;
  status: Status | null;
  threads: ThreadSummary[];
  threadsLoaded: boolean;
  /** Each thread's events, in order of first appearance. */
  events: Record<string, readonly Event[]>;
  /** Newest frame per task. */
  frames: Record<string, FramePush>;
  /** Approvals this phone already answered (or gave up on), so the sheet moves on before the Mac's update arrives. */
  answered: Record<string, true>;
  /** A pairing link that arrived by deep link, waiting on the Connect screen. */
  offer: { result: PairingParseResult; receivedAt: number } | null;
  /** Mac clock minus this phone's clock, from `ping`. Used for approval countdowns. */
  clockOffset: number;
};

export const initialData = {
  host: null,
  lastError: null,
  status: null,
  threads: [],
  threadsLoaded: false,
  events: {},
  frames: {},
  answered: {},
  clockOffset: 0,
} satisfies Partial<LinkState>;

export const useLink = create<LinkState>(() => ({
  phase: 'booting',
  mac: null,
  offer: null,
  ...initialData,
}));

export type PendingApproval = { threadId: string; event: ApprovalEvent };

/** Every approval still waiting for an answer, oldest first. */
export function selectPendingApprovals(state: Pick<LinkState, 'events' | 'answered'>): PendingApproval[] {
  const pending: PendingApproval[] = [];
  for (const [threadId, events] of Object.entries(state.events)) {
    for (const event of events) {
      if (event.kind === 'approval' && event.status === 'pending' && !state.answered[event.approval_id]) {
        pending.push({ threadId, event });
      }
    }
  }
  return pending.sort((a, b) => a.event.at - b.event.at);
}

/** Mac time now, by this phone's clock and the measured offset. */
export function macNow(): number {
  return Date.now() + useLink.getState().clockOffset;
}
