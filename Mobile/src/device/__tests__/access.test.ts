import { accessRows, allowAll, allowOffer, dismissWanted, refreshAccess, useAccess, wantAccess } from '../access';
import { makeFakeDevice } from '../testing/fakeDevice';

const mockDevice = makeFakeDevice();

jest.mock('../../../modules/hench-device', () => ({
  __esModule: true,
  get default() {
    return mockDevice.present ? mockDevice.module : null;
  },
}));

beforeEach(() => {
  mockDevice.reset();
  useAccess.setState({ alarms: 'notDetermined', location: 'notDetermined', wanted: [], loaded: false });
});

describe('the rows under Access in Hench’s details', () => {
  it('say how each is on this iPhone, with Set Up or Settings when there’s something to do', () => {
    expect(accessRows({ alarms: 'authorized', location: 'notDetermined' }, true)).toEqual([
      { capability: 'alarms', label: 'Timers & Alarms', detail: 'Allowed on this iPhone', tone: 'ok' },
      {
        capability: 'location',
        label: 'Location',
        detail: 'Asks when needed',
        tone: 'ask',
        action: { kind: 'allow', label: 'Set Up' },
      },
    ]);
    expect(accessRows({ alarms: 'unsupported', location: 'denied' }, true)).toEqual([
      { capability: 'alarms', label: 'Timers & Alarms', detail: 'Needs iOS 26', tone: 'none' },
      {
        capability: 'location',
        label: 'Location',
        detail: 'Off in Settings',
        tone: 'off',
        action: { kind: 'settings', label: 'Settings' },
      },
    ]);
  });

  it('say an older build can’t, without buttons', () => {
    const rows = accessRows({ alarms: 'authorized', location: 'authorized' }, false);
    expect(rows.map((row) => [row.detail, row.action])).toEqual([
      ['Needs a newer Hench', undefined],
      ['Needs a newer Hench', undefined],
    ]);
  });
});

describe('the offer to allow what Hench needed while the app was closed', () => {
  it('is there only for what’s still unanswered', () => {
    expect(allowOffer({ alarms: 'notDetermined', location: 'notDetermined', wanted: [] })).toBeNull();
    expect(allowOffer({ alarms: 'notDetermined', location: 'notDetermined', wanted: ['alarms'] })).toEqual({
      capabilities: ['alarms'],
      title: 'Let Hench set timers and alarms?',
      message: expect.stringContaining('while the app was closed'),
    });
    expect(allowOffer({ alarms: 'denied', location: 'notDetermined', wanted: ['alarms', 'location'] })).toMatchObject({
      capabilities: ['location'],
      title: 'Let Hench use your location?',
    });
    expect(
      allowOffer({ alarms: 'notDetermined', location: 'notDetermined', wanted: ['location', 'alarms'] }),
    ).toMatchObject({ title: 'Let Hench set timers and use your location?' });
  });

  it('is kept across launches, and dropped once answered in Settings', async () => {
    wantAccess('alarms');
    wantAccess('location');
    wantAccess('alarms');
    expect(mockDevice.wanted).toEqual(['alarms', 'location']);
    mockDevice.status.alarms = 'notDetermined';
    mockDevice.status.location = 'authorized';
    useAccess.setState({ wanted: [] });
    const state = await refreshAccess();
    expect(state).toMatchObject({ alarms: 'notDetermined', location: 'authorized', wanted: ['alarms'], loaded: true });
    expect(mockDevice.wanted).toEqual(['alarms']);
  });

  it('asks with Apple’s prompt for each on Allow, and goes away', async () => {
    mockDevice.status = { alarms: 'notDetermined', location: 'notDetermined' };
    wantAccess('alarms');
    wantAccess('location');
    await allowAll(['alarms', 'location']);
    expect(mockDevice.prompts).toEqual(['alarms', 'location']);
    expect(allowOffer(useAccess.getState())).toBeNull();
    expect(mockDevice.wanted).toEqual([]);
  });

  it('goes away on Not Now', () => {
    wantAccess('location');
    dismissWanted();
    expect(useAccess.getState().wanted).toEqual([]);
    expect(mockDevice.wanted).toEqual([]);
  });
});
