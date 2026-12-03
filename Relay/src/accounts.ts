// Where accounts and the Aero subscription will plug in. There are no accounts yet: every check below allows
// everything, and the relay's own rules (a Mac proves its key, a phone shows a credential its Mac signed) are the only
// gate. When accounts come, they live on this same Worker:
//
// - A Mac signs in once (an account token in the `Authorization` header of its connection), and
//   `authorizeConnection` (role `mac`) checks the token and that the account's subscription covers the relay.
// - `mayRegisterMac` ties a new Mac id to the account instead of trusting the first key that claims it, which also
//   lets an account move a Mac id to a new key (after the Mac's keychain was reset).
// - For role `phone` it can stay open: a phone is already limited to Macs that issued it a credential.
//
// `authorizeConnection` returns null to let the request through, or a Response to refuse it.

import type { Env } from './env';

export type Role = 'mac' | 'phone';

/** Before any connection reaches a Mac's object. */
export async function authorizeConnection(_request: Request, _env: Env, _role: Role, _macId: string): Promise<Response | null> {
  return null;
}

/** Before a Mac id is bound to a key for the first time. */
export async function mayRegisterMac(_env: Env, _macId: string, _publicKey: string): Promise<boolean> {
  return true;
}
