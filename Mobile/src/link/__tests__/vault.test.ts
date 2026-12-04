const mockStore = new Map<string, string>();

jest.mock('expo-secure-store', () => ({
  WHEN_UNLOCKED_THIS_DEVICE_ONLY: 0,
  getItemAsync: jest.fn(async (key: string) => mockStore.get(key) ?? null),
  setItemAsync: jest.fn(async (key: string, value: string) => void mockStore.set(key, value)),
  deleteItemAsync: jest.fn(async (key: string) => void mockStore.delete(key)),
}));
jest.mock('expo-application', () => ({ nativeApplicationVersion: '1.0.0' }));
jest.mock('expo-crypto', () => ({ randomUUID: () => 'new-id' }));
jest.mock('expo-device', () => ({}));

import { adoptEarlierKeys, deviceId, loadPairing } from '../vault';

const mac = { id: 'mac', name: 'Mac', hosts: ['mac.local'], port: 47800, fingerprint: 'fp', paired_at: 1 };

beforeEach(() => mockStore.clear());

describe('adoptEarlierKeys', () => {
  it('carries the id and the pairing over from the earlier names, and deletes those', async () => {
    mockStore.set('aero.device_id', 'this-iphone');
    mockStore.set('aero.mac', JSON.stringify(mac));
    mockStore.set('aero.device_token', 'token');
    mockStore.set('aero.relay', 'wss://relay');
    await adoptEarlierKeys();
    expect(await deviceId()).toBe('this-iphone');
    expect(await loadPairing()).toEqual({ mac, token: 'token' });
    expect([...mockStore.keys()].filter((key) => key.startsWith('aero.'))).toEqual([]);
  });

  it('keeps what Hench already has, and does nothing without earlier keys', async () => {
    mockStore.set('hench.mac', JSON.stringify({ ...mac, name: 'Newer' }));
    mockStore.set('aero.mac', JSON.stringify(mac));
    await adoptEarlierKeys();
    expect(JSON.parse(mockStore.get('hench.mac') ?? '{}').name).toBe('Newer');
    mockStore.clear();
    await adoptEarlierKeys();
    expect(mockStore.size).toBe(0);
  });
});
