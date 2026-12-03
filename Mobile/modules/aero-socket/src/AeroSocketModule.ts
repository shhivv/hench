import { NativeModule, requireNativeModule } from 'expo';

import { AeroSocketModuleEvents } from './AeroSocket.types';

declare class AeroSocketModule extends NativeModule<AeroSocketModuleEvents> {
  /** Opens `url` (wss://), trusting only the certificate whose SHA-256 (DER, base64url, no padding) is `fingerprint`. */
  connect(id: string, url: string, fingerprint: string): void;
  send(id: string, text: string): void;
  close(id: string): void;
}

export default requireNativeModule<AeroSocketModule>('AeroSocket');
