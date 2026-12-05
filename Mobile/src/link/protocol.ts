// Hench Link wire protocol, as written in docs/hench-link.md. Field names are snake_case, as on the wire.
// Times are milliseconds since 1970.

export const PROTOCOL_VERSION = 1;
export const LINK_PATH = '/v1';
export const DEFAULT_PORT = 47800;
/** The conversation with Hench: always there, can't be deleted. */
export const MAIN_THREAD_ID = 'main';

// MARK: Types

export type MacRef = { id: string; name: string };

export type Status = {
  mac: MacRef;
  version: string;
  permissions: { accessibility: boolean; screen_recording: boolean; input_monitoring: boolean };
  planner: {
    /** Claude Code on the person's plan, or the Claude API with a key saved on the computer. */
    kind: 'claude_code' | 'claude_api';
    available: boolean;
    signed_in: boolean;
    model: string;
    /** Why it is unavailable, in a sentence. */
    detail?: string;
  };
  busy: boolean;
  running_task?: { task_id: string; thread_id: string };
  /** Messages waiting for their turn, across threads. */
  queued: number;
};

export type ThreadStatus = 'idle' | 'running' | 'failed';
export type ThreadKind = 'main' | 'side';
/** A message of a thread: where a side thread branched from. */
export type MessageRef = { thread_id: string; event_id: string };

export type ThreadSummary = {
  id: string;
  title: string;
  created_at: number;
  updated_at: number;
  status: ThreadStatus;
  preview: string;
  kind: ThreadKind;
  parent?: MessageRef;
};

export type Thread = ThreadSummary & { events: Event[] };

/** Work on the Mac: a task that took at least one step. */
export type TaskSummary = {
  task_id: string;
  thread_id: string;
  /** The message it answered. */
  title: string;
  status: TaskStatus;
  started_at: number;
  ended_at?: number;
  step_count: number;
  /** Apps it worked in, in order. */
  apps: string[];
};

export type AppRef = { name: string; bundle_id?: string; pid?: number };

export type EventBase = { id: string; seq: number; at: number; task_id?: string };

/** `queued`: waiting for Hench to be free; sent again with `queued: false` and the `task_id` when its task starts. */
/** A photo in a message of theirs: `image.get` fetches one this phone doesn't have. */
export type ImageRef = { id: string; width: number; height: number };

export type UserEvent = EventBase & { kind: 'user'; text: string; queued?: boolean; images?: ImageRef[] };

/** A side thread's first event: the message it branched from. */
export type BranchEvent = EventBase & { kind: 'branch'; from: MessageRef; role: 'user' | 'assistant'; text: string };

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

/** Steps that search or read the web: shown, but not work on the Mac. */
export const WEB_TOOLS: readonly string[] = ['web_search', 'web_fetch', 'WebSearch', 'WebFetch'];

/**
 * Tools whose steps the chat doesn't show (docs/hench-device.md): setting a reminder, a timer or an alarm, opening
 * something on the iPhone, and finding the location, places, travel times or the weather are said in Hench's reply, not
 * shown as work.
 */
export const QUIET_TOOLS: readonly string[] = [
  'follow_up',
  'morning_brief',
  'reminders_create',
  'iphone_timer',
  'iphone_alarm',
  'iphone_location',
  'iphone_open',
  'maps_search',
  'maps_directions',
  'weather',
];

export function isQuietStep(step: Pick<StepEvent, 'tool'>): boolean {
  return QUIET_TOOLS.includes(step.tool);
}

export function isWebStep(step: Pick<StepEvent, 'tool'>): boolean {
  return WEB_TOOLS.includes(step.tool);
}

/** A step that is work on the computer: not on the web, and not one the chat keeps quiet. */
export function isWorkStep(step: Pick<StepEvent, 'tool'>): boolean {
  return !isWebStep(step) && !isQuietStep(step);
}

/** Hench saved something to its memory (plain files in ~/Hench on the Mac): a quiet line, not work on the Mac. */
export type MemoryEvent = EventBase & {
  kind: 'memory';
  tool: string;
  title: string;
  /** The file's name, e.g. `me.md`. */
  detail?: string;
  status: 'running' | 'done' | 'failed';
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

/** The tool that asks to sign in: its step isn't shown, the `sign_in` card is. */
export const SIGN_IN_TOOL = 'request_sign_in';

export type SignInField = 'username' | 'password' | 'code';
/**
 * pending: waiting for the person (again, after a try that didn't work: `note`); signing_in: what they sent is being
 * entered; sent: the site took it and asks for more (a new card follows); failed: the tries ran out.
 */
export type SignInStatus = 'pending' | 'signing_in' | 'signed_in' | 'sent' | 'failed' | 'cancelled' | 'expired';
/** Hench asks the person to sign in to a site, in their words. It never holds what they enter. */
export type SignInEvent = EventBase & {
  kind: 'sign_in';
  sign_in_id: string;
  /** The site, e.g. `github.com`. */
  site: string;
  /** "Sign in to github.com", or "Enter the code for github.com". */
  title: string;
  /** Why, in Hench's words. */
  detail?: string;
  fields: SignInField[];
  /** The answer awaited: `sign_in.respond` names it. */
  attempt: number;
  status: SignInStatus;
  /** "Didn't work, try again". */
  note?: string;
  expires_at: number;
};

/** waiting: what's left needs the computer's screen, and it's locked; Hench picks it up once it's unlocked. */
export type TaskStatus = 'running' | 'waiting' | 'done' | 'failed' | 'stopped';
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

/** An airport at one end of a flight. Every value is display text ("9:40 AM"). */
export type CardAirport = { code: string; city?: string; time?: string; date?: string; terminal?: string; gate?: string };

/** Details Hench shows as a ready-made component (docs/hench-link.md, Cards). Values are display text unless numbers. */
export type Card =
  | {
      kind: 'flight';
      /** A flight they're taking has a number; one from a search may have only its airline. */
      number?: string;
      airline?: string;
      /** For an option from a search: as the site shows it. */
      price?: string;
      stops?: string;
      date?: string;
      status?: string;
      delay_minutes?: number;
      duration?: string;
      seat?: string;
      confirmation?: string;
      aircraft?: string;
      note?: string;
      from: CardAirport;
      to: CardAirport;
    }
  | {
      kind: 'weather';
      place: string;
      /** A forecast's day ("Tomorrow"); none for the weather now. */
      day?: string;
      /** The weather now; a forecast has high (and low) instead. */
      now?: string;
      condition: string;
      high?: string;
      low?: string;
      feels_like?: string;
      note?: string;
      hourly?: { time: string; temp: string; condition?: string }[];
    }
  | {
      kind: 'place';
      name: string;
      category?: string;
      address?: string;
      rating?: number;
      reviews?: number;
      price?: string;
      hours?: string;
      distance?: string;
      phone?: string;
      url?: string;
      maps_url?: string;
      note?: string;
    }
  | { kind: 'event'; title: string; date: string; time?: string; location?: string; address?: string; url?: string; note?: string };

/** A card in the conversation; `text` says it in words. */
export type CardEvent = EventBase & { kind: 'card'; card: Card; text: string };

export type Event =
  | UserEvent
  | BranchEvent
  | AssistantEvent
  | StepEvent
  | MemoryEvent
  | ApprovalEvent
  | SignInEvent
  | TaskEvent
  | NoticeEvent
  | CardEvent;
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
  /** Adds the user's message to a thread (omit `thread_id` for the main thread). No `task_id` when it waits its turn. */
  'message.send': {
    /** `images`: photos already sent with `image.upload`; `text` may then be empty. */
    fields: { text: string; thread_id?: string; images?: string[] };
    data: { thread_id: string; event_id: string; task_id?: string };
  };
  /** A photo, sent on its own before the message that carries it (a JPEG, base64, under 1 MB). */
  'image.upload': { fields: { image_id: string; data: string }; data: { image_id: string; width: number; height: number } };
  /** A photo this phone doesn't have. */
  'image.get': { fields: { image_id: string }; data: { image_id: string; data: string } };
  /** The main thread first, then side threads, newest first. */
  'threads.list': { fields: { limit?: number }; data: { threads: ThreadSummary[] } };
  'thread.get': { fields: { thread_id: string }; data: Thread };
  /** A new side thread from a `user` or `assistant` event. */
  'thread.branch': { fields: { thread_id: string; event_id: string }; data: { thread: ThreadSummary } };
  /** A side thread; the main thread can't be deleted. */
  'thread.delete': { fields: { thread_id: string }; data: Record<string, never> };
  /** Hench's work on the Mac, across threads, newest first. */
  'tasks.list': { fields: { limit?: number }; data: { tasks: TaskSummary[] } };
  'task.stop': { fields: { task_id: string }; data: Record<string, never> };
  'approval.respond': {
    fields: { approval_id: string; decision: 'approve' | 'deny' };
    data: Record<string, never>;
  };
  /**
   * What the person entered to sign in, for the `sign_in` event's `attempt`: only the fields it asks for. Never kept:
   * through iCloud it travels in memory only (see cloudSocket).
   */
  'sign_in.respond': {
    fields: { sign_in_id: string; attempt: number; username?: string; password?: string; code?: string };
    data: Record<string, never>;
  };
  'sign_in.cancel': { fields: { sign_in_id: string }; data: Record<string, never> };
  'live.watch': { fields: { task_id?: string }; data: Record<string, never> };
  'live.unwatch': { fields: Record<string, never>; data: Record<string, never> };
  ping: { fields: Record<string, never>; data: { at: number } };
  /** The Mac forgets this iPhone and closes the connection. */
  'device.unpair': { fields: Record<string, never>; data: Record<string, never> };
  /** Through iCloud only: a local-network credential for this iPhone, so it can connect straight to the Mac. */
  'device.link': { fields: Record<string, never>; data: DeviceLink };
};
export type RequestType = keyof Requests;

/** `device.link`'s result: what a QR code and `pair` give, without either. */
export type DeviceLink = { device_id: string; token: string; fingerprint: string; hosts: string[]; port: number };

// MARK: Hench Cloud (docs/hench-cloud.md)

/** A `Mac` record's `info`: the Mac as the phone finds it in the person's iCloud. */
export type CloudMacInfo = {
  id: string;
  name: string;
  version?: string;
  status?: Status;
  /** Off when "Allow iPhones on my Apple ID" is: the Mac then ignores commands through iCloud. */
  allowsPhones: boolean;
  lan?: { hosts: string[]; port: number; fingerprint: string };
};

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

/**
 * The Mac asks this iPhone to do something (docs/hench-device.md): `iphone_timer`, `iphone_alarm`, `iphone_location`
 * or `iphone_open`. The phone answers with `action.result`, carrying the same `id`.
 */
export type ActionPush = { type: 'action'; id: string; name: string; args: Record<string, unknown> };
export type Push = EventPush | FramePush | StatusPush | ActionPush;

export type ActionErrorCode = 'permission_denied' | 'unsupported' | 'unavailable' | 'invalid' | 'timeout' | 'failed';

/** The answer to an `action`: a request on the local network, a `Command` through iCloud. */
export type ActionResult =
  | { type: 'action.result'; id: string; ok: true; data: Record<string, unknown> }
  | { type: 'action.result'; id: string; ok: false; error: { code: ActionErrorCode; message: string } };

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
    case 'action':
      return parseAction(value);
    default:
      return null;
  }
}

/** An `action` from the Mac, the local network's push or an `Action` record's `json`; null when it isn't one. */
export function parseAction(value: unknown): ActionPush | null {
  if (!value || typeof value !== 'object') return null;
  const { type, id, name, args } = value as Partial<ActionPush>;
  if (type !== 'action' || typeof id !== 'string' || !id || typeof name !== 'string') return null;
  return { type, id, name, args: args && typeof args === 'object' && !Array.isArray(args) ? args : {} };
}

export function isEvent(value: unknown): value is Event {
  if (!value || typeof value !== 'object') return false;
  const event = value as Partial<Event>;
  return typeof event.id === 'string' && typeof event.seq === 'number' && typeof event.kind === 'string';
}
