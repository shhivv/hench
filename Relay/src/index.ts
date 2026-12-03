// Aero's relay: lets the Aero iPhone app reach its Mac from any network. Each Mac connects out to its own Durable
// Object and stays connected; phones connect to that object, which passes bytes between them and the Mac. Everything
// between a phone and its Mac is end-to-end encrypted, so the relay sees only ciphertext. docs/aero-relay.md is the
// contract.
//
//   GET /v1/mac/<mac id>     WebSocket: the Mac's one connection (challenge, then envelopes for every phone)
//   GET /v1/phone/<mac id>   WebSocket: one phone, with `Authorization: Aero-Device <credential>` or
//                            `Authorization: Aero-Pairing <ticket>`
//   GET /health              liveness

import { authorizeConnection } from './accounts';
import type { Env } from './env';
import { refuse, routeOf } from './routes';

export { MacRelay } from './relay';

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === '/health' || url.pathname === '/') {
      return new Response('Aero relay\n', { headers: { 'content-type': 'text/plain; charset=utf-8' } });
    }
    const route = routeOf(request.url);
    if (!route) return refuse(404, 'not_found', 'No such path.');
    if (request.method !== 'GET' || request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
      return refuse(426, 'upgrade_required', 'Connect with a WebSocket.');
    }
    const denied = await authorizeConnection(request, env, route.role, route.macId);
    if (denied) return denied;
    return env.MAC_RELAY.get(env.MAC_RELAY.idFromName(route.macId)).fetch(request);
  },
} satisfies ExportedHandler<Env>;
