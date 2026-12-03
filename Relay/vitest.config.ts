import { cloudflareTest } from '@cloudflare/vitest-plugin';
import { defineConfig } from 'vitest/config';

// The tests run inside the Workers runtime (Miniflare), against the Worker and its Durable Object as wrangler.jsonc
// defines them, with short timeouts so idle and sign-in limits can be seen quickly.
export default defineConfig({
  plugins: [
    cloudflareTest({
      wrangler: { configPath: './wrangler.jsonc' },
      miniflare: {
        bindings: {
          AUTH_TIMEOUT_MS: '300',
          PHONE_IDLE_MS: '400',
          MAX_FRAME_BYTES: '65536',
          PHONE_MESSAGES_PER_SECOND: '5',
          PHONE_MESSAGE_BURST: '20',
          MAX_PHONES_PER_DEVICE: '2',
          MAX_FAILURES_PER_MINUTE: '50',
        },
      },
    }),
  ],
});
