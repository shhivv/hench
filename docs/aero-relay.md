# The Aero relay: reaching the Mac from anywhere

On the same network (or over Tailscale) the iPhone app connects straight to the Mac, as `aero-link.md` describes.
Everywhere else it goes through the **relay**: a small Cloudflare Worker (`Relay/`) that the Mac keeps a connection
open to, and that passes each phone's bytes to it. The relay cannot read them: the phone and the Mac encrypt
everything end to end, with a key the phone learned from the pairing QR code. The relay decides only **who may
connect**, and it does that without accounts.

```
iPhone ──wss──► relay (one Durable Object per Mac) ◄──wss── Mac (connects out, stays connected)
   └──────────── Noise NK, end to end: the relay sees ciphertext ────────────┘
```

Inside the encrypted channel the phone and the Mac speak exactly the JSON protocol of `aero-link.md`: `pair`,
`hello`, requests, results, events and frames, unchanged.

This document is the contract between the relay (`Relay/src`), the Mac (`Sources/AeroLink/RelayClient.swift`,
`RelayKeys.swift`, `RelayE2E.swift`) and the iPhone app (`Mobile/modules/aero-socket/ios/RelayChannel.swift`,
`RelayE2E.swift`, `Mobile/src/link/transport.ts`). `RelayE2E.swift` is one file, kept identical on both sides; a
test fails if the two copies differ.

## Keys

The Mac has two relay keys, made once and kept in the **login keychain** (a generic password, service
`Aero Link Relay`, account `keys`), next to its TLS identity (`Aero Link`):

| Key | Kind | What it is for |
|---|---|---|
| signing key | Ed25519 | Proves to the relay that a connection is this Mac, and signs device credentials. |
| agreement key | X25519 | The Mac's static key for the end-to-end handshake. Its public half is `k` in the QR code. |

Why the keychain: the keys are the Mac's identity on the relay and to its phones, so they belong with the other
identity (the TLS certificate), encrypted at rest, kept across app updates and never in a plain file that a backup
or a sync folder would copy. The keychain item belongs to the signed Aero app, like the TLS identity, which is
another reason to keep the app's signing identity stable.

Losing the keys (a new Mac, a wiped keychain) means the relay refuses the Mac's new key for the old Mac id (see
"Trust on first use"); without accounts the way back is a new Mac id and pairing the phones again.

## Addresses

The relay has one base URL, for example `wss://relay.example.com`. Under it:

| Path | Who |
|---|---|
| `/v1/mac/<mac id>` | The Mac. |
| `/v1/phone/<mac id>` | A phone, for that Mac. |
| `/health` | `200`, `Aero relay`. |

`<mac id>` is the Mac's id from the pairing link (`id`), 8 to 64 characters of `A–Z a–z 0–9 -`. Each Mac id has its
own Durable Object, which holds the Mac's connection, its phones' connections and the little the relay stores:

| Stored | Meaning |
|---|---|
| `mac_key` | The Mac's Ed25519 public key (trust on first use). |
| `revoked:<device id>` | Credentials for that device issued at or before this time (ms) are refused. |
| `ticket` | The pairing ticket that is open now, its expiry and how many times it was used. |

Both connections are WebSockets. Anything else on those paths gets `426`; any other path gets `404`. Refusals are
HTTP responses before the upgrade, with a JSON body `{"error": "<code>", "message": "<sentence>"}`.

## The Mac's connection

1. The Mac opens `/v1/mac/<mac id>`. The relay sends a text message:
   `{"type": "challenge", "nonce": "<32 random bytes, base64url>", "relay": "aero-relay/1"}`.
2. The Mac signs, with its signing key, the UTF-8 bytes of

   ```
   aero-relay/1 mac-auth\n<mac id>\n<nonce>
   ```

   and answers `{"type": "auth", "key": "<Ed25519 public key, base64url>", "sig": "<signature, base64url>",
   "client": "aero-mac/1"}` within **10 seconds**.
3. **Trust on first use.** If no key is stored for this Mac id, the relay stores this one (asking
   `mayRegisterMac` in `Relay/src/accounts.ts` first, the place accounts plug in). Afterwards only that key signs in
   as this Mac.
4. The relay answers `{"type": "ready", "registered": true|false, "limits": {"max_frame_bytes": 1048576,
   "phone_idle_ms": 120000}}`. A newer signed-in connection for the same Mac replaces an older one (closed with
   `4409`; its phones with `4502`).

   Refusals arrive as `{"type": "error", "code": "…", "message": "…"}` and then a close with `4401`:
   `key_mismatch` (another key is registered for this Mac id), `bad_signature`, `bad_auth`, `not_allowed`. After
   these the Mac tries again only about once a minute; they will not fix themselves.
5. Afterwards the Mac sends text messages to manage its phones (below), and the string `ping` every **25 seconds**,
   which the relay answers with `pong` without waking the Durable Object. The Mac treats **60 seconds** without
   anything from the relay as a dead connection; the relay treats a Mac silent for **90 seconds** as away.

The Mac reconnects after any failure with backoff (1, 2, 4… seconds up to a minute, with jitter), at once after the
Mac wakes from sleep, and when the network path changes it checks the connection with a ping and reconnects if the
answer does not come within 10 seconds.

### The Mac's control messages

| Mac → relay | Meaning |
|---|---|
| `{"type": "pairing", "ticket": "<base64url, 32 bytes>", "ttl_ms": 300000}` | A pairing code is open on the Mac (see "Pairing through the relay"). At most 10 minutes. |
| `{"type": "pairing", "ticket": null}` | No pairing code is open any more. |
| `{"type": "revoke", "device_id": "<id>", "before": <ms>}` | Revoke a device (below). The relay answers `{"type": "revoked", "device_id", "before"}`. |

## Who may connect as a phone

A phone sends an `Authorization` header with its upgrade request, one of:

- `Aero-Device <credential>`: a **device credential** the Mac issued.
- `Aero-Pairing <ticket>`: while pairing, before it has a credential.

### Device credentials

The Mac issues one in the result of every `pair` and `hello` (inside the encrypted channel, so the relay never sees
it issued), so a phone's credential is always fresh from its last connection. It is

```
base64url(payload) "." base64url(signature)
payload   = {"dev":"<device id>","iat":<ms>,"mac":"<mac id>","v":1}   (UTF-8 JSON, keys in this order, no spaces)
signature = Ed25519(signing key, "aero-relay/1 device-credential\n" || payload)
```

The relay checks the signature with the stored Mac key, that `mac` is this Mac and `v` is 1, that `dev` is 1 to 100
characters and `iat` a whole number, and that the device is not revoked for that `iat`. The relay verifies over the
payload's exact bytes, so their key order does not matter to it; the Mac writes them sorted.

### Pairing through the relay

A phone that scans the QR code away from the Mac's network pairs through the relay. It may not have a credential
yet, and the relay must not learn the pairing code (it would then be able to pair a phone of its own), so the phone
shows a **ticket** derived from the code:

```
ticket = base64url(SHA-256("aero-relay/1 pairing-ticket\n" || code))
```

The Mac sends the same ticket to the relay whenever it shows a code (`pairing`, above), and withdraws it when the
code is used or replaced. The relay lets a phone with the open ticket connect up to **5** times while it lasts; the
Mac still accepts the code itself only once, in `pair`, inside the encrypted channel. The code is 128 random bits,
so the ticket does not reveal it.

### Refusals

| Status | `error` | When |
|---|---|---|
| 401 | `unauthorized` | No header, a bad or foreign credential, or a ticket that is not open. |
| 403 | `revoked` | The device was revoked after this credential was issued. |
| 404 | `unknown_mac` | No Mac has ever signed in with this id. |
| 429 | `rate_limited` | Ten failed credentials or tickets from one address in a minute: refused for that minute. |
| 429 | `too_many_phones`, `too_many_connections` | More than 16 phones for the Mac, or 4 connections for one device. |
| 503 | `mac_offline` | The Mac is not connected now (asleep, offline, or silent for 90 seconds). |

The phone shows each as a sentence (asleep, removed, pair again…). A relay refusal never makes the phone forget its
pairing: only the Mac's own answer inside the encrypted channel can do that, so a relay cannot unpair a phone.

## Revocation

When the Mac revokes a device (or a phone unpairs itself), the Mac closes that device's connections and, a second
later (so a phone that unpaired itself gets its answer first), sends `revoke` with `before` = now. The relay stores
the larger of any earlier cutoff and this one, closes that device's phone connections whose credential was issued
at or before it (`4403`), and confirms with `revoked`. From then on the relay refuses those credentials with `403`.
A credential the Mac issues later (if the device pairs again) has a later `iat` and works.

Until the relay confirms, the Mac keeps the revocation in `relay-revocations.json` (in its pairing directory) and
sends it again each time it signs in, so a revocation made while the relay was unreachable still arrives. Even
before it does, a revoked phone gets nothing: its device token no longer works in `hello` on the Mac.

## The envelope (relay ↔ Mac)

The Mac has one connection to the relay and carries every phone over it. Binary messages on the Mac's connection are
envelopes:

```
kind (1 byte) | connection id (4 bytes, unsigned, big-endian) | body
```

| Kind | Direction | Body |
|---|---|---|
| `0x01` open | relay → Mac | JSON `{"device_id": "<id>" \| null, "via": "device" \| "pairing"}`: a phone connected. |
| `0x02` data | both | One binary WebSocket message from or to that phone, as is: the end-to-end frames below. |
| `0x03` close | both | Close code (2 bytes, big-endian), then a UTF-8 reason of at most 123 bytes. |

The relay chooses connection ids. A phone's binary messages become `data` envelopes to the Mac; `data` from the Mac
goes to that phone as a binary message. A phone's text message closes it with `4400` (phones send only binary),
except the string `ping`, which the relay answers with `pong` itself. When
a phone leaves, the Mac gets a `close`; when the Mac sends `close`, the relay closes that phone with the Mac's code
(1000, or 4000 to 4999; anything else becomes 1000).

### Close codes

| Code | Meaning |
|---|---|
| 1000 | Normal close. |
| 1009 | A message over the size limit. |
| 4400 | A malformed message (from the Mac to a phone: the end-to-end handshake or a frame failed). |
| 4401 | Not signed in, or refused. |
| 4403 | The device was revoked. |
| 4408 | A timeout (sign-in, the phone idle for 2 minutes, or the end-to-end handshake). |
| 4409 | Replaced by a newer connection for the same Mac. |
| 4429 | Over a rate limit. |
| 4502 | The Mac went away. |

## End-to-end encryption (phone ↔ Mac)

The handshake is **Noise NK**, `Noise_NK_25519_ChaChaPoly_SHA256`, from the Noise Protocol Framework (revision 34):
X25519, ChaCha20-Poly1305 and SHA-256. NK means the phone already knows the Mac's static key (from the QR code) and
the phone has none of its own; the phone proves who it is inside the channel, with its device token (`hello`) or
the pairing code (`pair`), exactly as on the local network.

```
NK:
  <- s
  ...
  -> e, es
  <- e, ee
```

### The handshake, step by step

Notation: `||` joins bytes; `HASH` is SHA-256; `DH(a, B)` is X25519 of private key `a` and public key `B`;
`ENC(k, n, ad, p)` is ChaCha20-Poly1305 with key `k`, a 12-byte nonce of four zero bytes and `n` as a 64-bit
little-endian number, associated data `ad`, giving the ciphertext followed by the 16-byte tag.
`HKDF(ck, ikm)` is Noise's: `t = HMAC-SHA256(ck, ikm)`, `out1 = HMAC-SHA256(t, 0x01)`,
`out2 = HMAC-SHA256(t, out1 || 0x02)`.

Both sides start the same way:

1. `h` = the 32 bytes of `Noise_NK_25519_ChaChaPoly_SHA256` (the name is exactly 32 bytes, so it is used as is),
   `ck = h`.
2. `h = HASH(h || prologue)`, where the prologue is the UTF-8 bytes of `aero-link-e2e/1\n<mac id>`, with the Mac id
   exactly as in the pairing link. This binds the session to this protocol and this Mac.
3. `h = HASH(h || S)`, where `S` is the Mac's static X25519 public key (`k` in the QR code, 32 bytes).

**Message 1, phone → Mac.** The phone makes a fresh X25519 key `e` and

4. `h = HASH(h || e.public)`
5. `ck, k = HKDF(ck, DH(e, S))`
6. `c = ENC(k, 0, h, "")` (just a 16-byte tag: the payload is empty), `h = HASH(h || c)`
7. sends the frame `0x01 || e.public || c` (49 bytes).

**Message 2, Mac → phone.** The Mac repeats steps 4 to 6 with its static private key (`DH(s, e.public)`) and checks
`c`; if it does not open, the phone used another key: the Mac closes the connection with `4400`. Otherwise it makes
a fresh X25519 key `f` and

8. `h = HASH(h || f.public)`
9. `ck, k = HKDF(ck, DH(f, e.public))`
10. `c2 = ENC(k, 0, h, "")`, `h = HASH(h || c2)`
11. sends the frame `0x02 || f.public || c2` (49 bytes).

The phone repeats steps 8 to 10 with `DH(e, f.public)` and checks `c2`. Only the holder of the Mac's static private
key can produce it (it depends on `DH(e, S)` through `ck`), so a phone that gets this far is talking to its Mac. If
it does not open, or the connection closes with `4400` before it arrives, the phone reports `pin_mismatch`: the Mac's
key changed, pair again.

**Split.** `phone_key, mac_key = HKDF(ck, "")`. The phone sends with `phone_key`, the Mac with `mac_key`, each with
its own counter starting at 0. `h` is the handshake hash, equal on both sides.

Each side gives the other **10 seconds** to complete its part of the handshake.

### Frames after the handshake

Every binary message between the phone and the Mac is a frame:

```
kind (1 byte) || ENC(sending key, counter, kind, plaintext)
```

The kind byte is the associated data of its own encryption, so it cannot be changed in transit. The counter goes up
by one with every frame a side sends, frames of every kind included, and the receiver expects exactly the next
counter: a changed, replayed, reordered or dropped frame fails to open, and the connection is closed (`4400`).

| Kind | Plaintext |
|---|---|
| `0x03` message | One JSON message of `aero-link.md`, UTF-8, or the last part of one. |
| `0x04` fragment | A part of a message, more parts follow. |
| `0x05` message wanting an ack | As `0x03`, and the receiver answers with an ack once it has the whole message. |
| `0x06` ack | Empty: the encryption of nothing, 16 bytes. |

A message longer than **1,000,000 bytes** is split into fragments of at most that much plaintext (the sender may
use smaller ones), sent as `0x04 … 0x04` and a final `0x03` (or `0x05`). A frame is then at most 1,000,017 bytes,
which with the 5-byte envelope fits the relay's 1 MiB message limit. The Mac accepts messages of up to 1 MiB from a
phone, as on the local network; the phone accepts up to 32 MiB from the Mac.

The Mac sends **live view frames** as `0x05` and sends the next one to that phone only after its ack (or after 10
seconds), skipping the frames in between, so a phone on a slow network gets fewer frames instead of a growing queue
inside the relay. This is the relay's version of the local network's "skip a frame while the previous one is still
being sent".

### Where this differs from plain Noise

- Transport messages may be up to 1,000,017 bytes, not Noise's 65,535: the relay bills by message, so fewer, larger
  frames cost less, and ChaCha20-Poly1305 has no trouble with them.
- Each frame starts with a kind byte, which is the associated data of its encryption (plain Noise uses none).
- Fragments and acks are Aero's, above Noise.
- The handshake payloads are empty. There is no rekeying; a connection would need 2^64 frames to run out.

With empty associated data, the implementations reproduce the official Noise test vector for this protocol
(cacophony's `Noise_NK_25519_ChaChaPoly_SHA256`); the tests check it.

### What the relay knows

The relay sees, and could log: the Mac id, its signing public key, the device ids of credentials (they are needed for
revocation), when and from which IP addresses the Mac and the phones connect, and the size and timing of every
frame. It does not see the pairing code, device tokens, or anything of the conversation, the live view, the device
names or the approvals.

## The pairing link and the `relay` result

When the Mac has a relay configured, its pairing link gains two parameters:

```
aero://pair?v=1&id=…&n=…&h=…&p=47800&fp=…&c=…&k=<Mac's X25519 public key>&r=<relay URL>
```

| Parameter | Value |
|---|---|
| `k` | The Mac's static X25519 public key, 32 bytes, base64url without padding (43 characters). |
| `r` | The relay's base URL, `wss://…` (or `ws://…` for a relay on a developer's machine), percent-encoded or not. |

The phone uses them only when both are present and well formed; otherwise it pairs on the local network as before.
An older phone ignores them.

The results of `pair` and `hello` then carry what the phone needs for its next connection through the relay:

```jsonc
"relay": {"url": "wss://relay.example.com", "key": "<k>", "credential": "<device credential>"}
```

The phone keeps it in the iOS Keychain (`aero.relay`), with the Mac's record.

## How the phone chooses

`Mobile/src/link/transport.ts`: the phone tries the Mac's local addresses first, as before. If the Mac has a relay,
the phone also starts the relay connection after **1.5 seconds**, or at once when every local address has failed or
when its last connection went through the relay. The first connection to open wins and the other is closed, so at
home the phone uses the local network and away it is on the relay within a second or two. A connection through the
relay reports its host as `relay`.

## The Mac's setting

The relay is off unless a URL is set: `AERO_RELAY_URL` in the environment, else the `AeroRelayURL` user default, else
`RelaySettings.defaultURL` in `Sources/AeroLink/RelayKeys.swift` (empty for now). `off` turns it off. Only `ws://`
and `wss://` URLs are accepted.

## Limits

Defaults in `Relay/src/limits.ts`; each can be changed with a variable in `wrangler.jsonc`.

| Limit | Default |
|---|---|
| Largest message, any connection | 1 MiB |
| Mac must answer the challenge within | 10 s |
| A phone connection with no message either way is closed after | 2 min (the phone pings every 20 s) |
| A Mac silent this long is treated as away | 90 s |
| Phones per Mac, connections per device | 16, 4 |
| Mac connections waiting to sign in | 4 |
| Per phone connection | 30 messages/s (bursts of 120), 1 MiB/s (bursts of 4 MiB) |
| The Mac's connection | 300 messages/s (bursts of 600), 8 MiB/s (bursts of 16 MiB) |
| Failed credentials or tickets per address | 10 a minute |
| Connections per pairing ticket | 5 |
| Pairing ticket lifetime | as the Mac says, at most 10 min |

## Test vectors

Generated independently by `node Relay/scripts/check-vectors.mjs` (Node's own crypto, no code shared with the
Swift), which also checks the official Noise vector; `Tests/AeroLinkTests/RelayE2ETests.swift` checks both Swift
copies against the same values. Bytes are hex unless marked base64url.

Inputs:

| | |
|---|---|
| Mac id | `6f1c8b0e-3a4d-4f5b-9c2e-7d8a1b2c3d4e` |
| Mac static X25519 private key | `000102…1f` (the bytes 0x00 to 0x1f) |
| Phone ephemeral private key | `202122…3f` |
| Mac ephemeral private key | `404142…5f` |
| Mac Ed25519 signing key (seed) | `606162…7f` |

Handshake and frames:

| | |
|---|---|
| `k` (Mac static public, base64url) | `j0DFrbaPJWJK5bIU6nZ6bslNgp09e14a0bpvPiE4KF8` |
| Frame 1, phone → Mac | `01358072d6365880d1aeea329adf9121383851ed21a28e3b75e965d0d2cd16625433d6c3305745d89384f74ed59508b958` |
| Frame 2, Mac → phone | `0279a631eede1bf9c98f12032cdeadd0e7a079398fc786b88cc846ec89af85a51a0b5d4df82b5343df72362dc8f7638f0b` |
| Handshake hash | `e217b587d4042d3c9032f89f015800329c6b47f576738703b477b6f8e90e1569` |
| Phone's sending key | `e255482b8fc4cc83be40d38c202f483aa985f7388c139ef05b0798a8dd88404b` |
| Mac's sending key | `61097ed781f66f4754396a0e19abf66c451a2f93e1edc1cbb66041bdd1651ec8` |
| Frame 3, phone → Mac, `{"type":"ping","id":"1"}`, counter 0 | `03cbda2e3d84d2d5c30c904538d4172e2e05feec10a4c5d8b924878dca322ad1f018f8b0a983ce40d3` |
| Frame 4, Mac → phone, `{"type":"result","id":"1","ok":true,"data":{"at":0}}`, counter 0 | `036aa878ae31903b6fe7383b7025f99f820e8c4545675f947a2c08d9dde9a4f414f79482a55ca4413e57b356e9ebe6994f929959d40862b143802adac386e165eb27839a52` |
| Frame 5, Mac → phone, `abc` wanting an ack, as `ab` (counter 1) and `c` (counter 2) | `04303de589f3d52b0c420952494198ffb49ec2`, then `054fa2fb455d04e75ad89f522e254996cd7d` |
| Frame 6, phone → Mac, the ack, counter 1 | `06f0dbb9b415b2da7aecea2a97235865d8` |

Relay formats:

| | |
|---|---|
| Ticket for the code `Zm9vYmFyYmF6cXV4MTIzNA` | `WtuW3FsXMGJqwttbLD_mnCYGWOdniqbsYp5ZDtd4E9A` |
| Mac signing public key (base64url) | `F0VTtFbd38aQjsqxwQH-arIeK6oGF3lbfUOmNIKZP9U` |
| Credential for `device-1`, `iat` 1764671234000 | `eyJkZXYiOiJkZXZpY2UtMSIsImlhdCI6MTc2NDY3MTIzNDAwMCwibWFjIjoiNmYxYzhiMGUtM2E0ZC00ZjViLTljMmUtN2Q4YTFiMmMzZDRlIiwidiI6MX0.VRzl6Ct0CJ2OzdWUyTSXutMIC8Un1sydsf5eb112y21OTQpeiYl9c2GRaWgu7gkAM7qVwnZ5D0WvJO_9VqmbDA` |
| Answer to the challenge nonce `q3Xh0d0vYb8m4l1j7k2p9s5t6u0w3x8y1z4a7b2c5d0` | `_NlnNGJCbo9oOjdNVU6TPEN-fP59z1CBs1k7HfkmV-PVGtbPnoX0I8JnVgvjpV-SpHwgS8EQDYEW-ONanuLCBQ` |
| `close` envelope for connection 7, code 4403, `revoked` | `030000000711337265766f6b6564` |

Ed25519 signatures are deterministic, so these match any correct implementation; CryptoKit's own signatures are
randomized, so the Mac's credentials differ byte for byte but verify the same way.

## Known gaps

- **Trust on first use.** Whoever signs in first with a Mac id owns it on the relay. Mac ids are random UUIDs that
  appear only in the pairing link, so this needs someone who saw the QR code before the Mac first connected. Accounts
  (`Relay/src/accounts.ts`) are where to close this, and to let a Mac that lost its keys sign in again.
- Credentials do not expire on their own; revocation is what ends them. Every connection refreshes the credential,
  so an expiry (say 90 days) could be added to the relay's check without bothering anyone who uses the app.
- The relay sees metadata (above). It cannot add, change or read messages, but it can drop them or refuse service.
