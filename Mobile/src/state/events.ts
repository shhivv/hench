import type { Event, ThreadStatus, ThreadSummary } from '@/link/protocol';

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

/** Updates a thread's summary from a live event, so the list on Home is right before the next `threads.list`. */
export function summarize(summary: ThreadSummary, event: Event): ThreadSummary {
  let status: ThreadStatus = summary.status;
  let preview = summary.preview;
  if (event.kind === 'task') {
    status = event.status === 'running' ? 'running' : event.status === 'failed' ? 'failed' : 'idle';
  } else if (event.kind === 'user' || event.kind === 'assistant') {
    preview = event.text;
  }
  const updated_at = Math.max(summary.updated_at, event.at);
  if (status === summary.status && preview === summary.preview && updated_at === summary.updated_at) return summary;
  return { ...summary, status, preview, updated_at };
}

export function sortThreads(threads: readonly ThreadSummary[]): ThreadSummary[] {
  return threads.slice().sort((a, b) => b.updated_at - a.updated_at);
}
