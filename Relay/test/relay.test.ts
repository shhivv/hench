import { env, evictDurableObject, runDurableObjectAlarm, SELF } from 'cloudflare:test';
import { describe, expect, it } from 'vitest';

import { Close, decodeClose, encodeClose, encodeEnvelope, Envelope, macAuthText, utf8 } from '../src/wire';
import { bytes, open, sleep, TestMac, text, upgrade } from './helpers';

const stub = (mac: TestMac) => env.MAC_RELAY.get(env.MAC_RELAY.idFromName(mac.id));

/** Waits past a timeout, then runs the object's alarm (if the runtime has not already). */
async function afterAlarm(mac: TestMac, ms: number) {
  await sleep(ms);
  await runDurableObjectAlarm(stub(mac));
}

describe('routing', () => {
  it('answers health and refuses other paths and plain requests', async () => {
    expect((await SELF.fetch('https://relay.test/health')).status).toBe(200);
    expect((await SELF.fetch('https://relay.test/v2/mac/abcdefgh')).status).toBe(404);
    expect((await upgrade('/v1/mac/short')).status).toBe(404);
    expect((await upgrade('/v1/mac/has.dots.in.it')).status).toBe(404);
    expect((await SELF.fetch('https://relay.test/v1/mac/0123456789')).status).toBe(426);
  });

  it('keeps each Mac in its own object', async () => {
    const one = await TestMac.make();
    const two = await TestMac.make();
    const { socket: macOne } = await one.connect();
    const { socket: macTwo } = await two.connect();
    const phone = await one.phone('device-a');
    expect((await macOne.nextEnvelope()).kind).toBe(Envelope.open);
    phone.send(bytes(1, 2, 3));
    expect([...(await macOne.nextEnvelope()).body]).toEqual([1, 2, 3]);
    await expect(macTwo.next(200)).rejects.toThrow();
  });
});

describe('the Mac signing in', () => {
  it('registers the first key for a Mac id, and accepts it again', async () => {
    const mac = await TestMac.make();
    const first = await mac.connect();
    expect(first.ready.registered).toBe(true);
    first.socket.close();
    const again = await mac.connect();
    expect(again.ready.registered).toBe(false);
  });

  it('refuses another key for a registered Mac id', async () => {
    const mac = await TestMac.make();
    await mac.connect();
    const impostor = await TestMac.make(mac.id);
    const socket = await open(`/v1/mac/${mac.id}`);
    const challenge = await socket.nextJSON();
    const sig = await impostor.sign(utf8(macAuthText(mac.id, challenge.nonce as string)));
    socket.send(JSON.stringify({ type: 'auth', key: impostor.publicKey, sig }));
    expect((await socket.nextJSON()).code).toBe('key_mismatch');
    expect((await socket.closedWith()).code).toBe(Close.unauthorized);
  });

  it('refuses a signature over anything but this challenge', async () => {
    const mac = await TestMac.make();
    const socket = await open(`/v1/mac/${mac.id}`);
    await socket.nextJSON();
    const sig = await mac.sign(utf8(macAuthText(mac.id, 'another-nonce')));
    socket.send(JSON.stringify({ type: 'auth', key: mac.publicKey, sig }));
    expect((await socket.nextJSON()).code).toBe('bad_signature');
    expect((await socket.closedWith()).code).toBe(Close.unauthorized);
  });

  it('refuses envelopes and control messages before signing in', async () => {
    const mac = await TestMac.make();
    const socket = await open(`/v1/mac/${mac.id}`);
    await socket.nextJSON();
    socket.send(JSON.stringify({ type: 'revoke', device_id: 'x', before: 1 }));
    expect((await socket.closedWith()).code).toBe(Close.unauthorized);
  });

  it('closes a Mac that does not answer the challenge in time', async () => {
    const mac = await TestMac.make();
    const socket = await open(`/v1/mac/${mac.id}`);
    await socket.nextJSON();
    await afterAlarm(mac, 400);
    expect((await socket.closedWith()).code).toBe(Close.timeout);
  });

  it('lets a new connection replace the old one, closing the phones it carried', async () => {
    const mac = await TestMac.make();
    const { socket: old } = await mac.connect();
    const phone = await mac.phone('device-a');
    await old.nextEnvelope();
    const { socket: fresh } = await mac.connect();
    expect((await old.closedWith()).code).toBe(Close.replaced);
    expect((await phone.closedWith()).code).toBe(Close.macGone);
    const next = await mac.phone('device-a');
    expect((await fresh.nextEnvelope()).kind).toBe(Envelope.open);
    next.send(bytes(9));
    expect([...(await fresh.nextEnvelope()).body]).toEqual([9]);
  });

  it('answers pings without waking the object', async () => {
    const mac = await TestMac.make();
    const { socket } = await mac.connect();
    socket.send('ping');
    expect(await socket.next()).toBe('pong');
  });
});

describe('phones', () => {
  it('reach their Mac with a credential it signed, each on its own connection id', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const phoneA = await mac.phone('device-a');
    const openA = await macSocket.nextEnvelope();
    expect(openA.kind).toBe(Envelope.open);
    expect(JSON.parse(text(openA.body))).toEqual({ device_id: 'device-a', via: 'device' });
    const phoneB = await mac.phone('device-b');
    const openB = await macSocket.nextEnvelope();
    expect(openB.conn).not.toBe(openA.conn);

    phoneA.send(bytes(1, 1));
    phoneB.send(bytes(2, 2));
    const fromA = await macSocket.nextEnvelope();
    const fromB = await macSocket.nextEnvelope();
    expect(fromA).toMatchObject({ kind: Envelope.data, conn: openA.conn });
    expect([...fromA.body]).toEqual([1, 1]);
    expect(fromB).toMatchObject({ kind: Envelope.data, conn: openB.conn });

    macSocket.send(encodeEnvelope(Envelope.data, openB.conn, bytes(7, 7, 7)));
    expect([...(await phoneB.nextBytes())]).toEqual([7, 7, 7]);
    macSocket.send(encodeEnvelope(Envelope.data, openA.conn, bytes(5)));
    expect([...(await phoneA.nextBytes())]).toEqual([5]);
  });

  it('are refused without a valid credential, and told when the Mac is away', async () => {
    const mac = await TestMac.make();
    const path = `/v1/phone/${mac.id}`;
    expect((await upgrade(path)).status).toBe(404); // No Mac has registered this id yet.
    const { socket } = await mac.connect();

    expect((await upgrade(path)).status).toBe(401);
    expect((await upgrade(path, { Authorization: 'Bearer something' })).status).toBe(401);
    const stranger = await TestMac.make();
    expect((await upgrade(path, { Authorization: `Aero-Device ${await stranger.credential('device-a', Date.now(), mac.id)}` })).status).toBe(401);
    const otherMac = await mac.credential('device-a', Date.now(), stranger.id);
    expect((await upgrade(path, { Authorization: `Aero-Device ${otherMac}` })).status).toBe(401);
    const good = await mac.credential('device-a');
    const tampered = good.replace(/^[^.]+/, (payload) => payload.slice(0, -2) + (payload.endsWith('A') ? 'BA' : 'AA'));
    expect((await upgrade(path, { Authorization: `Aero-Device ${tampered}` })).status).toBe(401);

    socket.close();
    await socket.closedWith().catch(() => undefined);
    await sleep(50);
    const away = await mac.phoneResponse('device-a');
    expect(away.status).toBe(503);
    expect(((await away.json()) as { error: string }).error).toBe('mac_offline');
  });

  it('closing a phone tells the Mac, and the Mac can close a phone', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const phoneA = await mac.phone('device-a');
    const openA = await macSocket.nextEnvelope();
    phoneA.close(1000, 'bye');
    const closed = await macSocket.nextEnvelope();
    expect(closed).toMatchObject({ kind: Envelope.close, conn: openA.conn });
    expect(decodeClose(closed.body).code).toBe(1000);

    const phoneB = await mac.phone('device-b');
    const openB = await macSocket.nextEnvelope();
    macSocket.send(encodeEnvelope(Envelope.close, openB.conn, encodeClose(4401, 'unauthorized')));
    expect(await phoneB.closedWith()).toEqual({ code: 4401, reason: 'unauthorized' });
  });

  it('are all closed when the Mac goes', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const phoneA = await mac.phone('device-a');
    const phoneB = await mac.phone('device-b');
    await macSocket.nextEnvelope();
    await macSocket.nextEnvelope();
    macSocket.close(1000, 'sleeping');
    expect((await phoneA.closedWith()).code).toBe(Close.macGone);
    expect((await phoneB.closedWith()).code).toBe(Close.macGone);
  });

  it('may send binary frames only', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const phone = await mac.phone('device-a');
    const opened = await macSocket.nextEnvelope();
    phone.send('{"type":"hello"}');
    expect((await phone.closedWith()).code).toBe(Close.badFrame);
    const notice = await macSocket.nextEnvelope();
    expect(notice).toMatchObject({ kind: Envelope.close, conn: opened.conn });
    expect(decodeClose(notice.body).code).toBe(Close.badFrame);
  });

  it('still reach the Mac after the object hibernates', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const phone = await mac.phone('device-a');
    const opened = await macSocket.nextEnvelope();
    await evictDurableObject(stub(mac));
    phone.send(bytes(4, 2));
    const data = await macSocket.nextEnvelope();
    expect(data).toMatchObject({ kind: Envelope.data, conn: opened.conn });
    macSocket.send(encodeEnvelope(Envelope.data, opened.conn, bytes(2, 4)));
    expect([...(await phone.nextBytes())]).toEqual([2, 4]);
  });
});

describe('revocation', () => {
  it('closes the device at once and refuses its credential afterwards, but not a newer one', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const issued = Date.now() - 1000;
    const phone = await mac.phone('device-a', issued);
    const other = await mac.phone('device-b', issued);
    const opened = await macSocket.nextEnvelope();
    await macSocket.nextEnvelope();

    const revokedAt = Date.now();
    macSocket.send(JSON.stringify({ type: 'revoke', device_id: 'device-a', before: revokedAt }));
    expect((await phone.closedWith()).code).toBe(Close.revoked);
    const notice = await macSocket.nextEnvelope();
    expect(notice).toMatchObject({ kind: Envelope.close, conn: opened.conn });
    expect(await macSocket.nextJSON()).toEqual({ type: 'revoked', device_id: 'device-a', before: revokedAt });
    expect(other.closed).toBeNull();

    expect((await mac.phoneResponse('device-a', issued)).status).toBe(403);
    expect((await mac.phoneResponse('device-a', revokedAt)).status).toBe(403);
    // Paired again later: a credential issued after the revocation works.
    const again = await mac.phone('device-a', revokedAt + 1);
    expect((await macSocket.nextEnvelope()).kind).toBe(Envelope.open);
    again.close();
  });

  it('survives the Mac reconnecting', async () => {
    const mac = await TestMac.make();
    const first = await mac.connect();
    first.socket.send(JSON.stringify({ type: 'revoke', device_id: 'device-a', before: Date.now() }));
    await first.socket.nextJSON();
    first.socket.close();
    await mac.connect();
    expect((await mac.phoneResponse('device-a', Date.now() - 10)).status).toBe(403);
  });
});

describe('pairing over the relay', () => {
  const ticket = 'q3Xh0d0vYb8m4l1j7k2p9s5t6u0w3x8y1z4a7b2c5d0';

  it('lets a phone in with the open pairing ticket, until it is cleared', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const path = `/v1/phone/${mac.id}`;
    expect((await upgrade(path, { Authorization: `Aero-Pairing ${ticket}` })).status).toBe(401);

    macSocket.send(JSON.stringify({ type: 'pairing', ticket, ttl_ms: 60_000 }));
    await sleep(20);
    const phone = await open(path, { Authorization: `Aero-Pairing ${ticket}` });
    const opened = await macSocket.nextEnvelope();
    expect(JSON.parse(text(opened.body))).toEqual({ device_id: null, via: 'pairing' });
    phone.send(bytes(1));
    expect((await macSocket.nextEnvelope()).kind).toBe(Envelope.data);
    expect((await upgrade(path, { Authorization: `Aero-Pairing ${ticket.replace('q', 'r')}` })).status).toBe(401);

    macSocket.send(JSON.stringify({ type: 'pairing', ticket: null }));
    await sleep(20);
    expect((await upgrade(path, { Authorization: `Aero-Pairing ${ticket}` })).status).toBe(401);
  });

  it('refuses an expired ticket', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    macSocket.send(JSON.stringify({ type: 'pairing', ticket, ttl_ms: 50 }));
    await sleep(100);
    expect((await upgrade(`/v1/phone/${mac.id}`, { Authorization: `Aero-Pairing ${ticket}` })).status).toBe(401);
  });
});

describe('limits', () => {
  it('closes a phone that sends a frame over the limit', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const phone = await mac.phone('device-a');
    await macSocket.nextEnvelope();
    phone.send(new Uint8Array(65536));
    expect((await phone.closedWith()).code).toBe(Close.tooBig);
    const notice = await macSocket.nextEnvelope();
    expect(decodeClose(notice.body).code).toBe(Close.tooBig);
  });

  it('closes a phone that sends too fast', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const phone = await mac.phone('device-a');
    await macSocket.nextEnvelope();
    for (let index = 0; index < 40; index++) phone.send(bytes(index));
    expect((await phone.closedWith()).code).toBe(Close.rateLimited);
  });

  it('closes an idle phone and tells the Mac', async () => {
    const mac = await TestMac.make();
    const { socket: macSocket } = await mac.connect();
    const phone = await mac.phone('device-a');
    const opened = await macSocket.nextEnvelope();
    await afterAlarm(mac, 500);
    expect((await phone.closedWith()).code).toBe(Close.timeout);
    const notice = await macSocket.nextEnvelope();
    expect(notice).toMatchObject({ kind: Envelope.close, conn: opened.conn });
  });

  it('limits connections per device', async () => {
    const mac = await TestMac.make();
    await mac.connect();
    await mac.phone('device-a');
    await mac.phone('device-a');
    expect((await mac.phoneResponse('device-a')).status).toBe(429);
    expect((await mac.phoneResponse('device-b')).status).toBe(101);
  });

  it('closes a Mac that sends a frame over the limit', async () => {
    const mac = await TestMac.make();
    const { socket } = await mac.connect();
    const phone = await mac.phone('device-a');
    const opened = await socket.nextEnvelope();
    socket.send(encodeEnvelope(Envelope.data, opened.conn, new Uint8Array(65536)));
    expect((await socket.closedWith()).code).toBe(Close.tooBig);
    expect((await phone.closedWith()).code).toBe(Close.macGone);
  });
});
