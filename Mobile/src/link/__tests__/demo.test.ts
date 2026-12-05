import { endDemo, jpegSize, openDemoConnection } from '../demo';
import { DEMO_FRAMES } from '../demoFrames';
import type { ApprovalEvent, Event, Push } from '../protocol';

// The demo needs no socket, but the connection's module loads it (jest.mock is hoisted above the imports).
jest.mock('../../../modules/hench-socket', () => ({ __esModule: true, default: {} }));

/** The demo answers the real protocol: a connection to it is used as one to a Mac would be. */
function connect() {
  const connection = openDemoConnection();
  const events = new Map<string, Event>();
  const pushes: Push[] = [];
  connection.attach({
    onPush: (push) => {
      pushes.push(push);
      if (push.type === 'event') events.set(push.event.id, push.event);
    },
    onClose: () => {},
  });
  const list = () => [...events.values()].sort((a, b) => a.seq - b.seq);
  return { connection, events: list, pushes };
}

async function until(check: () => boolean, ms = 30_000) {
  for (let waited = 0; waited < ms; waited += 100) {
    if (check()) return;
    await jest.advanceTimersByTimeAsync(100);
  }
  throw new Error('timed out');
}

beforeEach(() => {
  jest.useFakeTimers();
  endDemo();
});

afterEach(() => {
  jest.useRealTimers();
});

test('says hello as a Mac would, and the conversation starts with what the demo is', async () => {
  const { connection } = connect();
  const hello = connection.hello('phone', 'demo', '1.0.0');
  await jest.advanceTimersByTimeAsync(50);
  expect(await hello).toMatchObject({ mac: { id: 'demo', name: 'Demo Mac' } });
  const thread = connection.request('thread.get', { thread_id: 'main' });
  const status = connection.request('status', {});
  await jest.advanceTimersByTimeAsync(50);
  const first = (await thread).events[0];
  expect(first.kind).toBe('assistant');
  expect(first.kind === 'assistant' && first.text).toContain('This is a demo');
  expect((await status).planner.available).toBe(true);
});

test('an email waits for approval, shows the window live, and is sent once approved', async () => {
  const { connection, events, pushes } = connect();
  const watch = connection.request('live.watch', {});
  const sent = connection.request('message.send', { text: 'Email Sam that I’m running late' });
  await jest.advanceTimersByTimeAsync(50);
  await watch;
  expect((await sent).task_id).toBeTruthy();

  await until(() => events().some((event) => event.kind === 'approval'));
  const approval = events().find((event): event is ApprovalEvent => event.kind === 'approval')!;
  expect(approval).toMatchObject({ status: 'pending', risks: ['send'], title: 'Send in Mail?' });
  expect(approval.image).toBe(DEMO_FRAMES['mail-6-send-small']);
  expect(pushes.some((push) => push.type === 'frame' && push.app === 'Mail')).toBe(true);
  expect(events().some((event) => event.kind === 'step' && event.app?.name === 'Mail')).toBe(true);

  const answer = connection.request('approval.respond', { approval_id: approval.approval_id, decision: 'approve' });
  await jest.advanceTimersByTimeAsync(50);
  await answer;
  await until(() => events().some((event) => event.kind === 'task' && event.status === 'done'));
  const words = events().filter((event) => event.kind === 'assistant' && !event.streaming);
  expect(words.at(-1)).toMatchObject({ text: expect.stringContaining('no email really went anywhere') });

  const tasks = connection.request('tasks.list', {});
  await jest.advanceTimersByTimeAsync(50);
  expect((await tasks).tasks[0]).toMatchObject({ title: 'Email Sam that I’m running late', status: 'done', apps: ['Mail'] });
});

test('a refused order buys nothing, and a message sent meanwhile waits its turn', async () => {
  const { connection, events } = connect();
  const sent = connection.request('message.send', { text: 'Order The Overstory' });
  await jest.advanceTimersByTimeAsync(50);
  await sent;
  await until(() => events().some((event) => event.kind === 'approval'));
  const approval = events().find((event): event is ApprovalEvent => event.kind === 'approval')!;
  expect(approval.risks).toEqual(['purchase']);

  const waiting = connection.request('message.send', { text: 'thanks' });
  await jest.advanceTimersByTimeAsync(50);
  expect((await waiting).task_id).toBeUndefined();

  const answer = connection.request('approval.respond', { approval_id: approval.approval_id, decision: 'deny' });
  await jest.advanceTimersByTimeAsync(50);
  await answer;
  await until(() => events().filter((event) => event.kind === 'task' && event.status !== 'running').length === 2);
  const texts = events().flatMap((event) => (event.kind === 'assistant' && !event.streaming ? [event.text] : []));
  expect(texts).toContain('I didn’t place the order. The book is still in your cart at Harbor Books.');
  expect(events().find((event) => event.kind === 'user' && event.text === 'thanks')).toMatchObject({ queued: false });
});

test('the conversation lasts while the app runs, and a new demo starts afresh', async () => {
  const first = connect();
  const sent = first.connection.request('message.send', { text: 'hi' });
  await jest.advanceTimersByTimeAsync(50);
  await sent;
  await until(() => first.events().some((event) => event.kind === 'task' && event.status === 'done'));
  first.connection.close();

  const again = connect().connection;
  const thread = again.request('thread.get', { thread_id: 'main' });
  await jest.advanceTimersByTimeAsync(50);
  expect((await thread).events.some((event) => event.kind === 'user' && event.text === 'hi')).toBe(true);

  endDemo();
  const fresh = connect().connection;
  const empty = fresh.request('thread.get', { thread_id: 'main' });
  await jest.advanceTimersByTimeAsync(50);
  expect((await empty).events.filter((event) => event.kind === 'user')).toHaveLength(0);
});

test('reads a photo’s size from its JPEG', () => {
  expect(jpegSize(DEMO_FRAMES['mail-1-inbox'])).toEqual({ width: 900, height: 600 });
  expect(jpegSize('bm90IGEganBlZw==')).toBeNull();
});
