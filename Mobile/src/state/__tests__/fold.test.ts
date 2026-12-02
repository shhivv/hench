import type { Event } from '@/link/protocol';

import { foldThread, formatClock, formatDuration, outcomeTitle, runningTask, summaryLabel, type TaskBlock } from '../fold';

const events: Event[] = [
  { id: 'u1', seq: 1, at: 1000, kind: 'user', text: 'Email Sam that I’m running late' },
  { id: 't1', seq: 2, at: 1001, task_id: 'T1', kind: 'task', status: 'done', started_at: 1000, ended_at: 42_000 },
  { id: 'a1', seq: 3, at: 1002, task_id: 'T1', kind: 'assistant', text: 'Writing it now.', streaming: false },
  { id: 's1', seq: 4, at: 1003, task_id: 'T1', kind: 'step', tool: 'open', title: 'Opening Mail', status: 'done' },
  {
    id: 's2',
    seq: 5,
    at: 1004,
    task_id: 'T1',
    kind: 'step',
    tool: 'click',
    title: 'Clicking “Cc”',
    status: 'failed',
    error: 'The button was not found.',
  },
  {
    id: 'p1',
    seq: 6,
    at: 1005,
    task_id: 'T1',
    kind: 'approval',
    approval_id: 'ap1',
    title: 'Send in Mail?',
    risks: ['send'],
    status: 'approved',
    expires_at: 301_005,
  },
  { id: 's3', seq: 7, at: 1006, task_id: 'T1', kind: 'step', tool: 'click', title: 'Clicking “Send”', status: 'done' },
  { id: 'a2', seq: 8, at: 1007, task_id: 'T1', kind: 'assistant', text: 'Sent.', streaming: false },
  { id: 'u2', seq: 9, at: 2000, kind: 'user', text: 'And tell Maya too' },
  { id: 's4', seq: 10, at: 2001, task_id: 'T2', kind: 'step', tool: 'open', title: 'Opening Mail', status: 'running' },
];

describe('foldThread', () => {
  const items = foldThread(events);

  it('folds a task’s steps into one block where its first step happened', () => {
    expect(items.map((item) => item.type)).toEqual([
      'user',
      'assistant',
      'task',
      'approval',
      'assistant',
      'user',
      'task',
    ]);
    const block = items[2] as TaskBlock;
    expect(block.steps.map((step) => step.id)).toEqual(['s1', 's2', 's3']);
  });

  it('counts steps and failures, and measures the task', () => {
    const block = items[2] as TaskBlock;
    expect(block).toMatchObject({ state: 'done', stepCount: 3, failedCount: 1, durationMs: 41_000 });
    expect(summaryLabel(block)).toBe('3 steps · 41s');
  });

  it('treats a task with a running step and no task event as running', () => {
    const block = items[6] as TaskBlock;
    expect(block.state).toBe('running');
    expect(block.durationMs).toBeUndefined();
    expect(runningTask(items)?.taskId).toBe('T2');
  });

  it('places a block without steps by its state', () => {
    const task = (id: string, status: 'running' | 'done' | 'failed', seq: number) =>
      ({ id, seq, at: seq, task_id: id, kind: 'task', status, started_at: seq }) as const;
    const said = (id: string, seq: number) => ({ id, seq, at: seq, kind: 'assistant', text: id, streaming: false }) as const;
    // Running, no steps yet: after the words that came with it, so it doesn't jump when the first step lands.
    expect(foldThread([task('R', 'running', 1), said('hi', 2)]).map((item) => item.key)).toEqual(['hi', 'task:R']);
    // Done with nothing done: nothing to show. Failed: where it happened.
    expect(foldThread([task('D', 'done', 1), said('ok', 2)]).map((item) => item.key)).toEqual(['ok']);
    expect(foldThread([said('a', 1), task('F', 'failed', 2), said('b', 3)]).map((item) => item.key)).toEqual([
      'a',
      'task:F',
      'b',
    ]);
  });

  it('shows the latest copy of a step after it was replaced', () => {
    const replaced = foldThread([
      { id: 's', seq: 1, at: 1, task_id: 'T', kind: 'step', tool: 'type', title: 'Typing in “To”', status: 'done' },
    ]);
    expect((replaced[0] as TaskBlock).steps[0].status).toBe('done');
  });
});

describe('labels', () => {
  it('reads naturally', () => {
    expect(summaryLabel({ stepCount: 1, durationMs: 800 })).toBe('1 step · 1s');
    expect(summaryLabel({ stepCount: 12, durationMs: undefined })).toBe('12 steps');
    expect(formatDuration(41_000)).toBe('41s');
    expect(formatDuration(125_000)).toBe('2m 5s');
    expect(formatDuration(120_000)).toBe('2m');
    expect(formatDuration(3_840_000)).toBe('1h 4m');
    expect(formatClock(7_400)).toBe('0:07');
    expect(formatClock(750_000)).toBe('12:30');
  });
});

describe('outcomeTitle', () => {
  const step = (app?: string) => ({ app: app ? { name: app } : undefined }) as TaskBlock['steps'][number];

  it('says how the task ended and in which apps, without repeating the answer', () => {
    expect(outcomeTitle({ state: 'done', steps: [step()] })).toBe('Done');
    expect(outcomeTitle({ state: 'done', steps: [step('Mail'), step('Mail')] })).toBe('Done in Mail');
    expect(outcomeTitle({ state: 'done', steps: [step('Mail'), step('Safari')] })).toBe('Done in Mail and Safari');
    expect(outcomeTitle({ state: 'failed', steps: [step('Mail'), step('Safari'), step('Finder')] })).toBe(
      'Couldn’t finish in Mail, Safari and one more app',
    );
    expect(outcomeTitle({ state: 'stopped', steps: [step('Mail')] })).toBe('Stopped');
  });
});
