import type { CloseEvent, ErrorEvent } from '../../../modules/aero-socket';
import { parsePairingLink } from '../pairing';
import { LinkError } from '../client';
import { CLOUD_HOST } from '../cloud';
import { connectToMac, RELAY_HEAD_START_MS, RELAY_HOST, relayForOffer, savedRelay, type MacTarget } from '../transport';

// A stand-in for the native module: records each connection and lets a test open, fail or message it.
const mockNative = {
  listeners: {} as Record<string, ((event: unknown) => void)[]>,
  opened: [] as { id: string; kind: 'lan' | 'relay'; args: unknown[] }[],
  sent: [] as { id: string; text: string }[],
  closed: [] as string[],
};

jest.mock('../../../modules/aero-socket', () => ({
  __esModule: true,
  default: {
    addListener: (name: string, listener: (event: unknown) => void) => {
      (mockNative.listeners[name] ??= []).push(listener);
      return { remove() {} };
    },
    connect: (id: string, ...args: unknown[]) => mockNative.opened.push({ id, kind: 'lan', args }),
    connectRelay: (id: string, ...args: unknown[]) => mockNative.opened.push({ id, kind: 'relay', args }),
    send: (id: string, text: string) => mockNative.sent.push({ id, text }),
    close: (id: string) => mockNative.closed.push(id),
  },
}));

// iCloud's side: each attempt waits until the test opens or fails it.
const mockCloud = {
  attempts: [] as { target: unknown; resolve: (value: unknown) => void; reject: (error: unknown) => void }[],
};
jest.mock('../cloudSocket', () => ({
  openCloudConnection: (target: unknown) =>
    new Promise((resolve, reject) => mockCloud.attempts.push({ target, resolve, reject })),
}));

const mockStore = new Map<string, string>();
jest.mock('expo-secure-store', () => ({
  WHEN_UNLOCKED_THIS_DEVICE_ONLY: 'when-unlocked-this-device-only',
  getItemAsync: async (key: string) => mockStore.get(key) ?? null,
  setItemAsync: async (key: string, value: string) => void mockStore.set(key, value),
  deleteItemAsync: async (key: string) => void mockStore.delete(key),
}));

function emit(name: string, event: object) {
  for (const listener of mockNative.listeners[name] ?? []) listener(event);
}
const open = (id: string) => emit('onOpen', { id });
function fail(id: string, error?: Partial<ErrorEvent>) {
  if (error) emit('onError', { id, kind: 'network', message: 'failed', ...error });
  emit('onClose', { id, code: 1006, reason: 'failed', byClient: false } satisfies CloseEvent);
}
const attempts = (kind: 'lan' | 'relay') => mockNative.opened.filter((entry) => entry.kind === kind);

const relay = { url: 'wss://relay.example.com', macId: 'mac-1', macKey: 'K'.repeat(43), credential: 'cred.sig' };
const lan: MacTarget = { hosts: ['mac.local', '10.0.0.2'], port: 47800, fingerprint: 'F'.repeat(43) };

beforeEach(() => {
  jest.useFakeTimers();
  mockNative.opened.length = 0;
  mockNative.sent.length = 0;
  mockNative.closed.length = 0;
  mockCloud.attempts.length = 0;
  mockStore.clear();
});

afterEach(() => {
  jest.useRealTimers();
});

describe('connectToMac', () => {
  it('uses only the local network when the Mac has no relay', async () => {
    const connecting = connectToMac(lan);
    await jest.advanceTimersByTimeAsync(0);
    open(attempts('lan')[0].id);
    const connection = await connecting;
    expect(connection.host).toBe('mac.local');
    await jest.advanceTimersByTimeAsync(RELAY_HEAD_START_MS * 2);
    expect(attempts('relay')).toHaveLength(0);
  });

  it('prefers the local network when it answers within the head start', async () => {
    const connecting = connectToMac({ ...lan, relay });
    await jest.advanceTimersByTimeAsync(RELAY_HEAD_START_MS / 2);
    open(attempts('lan')[0].id);
    expect((await connecting).host).toBe('mac.local');
    await jest.advanceTimersByTimeAsync(RELAY_HEAD_START_MS * 2);
    expect(attempts('relay')).toHaveLength(0);
  });

  it('tries the relay after the head start, and closes the local attempt that opens later', async () => {
    const connecting = connectToMac({ ...lan, relay });
    await jest.advanceTimersByTimeAsync(RELAY_HEAD_START_MS - 1);
    expect(attempts('relay')).toHaveLength(0);
    await jest.advanceTimersByTimeAsync(1);
    const [relayed] = attempts('relay');
    expect(relayed.args).toEqual(['wss://relay.example.com', 'mac-1', 'K'.repeat(43), 'cred.sig', null]);
    open(relayed.id);
    expect((await connecting).host).toBe(RELAY_HOST);

    const local = attempts('lan')[0];
    open(local.id);
    await jest.advanceTimersByTimeAsync(0);
    expect(mockNative.closed).toContain(local.id);
  });

  it('goes to the relay at once when no local host answers', async () => {
    const connecting = connectToMac({ ...lan, relay });
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[0].id);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[1].id);
    await jest.advanceTimersByTimeAsync(0);
    expect(attempts('relay')).toHaveLength(1);
    open(attempts('relay')[0].id);
    expect((await connecting).host).toBe(RELAY_HOST);
  });

  it('starts with the relay when the last connection went through it', async () => {
    const connecting = connectToMac({ ...lan, relay, lastHost: RELAY_HOST });
    await jest.advanceTimersByTimeAsync(0);
    expect(attempts('relay')).toHaveLength(1);
    open(attempts('relay')[0].id);
    expect((await connecting).host).toBe(RELAY_HOST);
  });

  it('reports the relay’s reason when neither path works, and a wrong key above all', async () => {
    const connecting = connectToMac({ ...lan, relay });
    const settled = connecting.catch((error) => error);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[0].id);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[1].id);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('relay')[0].id, { kind: 'relay', status: 503, message: 'Your Mac isn’t connected right now.' });
    const error = await settled;
    expect(error).toMatchObject({ code: 'unreachable', message: 'Your Mac isn’t connected right now.' });

    const again = connectToMac({ ...lan, relay, lastHost: RELAY_HOST }).catch((caught) => caught);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('relay')[1].id, { kind: 'pin_mismatch', message: 'The Mac’s key does not match.' });
    fail(attempts('lan')[2].id);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[3].id);
    await jest.advanceTimersByTimeAsync(0);
    expect(await again).toMatchObject({ code: 'pin_mismatch' });
  });

  it('saves the relay details from a pair result, for the next connection', async () => {
    const offer = parsePairingLink(
      `aero://pair?v=1&id=mac-1&n=Mac&h=mac.local&p=47800&fp=${'F'.repeat(43)}&c=code123&k=${'K'.repeat(43)}&r=wss://relay.example.com`,
    );
    if (!offer.ok) throw new Error('offer');
    const pairing = relayForOffer(offer.offer);
    expect(pairing).toEqual({ url: 'wss://relay.example.com', macId: 'mac-1', macKey: 'K'.repeat(43), pairingCode: 'code123' });
    expect(await savedRelay('mac-1')).toBeNull();

    const connecting = connectToMac({ hosts: ['mac.local'], port: 47800, fingerprint: 'F'.repeat(43), relay: pairing }, () => false);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[0].id);
    await jest.advanceTimersByTimeAsync(0);
    const relayed = attempts('relay')[0];
    expect(relayed.args.slice(3)).toEqual([null, 'code123']);
    open(relayed.id);
    const connection = await connecting;

    const paired = connection.pair('code123', { id: 'dev-1', name: 'iPhone', model: 'iPhone17,1', os: 'iOS 27', app_version: '1.0.0' });
    await jest.advanceTimersByTimeAsync(0);
    const request = JSON.parse(mockNative.sent.at(-1)!.text);
    emit('onMessage', {
      id: relayed.id,
      text: JSON.stringify({
        type: 'result',
        id: request.id,
        ok: true,
        data: {
          device_token: 't',
          mac: { id: 'mac-1', name: 'Mac' },
          protocol: 1,
          relay: { url: 'wss://relay.example.com', key: 'K'.repeat(43), credential: 'issued.credential' },
        },
      }),
    });
    await paired;
    expect(await savedRelay('mac-1')).toEqual({ url: 'wss://relay.example.com', macId: 'mac-1', macKey: 'K'.repeat(43), credential: 'issued.credential' });
    expect(await savedRelay('another-mac')).toBeNull();
  });
});

describe('connectToMac through iCloud', () => {
  const cloud = { macId: 'mac-1', deviceId: 'dev-1' };
  const cloudConnection = { host: CLOUD_HOST, close: jest.fn(), pair: jest.fn(), hello: jest.fn() };

  it('tries iCloud in place of the relay, once the local network has had its head start', async () => {
    const connecting = connectToMac({ ...lan, cloud });
    await jest.advanceTimersByTimeAsync(RELAY_HEAD_START_MS - 1);
    expect(mockCloud.attempts).toHaveLength(0);
    await jest.advanceTimersByTimeAsync(1);
    expect(mockCloud.attempts.map((attempt) => attempt.target)).toEqual([cloud]);
    mockCloud.attempts[0].resolve(cloudConnection);
    expect((await connecting).host).toBe(CLOUD_HOST);

    // The local network answering later is closed.
    open(attempts('lan')[0].id);
    await jest.advanceTimersByTimeAsync(0);
    expect(mockNative.closed).toContain(attempts('lan')[0].id);
  });

  it('prefers the local network when it answers within the head start', async () => {
    const connecting = connectToMac({ ...lan, cloud });
    await jest.advanceTimersByTimeAsync(RELAY_HEAD_START_MS / 2);
    open(attempts('lan')[0].id);
    expect((await connecting).host).toBe('mac.local');
    await jest.advanceTimersByTimeAsync(RELAY_HEAD_START_MS * 2);
    expect(mockCloud.attempts).toHaveLength(0);
  });

  it('goes to iCloud at once when no local host answers, and gives the local network its head start every time', async () => {
    const connecting = connectToMac({ ...lan, cloud });
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[0].id);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[1].id);
    await jest.advanceTimersByTimeAsync(0);
    expect(mockCloud.attempts).toHaveLength(1);
    mockCloud.attempts[0].resolve(cloudConnection);
    expect((await connecting).host).toBe(CLOUD_HOST);

    // iCloud opens at once from the copy: starting it first would leave the local network no chance.
    const again = connectToMac({ ...lan, cloud, lastHost: CLOUD_HOST });
    await jest.advanceTimersByTimeAsync(RELAY_HEAD_START_MS - 1);
    expect(mockCloud.attempts).toHaveLength(1);
    await jest.advanceTimersByTimeAsync(1);
    expect(mockCloud.attempts).toHaveLength(2);
    mockCloud.attempts[1].resolve(cloudConnection);
    expect((await again).host).toBe(CLOUD_HOST);
  });

  it('uses only iCloud for a Mac found there that hasn’t given this iPhone a local-network credential yet', async () => {
    const connecting = connectToMac({ hosts: [], port: 47800, fingerprint: '', cloud });
    await jest.advanceTimersByTimeAsync(0);
    expect(attempts('lan')).toHaveLength(0);
    expect(mockCloud.attempts).toHaveLength(1);
    mockCloud.attempts[0].resolve(cloudConnection);
    expect((await connecting).host).toBe(CLOUD_HOST);
  });

  it('keeps using a saved relay rather than iCloud', async () => {
    const connecting = connectToMac({ ...lan, relay, cloud });
    await jest.advanceTimersByTimeAsync(RELAY_HEAD_START_MS);
    expect(attempts('relay')).toHaveLength(1);
    expect(mockCloud.attempts).toHaveLength(0);
    open(attempts('relay')[0].id);
    expect((await connecting).host).toBe(RELAY_HOST);
  });

  it('gives iCloud’s reason when neither path works', async () => {
    const connecting = connectToMac({ ...lan, cloud }).catch((error: unknown) => error);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[0].id);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts('lan')[1].id);
    await jest.advanceTimersByTimeAsync(0);
    mockCloud.attempts[0].reject(new LinkError('icloud_off', 'Studio doesn’t allow iPhones on your Apple ID.'));
    expect(await connecting).toMatchObject({ code: 'icloud_off' });
  });
});
