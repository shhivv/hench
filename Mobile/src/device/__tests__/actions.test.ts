import { Connection } from '@/link/client';
import { parseIncoming, type ActionPush, type ActionResult, type Push } from '@/link/protocol';

import { useAccess } from '../access';
import { answerAction, firstTime, LOCATION_TIMEOUT_MS, parseAt, runAction } from '../actions';
import { makeFakeDevice } from '../testing/fakeDevice';

const mockDevice = makeFakeDevice();

jest.mock('../../../modules/hench-device', () => ({
  __esModule: true,
  get default() {
    return mockDevice.present ? mockDevice.module : null;
  },
}));

// The local network's socket isn't opened here.
jest.mock('../../../modules/hench-socket', () => ({ __esModule: true, default: {} }));

let ids = 0;
function action(name: string, args: Record<string, unknown> = {}): ActionPush {
  return { type: 'action', id: `action-${++ids}`, name, args };
}

async function run(name: string, args: Record<string, unknown> = {}, inFront = true) {
  const { result, after } = await runAction(action(name, args), inFront);
  await after?.();
  return result;
}

function failure(result: ActionResult) {
  if (result.ok) throw new Error(`expected a failure, got ${JSON.stringify(result.data)}`);
  return result.error;
}

function data(result: ActionResult) {
  if (!result.ok) throw new Error(`${result.error.code}: ${result.error.message}`);
  return result.data;
}

beforeEach(() => {
  mockDevice.reset();
  useAccess.setState({ alarms: 'notDetermined', location: 'notDetermined', wanted: [], loaded: false });
});

describe('timers', () => {
  it('sets one and answers with its id and when it ends', async () => {
    const result = await run('iphone_timer', { action: 'set', seconds: 600, label: ' Pasta ' });
    expect(result.type).toBe('action.result');
    expect(data(result)).toEqual({
      id: 'timer-1',
      label: 'Pasta',
      seconds: 600,
      ends_at: 1_600_000,
      state: 'countdown',
    });
    expect(mockDevice.calls).toEqual([{ name: 'setTimer', args: [600, 'Pasta'] }]);
  });

  it('sets one when no action is given', async () => {
    expect(data(await run('iphone_timer', { seconds: 90.4 }))).toMatchObject({ seconds: 90 });
  });

  it('lists only timers, and cancels one by id', async () => {
    await run('iphone_timer', { seconds: 60 });
    await run('iphone_alarm', { action: 'set', at: '07:30' });
    const listed = data(await run('iphone_timer', { action: 'list' }));
    expect(listed).toEqual({ timers: [{ id: 'timer-1', seconds: 60, ends_at: 1_060_000, state: 'countdown' }] });
    expect(data(await run('iphone_timer', { action: 'cancel', id: 'timer-1' }))).toEqual({ cancelled: 'timer-1' });
    expect(data(await run('iphone_timer', { action: 'list' }))).toEqual({ timers: [] });
  });

  it('says which arguments are wrong', async () => {
    expect(failure(await run('iphone_timer', { action: 'set' })).code).toBe('invalid');
    expect(failure(await run('iphone_timer', { seconds: 0 })).code).toBe('invalid');
    expect(failure(await run('iphone_timer', { seconds: 2 * 24 * 3600 })).code).toBe('invalid');
    expect(failure(await run('iphone_timer', { action: 'pause' })).code).toBe('invalid');
    expect(failure(await run('iphone_timer', { action: 'cancel' })).code).toBe('invalid');
    const missing = failure(await run('iphone_timer', { action: 'cancel', id: 'nope' }));
    expect(missing).toEqual({ code: 'invalid', message: expect.stringContaining('list shows') });
    expect(mockDevice.calls.filter((call) => call.name === 'setTimer')).toEqual([]);
  });

  it('is unsupported before iOS 26, listing included', async () => {
    mockDevice.status.alarms = 'unsupported';
    expect(failure(await run('iphone_timer', { seconds: 60 }))).toEqual({
      code: 'unsupported',
      message: expect.stringContaining('iOS 26'),
    });
    expect(failure(await run('iphone_timer', { action: 'list' })).code).toBe('unsupported');
  });

  it('turns a full iPhone into a failure that says so', async () => {
    mockDevice.failNext = { code: 'limit', message: 'full' };
    expect(failure(await run('iphone_timer', { seconds: 60 }))).toEqual({
      code: 'failed',
      message: expect.stringContaining('cancel one first'),
    });
  });
});

describe('alarms', () => {
  it('sets one at a time of day', async () => {
    const result = data(await run('iphone_alarm', { action: 'set', at: '7:05', label: 'Gym' }));
    expect(mockDevice.calls).toEqual([{ name: 'setAlarm', args: [7, 5, null, [], 'Gym'] }]);
    expect(result).toEqual({ id: 'alarm-1', label: 'Gym', time: '07:05', fires_at: 2_000_000, state: 'scheduled' });
  });

  it('sets one on a day, in local time', async () => {
    const day = new Date();
    day.setDate(day.getDate() + 1);
    const at = `${day.getFullYear()}-${String(day.getMonth() + 1).padStart(2, '0')}-${String(day.getDate()).padStart(2, '0')}T06:45`;
    await run('iphone_alarm', { at });
    const expected = new Date(day.getFullYear(), day.getMonth(), day.getDate(), 6, 45).getTime();
    expect(mockDevice.calls[0]).toEqual({ name: 'setAlarm', args: [6, 45, expected, [], null] });
  });

  it('repeats on weekdays (1 is Sunday), in order and once each, without a day', async () => {
    await run('iphone_alarm', { at: '2030-01-07T06:30', repeats: [6, 2, 2, 4] });
    expect(mockDevice.calls[0]).toEqual({ name: 'setAlarm', args: [6, 30, null, [2, 4, 6], null] });
  });

  it('refuses a time that has passed, a bad time and bad weekdays', async () => {
    expect(failure(await run('iphone_alarm', { at: '2020-01-01T07:00' }))).toEqual({
      code: 'invalid',
      message: 'That time has already passed.',
    });
    expect(failure(await run('iphone_alarm', { at: 'tomorrow morning' })).code).toBe('invalid');
    expect(failure(await run('iphone_alarm', { at: '25:00' })).code).toBe('invalid');
    expect(failure(await run('iphone_alarm', {})).code).toBe('invalid');
    expect(failure(await run('iphone_alarm', { at: '07:00', repeats: [0, 8] })).code).toBe('invalid');
    expect(failure(await run('iphone_alarm', { at: '07:00', repeats: 'weekdays' })).code).toBe('invalid');
    expect(mockDevice.calls).toEqual([]);
  });

  it('lists only alarms', async () => {
    await run('iphone_timer', { seconds: 60 });
    await run('iphone_alarm', { at: '07:30', repeats: [2] });
    expect(data(await run('iphone_alarm', { action: 'list' }))).toEqual({
      alarms: [{ id: 'alarm-2', time: '07:30', repeats: [2], fires_at: 2_000_000, state: 'scheduled' }],
    });
  });
});

describe('parseAt', () => {
  it('reads a time of day, a local day and time, and a moment with an offset', () => {
    expect(parseAt('07:30')).toEqual({ hour: 7, minute: 30 });
    expect(parseAt('23:59:59')).toEqual({ hour: 23, minute: 59 });
    const local = parseAt('2030-03-04T09:15');
    expect(local).toEqual({ hour: 9, minute: 15, date: new Date(2030, 2, 4, 9, 15).getTime() });
    const zoned = parseAt('2030-03-04T09:15:00Z');
    const moment = new Date(Date.UTC(2030, 2, 4, 9, 15));
    expect(zoned).toEqual({ hour: moment.getHours(), minute: moment.getMinutes(), date: moment.getTime() });
    expect(parseAt('9 am')).toBeNull();
    expect(parseAt(730)).toBeNull();
  });
});

describe('permission', () => {
  it('asks with Apple’s prompt the first time, in front, then does it', async () => {
    mockDevice.status.alarms = 'notDetermined';
    expect(data(await run('iphone_timer', { seconds: 60 }))).toMatchObject({ id: 'timer-1' });
    expect(mockDevice.prompts).toEqual(['alarms']);
    expect(useAccess.getState().alarms).toBe('authorized');
  });

  it('says where to allow it when the prompt is turned down', async () => {
    mockDevice.status.alarms = 'notDetermined';
    mockDevice.answer.alarms = 'denied';
    expect(failure(await run('iphone_timer', { seconds: 60 }))).toEqual({
      code: 'permission_denied',
      message: expect.stringContaining('Settings'),
    });
    expect(mockDevice.calls).toEqual([]);
  });

  it('can’t ask while the app isn’t in front: fails, and offers Allow next time', async () => {
    mockDevice.status.alarms = 'notDetermined';
    expect(failure(await run('iphone_timer', { seconds: 60 }, false))).toEqual({
      code: 'permission_denied',
      message: expect.stringContaining('next time they open Hench'),
    });
    expect(mockDevice.prompts).toEqual([]);
    expect(mockDevice.wanted).toEqual(['alarms']);
    expect(useAccess.getState().wanted).toEqual(['alarms']);
  });

  it('doesn’t ask again once turned off, and says where to turn it on', async () => {
    mockDevice.status.location = 'denied';
    const error = failure(await run('iphone_location'));
    expect(error.code).toBe('permission_denied');
    expect(error.message).toContain('Location Services');
    expect(mockDevice.prompts).toEqual([]);
  });

  it('doesn’t ask to list or cancel', async () => {
    mockDevice.status.alarms = 'notDetermined';
    expect(data(await run('iphone_timer', { action: 'list' }, false))).toEqual({ timers: [] });
    expect(mockDevice.prompts).toEqual([]);
    expect(mockDevice.wanted).toEqual([]);
  });
});

describe('location', () => {
  it('answers with one fix and the place', async () => {
    expect(data(await run('iphone_location'))).toEqual({
      latitude: 37.76,
      longitude: -122.42,
      accuracy_m: 35,
      at: 1_000,
      place: 'Valencia St, San Francisco',
    });
    expect(mockDevice.calls).toEqual([{ name: 'currentLocation', args: [LOCATION_TIMEOUT_MS] }]);
  });

  it('is unavailable while the app isn’t in front', async () => {
    expect(failure(await run('iphone_location', {}, false)).code).toBe('unavailable');
    expect(mockDevice.calls).toEqual([]);
  });

  it('times out, or can’t tell, with the native side’s reason', async () => {
    mockDevice.failNext = { code: 'timeout', message: 'slow' };
    expect(failure(await run('iphone_location')).code).toBe('timeout');
    mockDevice.failNext = { code: 'unavailable', message: 'no fix' };
    expect(failure(await run('iphone_location')).code).toBe('unavailable');
    mockDevice.failNext = { code: 'denied', message: 'off' };
    expect(failure(await run('iphone_location')).code).toBe('permission_denied');
  });
});

describe('opening things', () => {
  it('answers first, then opens', async () => {
    const { result, after } = await runAction(action('iphone_open', { url: 'maps://?daddr=Ferry+Building' }), true);
    expect(data(result)).toEqual({ opened: 'maps://?daddr=Ferry+Building' });
    expect(mockDevice.opened).toEqual([]);
    await after?.();
    expect(mockDevice.opened).toEqual(['maps://?daddr=Ferry+Building']);
  });

  it('opens any link but file:, javascript: and data: ones', async () => {
    expect((await run('iphone_open', { url: 'https://example.com' })).ok).toBe(true);
    expect((await run('iphone_open', { url: 'shortcuts://run-shortcut?name=Home' })).ok).toBe(true);
    expect((await run('iphone_open', { url: 'music://' })).ok).toBe(true);
    expect(failure(await run('iphone_open', { url: 'file:///etc/hosts' })).code).toBe('invalid');
    expect(failure(await run('iphone_open', { url: 'JavaScript:alert(1)' })).code).toBe('invalid');
    expect(failure(await run('iphone_open', { url: 'data:text/html,hi' })).code).toBe('invalid');
    expect(failure(await run('iphone_open', { url: 'example.com' })).code).toBe('invalid');
    expect(failure(await run('iphone_open', {})).code).toBe('invalid');
    expect(mockDevice.opened).toEqual(['https://example.com', 'shortcuts://run-shortcut?name=Home', 'music://']);
    // iOS can only be asked about the schemes Hench lists; any other opens without asking.
    expect(mockDevice.calls.map((call) => call.args[0])).toEqual([
      'https://example.com',
      'shortcuts://run-shortcut?name=Home',
    ]);
  });

  it('is unavailable while the app isn’t in front', async () => {
    const error = failure(await run('iphone_open', { url: 'https://example.com' }, false));
    expect(error.code).toBe('unavailable');
    expect(mockDevice.opened).toEqual([]);
  });

  it('fails when nothing opens the link', async () => {
    mockDevice.canOpen = false;
    expect(failure(await run('iphone_open', { url: 'https://example.com' })).code).toBe('failed');
    expect(mockDevice.opened).toEqual([]);
  });
});

describe('anything else', () => {
  it('is invalid for a tool the iPhone doesn’t have', async () => {
    expect(failure(await run('iphone_flashlight')).code).toBe('invalid');
  });

  it('is unsupported on a build without the native side', async () => {
    mockDevice.present = false;
    expect(failure(await run('iphone_timer', { seconds: 60 }))).toEqual({
      code: 'unsupported',
      message: expect.stringContaining('updating Hench'),
    });
  });
});

describe('on the local network', () => {
  /** A connection whose Mac acknowledges each answer, as it does every request. */
  function connect() {
    const sent: Record<string, unknown>[] = [];
    const connection: Connection = new Connection(
      {
        send: (text: string) => {
          const message = JSON.parse(text);
          sent.push(message);
          queueMicrotask(() =>
            connection.receive(JSON.stringify({ type: 'result', id: message.id, ok: true, data: {} })),
          );
          return true;
        },
        close: () => {},
      },
      'mac.local',
    );
    const pushes: Push[] = [];
    connection.attach({ onPush: (push) => pushes.push(push), onClose: () => {} });
    return { connection, sent, pushes };
  }

  it('takes the Mac’s action push and answers with its id, as a request the Mac acknowledges', async () => {
    const { connection, sent, pushes } = connect();
    const push = { type: 'action', id: 'uuid-1', name: 'iphone_timer', args: { action: 'set', seconds: 600 } };
    connection.receive(JSON.stringify(push));
    expect(pushes).toEqual([push]);

    await answerAction(pushes[0] as ActionPush, connection, true);
    expect(sent).toEqual([
      {
        type: 'action.result',
        id: 'uuid-1',
        ok: true,
        data: { id: 'timer-1', seconds: 600, ends_at: 1_600_000, state: 'countdown' },
      },
    ]);
  });

  it('answers a failure with its code', async () => {
    const { connection, sent } = connect();
    mockDevice.status.alarms = 'notDetermined';
    await answerAction(
      { type: 'action', id: 'uuid-2', name: 'iphone_alarm', args: { at: '07:00' } },
      connection,
      false,
    );
    expect(sent).toEqual([
      {
        type: 'action.result',
        id: 'uuid-2',
        ok: false,
        error: { code: 'permission_denied', message: expect.stringContaining('next time') },
      },
    ]);
  });

  it('runs an action once, even if it comes again', async () => {
    const { connection, sent } = connect();
    const push: ActionPush = { type: 'action', id: 'uuid-3', name: 'iphone_timer', args: { seconds: 5 } };
    await answerAction(push, connection, true);
    await answerAction(push, connection, true);
    expect(sent).toHaveLength(1);
    expect(mockDevice.alarms).toHaveLength(1);
    expect(firstTime('uuid-3')).toBe(false);
  });

  it('parses only well-formed actions', () => {
    expect(parseIncoming(JSON.stringify({ type: 'action', id: 'a', name: 'iphone_location' }))).toEqual({
      type: 'action',
      id: 'a',
      name: 'iphone_location',
      args: {},
    });
    expect(parseIncoming(JSON.stringify({ type: 'action', name: 'iphone_location' }))).toBeNull();
    expect(parseIncoming(JSON.stringify({ type: 'action', id: 'a' }))).toBeNull();
  });
});
