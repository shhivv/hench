import { MAIN_THREAD_ID, type Event, type ThreadStatus, type ThreadSummary } from '@/link/protocol';

/**
 * Applies one event to a thread's list. An event whose `id` was seen replaces the earlier one in place when its `seq`
 * is higher (steps, approvals, tasks and streamed text are sent again as they change); a lower or equal `seq` is a
 * stale copy and is ignored. A new `id` is appended. Returns the same array when nothing changed.
 */
export function applyEvent(list: readonly Event[], event: Event): readonly Event[] {
  const index = list.findIndex((existing) => existing.id === event.id);
  if (index < 0) return [...list, event];
  if (list[index].seq >= event.seq) return list;
  const next = list.slice();
  next[index] = event;
  return next;
}

/**
 * Merges a fresh `thread.get` snapshot with what this phone already holds. The snapshot's order wins; for each event
 * the copy with the higher `seq` wins. Events that only this phone has are kept when they are newer than everything
 * in the snapshot (they arrived while the snapshot was on its way); older ones were dropped by the Mac.
 */
export function mergeSnapshot(local: readonly Event[], snapshot: readonly Event[]): readonly Event[] {
  const localById = new Map(local.map((event) => [event.id, event]));
  const snapshotIds = new Set(snapshot.map((event) => event.id));
  const newestSnapshotSeq = snapshot.reduce((max, event) => Math.max(max, event.seq), -Infinity);

  const merged = snapshot.map((event) => {
    const mine = localById.get(event.id);
    return mine && mine.seq > event.seq ? mine : event;
  });
  for (const event of local) {
    if (!snapshotIds.has(event.id) && event.seq > newestSnapshotSeq) merged.push(event);
  }
  return merged;
}

/** Updates a thread's summary from a live event, so lists are right before the next `threads.list`. */
export function summarize(summary: ThreadSummary, event: Event): ThreadSummary {
  let status: ThreadStatus = summary.status;
  let preview = summary.preview;
  if (event.kind === 'task') {
    status = event.status === 'running' ? 'running' : event.status === 'failed' ? 'failed' : 'idle';
  } else if (event.kind === 'user' || event.kind === 'assistant') {
    preview = event.kind === 'user' && !event.text && event.images?.length ? 'Photo' : event.text;
  }
  const updated_at = Math.max(summary.updated_at, event.at);
  if (status === summary.status && preview === summary.preview && updated_at === summary.updated_at) return summary;
  return { ...summary, status, preview, updated_at };
}

export function isMainThread(thread: Pick<ThreadSummary, 'id' | 'kind'>): boolean {
  return thread.kind === 'main' || thread.id === MAIN_THREAD_ID;
}

/** As `threads.list` orders them: the main thread first, then side threads, newest first. */
export function sortThreads(threads: readonly ThreadSummary[]): ThreadSummary[] {
  return threads.slice().sort((a, b) => {
    const main = Number(isMainThread(b)) - Number(isMainThread(a));
    return main !== 0 ? main : b.updated_at - a.updated_at;
  });
}

/** How many messages a reply thread holds: yours and Hench's, not the message it quotes. */
export function replyCount(events: readonly Event[]): number {
  return events.filter((event) => event.kind === 'user' || (event.kind === 'assistant' && event.text.trim() !== ''))
    .length;
}

/** The replies to one message: the threads that branched from it, and how many messages they hold. */
export type Replies = {
  threadIds: string[];
  /** `null` until each of those threads is loaded. */
  count: number | null;
};

/** The replies to each message of a thread that has some: `event_id` → its replies. */
export function repliesTo(
  threads: readonly ThreadSummary[],
  threadId: string,
  events: Readonly<Record<string, readonly Event[]>>,
  loaded: Readonly<Record<string, boolean>>,
): Record<string, Replies> {
  const out: Record<string, Replies> = {};
  for (const thread of threads) {
    const parent = thread.parent;
    if (parent?.thread_id !== threadId) continue;
    const entry = (out[parent.event_id] ??= { threadIds: [], count: 0 });
    entry.threadIds.push(thread.id);
    const list = events[thread.id];
    entry.count = entry.count === null || !loaded[thread.id] || !list ? null : entry.count + replyCount(list);
  }
  return out;
}

/** "1 Reply", "3 Replies"; "Replies" while the count isn't known. */
export function repliesLabel(count: number | null): string {
  if (count === null) return 'Replies';
  return `${count} ${count === 1 ? 'Reply' : 'Replies'}`;
}
