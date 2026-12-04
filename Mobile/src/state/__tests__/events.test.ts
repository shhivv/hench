import type { Event, StepEvent, ThreadSummary } from '@/link/protocol';

import { applyEvent, mergeSnapshot, repliesLabel, repliesTo, replyCount, sortThreads, summarize } from '../events';

const step = (id: string, seq: number, status: StepEvent['status'], title = id): StepEvent => ({
  id,
  seq,
  at: 1000 + seq,
  task_id: 't1',
  kind: 'step',
  tool: 'click',
  title,
  status,
});

describe('applyEvent', () => {
  it('appends an event with a new id', () => {
    const list = applyEvent([step('a', 1, 'done')], step('b', 2, 'running'));
    expect(list.map((event) => event.id)).toEqual(['a', 'b']);
  });

  it('replaces an event in place when the same id arrives with a higher seq', () => {
    const list: Event[] = [step('a', 1, 'running'), step('b', 2, 'running')];
    const next = applyEvent(list, step('a', 3, 'done'));
    expect(next.map((event) => event.id)).toEqual(['a', 'b']);
    expect((next[0] as StepEvent).status).toBe('done');
  });

  it('ignores a stale or repeated copy', () => {
    const list: Event[] = [step('a', 5, 'done')];
    expect(applyEvent(list, step('a', 4, 'running'))).toBe(list);
    expect(applyEvent(list, step('a', 5, 'running'))).toBe(list);
  });

  it('streams assistant text by replacing the same id', () => {
    let list: readonly Event[] = [];
    ['Opening', 'Opening Mail', 'Opening Mail now.'].forEach((text, index) => {
      list = applyEvent(list, { id: 'm', seq: index + 1, at: 1, kind: 'assistant', text, streaming: index < 2 });
    });
    expect(list).toHaveLength(1);
    expect(list[0]).toMatchObject({ text: 'Opening Mail now.', streaming: false });
  });
});

describe('mergeSnapshot', () => {
  it('takes the snapshot order, keeps newer local copies, and keeps events that arrived after it', () => {
    const local: Event[] = [step('a', 1, 'running'), step('b', 6, 'done'), step('late', 9, 'running')];
    const snapshot: Event[] = [step('a', 4, 'done'), step('b', 5, 'running'), step('c', 7, 'done')];
    const merged = mergeSnapshot(local, snapshot);
    expect(merged.map((event) => [event.id, event.seq])).toEqual([
      ['a', 4],
      ['b', 6],
      ['c', 7],
      ['late', 9],
    ]);
  });

  it('drops local events the snapshot no longer has when they are older than it', () => {
    const merged = mergeSnapshot([step('gone', 1, 'done')], [step('a', 3, 'done')]);
    expect(merged.map((event) => event.id)).toEqual(['a']);
  });
});

describe('summarize', () => {
  const summary: ThreadSummary = {
    id: 'th',
    title: 'Email Sam',
    created_at: 1,
    updated_at: 10,
    status: 'idle',
    preview: '',
    kind: 'side',
  };

  it('reads "Photo" for a photo sent without words', () => {
    const photo = summarize(summary, {
      id: 'p',
      seq: 1,
      at: 20,
      kind: 'user',
      text: '',
      images: [{ id: 'photo-aaaa1111', width: 1568, height: 1176 }],
    });
    expect(photo.preview).toBe('Photo');
  });

  it('follows the task status and the latest words', () => {
    const running = summarize(summary, {
      id: 'task',
      seq: 1,
      at: 20,
      kind: 'task',
      status: 'running',
      started_at: 20,
    });
    expect(running).toMatchObject({ status: 'running', updated_at: 20 });
    const said = summarize(running, { id: 'm', seq: 2, at: 30, kind: 'assistant', text: 'Sent.', streaming: false });
    expect(said).toMatchObject({ preview: 'Sent.', updated_at: 30 });
    const failed = summarize(said, {
      id: 'task',
      seq: 3,
      at: 40,
      kind: 'task',
      status: 'failed',
      started_at: 20,
      ended_at: 40,
    });
    expect(failed.status).toBe('failed');
  });
});

describe('threads', () => {
  const thread = (id: string, updated_at: number, extra: Partial<ThreadSummary> = {}): ThreadSummary => ({
    id,
    title: id,
    created_at: 0,
    updated_at,
    status: 'idle',
    preview: '',
    kind: id === 'main' ? 'main' : 'side',
    ...extra,
  });

  it('keeps the main thread first, then side threads newest first', () => {
    const sorted = sortThreads([thread('a', 5), thread('main', 1), thread('b', 9)]);
    expect(sorted.map((t) => t.id)).toEqual(['main', 'b', 'a']);
  });

  const message = (id: string, kind: 'user' | 'assistant' | 'branch', text = id): Event =>
    kind === 'branch'
      ? { id, seq: 1, at: 1, kind, text, role: 'user', from: { thread_id: 'main', event_id: 'm1' } }
      : kind === 'user'
        ? { id, seq: 1, at: 1, kind, text }
        : { id, seq: 1, at: 1, kind, text, streaming: false };

  it('counts the messages in a reply thread, not the message it quotes', () => {
    const events = [
      message('b', 'branch'),
      message('u', 'user'),
      message('a', 'assistant'),
      message('e', 'assistant', ' '),
    ];
    expect(replyCount(events)).toBe(2);
  });

  it('counts the replies to each message, across the threads that branched from it', () => {
    const threads = [
      thread('main', 1),
      thread('a', 2, { parent: { thread_id: 'main', event_id: 'm1' } }),
      thread('b', 3, { parent: { thread_id: 'main', event_id: 'm1' } }),
      thread('c', 4, { parent: { thread_id: 'main', event_id: 'm2' } }),
      thread('d', 5, { parent: { thread_id: 'a', event_id: 'x' } }),
    ];
    const events = {
      a: [message('a0', 'branch'), message('a1', 'user'), message('a2', 'assistant')],
      b: [message('b0', 'branch'), message('b1', 'user')],
      c: [message('c0', 'branch'), message('c1', 'user')],
    };
    expect(repliesTo(threads, 'main', events, { a: true, b: true, c: true })).toEqual({
      m1: { threadIds: ['a', 'b'], count: 3 },
      m2: { threadIds: ['c'], count: 1 },
    });
    // Until each thread is loaded, the count isn't known.
    expect(repliesTo(threads, 'main', events, { a: true, c: true }).m1.count).toBeNull();
    expect(repliesTo(threads, 'a', {}, {})).toEqual({ x: { threadIds: ['d'], count: null } });
  });

  it('labels replies as Messages does', () => {
    expect([repliesLabel(1), repliesLabel(4), repliesLabel(null)]).toEqual(['1 Reply', '4 Replies', 'Replies']);
  });
});
