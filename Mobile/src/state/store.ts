import { create } from 'zustand';

import type { PairingParseResult } from '@/link/pairing';
import type { ApprovalEvent, Event, FramePush, Status, TaskSummary, ThreadSummary } from '@/link/protocol';
import type { MacRecord } from '@/link/vault';
import type { Photo } from './photos';

/**
 * - `booting`: reading the Keychain.
 * - `unpaired`: no Mac yet.
 * - `connecting`: trying the Mac's hosts (first attempt after launch, or right after a drop).
 * - `online`: authenticated.
 * - `offline`: an attempt failed; retrying with backoff.
 * - `revoked`: the Mac refused this iPhone's token (it was removed on the Mac).
 */
export type Phase = 'booting' | 'unpaired' | 'connecting' | 'online' | 'offline' | 'revoked';

/**
 * A message typed on this phone that the Mac hasn't confirmed yet. It shows in the thread at once, and gives way to the
 * Mac's own `user` event (`eventId`) once that has arrived.
 */
export type OutboxMessage = {
  localId: string;
  threadId: string;
  text: string;
  /** Photos with it, kept on this phone until they're sent. */
  images?: Photo[];
  at: number;
  state: 'sending' | 'sent' | 'failed';
  /** The Mac's `user` event, once `message.send` answered. */
  eventId?: string;
  /** Why it wasn't delivered, fit to show. */
  error?: string;
};

/** A request to show one item of a thread (a task, from the computer's history), consumed by the screen showing it. */
export type FocusRequest = { threadId: string; key: string; nonce: number };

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
  /** Work on the Mac, newest first: `tasks.list`, kept current by events. */
  tasks: readonly TaskSummary[];
  tasksLoaded: boolean;
  /** Each thread's events, in order of first appearance. */
  events: Record<string, readonly Event[]>;
  /** Threads whose `thread.get` has answered at least once since launch. */
  loaded: Record<string, true>;
  /** Messages on their way to the Mac, per thread. */
  outbox: Record<string, readonly OutboxMessage[]>;
  /** When each message of yours came back from the Mac live (this phone's clock): "Delivered" shows from then. */
  deliveredAt: Record<string, number>;
  /** Newest frame per task. */
  frames: Record<string, FramePush>;
  /** Approvals this phone already answered (or gave up on), so the sheet moves on before the Mac's update arrives. */
  answered: Record<string, true>;
  /** A pairing link that arrived by deep link, waiting on the Connect screen. */
  offer: { result: PairingParseResult; receivedAt: number } | null;
  /** Mac clock minus this phone's clock, from `ping`. Used for approval countdowns. */
  clockOffset: number;
  focus: FocusRequest | null;
  /** Through iCloud: when the Mac last renewed its record there (long ago: it's asleep or offline). */
  seenAt: number | null;
  /** This iPhone was set to forget its Mac in this session: Set Up doesn't connect to one on its own again. */
  forgotten: boolean;
};

export const initialData = {
  host: null,
  lastError: null,
  status: null,
  threads: [],
  threadsLoaded: false,
  tasks: [],
  tasksLoaded: false,
  events: {},
  loaded: {},
  outbox: {},
  deliveredAt: {},
  frames: {},
  answered: {},
  clockOffset: 0,
  focus: null,
  seenAt: null,
} satisfies Partial<LinkState>;

export const useLink = create<LinkState>(() => ({
  phase: 'booting',
  mac: null,
  offer: null,
  forgotten: false,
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
