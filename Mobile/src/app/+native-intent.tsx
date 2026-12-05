import { isPairingLink, parsePairingLink } from '@/link/pairing';
import { useLink } from '@/state/store';

/** The app's own screens, which a path may name as it is. */
const ROUTES = [/^\/$/, /^\/connect$/, /^\/hench(\/computer)?$/, /^\/live\/[^/]+$/, /^\/thread\/[^/]+$/];

/**
 * `hench://pair?…` (from the camera app, or `xcrun simctl openurl`) goes to the Connect screen with the offer, parsed by
 * our own parser so its values are read exactly as the Mac encoded them. `hench://work` (the Live Activity) opens the
 * conversation, and so does any other link: one the app doesn't know never lands on a screen that isn't there.
 */
export function redirectSystemPath({ path }: { path: string; initial: boolean }) {
  try {
    if (isPairingLink(path)) {
      useLink.setState({ offer: { result: parsePairingLink(path), receivedAt: Date.now() } });
      return '/connect';
    }
    // The Live Activity: to the conversation, where an approval waiting shows over it.
    if (/^hench:\/\/work\b/.test(path)) return '/';
    const route = path.split(/[?#]/)[0];
    return ROUTES.some((known) => known.test(route)) ? path : '/';
  } catch {
    return '/';
  }
}
