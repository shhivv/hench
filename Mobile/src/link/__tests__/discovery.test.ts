import type { CloudRecord } from '../../../modules/hench-cloud';
import { cloudMacFrom, isAway, MAC_AWAY_AFTER_MS, type CloudMac } from '../cloud';
import { cloudSetup, connectsAtOnce, findCloudMacs, STALE_MAC_MS } from '../discovery';

const mockNative = {
  account: 'available' as string,
  records: [] as CloudRecord[],
  fetches: 0,
};

jest.mock('../../../modules/hench-cloud', () => ({
  __esModule: true,
  default: {
    addListener: () => ({ remove() {} }),
    accountStatus: async () => mockNative.account,
    start: async () => undefined,
    records: async () => mockNative.records,
    fetchNow: async () => {
      mockNative.fetches += 1;
    },
  },
}));

const NOW = 1_800_000_000_000;

function mac(id: string, seenAgo = 0, allowsPhones = true): CloudMac {
  return { id, name: id, allowsPhones, seenAt: NOW - seenAgo };
}

function macRecord(id: string, info: object, seenAt: number): CloudRecord {
  return { type: 'Mac', name: `mac.${id}`, fields: { seenAt, info: JSON.stringify({ id, ...info }) } };
}

describe('cloudSetup', () => {
  it('connects at once to the one Mac on the Apple ID', () => {
    const setup = cloudSetup('available', [mac('studio')], NOW);
    expect(setup).toEqual({ kind: 'one', mac: mac('studio') });
    expect(connectsAtOnce(setup, false)).toBe(true);
    // Right after this iPhone was told to forget its Mac, it asks first.
    expect(connectsAtOnce(setup, true)).toBe(false);
  });

  it('lets the person pick between several, the one seen most recently first', () => {
    const setup = cloudSetup('available', [mac('air', 60_000), mac('studio')], NOW);
    expect(setup).toEqual({ kind: 'choose', macs: [mac('studio'), mac('air', 60_000)] });
    expect(connectsAtOnce(setup, false)).toBe(false);
  });

  it('offers a Mac that is asleep, but not one gone for a month', () => {
    expect(cloudSetup('available', [mac('asleep', MAC_AWAY_AFTER_MS * 10)], NOW)).toMatchObject({ kind: 'one' });
    expect(cloudSetup('available', [mac('gone', STALE_MAC_MS + 1)], NOW)).toEqual({ kind: 'none' });
  });

  it('says when the Macs found don’t allow iPhones, and when there are none', () => {
    expect(cloudSetup('available', [mac('studio', 0, false)], NOW)).toEqual({
      kind: 'notAllowed',
      macs: [mac('studio', 0, false)],
    });
    // One that allows them is enough.
    expect(cloudSetup('available', [mac('studio', 0, false), mac('air')], NOW)).toEqual({ kind: 'one', mac: mac('air') });
    expect(cloudSetup('available', [], NOW)).toEqual({ kind: 'none' });
  });

  it('falls back to the code when iCloud can’t help', () => {
    expect(cloudSetup('noAccount', [mac('studio')], NOW)).toEqual({ kind: 'signedOut', account: 'noAccount' });
    expect(cloudSetup('temporarilyUnavailable', [], NOW)).toEqual({ kind: 'signedOut', account: 'temporarilyUnavailable' });
    expect(cloudSetup('unsupported', [], NOW)).toEqual({ kind: 'unavailable' });
  });
});

describe('the Mac records', () => {
  it('reads a Mac from its record, and whether it’s away', () => {
    const record = macRecord('studio', { name: 'Studio', allowsPhones: true, lan: { hosts: ['studio.local'], port: 47800, fingerprint: 'F' } }, NOW);
    expect(cloudMacFrom(record)).toEqual({
      id: 'studio',
      name: 'Studio',
      allowsPhones: true,
      lan: { hosts: ['studio.local'], port: 47800, fingerprint: 'F' },
      seenAt: NOW,
    });
    expect(isAway({ seenAt: NOW - MAC_AWAY_AFTER_MS + 1 }, NOW)).toBe(false);
    expect(isAway({ seenAt: NOW - MAC_AWAY_AFTER_MS - 1 }, NOW)).toBe(true);
    expect(cloudMacFrom({ ...record, fields: { info: 'not json' } })).toBeNull();
  });

  it('finds the Macs after fetching from iCloud', async () => {
    mockNative.records = [
      macRecord('studio', { name: 'Studio', allowsPhones: true }, Date.now()),
      { type: 'Thread', name: 'thread.studio.main', fields: { mac: 'studio', json: '{}' } },
    ];
    const setup = await findCloudMacs();
    expect(mockNative.fetches).toBe(1);
    expect(setup).toMatchObject({ kind: 'one', mac: { id: 'studio', name: 'Studio' } });

    mockNative.account = 'noAccount';
    expect(await findCloudMacs()).toEqual({ kind: 'signedOut', account: 'noAccount' });
    expect(mockNative.fetches).toBe(1);
  });
});
