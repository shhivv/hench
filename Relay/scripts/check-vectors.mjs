// An independent check of docs/aero-relay.md: Noise NK, the end-to-end framing, the pairing ticket and a device
// credential, written from the specification with Node's crypto only (no code shared with the Swift side).
//
//   node Relay/scripts/check-vectors.mjs
//
// It first runs the official Noise test vector for Noise_NK_25519_ChaChaPoly_SHA256 (cacophony), then prints Aero's
// vectors. The Swift tests (Tests/AeroLinkTests/RelayE2ETests.swift) expect exactly these values.

import { createCipheriv, createHash, createHmac, createPrivateKey, createPublicKey, diffieHellman, sign, verify } from 'node:crypto';

const hex = (bytes) => Buffer.from(bytes).toString('hex');
const fromHex = (text) => Buffer.from(text, 'hex');
const b64url = (bytes) => Buffer.from(bytes).toString('base64url');

// MARK: Curve25519 and Ed25519 from raw bytes

const x25519Private = (raw) => createPrivateKey({ key: Buffer.concat([fromHex('302e020100300506032b656e04220420'), raw]), format: 'der', type: 'pkcs8' });
const x25519Public = (raw) => createPublicKey({ key: Buffer.concat([fromHex('302a300506032b656e032100'), raw]), format: 'der', type: 'spki' });
const publicOf = (privateKey) => createPublicKey(privateKey).export({ format: 'der', type: 'spki' }).subarray(-32);
const dh = (privateRaw, publicRaw) => diffieHellman({ privateKey: x25519Private(privateRaw), publicKey: x25519Public(publicRaw) });

// MARK: Noise

const sha256 = (...parts) => createHash('sha256').update(Buffer.concat(parts)).digest();
const hmac = (key, ...parts) => createHmac('sha256', key).update(Buffer.concat(parts)).digest();
function hkdf(chainingKey, input) {
  const temp = hmac(chainingKey, input);
  const first = hmac(temp, Buffer.from([1]));
  return [first, hmac(temp, first, Buffer.from([2]))];
}
function nonce(n) {
  const out = Buffer.alloc(12);
  out.writeBigUInt64LE(BigInt(n), 4);
  return out;
}
function seal(key, n, ad, plaintext) {
  const cipher = createCipheriv('chacha20-poly1305', key, nonce(n), { authTagLength: 16 });
  cipher.setAAD(ad, { plaintextLength: plaintext.length });
  return Buffer.concat([cipher.update(plaintext), cipher.final(), cipher.getAuthTag()]);
}

class Symmetric {
  constructor(name) {
    const bytes = Buffer.from(name);
    this.h = bytes.length <= 32 ? Buffer.concat([bytes, Buffer.alloc(32 - bytes.length)]) : sha256(bytes);
    this.ck = this.h;
    this.k = null;
    this.n = 0;
  }
  mixHash(data) {
    this.h = sha256(this.h, data);
  }
  mixKey(input) {
    [this.ck, this.k] = hkdf(this.ck, input);
    this.n = 0;
  }
  encryptAndHash(plaintext) {
    const out = this.k ? seal(this.k, this.n++, this.h, plaintext) : plaintext;
    this.mixHash(out);
    return out;
  }
  split() {
    return hkdf(this.ck, Buffer.alloc(0));
  }
}

/** Both sides of Noise NK, run in one place: returns the two handshake messages, the hash and the transport keys. */
function handshakeNK({ prologue, macStatic, phoneEphemeral, macEphemeral, payload1 = Buffer.alloc(0), payload2 = Buffer.alloc(0) }) {
  const macStaticPublic = publicOf(x25519Private(macStatic));
  const phone = new Symmetric('Noise_NK_25519_ChaChaPoly_SHA256');
  phone.mixHash(prologue);
  phone.mixHash(macStaticPublic);
  const e = publicOf(x25519Private(phoneEphemeral));
  phone.mixHash(e);
  phone.mixKey(dh(phoneEphemeral, macStaticPublic));
  const message1 = Buffer.concat([e, phone.encryptAndHash(payload1)]);

  // The Mac's reply, computed on the phone's state (the Mac's own state would be identical).
  const re = publicOf(x25519Private(macEphemeral));
  phone.mixHash(re);
  phone.mixKey(dh(macEphemeral, e));
  const message2 = Buffer.concat([re, phone.encryptAndHash(payload2)]);
  const [phoneSends, macSends] = phone.split();
  return { message1, message2, hash: phone.h, phoneSends, macSends };
}

let failures = 0;
function expect(label, actual, wanted) {
  const ok = actual === wanted;
  if (!ok) failures++;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${label}${ok ? '' : `\n     got    ${actual}\n     wanted ${wanted}`}`);
}

// MARK: The official vector

{
  const v = {
    prologue: '4a6f686e2047616c74',
    init_ephemeral: '893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a',
    resp_static: '4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893',
    resp_ephemeral: 'bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b',
    handshake_hash: '2efa38a9c7c93ac98f3a097af25c2f58b9e7673787717bc27e98827118c2c1a5',
    messages: [
      ['4c756477696720766f6e204d69736573', 'ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c79448134d00711fdb390a0d178fa008f6d47d2891e5ea18ae136c3b4c23ac384efb0'],
      ['4d757272617920526f746862617264', '95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f1448088438ea16e3701bc0d77744f117bee22451c9afa7f4cdbbcff00c04a8ee0913c88'],
      ['462e20412e20486179656b', 'a62de29ce27cb80245d440d986ed816c156e9d757d7008df2198b0'],
      ['4361726c204d656e676572', '174a35f11c689f4530d7208618e0564ae12f2f50ba8eb4df5382ff'],
      ['4a65616e2d426170746973746520536179', '337e475ebb8eae60f91974c4e455a5af38d1d8628d1803b160d60442874b0a1777'],
      ['457567656e2042f6686d20766f6e2042617765726b', '047e80e060b7bb08b53c5a23dfe9920cae135b9d1dc6302fc475003062723700366346ac9d'],
    ],
  };
  const run = handshakeNK({
    prologue: fromHex(v.prologue),
    macStatic: fromHex(v.resp_static),
    phoneEphemeral: fromHex(v.init_ephemeral),
    macEphemeral: fromHex(v.resp_ephemeral),
    payload1: fromHex(v.messages[0][0]),
    payload2: fromHex(v.messages[1][0]),
  });
  expect('cacophony NK message 1', hex(run.message1), v.messages[0][1]);
  expect('cacophony NK message 2', hex(run.message2), v.messages[1][1]);
  expect('cacophony NK handshake hash', hex(run.hash), v.handshake_hash);
  const counters = [0, 0];
  for (const [index, [payload, ciphertext]] of v.messages.slice(2).entries()) {
    const fromPhone = index % 2 === 0;
    const key = fromPhone ? run.phoneSends : run.macSends;
    const sealed = seal(key, counters[fromPhone ? 0 : 1]++, Buffer.alloc(0), fromHex(payload));
    expect(`cacophony NK transport message ${index + 3}`, hex(sealed), ciphertext);
  }
}

// MARK: Aero's vectors

const bytesFrom = (start) => Buffer.from(Array.from({ length: 32 }, (_, index) => start + index));
const macId = '6f1c8b0e-3a4d-4f5b-9c2e-7d8a1b2c3d4e';
const aero = handshakeNK({
  prologue: Buffer.from(`aero-link-e2e/1\n${macId}`),
  macStatic: bytesFrom(0x00),
  phoneEphemeral: bytesFrom(0x20),
  macEphemeral: bytesFrom(0x40),
});
const ping = Buffer.from('{"type":"ping","id":"1"}');
const answer = Buffer.from('{"type":"result","id":"1","ok":true,"data":{"at":0}}');
// A frame is its kind byte, then the encryption of its plaintext with the kind byte as associated data.
const frame = (kind, key, counter, plaintext) => hex(Buffer.concat([Buffer.from([kind]), seal(key, counter, Buffer.from([kind]), plaintext)]));
const printed = {
  'mac static public (k)': b64url(publicOf(x25519Private(bytesFrom(0x00)))),
  'frame 1 (phone → Mac)': hex(Buffer.concat([Buffer.from([0x01]), aero.message1])),
  'frame 2 (Mac → phone)': hex(Buffer.concat([Buffer.from([0x02]), aero.message2])),
  'handshake hash': hex(aero.hash),
  'phone sends with': hex(aero.phoneSends),
  'Mac sends with': hex(aero.macSends),
  'frame 3 (phone → Mac, ping, counter 0)': frame(0x03, aero.phoneSends, 0, ping),
  'frame 4 (Mac → phone, its result, counter 0)': frame(0x03, aero.macSends, 0, answer),
  'frame 5 (Mac → phone, "abc" wanting an ack, sent as fragment "ab" then "c", counters 1 and 2)':
    `${frame(0x04, aero.macSends, 1, Buffer.from('ab'))} ${frame(0x05, aero.macSends, 2, Buffer.from('c'))}`,
  'frame 6 (phone → Mac, the ack, counter 1)': frame(0x06, aero.phoneSends, 1, Buffer.alloc(0)),
  'pairing ticket for code Zm9vYmFyYmF6cXV4MTIzNA': b64url(sha256(Buffer.from('aero-relay/1 pairing-ticket\nZm9vYmFyYmF6cXV4MTIzNA'))),
};

// A device credential, signed with Ed25519 (deterministic, RFC 8032) by the key whose seed is 0x60…0x7f.
const signingKey = createPrivateKey({ key: Buffer.concat([fromHex('302e020100300506032b657004220420'), bytesFrom(0x60)]), format: 'der', type: 'pkcs8' });
const signingPublic = createPublicKey(signingKey).export({ format: 'der', type: 'spki' }).subarray(-32);
const payload = Buffer.from(`{"dev":"device-1","iat":1764671234000,"mac":"${macId}","v":1}`);
const signed = Buffer.concat([Buffer.from('aero-relay/1 device-credential\n'), payload]);
const signature = sign(null, signed, signingKey);
if (!verify(null, signed, createPublicKey(signingKey), signature)) failures++;
printed['mac signing public key'] = b64url(signingPublic);
printed['device credential'] = `${b64url(payload)}.${b64url(signature)}`;
const nonceText = 'q3Xh0d0vYb8m4l1j7k2p9s5t6u0w3x8y1z4a7b2c5d0';
printed['challenge answer for nonce q3Xh…c5d0'] = b64url(sign(null, Buffer.from(`aero-relay/1 mac-auth\n${macId}\n${nonceText}`), signingKey));

console.log('\nAero vectors:');
for (const [label, value] of Object.entries(printed)) console.log(`  ${label}: ${value}`);
process.exit(failures === 0 ? 0 : 1);
