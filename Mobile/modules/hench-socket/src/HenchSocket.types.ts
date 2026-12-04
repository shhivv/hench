export type OpenEvent = { id: string };
export type MessageEvent = { id: string; text: string };
export type CloseEvent = { id: string; code: number; reason: string; byClient: boolean };
/** `pin_mismatch`: the server's certificate had another fingerprint. `network`: anything else. */
export type ErrorEvent = { id: string; kind: 'pin_mismatch' | 'network' | 'send'; message: string };

export type HenchSocketModuleEvents = {
  onOpen: (event: OpenEvent) => void;
  onMessage: (event: MessageEvent) => void;
  onClose: (event: CloseEvent) => void;
  onError: (event: ErrorEvent) => void;
};
