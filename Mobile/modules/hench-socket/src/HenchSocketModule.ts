import { NativeModule, requireNativeModule } from 'expo';

import { HenchSocketModuleEvents } from './HenchSocket.types';

declare class HenchSocketModule extends NativeModule<HenchSocketModuleEvents> {
  /** Opens `url` (wss://), trusting only the certificate whose SHA-256 (DER, base64url, no padding) is `fingerprint`. */
  connect(id: string, url: string, fingerprint: string): void;
  send(id: string, text: string): void;
  close(id: string): void;
}

export default requireNativeModule<HenchSocketModule>('HenchSocket');
