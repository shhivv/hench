import type { MacRelay } from '../src/relay';

declare global {
  namespace Cloudflare {
    interface Env {
      MAC_RELAY: DurableObjectNamespace<MacRelay>;
    }
  }
}
