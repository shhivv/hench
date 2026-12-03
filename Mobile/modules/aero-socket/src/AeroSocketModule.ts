import { NativeModule, requireNativeModule } from 'expo';

import { AeroSocketModuleEvents } from './AeroSocket.types';

declare class AeroSocketModule extends NativeModule<AeroSocketModuleEvents> {
  /** Opens `url` (wss://), trusting only the certificate whose SHA-256 (DER, base64url, no padding) is `fingerprint`. */
  connect(id: string, url: string, fingerprint: string): void;
  /**
   * Opens a connection to the Mac `macId` through the relay at `url` (its base, wss://), end-to-end encrypted to the
   * Mac's X25519 key `macKey` (base64url). Authorized with `credential` from the Mac, or, to pair, the QR code's
   * `pairingCode`. `onOpen` comes once the encrypted session is up; messages are then as on the local network.
   */
  connectRelay(id: string, url: string, macId: string, macKey: string, credential: string | null, pairingCode: string | null): void;
  send(id: string, text: string): void;
  close(id: string): void;
}

export default requireNativeModule<AeroSocketModule>('AeroSocket');
