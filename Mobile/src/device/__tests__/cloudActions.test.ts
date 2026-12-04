import { AppState } from 'react-native';

import type { CloudRecord } from '../../../modules/hench-cloud';
import type { ActionResult } from '@/link/protocol';
import { useLink } from '@/state/store';

import { useAccess } from '../access';
import { ACTION_FRESH_MS, startCloudActions, takeAction } from '../cloudActions';
import { makeFakeDevice } from '../testing/fakeDevice';

const mockDevice = makeFakeDevice();

jest.mock('../../../modules/hench-device', () => ({
  __esModule: true,
  get default() {
    return mockDevice.present ? mockDevice.module : null;
  },
}));

// A stand-in for iCloud: the copy, and the commands the phone saves.
const mockCloud = {
  listeners: {} as Record<string, ((event: unknown) => void)[]>,
  records: [] as CloudRecord[],
  commands: [] as { mac: string; device: string; uuid: string; json: string }[],
  forgotten: [] as string[],
  /** What had happened when each command was saved. */
  openedWhenSaved: [] as string[][],
};

jest.mock('../../../modules/hench-cloud', () => ({
  __esModule: true,
  default: {
    addListener: (name: string, listener: (event: unknown) => void) => {
      (mockCloud.listeners[name] ??= []).push(listener);
      return { remove() {} };
    },
    accountStatus: async () => 'available',
    start: async () => undefined,
    records: async () => mockCloud.records,
    fetchNow: async () => undefined,
    saveCommand: async (mac: string, device: string, uuid: string, json: string) => {
      mockCloud.commands.push({ mac, device, uuid, json });
      mockCloud.openedWhenSaved.push([...mockDevice.opened]);
    },
    forget: async (name: string) => {
      mockCloud.forgotten.push(name);
    },
  },
}));

jest.mock('@/link/vault', () => ({ deviceId: async () => 'device-1' }));

const MAC = 'mac-1';
const DEVICE = 'device-1';
let uuids = 0;

function actionRecord(
  name: string,
  args: Record<string, unknown>,
  options: { mac?: string; device?: string; at?: number; uuid?: string } = {},
): CloudRecord {
  const mac = options.mac ?? MAC;
  const uuid = options.uuid ?? `uuid-${++uuids}`;
  return {
    type: 'Action',
    name: `action.${mac}.${uuid}`,
    fields: {
      mac,
      device: options.device ?? DEVICE,
      at: options.at ?? Date.now(),
      json: JSON.stringify({ type: 'action', id: uuid, name, args }),
    },
  };
}

function answers(): ActionResult[] {
  return mockCloud.commands.map((command) => JSON.parse(command.json));
}

function setFront(front: boolean) {
  (AppState as { currentState: string }).currentState = front ? 'active' : 'background';
}

beforeEach(() => {
  mockDevice.reset();
  mockCloud.records = [];
  mockCloud.commands = [];
  mockCloud.forgotten = [];
  mockCloud.openedWhenSaved = [];
  setFront(true);
  useAccess.setState({ alarms: 'notDetermined', location: 'notDetermined', wanted: [], loaded: false });
  useLink.setState({
    mac: { id: MAC, name: 'Studio', hosts: [], port: 47800, fingerprint: '', paired_at: 1, icloud: true },
  });
});

it('runs an action for this iPhone and answers with an action.result command named for it', async () => {
  const record = actionRecord('iphone_timer', { action: 'set', seconds: 300, label: 'Tea' }, { uuid: 'abc-1' });
  await takeAction(record);
  expect(mockCloud.commands).toEqual([{ mac: MAC, device: DEVICE, uuid: 'abc-1', json: expect.any(String) }]);
  expect(answers()).toEqual([
    {
      type: 'action.result',
      id: 'abc-1',
      ok: true,
      data: { id: 'timer-1', label: 'Tea', seconds: 300, ends_at: 1_300_000, state: 'countdown' },
    },
  ]);
  // Taken: out of the copy, so a relaunch doesn't run it again. The Mac deletes it in iCloud.
  expect(mockCloud.forgotten).toEqual([record.name]);
});

it('runs it once, however often the record comes', async () => {
  const record = actionRecord('iphone_timer', { seconds: 60 });
  await takeAction(record);
  await takeAction(record);
  expect(mockDevice.alarms).toHaveLength(1);
  expect(mockCloud.commands).toHaveLength(1);
});

it('leaves another iPhone’s actions, and another Mac’s', async () => {
  await takeAction(actionRecord('iphone_timer', { seconds: 60 }, { device: 'device-2' }));
  await takeAction(actionRecord('iphone_timer', { seconds: 60 }, { mac: 'mac-2' }));
  expect(mockDevice.calls).toEqual([]);
  expect(mockCloud.commands).toEqual([]);
  expect(mockCloud.forgotten).toEqual([]);
});

it('takes one addressed to the device id the Mac gave this iPhone', async () => {
  useLink.setState((state) => ({ mac: state.mac && { ...state.mac, device_id: 'linked-1' } }));
  await takeAction(actionRecord('iphone_timer', { seconds: 60 }, { device: 'linked-1' }));
  expect(mockCloud.commands).toEqual([expect.objectContaining({ device: 'linked-1' })]);
});

it('doesn’t do an action late: one the Mac has stopped waiting for is dropped', async () => {
  const record = actionRecord('iphone_timer', { seconds: 60 }, { at: Date.now() - ACTION_FRESH_MS - 1 });
  await takeAction(record);
  expect(mockDevice.calls).toEqual([]);
  expect(mockCloud.commands).toEqual([]);
  expect(mockCloud.forgotten).toEqual([record.name]);
});

it('answers while the app isn’t in front: a permission it can’t ask for is offered next time', async () => {
  setFront(false);
  mockDevice.status.alarms = 'notDetermined';
  await takeAction(actionRecord('iphone_alarm', { at: '07:00' }));
  await takeAction(actionRecord('iphone_open', { url: 'https://example.com' }));
  expect(answers().map((answer) => (answer.ok ? 'ok' : answer.error.code))).toEqual([
    'permission_denied',
    'unavailable',
  ]);
  expect(mockDevice.prompts).toEqual([]);
  expect(useAccess.getState().wanted).toEqual(['alarms']);
});

it('saves the answer before opening anything (the app leaves the front then)', async () => {
  await takeAction(actionRecord('iphone_open', { url: 'maps://?daddr=Home' }));
  expect(mockCloud.openedWhenSaved).toEqual([[]]);
  expect(mockDevice.opened).toEqual(['maps://?daddr=Home']);
});

it('starts with the actions already in the copy, then takes new ones as they come', async () => {
  const waiting = actionRecord('iphone_timer', { seconds: 30 });
  const old = actionRecord('iphone_timer', { seconds: 45 }, { at: Date.now() - 5 * 60_000 });
  mockCloud.records = [waiting, old];
  expect(await startCloudActions()).toBe(true);
  await flush();
  expect(mockDevice.alarms.map((entry) => entry.seconds)).toEqual([30]);

  const next = actionRecord('iphone_location', {});
  for (const listener of mockCloud.listeners.onChanges ?? []) listener({ changed: [next], deleted: [] });
  await flush();
  expect(answers().map((answer) => answer.ok)).toEqual([true, true]);
  expect(answers()[1]).toMatchObject({ data: { place: 'Valencia St, San Francisco' } });
});

async function flush() {
  for (let i = 0; i < 10; i++) await new Promise((resolve) => setTimeout(resolve, 0));
}
