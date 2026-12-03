export type OpenEvent = { id: string };
export type MessageEvent = { id: string; text: string };
export type CloseEvent = { id: string; code: number; reason: string; byClient: boolean };
/**
 * `pin_mismatch`: the server's certificate had another fingerprint, or (through the relay) the Mac did not prove the
 * key it was paired with. `relay`: the relay refused the connection; `status` is its HTTP status. `network`: anything
 * else.
 */
export type ErrorEvent = { id: string; kind: 'pin_mismatch' | 'network' | 'send' | 'relay'; message: string; status?: number };

export type AeroSocketModuleEvents = {
  onOpen: (event: OpenEvent) => void;
  onMessage: (event: MessageEvent) => void;
  onClose: (event: CloseEvent) => void;
  onError: (event: ErrorEvent) => void;
};
