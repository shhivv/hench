import { isPairingLink, parsePairingLink } from '@/link/pairing';
import { useLink } from '@/state/store';

/**
 * `hench://pair?…` (from the camera app, or `xcrun simctl openurl`) goes to the Connect screen with the offer, parsed by
 * our own parser so its values are read exactly as the Mac encoded them. `hench://work` (the Live Activity) opens the
 * conversation.
 */
export function redirectSystemPath({ path }: { path: string; initial: boolean }) {
  try {
    if (isPairingLink(path)) {
      useLink.setState({ offer: { result: parsePairingLink(path), receivedAt: Date.now() } });
      return '/connect';
    }
    // The Live Activity: to the conversation, where an approval waiting shows over it.
    if (/^hench:\/\/work\b/.test(path)) return '/';
    return path;
  } catch {
    return '/';
  }
}
