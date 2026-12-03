# Aero relay

A Cloudflare Worker that lets the Aero iPhone app reach its Mac from any network. The Mac connects out to it and
stays connected; phones connect to their Mac's Durable Object, which passes their bytes along. Everything between a
phone and its Mac is encrypted end to end (Noise NK), so the relay never sees what they say. The protocol, the
handshake and test vectors are in [`docs/aero-relay.md`](../docs/aero-relay.md).

```
src/index.ts     routing: /v1/mac/<mac id>, /v1/phone/<mac id>, /health
src/relay.ts     MacRelay, the Durable Object for one Mac (WebSocket hibernation API)
src/wire.ts      the envelope, close codes, credentials and the Mac's sign-in text
src/limits.ts    sizes, rate limits and timeouts (each can be set in wrangler.jsonc)
src/accounts.ts  where accounts and the subscription plug in (open for now)
test/            vitest in the Workers runtime (Miniflare)
scripts/check-vectors.mjs   the docs' test vectors, computed independently with Node's crypto
```

## Running it locally

```sh
cd Relay
npm install
npm test                      # the Worker's tests, in the Workers runtime
npx wrangler dev              # the relay on ws://127.0.0.1:8787 (no Cloudflare account needed)
node scripts/check-vectors.mjs
```

With `wrangler dev` running, the Mac's end-to-end tests run against it:

```sh
AERO_LIVE_RELAY=1 swift test --filter RelayLiveTests          # from the repository root
AERO_LIVE_RELAY=1 AERO_LIVE_RELAY_SLOW=1 swift test --filter RelayLiveTests   # also the 75-second idle test
```

To point a Mac at a local relay, start Aero with `AERO_RELAY_URL=ws://127.0.0.1:8787`, or set the user default
`AeroRelayURL`. The relay is off unless one of these (or `RelaySettings.defaultURL` in
`Sources/AeroLink/RelayKeys.swift`) gives a URL.

## Deploying

Nothing here has been deployed. To do it:

1. `cd Relay && npm install`
2. `npx wrangler login`, which opens a browser to sign in to Cloudflare.
3. `npx wrangler deploy`. The relay is then at `wss://aero-relay.<your subdomain>.workers.dev`. The first deploy
   creates the `MacRelay` Durable Object class (migration `v1`, SQLite-backed, which the Free plan requires).
4. Check it: `curl https://aero-relay.<your subdomain>.workers.dev/health` answers `Aero relay`. `npx wrangler tail` shows
   live logs.

**A custom domain** (for example `relay.example.com`) needs the domain's zone on the same Cloudflare account. In
`wrangler.jsonc`, uncomment

```jsonc
"routes": [{ "pattern": "relay.example.com", "custom_domain": true }]
```

and deploy again: Cloudflare makes the DNS record and the certificate. (Or add it in the dashboard: Workers & Pages ›
aero-relay › Settings › Domains & Routes.) A custom domain can move to another account or provider later without
changing what phones have stored, which a `workers.dev` name cannot, so use one before shipping. To turn off the
`workers.dev` address, set `"workers_dev": false`.

**Pointing the Mac at it.** For one Mac: `defaults write com.getaero.app AeroRelayURL wss://relay.example.com`, then
restart Aero. For everyone: set `RelaySettings.defaultURL` and build. On the first start with a URL, the Mac makes
its relay keys (in the login keychain, item `Aero Link Relay`) and registers with the relay.

**Phones.** New pairing QR codes carry the relay (`k`, `r`). Phones paired before get the relay's details in the
result of their next `hello`, so each needs one connection on the local network (or Tailscale) after the Mac is set
up, and no new pairing.

**Changing limits.** Any name in `src/limits.ts` can be set under `vars` in `wrangler.jsonc`.

## What it costs

Cloudflare bills Durable Objects by requests and by duration (the time an object is awake, counted at 128 MB, so
one second awake is 0.125 GB-s). For WebSockets, an incoming message counts as 1/20 of a request and outgoing
messages are free; an object whose WebSockets are idle hibernates and is not billed for that time. There is no
charge for bandwidth. Prices below are Cloudflare's published ones as of late 2025; check
<https://developers.cloudflare.com/durable-objects/platform/pricing/> before relying on them.

| | Free plan | Paid plan ($5 a month) |
|---|---|---|
| Durable Object requests | 100,000 a day | 1 million a month included, then $0.15 a million |
| Durable Object duration | 13,000 GB-s a day | 400,000 GB-s a month included, then $12.50 a million GB-s |
| Worker requests (one per connection) | 100,000 a day | 10 million a month included |
| Storage | 5 GB | 5 GB-month included |

What one person (one Mac, one iPhone) uses in a day:

| Use | Incoming messages | Requests | Awake |
|---|---|---|---|
| The Mac connected all day: a `ping` every 25 s, answered without waking the object | 3,456 | ≤ 173 | 0 |
| The app open for an hour: the phone's `ping` every 20 s and its answer, plus chat | ~400 | ~20 | ≤ 3,600 s, 450 GB-s |
| Live view watched for 30 minutes: up to 3 frames a second (JPEG up to ~100 KB, about 135 KB with its JSON), each from the Mac and acked by the phone | 10,800 | 540 | 1,800 s, 225 GB-s |
| Total | ~14,700 | ~730 | ~675 GB-s |

- **Free plan:** one such person uses under 1% of the daily requests and about 5% of the daily duration. Even a
  phone watching the live view all day and night (about 26,000 requests and 10,800 GB-s a day) stays inside it.
  The duration allowance is what runs out first, at roughly 15 to 20 people as busy as the table. Free limits are
  hard: past them, requests fail until 00:00 UTC.
- **Paid plan:** the included amounts cover about 20 such people for $5 a month. Past that, each costs about
  $0.25 a month (almost all of it duration), or about $0.50 for someone who watches the live view three hours a day.
- **Bandwidth** is free to the relay, but live view is heavy for the phone: at its upper bound (3 frames a second of
  100 KB) it is about 400 KB/s, 1.4 GB an hour, on the phone's data plan. Frames are sent only when the picture
  changes, so real use is usually far lower.

## Later: push notifications (design only, not built)

So Aero can reach the phone when the app is not open (an answer is ready, an approval is waiting), the relay sends
Apple push notifications whose content only the phone can read.

**Keys.** At pairing, the phone makes an X25519 **push key**. It keeps the private half in a Keychain access group
it shares with its Notification Service Extension (NSE), and sends the public half and its APNs device token to the
Mac inside the encrypted channel (a new request, `push.register {token, key, environment}`, sent again whenever
either changes). The relay never learns the push key.

**Sending.** When something happens that the user should hear about and none of that device's connections is open,
the Mac seals a small JSON payload (`{"thread_id", "title", "body", "kind", "approval_id"?}`, at most about 3 KB) to
the phone's push key with **HPKE** (RFC 9180, `DHKEM(X25519, HKDF-SHA256)`, `HKDF-SHA256`, `ChaCha20Poly1305`,
base mode, CryptoKit's `HPKE`), with info `aero-push/1\n<mac id>\n<device id>`. It sends the relay a control message:

```jsonc
{"type": "push", "device_id": "…", "apns_token": "…", "environment": "production" | "development",
 "priority": "high" | "normal", "collapse_id": "<thread id>", "expires_at": <ms>,
 "sealed": "<base64url(encapsulated key || ciphertext)>"}
```

**The relay** accepts `push` only from the Mac's signed-in connection, refuses a device it has revoked, rate-limits
per Mac (say 60 an hour, approvals exempt up to a cap), and posts to APNs
(`https://api.push.apple.com/3/device/<token>`) with a JWT signed with the APNs auth key (ES256, made with
WebCrypto, cached for 50 minutes). The key, its id and the team id are Worker secrets (`npx wrangler secret put
APNS_KEY` and so on); the topic is the app's bundle id. The body is

```jsonc
{"aps": {"alert": {"title": "Aero", "body": "New message"}, "mutable-content": 1, "thread-id": "<collapse id>",
         "interruption-level": "time-sensitive"},   // for approvals only
 "e": "<sealed>"}
```

with `apns-push-type: alert`, `apns-priority` 10 for approvals and 5 otherwise, `apns-collapse-id`, and
`apns-expiration` at the approval's expiry. If APNs answers that the token is no longer valid, the relay tells the
Mac (`{"type": "push_failed", "device_id", "reason"}`), which stops pushing to it until the phone registers again.

**The phone's NSE** opens `e` with the push key and replaces the alert's title and body with the real ones, adding
the thread id so a tap opens that thread. If anything fails (no key, a payload it cannot open, out of time), the
generic "New message" stays: nothing readable ever passes through Apple or the relay. An approval notification
carries Approve and Deny actions; choosing one opens a connection (local or relay) in the background and sends
`approval.respond`, so the decision still comes from the paired, authenticated phone.

**Open questions to settle first.** APNs needs HTTP/2; check that a Worker's `fetch` reaches it (if not, a small
sender in a Cloudflare Container or elsewhere takes the same `push` messages). The app needs the Push Notifications
entitlement, an App Group or Keychain sharing for the NSE, and a `development` / `production` switch per build.

## Later: accounts and the subscription

`src/accounts.ts` is where they plug in, on this same Worker. `authorizeConnection` runs before any connection reaches
a Mac's object, and `mayRegisterMac` before a Mac id is first bound to a key. With accounts, a Mac signs in with an
account token, the subscription is checked there, a new Mac id is tied to the account rather than to whoever claims
it first, and an account can move its Mac id to a new key after a lost keychain (today that Mac gets
`key_mismatch`). Account data would live in D1 or a separate Durable Object; the per-Mac objects stay as they are.
