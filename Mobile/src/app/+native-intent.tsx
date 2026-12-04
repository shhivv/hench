import { isPairingLink, parsePairingLink } from '@/link/pairing';
import { useLink } from '@/state/store';

/**
 * `hench://pair?…` (from the camera app, or `xcrun simctl openurl`) goes to the Connect screen with the offer, parsed by
 * our own parser so its values are read exactly as the Mac encoded them.
 */
export function redirectSystemPath({ path }: { path: string; initial: boolean }) {
  try {
    if (isPairingLink(path)) {
      useLink.setState({ offer: { result: parsePairingLink(path), receivedAt: Date.now() } });
      return '/connect';
    }
    return path;
  } catch {
    return '/';
  }
}
