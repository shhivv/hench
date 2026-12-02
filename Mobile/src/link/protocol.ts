// Aero Link wire protocol, as written in docs/aero-link.md. Field names are snake_case, as on the wire.
// Times are milliseconds since 1970.

export const PROTOCOL_VERSION = 1;
export const LINK_PATH = '/v1';
export const DEFAULT_PORT = 47800;

// MARK: Types

export type MacRef = { id: string; name: string };

export type Status = {
  mac: MacRef;
  version: string;
  permissions: { accessibility: boolean; screen_recording: boolean; input_monitoring: boolean };
  planner: {
    kind: 'claude_code';
    available: boolean;
    signed_in: boolean;
    model: string;
    /** Why it is unavailable, in a sentence. */
    detail?: string;
  };
  busy: boolean;
  running_task?: { task_id: string; thread_id: string };
};

export type ThreadStatus = 'idle' | 'running' | 'failed';

export type ThreadSummary = {
  id: string;
  title: string;
  created_at: number;
  updated_at: number;
  status: ThreadStatus;
  preview: string;
};

export type Thread = ThreadSummary & { events: Event[] };

export type AppRef = { name: string; bundle_id?: string; pid?: number };

export type EventBase = { id: string; seq: number; at: number; task_id?: string };

export type UserEvent = EventBase & { kind: 'user'; text: string };

/** The planner's words to the user; `text` is the text so far. */
export type AssistantEvent = EventBase & { kind: 'assistant'; text: string; streaming: boolean };

export type StepStatus = 'running' | 'done' | 'changed' | 'failed';
export type StepEvent = EventBase & {
  kind: 'step';
  tool: string;
  title: string;
  detail?: string;
  app?: AppRef;
  window_id?: number;
  status: StepStatus;
  error?: string;
  elapsed_ms?: number;
};

export type Risk = 'send' | 'purchase' | 'delete' | 'close';
export type ApprovalStatus = 'pending' | 'approved' | 'denied' | 'expired';
export type ApprovalEvent = EventBase & {
  kind: 'approval';
  approval_id: string;
  title: string;
  detail?: string;
  risks: Risk[];
  app?: { name: string; bundle_id?: string };
  status: ApprovalStatus;
  expires_at: number;
  /** Small JPEG of the window, base64. */
  image?: string;
};

export type TaskStatus = 'running' | 'done' | 'failed' | 'stopped';
export type TaskEvent = EventBase & {
  kind: 'task';
  status: TaskStatus;
  summary?: string;
  error?: string;
  started_at: number;
  ended_at?: number;
};

export type SettingsPane = 'accessibility' | 'screen_recording' | 'automation';
export type NoticeEvent = EventBase & {
  kind: 'notice';
  level: 'info' | 'warning' | 'error';
  text: string;
  action?: { kind: 'open_settings_on_mac'; pane: SettingsPane };
};

export type Event = UserEvent | AssistantEvent | StepEvent | ApprovalEvent | TaskEvent | NoticeEvent;
export type EventKind = Event['kind'];

// MARK: Authentication

export type DeviceInfo = { id: string; name: string; model: string; os: string; app_version: string };

export type PairRequest = { type: 'pair'; id: string; code: string; protocol: number; device: DeviceInfo };
export type PairResult = { device_token: string; mac: MacRef; protocol: number };

export type HelloRequest = {
  type: 'hello';
  id: string;
  protocol: number;
  device_id: string;
  token: string;
  app_version: string;
};
export type HelloResult = { mac: MacRef; protocol: number };

// MARK: Results

export type ErrorCode =
  | 'unauthorized'
  | 'pairing_expired'
  | 'invalid_request'
  | 'not_found'
  | 'busy'
  | 'planner_unavailable'
  | 'permission_missing'
  | 'internal';

export type ResultMessage =
  | { type: 'result'; id: string; ok: true; data: unknown }
  | { type: 'result'; id: string; ok: false; error: { code: ErrorCode | string; message: string } };

// MARK: Requests (phone → Mac): fields, and the `data` of their result

export type Requests = {
  status: { fields: Record<string, never>; data: Status };
  'threads.list': { fields: { limit?: number }; data: { threads: ThreadSummary[] } };
  'thread.get': { fields: { thread_id: string }; data: Thread };
  'thread.delete': { fields: { thread_id: string }; data: Record<string, never> };
  'task.start': { fields: { text: string; thread_id?: string }; data: { thread_id: string; task_id: string } };
  'task.stop': { fields: { task_id: string }; data: Record<string, never> };
  'approval.respond': {
    fields: { approval_id: string; decision: 'approve' | 'deny' };
    data: Record<string, never>;
  };
  'live.watch': { fields: { task_id?: string }; data: Record<string, never> };
  'live.unwatch': { fields: Record<string, never>; data: Record<string, never> };
  ping: { fields: Record<string, never>; data: { at: number } };
  /** The Mac forgets this iPhone and closes the connection. */
  'device.unpair': { fields: Record<string, never>; data: Record<string, never> };
};
export type RequestType = keyof Requests;

// MARK: Pushes (Mac → phone)

export type EventPush = { type: 'event'; thread_id: string; event: Event };
export type FramePush = {
  type: 'frame';
  task_id: string;
  app: string;
  window: string;
  width: number;
  height: number;
  format: 'jpeg';
  data: string;
  seq: number;
  at: number;
};
export type StatusPush = { type: 'status'; status: Status };
export type Push = EventPush | FramePush | StatusPush;

export type IncomingMessage = ResultMessage | Push;

/** Parses one text frame. Returns null for anything that is not a protocol message. */
export function parseIncoming(text: string): IncomingMessage | null {
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch {
    return null;
  }
  if (!value || typeof value !== 'object') return null;
  const type = (value as { type?: unknown }).type;
  switch (type) {
    case 'result':
      return typeof (value as { id?: unknown }).id === 'string' ? (value as ResultMessage) : null;
    case 'event':
      return isEvent((value as EventPush).event) && typeof (value as EventPush).thread_id === 'string'
        ? (value as EventPush)
        : null;
    case 'frame':
      return typeof (value as FramePush).task_id === 'string' && typeof (value as FramePush).data === 'string'
        ? (value as FramePush)
        : null;
    case 'status':
      return (value as StatusPush).status ? (value as StatusPush) : null;
    default:
      return null;
  }
}

export function isEvent(value: unknown): value is Event {
  if (!value || typeof value !== 'object') return false;
  const event = value as Partial<Event>;
  return typeof event.id === 'string' && typeof event.seq === 'number' && typeof event.kind === 'string';
}
