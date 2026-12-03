import type { MacRelay } from './relay';

export interface Env {
  MAC_RELAY: DurableObjectNamespace<MacRelay>;
  /** Optional overrides of the limits in limits.ts, by name. */
  [name: string]: unknown;
}
