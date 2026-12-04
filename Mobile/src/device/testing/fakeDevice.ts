import type { Authorization, NativeAlarm, NativeFix } from '../../../modules/hench-device';

/**
 * A stand-in for the native module (modules/hench-device): what Hench may use, the answers Apple's prompts get, the timers
 * and alarms set, what was opened. Tests point `jest.mock` at `fakeDevice.module` (or at null for an older build).
 */
export function makeFakeDevice() {
  const fake = {
    present: true,
    status: { alarms: 'authorized', location: 'authorized' } as Record<'alarms' | 'location', Authorization>,
    /** What each prompt is answered with. */
    answer: { alarms: 'authorized', location: 'authorized' } as Record<'alarms' | 'location', Authorization>,
    prompts: [] as string[],
    alarms: [] as NativeAlarm[],
    wanted: [] as string[],
    opened: [] as string[],
    settingsOpened: 0,
    canOpen: true,
    fix: {
      latitude: 37.76,
      longitude: -122.42,
      accuracy_m: 35,
      at: 1_000,
      place: 'Valencia St, San Francisco',
    } as NativeFix,
    /** The next native call to fail, with this code. */
    failNext: null as { code: string; message: string } | null,
    calls: [] as { name: string; args: unknown[] }[],
    ids: 0,
    reset() {
      fake.present = true;
      fake.status = { alarms: 'authorized', location: 'authorized' };
      fake.answer = { alarms: 'authorized', location: 'authorized' };
      fake.prompts = [];
      fake.alarms = [];
      fake.wanted = [];
      fake.opened = [];
      fake.settingsOpened = 0;
      fake.canOpen = true;
      fake.failNext = null;
      fake.calls = [];
      fake.ids = 0;
    },
    module: {} as Record<string, (...args: never[]) => unknown>,
  };

  const failing = (name: string, args: unknown[]) => {
    fake.calls.push({ name, args });
    const failure = fake.failNext;
    if (!failure) return;
    fake.failNext = null;
    throw Object.assign(new Error(failure.message), { code: failure.code });
  };

  fake.module = {
    alarmsAuthorization: async () => fake.status.alarms,
    requestAlarms: async () => {
      fake.prompts.push('alarms');
      fake.status.alarms = fake.answer.alarms;
      return fake.status.alarms;
    },
    setTimer: async (seconds: number, label: string | null) => {
      failing('setTimer', [seconds, label]);
      const entry: NativeAlarm = {
        id: `timer-${++fake.ids}`,
        kind: 'timer',
        state: 'countdown',
        seconds,
        ends_at: 1_000_000 + seconds * 1000,
        ...(label ? { label } : {}),
      };
      fake.alarms.push(entry);
      return entry;
    },
    setAlarm: async (hour: number, minute: number, date: number | null, weekdays: number[], label: string | null) => {
      failing('setAlarm', [hour, minute, date, weekdays, label]);
      const entry: NativeAlarm = {
        id: `alarm-${++fake.ids}`,
        kind: 'alarm',
        state: 'scheduled',
        time: `${String(hour).padStart(2, '0')}:${String(minute).padStart(2, '0')}`,
        fires_at: date ?? 2_000_000,
        ...(weekdays.length ? { repeats: weekdays } : {}),
        ...(label ? { label } : {}),
      };
      fake.alarms.push(entry);
      return entry;
    },
    alarms: async () => {
      failing('alarms', []);
      return fake.alarms;
    },
    cancelAlarm: async (id: string) => {
      failing('cancelAlarm', [id]);
      const before = fake.alarms.length;
      fake.alarms = fake.alarms.filter((entry) => entry.id !== id);
      return fake.alarms.length < before;
    },
    locationAuthorization: async () => fake.status.location,
    requestLocation: async () => {
      fake.prompts.push('location');
      fake.status.location = fake.answer.location;
      return fake.status.location;
    },
    currentLocation: async (timeoutMs: number) => {
      failing('currentLocation', [timeoutMs]);
      return fake.fix;
    },
    canOpenURL: async (url: string) => {
      failing('canOpenURL', [url]);
      return fake.canOpen;
    },
    openURL: async (url: string) => {
      fake.opened.push(url);
      return true;
    },
    openSettings: async () => {
      fake.settingsOpened += 1;
      return true;
    },
    wanted: () => fake.wanted,
    setWanted: (list: string[]) => {
      fake.wanted = list;
    },
  };
  return fake;
}
