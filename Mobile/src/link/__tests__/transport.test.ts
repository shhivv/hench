import type { CloseEvent, ErrorEvent } from '../../../modules/hench-socket';
import { LinkError } from '../client';
import { CLOUD_HOST } from '../cloud';
import { connectToMac, LOCAL_HEAD_START_MS, type MacTarget } from '../transport';

// A stand-in for the native module: records each connection and lets a test open, fail or message it.
const mockNative = {
  listeners: {} as Record<string, ((event: unknown) => void)[]>,
  opened: [] as { id: string; args: unknown[] }[],
  sent: [] as { id: string; text: string }[],
  closed: [] as string[],
};

jest.mock('../../../modules/hench-socket', () => ({
  __esModule: true,
  default: {
    addListener: (name: string, listener: (event: unknown) => void) => {
      (mockNative.listeners[name] ??= []).push(listener);
      return { remove() {} };
    },
    connect: (id: string, ...args: unknown[]) => mockNative.opened.push({ id, args }),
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

function emit(name: string, event: object) {
  for (const listener of mockNative.listeners[name] ?? []) listener(event);
}
const open = (id: string) => emit('onOpen', { id });
function fail(id: string, error?: Partial<ErrorEvent>) {
  if (error) emit('onError', { id, kind: 'network', message: 'failed', ...error });
  emit('onClose', { id, code: 1006, reason: 'failed', byClient: false } satisfies CloseEvent);
}
const attempts = () => mockNative.opened;

const lan: MacTarget = { hosts: ['mac.local', '10.0.0.2'], port: 47800, fingerprint: 'F'.repeat(43) };

beforeEach(() => {
  jest.useFakeTimers();
  mockNative.opened.length = 0;
  mockNative.sent.length = 0;
  mockNative.closed.length = 0;
  mockCloud.attempts.length = 0;
});

afterEach(() => {
  jest.useRealTimers();
});

describe('connectToMac', () => {
  it('uses only the local network when there is no iCloud to fall back on', async () => {
    const connecting = connectToMac(lan);
    await jest.advanceTimersByTimeAsync(0);
    open(attempts()[0].id);
    const connection = await connecting;
    expect(connection.host).toBe('mac.local');
    await jest.advanceTimersByTimeAsync(LOCAL_HEAD_START_MS * 2);
    expect(mockCloud.attempts).toHaveLength(0);
  });
});

describe('connectToMac through iCloud', () => {
  const cloud = { macId: 'mac-1', deviceId: 'dev-1' };
  const cloudConnection = { host: CLOUD_HOST, close: jest.fn(), pair: jest.fn(), hello: jest.fn() };

  it('tries iCloud once the local network has had its head start', async () => {
    const connecting = connectToMac({ ...lan, cloud });
    await jest.advanceTimersByTimeAsync(LOCAL_HEAD_START_MS - 1);
    expect(mockCloud.attempts).toHaveLength(0);
    await jest.advanceTimersByTimeAsync(1);
    expect(mockCloud.attempts.map((attempt) => attempt.target)).toEqual([cloud]);
    mockCloud.attempts[0].resolve(cloudConnection);
    expect((await connecting).host).toBe(CLOUD_HOST);

    // The local network answering later is closed.
    open(attempts()[0].id);
    await jest.advanceTimersByTimeAsync(0);
    expect(mockNative.closed).toContain(attempts()[0].id);
  });

  it('prefers the local network when it answers within the head start', async () => {
    const connecting = connectToMac({ ...lan, cloud });
    await jest.advanceTimersByTimeAsync(LOCAL_HEAD_START_MS / 2);
    open(attempts()[0].id);
    expect((await connecting).host).toBe('mac.local');
    await jest.advanceTimersByTimeAsync(LOCAL_HEAD_START_MS * 2);
    expect(mockCloud.attempts).toHaveLength(0);
  });

  it('goes to iCloud at once when no local host answers, and gives the local network its head start every time', async () => {
    const connecting = connectToMac({ ...lan, cloud });
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts()[0].id);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts()[1].id);
    await jest.advanceTimersByTimeAsync(0);
    expect(mockCloud.attempts).toHaveLength(1);
    mockCloud.attempts[0].resolve(cloudConnection);
    expect((await connecting).host).toBe(CLOUD_HOST);

    // iCloud opens at once from the copy: starting it first would leave the local network no chance.
    const again = connectToMac({ ...lan, cloud, lastHost: CLOUD_HOST });
    await jest.advanceTimersByTimeAsync(LOCAL_HEAD_START_MS - 1);
    expect(mockCloud.attempts).toHaveLength(1);
    await jest.advanceTimersByTimeAsync(1);
    expect(mockCloud.attempts).toHaveLength(2);
    mockCloud.attempts[1].resolve(cloudConnection);
    expect((await again).host).toBe(CLOUD_HOST);
  });

  it('uses only iCloud for a Mac found there that hasn’t given this iPhone a local-network credential yet', async () => {
    const connecting = connectToMac({ hosts: [], port: 47800, fingerprint: '', cloud });
    await jest.advanceTimersByTimeAsync(0);
    expect(attempts()).toHaveLength(0);
    expect(mockCloud.attempts).toHaveLength(1);
    mockCloud.attempts[0].resolve(cloudConnection);
    expect((await connecting).host).toBe(CLOUD_HOST);
  });

  it('gives iCloud’s reason when neither path works', async () => {
    const connecting = connectToMac({ ...lan, cloud }).catch((error: unknown) => error);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts()[0].id);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts()[1].id);
    await jest.advanceTimersByTimeAsync(0);
    mockCloud.attempts[0].reject(new LinkError('icloud_off', 'Studio doesn’t allow iPhones on your Apple ID.'));
    expect(await connecting).toMatchObject({ code: 'icloud_off' });
  });

  it('reports a wrong certificate on the local network above iCloud’s reason', async () => {
    const connecting = connectToMac({ ...lan, cloud }).catch((error: unknown) => error);
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts()[0].id, { kind: 'pin_mismatch', message: 'The computer’s certificate doesn’t match.' });
    await jest.advanceTimersByTimeAsync(0);
    fail(attempts()[1].id);
    await jest.advanceTimersByTimeAsync(0);
    mockCloud.attempts[0].reject(new LinkError('icloud_off', 'Studio doesn’t allow iPhones on your Apple ID.'));
    expect(await connecting).toMatchObject({ code: 'pin_mismatch' });
  });
});
