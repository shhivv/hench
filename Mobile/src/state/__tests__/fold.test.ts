import type { Event, SignInEvent, StepEvent, TaskEvent } from '@/link/protocol';

import {
  foldThread,
  formatClock,
  DELIVERED_BEAT_MS,
  formatDuration,
  holdDelivered,
  outcomeTitle,
  runningTaskId,
  runningWork,
  stepLook,
  TIME_GAP_MS,
  workLine,
  type ChatItem,
  type MineItem,
  type WorkItem,
} from '../fold';
import type { OutboxMessage } from '../store';

const T0 = 1_700_000_000_000;

let seq = 0;
const next = () => (seq += 1);

const user = (id: string, text: string, extra: Partial<{ task_id: string; queued: boolean; at: number }> = {}): Event => ({
  id,
  seq: next(),
  at: extra.at ?? T0 + seq,
  kind: 'user',
  text,
  ...(extra.task_id ? { task_id: extra.task_id } : {}),
  ...(extra.queued !== undefined ? { queued: extra.queued } : {}),
});
const said = (id: string, taskId: string, text: string, streaming = false): Event => ({
  id,
  seq: next(),
  at: T0 + seq,
  task_id: taskId,
  kind: 'assistant',
  text,
  streaming,
});
const task = (taskId: string, status: TaskEvent['status'], extra: Partial<TaskEvent> = {}): TaskEvent => ({
  id: `task-${taskId}`,
  seq: next(),
  at: T0 + seq,
  task_id: taskId,
  kind: 'task',
  status,
  started_at: T0,
  ...extra,
});
const step = (id: string, taskId: string, status: StepEvent['status'], app = 'Mail', title = id): StepEvent => ({
  id,
  seq: next(),
  at: T0 + seq,
  task_id: taskId,
  kind: 'step',
  tool: 'click',
  title,
  app: { name: app },
  status,
});

const shape = (items: ChatItem[]) => items.filter((item) => item.type !== 'time').map((item) => item.type);
const find = <T extends ChatItem['type']>(items: ChatItem[], type: T) =>
  items.find((item) => item.type === type) as Extract<ChatItem, { type: T }>;

beforeEach(() => {
  seq = 0;
});

describe('a task that is only words', () => {
  it('shows typing dots while it runs with nothing said yet', () => {
    const items = foldThread([user('u1', 'hey', { task_id: 'T1' }), task('T1', 'running')]);
    expect(shape(items)).toEqual(['mine', 'typing']);
    expect(find(items, 'typing')).toMatchObject({ taskId: 'T1', afterWords: false });
  });

  it('streams words as a bubble in place of the dots, and shows no card', () => {
    const streaming = foldThread([
      user('u1', 'hey', { task_id: 'T1' }),
      task('T1', 'running'),
      said('a1', 'T1', 'Hey! What', true),
    ]);
    expect(shape(streaming)).toEqual(['mine', 'hench']);

    const done = foldThread([
      user('u1', 'hey', { task_id: 'T1' }),
      task('T1', 'done', { ended_at: T0 + 900 }),
      said('a1', 'T1', 'Hey! What do you need?'),
    ]);
    expect(shape(done)).toEqual(['mine', 'hench']);
  });

  it('shows the dots again (flagged as after words) when it keeps running after it finished a sentence', () => {
    const items = foldThread([user('u1', 'hey', { task_id: 'T1' }), task('T1', 'running'), said('a1', 'T1', 'One sec.')]);
    expect(shape(items)).toEqual(['mine', 'hench', 'typing']);
    expect(find(items, 'typing').afterWords).toBe(true);
  });

  it('ignores a bubble with no words yet', () => {
    const items = foldThread([user('u1', 'hey', { task_id: 'T1' }), task('T1', 'running'), said('a1', 'T1', '', true)]);
    expect(shape(items)).toEqual(['mine']);
  });

  it('says so when it failed or was stopped, after its last words', () => {
    const items = foldThread([
      user('u1', 'hey', { task_id: 'T1' }),
      task('T1', 'failed', { error: 'Claude Code stopped answering.' }),
      said('a1', 'T1', 'Let me'),
      user('u2', 'hello?', { task_id: 'T2' }),
    ]);
    expect(shape(items)).toEqual(['mine', 'hench', 'ended', 'mine']);
    expect(find(items, 'ended').task.error).toBe('Claude Code stopped answering.');
  });
});

describe('work on the Mac', () => {
  const events: Event[] = [
    user('u1', 'Email Sam that I’m running late', { task_id: 'T1' }),
    task('T1', 'done', { ended_at: T0 + 41_000 }),
    said('a1', 'T1', 'Writing it now.'),
    step('s1', 'T1', 'done', 'Mail', 'Opening Mail'),
    { ...step('s2', 'T1', 'failed', 'Mail', 'Clicking “Cc”'), error: 'The button was not found.' },
    {
      id: 'p1',
      seq: next(),
      at: T0 + 30,
      task_id: 'T1',
      kind: 'approval',
      approval_id: 'ap1',
      title: 'Send in Mail?',
      risks: ['send'],
      status: 'approved',
      expires_at: T0 + 300_000,
    },
    step('s3', 'T1', 'changed', 'Mail', 'Clicking “Send”'),
    said('a2', 'T1', 'Sent.'),
  ];

  it('folds a task’s steps and approvals into one item where its first step happened', () => {
    const items = foldThread(events);
    expect(shape(items)).toEqual(['mine', 'hench', 'work', 'hench']);
    const work = find(items, 'work');
    expect(work.steps.map((s) => s.id)).toEqual(['s1', 's2', 's3']);
    expect(work.entries.map((entry) => entry.kind)).toEqual(['step', 'step', 'approval', 'step']);
    expect(work).toMatchObject({ state: 'done', stepCount: 3, apps: ['Mail'], durationMs: 41_000 });
  });

  it('reads as one line when done', () => {
    const work = find(foldThread(events), 'work');
    expect(workLine(work)).toBe('Done in Mail · 3 steps');
  });

  it('shows a step that failed in a task that ended done as worked around, not as a failure', () => {
    const work = find(foldThread(events), 'work');
    const failed = work.steps[1];
    expect(stepLook(failed, work.state)).toBe('workedAround');
    expect(stepLook(failed, 'running')).toBe('retrying');
    expect(stepLook(failed, 'failed')).toBe('failed');
    expect(stepLook(failed, 'stopped')).toBe('stopped');
    expect(stepLook({ status: 'changed' }, 'done')).toBe('done');
    expect(stepLook({ status: 'running' }, 'stopped')).toBe('stopped');
  });

  it('follows the running step and a pending approval, and shows no dots while working', () => {
    const items = foldThread([
      user('u1', 'Order the book', { task_id: 'T2' }),
      task('T2', 'running'),
      step('s1', 'T2', 'done', 'Safari', 'Opening Safari'),
      step('s2', 'T2', 'running', 'Safari', 'Clicking “Place order”'),
      {
        id: 'p1',
        seq: next(),
        at: T0 + 30,
        task_id: 'T2',
        kind: 'approval',
        approval_id: 'ap1',
        title: 'Buy in Safari?',
        risks: ['purchase'],
        status: 'pending',
        expires_at: T0 + 300_000,
      },
    ]);
    expect(shape(items)).toEqual(['mine', 'work']);
    const work = find(items, 'work');
    expect(work.state).toBe('running');
    expect(work.current?.id).toBe('s2');
    expect(work.pending?.approval_id).toBe('ap1');
    expect(runningWork(items)?.taskId).toBe('T2');
  });

  it('keeps words between steps out of the chat: the opening line and the reply are the only messages', () => {
    const narrated = (status: TaskEvent['status']): Event[] => [
      user('u1', 'Make a tiny cube in Blender', { task_id: 'T4' }),
      task('T4', status),
      said('a1', 'T4', 'On it, making a tiny cube in Blender.'),
      step('s1', 'T4', 'done', 'Blender', 'Pressing Esc'),
      said('a2', 'T4', 'Popup gone. Clearing the splash now.'),
      step('s2', 'T4', 'done', 'Blender', 'Clicking Add'),
      said('a3', 'T4', 'I added a tiny cube.'),
    ];
    const running = foldThread(narrated('running'));
    expect(shape(running)).toEqual(['mine', 'hench', 'work']);
    expect(find(running, 'work').note).toBe('I added a tiny cube.');

    const done = foldThread(narrated('done'));
    expect(shape(done)).toEqual(['mine', 'hench', 'work', 'hench']);
    expect(done.flatMap((item) => (item.type === 'hench' ? [item.event.text] : []))).toEqual([
      'On it, making a tiny cube in Blender.',
      'I added a tiny cube.',
    ]);
    expect(find(done, 'work').note).toBeUndefined();
  });

  it('shows a step, not old words, once the next step starts', () => {
    const work = find(
      foldThread([
        task('T5', 'running'),
        step('s1', 'T5', 'done', 'Blender', 'Pressing Esc'),
        said('a1', 'T5', 'Splash cleared.'),
        step('s2', 'T5', 'running', 'Blender', 'Clicking Add'),
      ]),
      'work',
    );
    expect(work.note).toBeUndefined();
    expect(work.current?.title).toBe('Clicking Add');
  });

  it('treats work with a running step and no task event yet as running', () => {
    const work = find(foldThread([step('s', 'T3', 'running')]), 'work');
    expect(work.state).toBe('running');
    expect(work.durationMs).toBeUndefined();
  });

  it('changes its version only when something shown changes', () => {
    const before = find(foldThread(events), 'work');
    const again = find(foldThread(events), 'work');
    expect(again.version).toBe(before.version);
    const replaced = events.map((event) => (event.id === 's3' ? { ...event, status: 'failed', seq: 99 } : event)) as Event[];
    const updated = find(foldThread(replaced), 'work');
    expect(updated.version).not.toBe(before.version);
  });

  it('headlines how it ended and where', () => {
    expect(outcomeTitle({ state: 'done', apps: [] })).toBe('Done');
    expect(outcomeTitle({ state: 'done', apps: ['Mail', 'Safari'] })).toBe('Done in Mail and Safari');
    expect(outcomeTitle({ state: 'failed', apps: ['Mail', 'Safari', 'Finder'] })).toBe(
      'Couldn’t finish in Mail, Safari and one more app',
    );
    expect(outcomeTitle({ state: 'stopped', apps: ['Mail'] })).toBe('Stopped');
    expect(workLine({ state: 'done', apps: ['Finder'], stepCount: 1 })).toBe('Done in Finder · 1 step');
  });
});

describe('memory and the web', () => {
  const memory = (id: string, taskId: string, status: 'running' | 'done' | 'failed', detail = 'me.md'): Event => ({
    id,
    seq: next(),
    at: T0 + seq,
    task_id: taskId,
    kind: 'memory',
    tool: 'write_file',
    title: 'Memory updated',
    detail,
    status,
  });
  const search = (id: string, taskId: string, status: StepEvent['status']): StepEvent => ({
    ...step(id, taskId, status),
    tool: 'web_search',
    title: 'Searching the web for “weather in SF”',
    app: undefined,
  });

  it('puts what Hench remembered in one quiet line under its reply, and never makes it work on the Mac', () => {
    const items = foldThread([
      user('u1', 'Remember that Sam is vegetarian', { task_id: 'T1' }),
      task('T1', 'done', { ended_at: T0 + 2000 }),
      memory('m1', 'T1', 'done', 'people/sam.md'),
      said('a1', 'T1', 'Got it.'),
      memory('m2', 'T1', 'done', 'me.md'),
    ]);
    expect(shape(items)).toEqual(['mine', 'hench', 'memory']);
    expect(find(items, 'memory')).toMatchObject({ state: 'done', files: ['people/sam.md', 'me.md'] });
  });

  it('shows a memory being saved instead of typing dots', () => {
    const items = foldThread([
      user('u1', 'I’m allergic to peanuts', { task_id: 'T1' }),
      task('T1', 'running'),
      said('a1', 'T1', 'Noted.'),
      memory('m1', 'T1', 'running'),
    ]);
    expect(shape(items)).toEqual(['mine', 'hench', 'memory']);
    expect(find(items, 'memory').state).toBe('running');
  });

  it('shows a task that only searched the web as a quiet line where it searched, not as work', () => {
    const items = foldThread([
      user('u1', 'Weather in SF?', { task_id: 'T1' }),
      task('T1', 'running'),
      said('a1', 'T1', 'Let me check.'),
      search('w1', 'T1', 'running'),
    ]);
    expect(shape(items)).toEqual(['mine', 'hench', 'web']);
    expect(find(items, 'web')).toMatchObject({ running: true, taskId: 'T1' });
    expect(runningWork(items)).toBeUndefined();

    const done = foldThread([
      user('u1', 'Weather in SF?', { task_id: 'T1' }),
      task('T1', 'done', { ended_at: T0 + 3000 }),
      said('a1', 'T1', 'Let me check.'),
      search('w1', 'T1', 'done'),
      said('a2', 'T1', '64° and foggy.'),
    ]);
    expect(shape(done)).toEqual(['mine', 'hench', 'web', 'hench']);
    expect(find(done, 'web').running).toBe(false);
  });

  it('keeps words between searches out of the chat, and types while the answer is written', () => {
    const steps: Event[] = [
      user('u1', 'Weather in SF?', { task_id: 'T1' }),
      said('a1', 'T1', 'Let me check.'),
      search('w1', 'T1', 'done'),
      said('a2', 'T1', 'That source is stale, trying another.'),
      search('w2', 'T1', 'done'),
      said('a3', 'T1', '64° and foggy.', true),
    ];
    expect(shape(foldThread([task('T1', 'running'), ...steps]))).toEqual(['mine', 'hench', 'web', 'typing']);
    expect(shape(foldThread([task('T1', 'done', { ended_at: T0 + 3000 }), ...steps]))).toEqual([
      'mine',
      'hench',
      'web',
      'hench',
    ]);
  });

  it('shows no work for a reminder being set, only what Hench says about it', () => {
    const items = foldThread([
      user('u1', 'Remind me Friday at 9 to call Sam', { task_id: 'T1' }),
      task('T1', 'done', { ended_at: T0 + 2000 }),
      { ...step('f1', 'T1', 'done', 'Hench', 'Reminder set for Friday 9:00'), tool: 'follow_up' },
      said('a1', 'T1', 'Will do, Friday at 9.'),
    ]);
    expect(shape(items)).toEqual(['mine', 'hench']);
  });

  it.each([
    'iphone_timer',
    'iphone_alarm',
    'iphone_location',
    'iphone_open',
    'reminders_create',
    'maps_search',
    'maps_directions',
    'weather',
  ])(
    'shows no work for %s, only what Hench says about it',
    (tool) => {
      const items = foldThread([
        user('u1', 'Set a timer for 10 minutes', { task_id: 'T1' }),
        task('T1', 'done', { ended_at: T0 + 2000 }),
        { ...step('q1', 'T1', 'done', 'Hench', 'Doing it'), tool },
        said('a1', 'T1', 'Timer set, 10 minutes.'),
      ]);
      expect(shape(items)).toEqual(['mine', 'hench']);
    },
  );

  it('shows the dots again after a search finishes, until Hench answers', () => {
    const items = foldThread([
      user('u1', 'Weather in SF?', { task_id: 'T1' }),
      task('T1', 'running'),
      search('w1', 'T1', 'done'),
    ]);
    expect(shape(items)).toEqual(['mine', 'web', 'typing']);
    expect(find(items, 'typing').afterWords).toBe(true);
  });

  it('keeps web steps inside the work when the task also worked on the Mac', () => {
    const items = foldThread([
      user('u1', 'Find the restaurant and email Sam', { task_id: 'T1' }),
      task('T1', 'running'),
      search('w1', 'T1', 'done'),
      step('s1', 'T1', 'running', 'Mail', 'Opening Mail'),
    ]);
    expect(shape(items)).toEqual(['mine', 'work']);
    expect(find(items, 'work').steps.map((s) => s.id)).toEqual(['w1', 's1']);
  });
});

describe('queued messages', () => {
  it('wait at the bottom, under the rest of Hench’s reply to what came before, with one line under the last', () => {
    const items = foldThread([
      user('u1', 'Email Sam', { task_id: 'T1' }),
      task('T1', 'running'),
      said('a1', 'T1', 'On it.'),
      step('s1', 'T1', 'running'),
      user('u2', 'and cc Maya', { queued: true }),
      user('u3', 'thanks!', { queued: true }),
    ]);
    expect(shape(items)).toEqual(['mine', 'hench', 'work', 'mine', 'mine']);
    const [, , , second, third] = items.filter((item) => item.type !== 'time') as MineItem[];
    expect(second).toMatchObject({ state: 'queued', showStatus: false, position: 'first' });
    expect(third).toMatchObject({ state: 'queued', showStatus: true, position: 'last' });
  });

  it('stay under Hench’s typing for the message before', () => {
    const items = foldThread([
      user('u1', 'hey', { task_id: 'T1' }),
      task('T1', 'running'),
      user('u2', 'are you there?', { queued: true }),
    ]);
    expect(shape(items)).toEqual(['mine', 'typing', 'mine']);
  });

  it('turn into ordinary sent messages where their task starts', () => {
    const items = foldThread([
      user('u1', 'Email Sam', { task_id: 'T1' }),
      task('T1', 'done'),
      step('s1', 'T1', 'changed'),
      user('u2', 'and cc Maya', { queued: false, task_id: 'T2' }),
      user('u3', 'thanks!', { queued: false, task_id: 'T2' }),
      said('a1', 'T1', 'Sent.'),
      task('T2', 'running'),
    ]);
    expect(shape(items)).toEqual(['mine', 'work', 'hench', 'mine', 'mine', 'typing']);
    expect((items.filter((item) => item.type === 'mine') as MineItem[]).map((item) => item.state)).toEqual([
      'sent',
      'sent',
      'sent',
    ]);
  });

  it('keep their place at the bottom until their task’s first event is here', () => {
    const items = foldThread([
      user('u1', 'Email Sam', { task_id: 'T1' }),
      task('T1', 'done'),
      user('u2', 'thanks!', { queued: false, task_id: 'T2' }),
      said('a1', 'T1', 'Sent.'),
    ]);
    expect(shape(items)).toEqual(['mine', 'hench', 'mine']);
  });
});

describe('messages still on this phone', () => {
  const outbox = (over: Partial<OutboxMessage>): OutboxMessage => ({
    localId: 'local-1',
    threadId: 'main',
    text: 'hello',
    at: T0 + 500,
    state: 'sending',
    ...over,
  });

  it('show at once, at the end, under the dots', () => {
    const items = foldThread([user('u1', 'hey', { task_id: 'T1' }), task('T1', 'running')], [outbox({})]);
    expect(shape(items)).toEqual(['mine', 'typing', 'mine']);
    expect(items.filter((item) => item.type === 'mine').map((item) => (item as MineItem).state)).toEqual([
      'sent',
      'sending',
    ]);
  });

  it('give way to the Mac’s copy once it is here', () => {
    const events = [user('u9', 'hello', { task_id: 'T1' })];
    const items = foldThread(events, [outbox({ state: 'sent', eventId: 'u9' })]);
    expect(items.filter((item) => item.type === 'mine')).toHaveLength(1);
  });

  it('say when they weren’t delivered', () => {
    const items = foldThread([], [outbox({ state: 'failed', error: 'Not connected to your Mac.' })]);
    expect(find(items, 'mine')).toMatchObject({ state: 'failed', showStatus: true });
  });
});

describe('receipts', () => {
  const receipts = (items: ChatItem[]) =>
    (items.filter((item) => item.type === 'mine') as MineItem[]).map((item) => item.receipt ?? '-');

  it('say Delivered under your newest message once the Mac has it', () => {
    expect(receipts(foldThread([user('u1', 'hey', { task_id: 'T1' })]))).toEqual(['delivered']);
    expect(receipts(foldThread([user('u1', 'hey')]))).toEqual(['delivered']);
  });

  it('say Read once Hench has started on it, over its typing dots', () => {
    const items = foldThread([user('u1', 'hey', { task_id: 'T1' }), task('T1', 'running')]);
    expect(shape(items)).toEqual(['mine', 'typing']);
    expect(receipts(items)).toEqual(['read']);
  });

  it('go away once Hench’s reply shows, in words or work', () => {
    const words = foldThread([user('u1', 'hey', { task_id: 'T1' }), task('T1', 'running'), said('a1', 'T1', 'Hi')]);
    expect(receipts(words)).toEqual(['-']);
    const work = foldThread([
      user('u1', 'Email Sam', { task_id: 'T1' }),
      task('T1', 'running'),
      step('s1', 'T1', 'running'),
    ]);
    expect(receipts(work)).toEqual(['-']);
  });

  it('sit only under the newest message', () => {
    const items = foldThread([
      user('u1', 'hey', { task_id: 'T1' }),
      task('T1', 'done'),
      said('a1', 'T1', 'Hi'),
      user('u2', 'one thing', { task_id: 'T2' }),
      user('u3', 'and another', { task_id: 'T2' }),
      task('T2', 'running'),
    ]);
    expect(receipts(items)).toEqual(['-', '-', 'read']);
  });

  it('leave waiting, sending and failed messages to say so themselves', () => {
    const queued = foldThread([
      user('u1', 'hey', { task_id: 'T1' }),
      task('T1', 'running'),
      user('u2', 'more', { queued: true }),
    ]);
    expect(receipts(queued)).toEqual(['-', '-']);
    const sending = foldThread([], [{ localId: 'l1', threadId: 'main', text: 'hi', at: T0, state: 'sending' }]);
    expect(receipts(sending)).toEqual(['-']);
  });
});

describe('a just-sent message', () => {
  const receipts = (items: ChatItem[]) =>
    (items.filter((item) => item.type === 'mine') as MineItem[]).map((item) => item.receipt ?? '-');
  const read = () => foldThread([user('u1', 'hey', { task_id: 'T1' }), task('T1', 'running')]);

  it('says Delivered for a beat, with no typing dots, before Read', () => {
    const { items, held } = holdDelivered(read(), { u1: T0 }, new Set());
    expect(receipts(items)).toEqual(['delivered']);
    expect(shape(items)).toEqual(['mine']);
    expect(held).toEqual({ key: 'u1', until: T0 + DELIVERED_BEAT_MS });
  });

  it('says Read, over the typing dots, once its beat is over', () => {
    const { items, held } = holdDelivered(read(), { u1: T0 }, new Set(['u1']));
    expect(receipts(items)).toEqual(['read']);
    expect(shape(items)).toEqual(['mine', 'typing']);
    expect(held).toBeNull();
  });

  it('holds nothing while it is only Delivered, or for a message from history', () => {
    const delivered = foldThread([user('u1', 'hey', { task_id: 'T1' })]);
    expect(holdDelivered(delivered, { u1: T0 }, new Set()).held).toBeNull();
    const history = holdDelivered(read(), {}, new Set());
    expect(receipts(history.items)).toEqual(['read']);
    expect(history.held).toBeNull();
  });

  it('leaves the list as it is once Hench replies', () => {
    const items = foldThread([user('u1', 'hey', { task_id: 'T1' }), task('T1', 'running'), said('a1', 'T1', 'Hi')]);
    const shown = holdDelivered(items, { u1: T0 }, new Set());
    expect(shown.items).toBe(items);
    expect(shown.held).toBeNull();
  });
});

describe('side threads', () => {
  it('open with the message they branched from, with no time above it', () => {
    const items = foldThread([
      {
        id: 'b',
        seq: next(),
        at: T0,
        kind: 'branch',
        from: { thread_id: 'main', event_id: 'a1' },
        role: 'assistant',
        text: 'Sent. Sam will see you’re late.',
      },
      user('u1', 'What did he say back?', { task_id: 'T1', at: T0 + 10 }),
    ]);
    expect(items.map((item) => item.type)).toEqual(['branch', 'time', 'mine']);
  });
});

describe('grouping and times', () => {
  it('shows the time after a gap of 15 minutes, as Messages does', () => {
    expect(TIME_GAP_MS).toBe(15 * 60 * 1000);
  });

  it('groups runs of bubbles from the same side and shows the time after a long gap', () => {
    const items = foldThread([
      user('u1', 'hey', { task_id: 'T1', at: T0 }),
      user('u2', 'you there?', { task_id: 'T1', at: T0 + 1000 }),
      { ...said('a1', 'T1', 'Here!'), at: T0 + 2000 },
      { ...user('u3', 'morning', { task_id: 'T2' }), at: T0 + TIME_GAP_MS + 5000 },
    ]);
    expect(items.map((item) => item.type)).toEqual(['time', 'mine', 'mine', 'hench', 'time', 'mine']);
    expect(items.map((item) => ('position' in item ? item.position : '-'))).toEqual([
      '-',
      'first',
      'last',
      'single',
      '-',
      'single',
    ]);
  });
});

describe('helpers', () => {
  it('finds the task running in a thread', () => {
    expect(runningTaskId([task('T1', 'done'), task('T2', 'running')])).toBe('T2');
    expect(runningTaskId([task('T1', 'done')])).toBeUndefined();
  });

  it('lets Stop reach a task waiting for the computer to be unlocked', () => {
    expect(runningTaskId([task('T1', 'done'), task('T2', 'waiting')])).toBe('T2');
    expect(outcomeTitle({ state: 'waiting', apps: ['Keynote'] })).toBe('Waiting for your computer to be unlocked');
  });

  it('formats times naturally', () => {
    expect(formatDuration(41_000)).toBe('41s');
    expect(formatDuration(125_000)).toBe('2m 5s');
    expect(formatDuration(120_000)).toBe('2m');
    expect(formatDuration(3_840_000)).toBe('1h 4m');
    expect(formatClock(7_400)).toBe('0:07');
    expect(formatClock(750_000)).toBe('12:30');
  });

  it('keeps a work item’s type for callers', () => {
    const work = find(foldThread([step('s', 'T', 'done')]), 'work') as WorkItem;
    expect(work.type).toBe('work');
  });
});

describe('signing in', () => {
  const signIn = (status: SignInEvent['status'], extra: Partial<SignInEvent> = {}): SignInEvent => ({
    id: 'T1-signin-1',
    seq: next(),
    at: T0 + seq,
    task_id: 'T1',
    kind: 'sign_in',
    sign_in_id: '1',
    site: 'github.com',
    title: 'Sign in to github.com',
    detail: 'To check your notifications',
    fields: ['username', 'password'],
    attempt: 1,
    status,
    expires_at: T0 + 300_000,
    ...extra,
  });
  const asking = (): StepEvent => ({
    ...step('ask', 'T1', 'running'),
    tool: 'request_sign_in',
    title: 'Waiting for you to sign in',
  });

  it('asks with a card where Hench asked, not as a step, and shows no typing dots while it waits', () => {
    const items = foldThread([
      user('u1', 'Check my GitHub notifications', { task_id: 'T1' }),
      task('T1', 'running'),
      asking(),
      signIn('pending'),
    ]);
    expect(shape(items)).toEqual(['mine', 'sign_in']);
    expect(find(items, 'sign_in').event.site).toBe('github.com');
  });

  it('types again once they signed in, with the card where it asked', () => {
    const items = foldThread([
      user('u1', 'Check my GitHub notifications', { task_id: 'T1' }),
      task('T1', 'running'),
      said('a1', 'T1', 'Opening GitHub.'),
      asking(),
      signIn('signed_in'),
    ]);
    expect(shape(items)).toEqual(['mine', 'hench', 'sign_in', 'typing']);
  });

  it('counts as Hench’s reply, so the message above shows no receipt', () => {
    const items = foldThread([user('u1', 'Check GitHub', { task_id: 'T1' }), task('T1', 'running'), signIn('pending')]);
    expect(find(items, 'mine').receipt).toBeUndefined();
  });

  it('shows a new card for the code the site asks for next', () => {
    const items = foldThread([
      user('u1', 'Check GitHub', { task_id: 'T1' }),
      task('T1', 'running'),
      signIn('sent'),
      signIn('pending', { id: 'T1-signin-2', sign_in_id: '2', fields: ['code'], title: 'Enter the code for github.com' }),
    ]);
    expect(shape(items)).toEqual(['mine', 'sign_in', 'sign_in']);
  });
});
