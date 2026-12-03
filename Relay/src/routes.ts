import type { Role } from './accounts';

/** `/v1/mac/<mac id>` and `/v1/phone/<mac id>`. A Mac id is the Mac's UUID; anything plainer is refused early. */
const ROUTE = /^\/v1\/(mac|phone)\/([A-Za-z0-9-]{8,64})$/;

export function routeOf(url: string): { role: Role; macId: string } | null {
  const match = ROUTE.exec(new URL(url).pathname);
  return match ? { role: match[1] as Role, macId: match[2] } : null;
}

/** An HTTP refusal, before any WebSocket: a JSON body with a code and a sentence. */
export function refuse(status: number, error: string, message: string): Response {
  return new Response(JSON.stringify({ error, message }), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8' },
  });
}
