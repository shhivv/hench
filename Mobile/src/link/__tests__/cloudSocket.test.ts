import type { CloudRecord } from '../../../modules/aero-cloud';
import type { Connection } from '../client';
import type { CloudMacInfo, Event, Push, Status, ThreadSummary } from '../protocol';

// A stand-in for the native module: the synced copy, what the phone saves, and the events it sends.
const mockNative = {
  listeners: {} as Record<string, ((event: unknown) => void)[]>,
  account: 'available' as string,
  records: [] as CloudRecord[],
  commands: [] as { mac: string; device: string; uuid: string; json: string }[],
  cancelled: [] as string[],
  deletedReplies: [] as string[],
  fetches: 0,
  uuids: 0,
};

jest.mock('../../../modules/aero-cloud', () => ({
  __esModule: true,
  default: {
    addListener: (name: string, listener: (event: unknown) => void) => {
      (mockNative.listeners[name] ??= []).push(listener);
      return { remove() {} };
    },
    accountStatus: async () => mockNative.account,
    start: async () => undefined,
    records: async () => mockNative.records,
    fetchNow: async () => {
      mockNative.fetches += 1;
    },
    saveCommand: async (mac: string, device: string, uuid: string, json: string) => {
      mockNative.commands.push({ mac, device, uuid, json });
    },
    cancelCommand: async (name: string) => {
      mockNative.cancelled.push(name);
    },
    deleteReply: async (name: string) => {
      mockNative.deletedReplies.push(name);
    },
    saveDevice: async () => undefined,
  },
}));

// Only iCloud here: the local network's sockets aren't opened.
jest.mock('../../../modules/aero-socket', () => ({ __esModule: true, default: {} }));

jest.mock('expo-crypto', () => ({
  randomUUID: () => `UUID-${++mockNative.uuids}`,
}));

const MAC = 'mac-1';
const DEVICE = 'device-1';

const status: Status = {
  mac: { id: MAC, name: 'Studio' },
  version: '1.0',
  permissions: { accessibility: true, screen_recording: true, input_monitoring: true },
  planner: { kind: 'claude_code', available: true, signed_in: true, model: 'claude-opus-5-5' },
  busy: false,
  queued: 0,
};

function macRecord(info: Partial<CloudMacInfo> = {}, seenAt = Date.now()): CloudRecord {
  const full: CloudMacInfo = { id: MAC, name: 'Studio', version: '1.0', status, allowsPhones: true, ...info };
  return { type: 'Mac', name: `mac.${MAC}`, fields: { seenAt, info: JSON.stringify(full) } };
}

function threadRecord(summary: Partial<ThreadSummary> & { id: string }): CloudRecord {
  const full: ThreadSummary = {
    title: summary.id,
    created_at: 1,
    updated_at: 1,
    status: 'idle',
    preview: '',
    kind: summary.id === 'main' ? 'main' : 'side',
    ...summary,
  };
  return { type: 'Thread', name: `thread.${MAC}.${full.id}`, fields: { mac: MAC, updatedAt: full.updated_at, json: JSON.stringify(full) } };
}

function eventRecord(threadId: string, event: Event): CloudRecord {
  return {
    type: 'Event',
    name: `event.${MAC}.${threadId}.${event.id}`,
    fields: { mac: MAC, thread: threadId, seq: event.seq, json: JSON.stringify(event) },
  };
}

function replyRecord(uuid: string, result: object, device = DEVICE): CloudRecord {
  return { type: 'Reply', name: `reply.${MAC}.${uuid}`, fields: { mac: MAC, device, json: JSON.stringify(result) } };
}

function emit(name: string, event: object) {
  for (const listener of mockNative.listeners[name] ?? []) listener(event);
}
const change = (changed: CloudRecord[], deleted: { type: string; name: string }[] = []) =>
  emit('onChanges', { changed, deleted });

let openCloudConnection: typeof import('../cloudSocket').openCloudConnection;
let COMMAND_TIMEOUT_MS: number;

// A fresh module each time: the copy and the commands awaiting replies are module state.
beforeEach(() => {
  jest.useFakeTimers();
  jest.resetModules();
  mockNative.listeners = {};
  mockNative.account = 'available';
  mockNative.records = [macRecord()];
  mockNative.commands = [];
  mockNative.cancelled = [];
  mockNative.deletedReplies = [];
  mockNative.fetches = 0;
  mockNative.uuids = 0;
  ({ openCloudConnection, COMMAND_TIMEOUT_MS } = jest.requireActual<typeof import('../cloudSocket')>('../cloudSocket'));
});

afterEach(() => {
  jest.useRealTimers();
});

async function open(): Promise<{ connection: Connection; pushes: Push[]; closed: string[] }> {
  const connection = await openCloudConnection({ macId: MAC, deviceId: DEVICE });
  const pushes: Push[] = [];
  const closed: string[] = [];
  connection.attach({ onPush: (push) => pushes.push(push), onClose: (reason) => closed.push(reason) });
  return { connection, pushes, closed };
}

const user = (id: string, seq: number, at: number, extra: object = {}): Event => ({ id, seq, at, kind: 'user', text: id, ...extra });

describe('openCloudConnection', () => {
  it('answers reads from the synced copy at once, sending nothing to the Mac', async () => {
    mockNative.records.push(
      threadRecord({ id: 'side', updated_at: 50 }),
      threadRecord({ id: 'main', updated_at: 10 }),
      eventRecord('main', { id: 'task-1', seq: 9, at: 2, kind: 'task', status: 'done', started_at: 2, ended_at: 9, task_id: 't1' }),
      eventRecord('main', user('ask', 1, 1, { task_id: 't1' })),
      eventRecord('main', { id: 's1', seq: 3, at: 3, kind: 'step', tool: 'click', title: 'Clicking', status: 'done', task_id: 't1', app: { name: 'Mail' } }),
      eventRecord('main', { id: 's2', seq: 4, at: 4, kind: 'step', tool: 'web_search', title: 'Searching', status: 'done', task_id: 't1' }),
      eventRecord('main', { id: 'reply', seq: 8, at: 5, kind: 'assistant', text: 'Sent.', streaming: false, task_id: 't1' }),
      eventRecord('side', user('elsewhere', 1, 1)),
    );
    const { connection } = await open();

    expect(await connection.hello(DEVICE, '', '1.0.0')).toEqual({ mac: { id: MAC, name: 'Studio' }, protocol: 1 });
    expect(await connection.request('status', {})).toEqual(status);
    expect((await connection.request('ping', {})).at).toEqual(expect.any(Number));
    const { threads } = await connection.request('threads.list', {});
    expect(threads.map((thread) => thread.id)).toEqual(['main', 'side']);
    const main = await connection.request('thread.get', { thread_id: 'main' });
    // In the order they happened, not by `seq` (which grows with every update).
    expect(main.events.map((event) => event.id)).toEqual(['ask', 'task-1', 's1', 's2', 'reply']);
    expect(await connection.request('tasks.list', {})).toEqual({
      tasks: [
        { task_id: 't1', thread_id: 'main', title: 'ask', status: 'done', started_at: 2, ended_at: 9, step_count: 1, apps: ['Mail'] },
      ],
    });
    await expect(connection.request('thread.get', { thread_id: 'gone' })).rejects.toMatchObject({ code: 'not_found' });
    expect(mockNative.commands).toHaveLength(0);
  });

  it('sends other requests as commands and resolves each from its reply', async () => {
    const { connection } = await open();
    const sending = connection.request('message.send', { text: 'hey' });
    await jest.advanceTimersByTimeAsync(0);

    expect(mockNative.commands).toHaveLength(1);
    const [command] = mockNative.commands;
    expect(command).toMatchObject({ mac: MAC, device: DEVICE, uuid: 'uuid-1' });
    // Exactly what the local network would carry, with the command's uuid as its id.
    expect(JSON.parse(command.json)).toEqual({ type: 'message.send', text: 'hey', id: 'uuid-1' });

    // Another iPhone's reply is neither taken nor deleted.
    change([replyRecord('uuid-1', { type: 'result', id: 'uuid-1', ok: true, data: { thread_id: 'x' } }, 'another-device')]);
    await jest.advanceTimersByTimeAsync(0);
    expect(mockNative.deletedReplies).toHaveLength(0);

    const data = { thread_id: 'main', event_id: 'msg-1', task_id: 't9' };
    change([replyRecord('uuid-1', { type: 'result', id: 'uuid-1', ok: true, data })]);
    expect(await sending).toEqual(data);
    expect(mockNative.deletedReplies).toEqual([`reply.${MAC}.uuid-1`]);
  });

  it('passes on the Mac’s error, and deletes replies nobody waits for', async () => {
    const { connection } = await open();
    const stopping = connection.request('task.stop', { task_id: 't1' });
    await jest.advanceTimersByTimeAsync(0);
    change([
      replyRecord('uuid-1', { type: 'result', id: 'uuid-1', ok: false, error: { code: 'not_found', message: 'No task.' } }),
      replyRecord('old-uuid', { type: 'result', id: 'old-uuid', ok: true, data: {} }),
    ]);
    await expect(stopping).rejects.toMatchObject({ code: 'not_found', message: 'No task.' });
    expect(mockNative.deletedReplies).toEqual([`reply.${MAC}.uuid-1`, `reply.${MAC}.old-uuid`]);
  });

  it('fails a command without a reply in 30 seconds with timeout', async () => {
    const { connection } = await open();
    const sending = connection.request('message.send', { text: 'hey' });
    const settled = sending.catch((error: unknown) => error);
    await jest.advanceTimersByTimeAsync(COMMAND_TIMEOUT_MS - 1);
    expect(mockNative.commands).toHaveLength(1);
    await jest.advanceTimersByTimeAsync(1);
    expect(await settled).toMatchObject({ code: 'timeout' });
  });

  it('takes back an unanswered message when it is sent again, so it isn’t said twice', async () => {
    const { connection } = await open();
    const first = connection.request('message.send', { text: 'hey', thread_id: 'side' }).catch(() => undefined);
    await jest.advanceTimersByTimeAsync(COMMAND_TIMEOUT_MS);
    await first;

    void connection.request('message.send', { text: 'other' }).catch(() => undefined);
    await jest.advanceTimersByTimeAsync(0);
    expect(mockNative.cancelled).toHaveLength(0);

    void connection.request('message.send', { text: 'hey', thread_id: 'side' }).catch(() => undefined);
    await jest.advanceTimersByTimeAsync(0);
    expect(mockNative.cancelled).toEqual([`command.${MAC}.uuid-1`]);
    expect(mockNative.commands).toHaveLength(3);
  });

  it('pushes events, status and frames as their records arrive', async () => {
    const { pushes } = await open();
    const later = user('later', 2, 20);
    const earlier = { id: 'earlier', seq: 5, at: 10, kind: 'assistant', text: 'Hi', streaming: false } as Event;
    change([
      eventRecord('main', later),
      eventRecord('main', earlier),
      { ...eventRecord('main', user('elsewhere', 1, 1)), name: 'event.mac-2.main.elsewhere', fields: { ...eventRecord('main', user('elsewhere', 1, 1)).fields, mac: 'mac-2' } },
    ]);
    expect(pushes).toEqual([
      { type: 'event', thread_id: 'main', event: earlier },
      { type: 'event', thread_id: 'main', event: later },
    ]);

    pushes.length = 0;
    const busy: Status = { ...status, busy: true, running_task: { task_id: 't1', thread_id: 'main' } };
    const record = macRecord({ status: busy });
    mockNative.records = [record];
    change([record]);
    expect(pushes).toEqual([{ type: 'status', status: busy }]);

    pushes.length = 0;
    change([
      {
        type: 'Frame',
        name: `frame.${MAC}.t1`,
        fields: { seq: 7, at: 1234, image: 'SlBFRw==', meta: JSON.stringify({ task_id: 't1', app: 'Mail', window: 'New Message', width: 900, height: 600 }) },
      },
    ]);
    expect(pushes).toEqual([
      { type: 'frame', task_id: 't1', app: 'Mail', window: 'New Message', width: 900, height: 600, format: 'jpeg', data: 'SlBFRw==', seq: 7, at: 1234 },
    ]);
  });

  it('fetches every 30 seconds, and every 2 while Aero works or a command waits', async () => {
    const { connection } = await open();
    await jest.advanceTimersByTimeAsync(0);
    const start = mockNative.fetches;
    await jest.advanceTimersByTimeAsync(29_000);
    expect(mockNative.fetches).toBe(start);
    await jest.advanceTimersByTimeAsync(1_000);
    expect(mockNative.fetches).toBe(start + 1);

    // A command waiting for its reply: soon, and then every 2 seconds.
    void connection.request('live.watch', { task_id: 't1' }).catch(() => undefined);
    await jest.advanceTimersByTimeAsync(2_000);
    expect(mockNative.fetches).toBe(start + 2);
    await jest.advanceTimersByTimeAsync(4_000);
    expect(mockNative.fetches).toBe(start + 4);
    change([replyRecord('uuid-1', { type: 'result', id: 'uuid-1', ok: true, data: {} })]);

    // Aero at work.
    const record = macRecord({ status: { ...status, running_task: { task_id: 't1', thread_id: 'main' } } });
    mockNative.records = [record];
    change([record]);
    await jest.advanceTimersByTimeAsync(6_000);
    expect(mockNative.fetches).toBe(start + 7);
  });

  it('won’t open without iCloud, the Mac in it, or the Mac allowing iPhones', async () => {
    mockNative.account = 'noAccount';
    await expect(openCloudConnection({ macId: MAC, deviceId: DEVICE })).rejects.toMatchObject({ code: 'unreachable' });

    mockNative.account = 'available';
    const missing = openCloudConnection({ macId: 'mac-9', deviceId: DEVICE }).catch((error: unknown) => error);
    await jest.advanceTimersByTimeAsync(0);
    expect(mockNative.fetches).toBe(1);
    expect(await missing).toMatchObject({ code: 'unreachable' });
  });

  it('won’t open, and closes, when the Mac doesn’t allow iPhones on the Apple ID', async () => {
    const { closed } = await open();
    change([macRecord({ allowsPhones: false })]);
    expect(closed).toEqual(['icloud off']);
    await expect(openCloudConnection({ macId: MAC, deviceId: DEVICE })).rejects.toMatchObject({ code: 'icloud_off' });
  });

  it('closes when iCloud signs out, failing what was waiting', async () => {
    const { connection, closed } = await open();
    const sending = connection.request('message.send', { text: 'hey' }).catch((error: unknown) => error);
    await jest.advanceTimersByTimeAsync(0);
    emit('onAccountChange', { status: 'noAccount' });
    expect(closed).toEqual(['icloud signed out']);
    expect(await sending).toMatchObject({ code: 'disconnected' });
  });
});
