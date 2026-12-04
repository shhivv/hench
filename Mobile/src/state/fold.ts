import {
  isQuietStep,
  isWebStep,
  SIGN_IN_TOOL,
  type ApprovalEvent,
  type AssistantEvent,
  type BranchEvent,
  type CardEvent,
  type Event,
  type ImageRef,
  type MemoryEvent,
  type NoticeEvent,
  type SignInEvent,
  type StepEvent,
  type TaskEvent,
  type TaskStatus,
  type UserEvent,
} from '@/link/protocol';

import type { OutboxMessage } from './store';

/**
 * Where a bubble sits in a run of bubbles from the same side, like Messages: it shapes the corners and the space above.
 */
export type GroupPosition = 'single' | 'first' | 'middle' | 'last';

/** A message from the user: sent (`event`), or still on this phone (`local`). */
export type MineItem = {
  type: 'mine';
  key: string;
  text: string;
  /** Photos sent with it. */
  images?: ImageRef[];
  at: number;
  /**
   * - `sending`: on its way to the Mac.
   * - `failed`: the Mac didn't take it; it can be sent again.
   * - `queued`: on the Mac, waiting for Hench to be free.
   * - `sent`: answered, or being answered.
   */
  state: 'sending' | 'failed' | 'queued' | 'sent';
  event?: UserEvent;
  local?: OutboxMessage;
  position: GroupPosition;
  /** Show the line under it: "Waiting" under the last of a run of queued messages, "Not delivered" under a failed one. */
  showStatus: boolean;
  /**
   * Like Messages, under your newest message until Hench replies: `delivered` once the Mac has it, `read` once Hench has
   * started on it.
   */
  receipt?: 'delivered' | 'read';
};

export type HenchItem = { type: 'hench'; key: string; event: AssistantEvent; position: GroupPosition };

export type WorkEntry = { kind: 'step'; step: StepEvent } | { kind: 'approval'; approval: ApprovalEvent };

/**
 * Work on the Mac: one task's steps (and the approvals they asked for). Shown where the task's first step happened, so
 * Hench's opening words read before it and its closing words after.
 */
export type WorkItem = {
  type: 'work';
  key: string;
  taskId: string;
  task?: TaskEvent;
  steps: StepEvent[];
  /** Steps and approvals, in order. */
  entries: WorkEntry[];
  state: TaskStatus;
  stepCount: number;
  /** Apps it worked in, in order. */
  apps: string[];
  /** The step running now, or else the latest. */
  current?: StepEvent;
  /** An approval waiting for the user. */
  pending?: ApprovalEvent;
  /** While it runs: what Hench said since its latest step, if anything (it reads better than the step). */
  note?: string;
  /** Known once the task ended. */
  durationMs?: number;
  startedAt?: number;
  at: number;
  position: GroupPosition;
  /** Changes whenever anything shown changes, so a row can skip re-rendering. */
  version: string;
};

/** Hench is writing: a task in this thread runs and shows neither words in progress nor work. */
export type TypingItem = {
  type: 'typing';
  key: 'typing';
  taskId: string;
  /** It already said something in this task (so a pause before the next words shouldn't flash dots). */
  afterWords: boolean;
  position: GroupPosition;
};

/** A task that was only words and failed or was stopped: a short line where it ended. */
export type EndedItem = { type: 'ended'; key: string; task: TaskEvent };

/**
 * Hench looked something up on the web in a task that did no work on the Mac: a quiet line where it searched, not a
 * work bubble.
 */
export type WebItem = {
  type: 'web';
  key: string;
  taskId: string;
  steps: StepEvent[];
  /** The step running now, or else the latest. */
  current: StepEvent;
  running: boolean;
  at: number;
  version: string;
};

/** Hench saved to its memory in a task: one quiet line under its reply. */
export type MemoryItem = {
  type: 'memory';
  key: string;
  events: MemoryEvent[];
  state: MemoryEvent['status'];
  /** The files it wrote, by name. */
  files: string[];
  at: number;
};

export type ChatItem =
  | MineItem
  | HenchItem
  | WorkItem
  | TypingItem
  | EndedItem
  | WebItem
  | MemoryItem
  | { type: 'branch'; key: string; event: BranchEvent }
  | { type: 'notice'; key: string; event: NoticeEvent }
  | { type: 'approval'; key: string; event: ApprovalEvent }
  /** Hench asks them to sign in to a site: a card in the conversation, where it asked. */
  | { type: 'sign_in'; key: string; event: SignInEvent }
  /** Details Hench shows as a component: a flight, the weather, a place, an event. */
  | { type: 'card'; key: string; event: CardEvent }
  | { type: 'time'; key: string; at: number };

/** A gap this long between two messages shows the time between them, as Messages does. */
export const TIME_GAP_MS = 15 * 60 * 1000;

type TaskInfo = {
  task?: TaskEvent;
  /** Its steps and approvals, in one item where the first of them happened. */
  work?: WorkItem;
  workIndex?: number;
  /** A step that isn't on the web, or an approval: work on the Mac. */
  onMac: boolean;
  hasWords: boolean;
  streaming: boolean;
  memories: MemoryEvent[];
  /** A sign-in waits for them (or is being entered): Hench isn't typing. */
  asking: boolean;
  /** Index in `items` just after this task's last words or work (or where its task event appeared). */
  endIndex?: number;
  /** What Hench said after its latest step, while the task runs: shown on the work, not as a message. */
  note?: string;
};

/**
 * For each task with steps or approvals: where its first and last are in `ordered`, and whether it still runs. Words
 * after the first and before the last narrate the work; so do words after the last while the task runs.
 */
function workSpans(ordered: readonly Event[]): Map<string, { first: number; last: number; running: boolean }> {
  const spans = new Map<string, { first: number; last: number; running: boolean }>();
  ordered.forEach((event, index) => {
    if (!event.task_id) return;
    if ((event.kind === 'step' && !isQuietStep(event) && !isSignInStep(event)) || event.kind === 'approval') {
      const span = spans.get(event.task_id);
      if (span) span.last = index;
      else spans.set(event.task_id, { first: index, last: index, running: false });
    }
  });
  for (const event of ordered) {
    if (event.kind !== 'task') continue;
    const span = spans.get(event.task_id ?? event.id);
    if (span) span.running = event.status === 'running';
  }
  return spans;
}

/**
 * Turns a thread's events, and the messages still on their way from this phone, into what the chat shows, in order.
 *
 * - The user's messages are bubbles; queued ones wait (until their task starts, when the Mac sends them again).
 * - Hench's words are bubbles, streaming in place.
 * - A task that worked on the Mac is one work item where its first step (or approval) happened. A task whose only steps
 *   searched the web gets a quiet line there instead. A task that is only words has neither, unless it failed or was
 *   stopped, which shows as a line where it ended.
 * - What Hench saved to its memory in a task is one quiet line under its reply.
 * - While a task runs and nothing else shows it (no work, no words streaming, no search or memory in progress), Hench is
 *   typing: dots at the end.
 * - Notices and a side thread's opening quote stay where they happened. Times show at the start and after long gaps.
 * - Your newest message says "Delivered", then "Read", until Hench replies.
 */
export function foldThread(events: readonly Event[], outbox: readonly OutboxMessage[] = []): ChatItem[] {
  const items: ChatItem[] = [];
  const tasks = new Map<string, TaskInfo>();
  const seen = new Set<string>();
  const info = (taskId: string) => {
    let entry = tasks.get(taskId);
    if (!entry) {
      entry = { onMac: false, hasWords: false, streaming: false, memories: [], asking: false };
      tasks.set(taskId, entry);
    }
    return entry;
  };

  const { ordered, waiting } = inTurn(events);
  for (const event of events) seen.add(event.id);
  const spans = workSpans(ordered);
  for (const [index, event] of ordered.entries()) {
    switch (event.kind) {
      case 'user':
        items.push(mineItem(event));
        break;
      case 'branch':
        items.push({ type: 'branch', key: event.id, event });
        break;
      case 'assistant': {
        const span = event.task_id ? spans.get(event.task_id) : undefined;
        if (span && index > span.first && (index < span.last || span.running)) {
          // Words between steps narrate the work: they belong to it, not the chat. The newest, after the latest
          // step, is the work's line while it runs; once it ends, words after the last step are the reply.
          if (index > span.last) info(event.task_id!).note = event.text.trim() || undefined;
          break;
        }
        if (event.task_id) {
          const task = info(event.task_id);
          task.streaming = task.streaming || event.streaming;
          if (event.text.trim()) task.hasWords = true;
        }
        // Nothing to show until the first words arrive.
        if (!event.text.trim()) break;
        items.push({ type: 'hench', key: event.id, event, position: 'single' });
        if (event.task_id) info(event.task_id).endIndex = items.length;
        break;
      }
      case 'step':
      case 'approval': {
        if (!event.task_id) {
          if (event.kind === 'approval') items.push({ type: 'approval', key: event.id, event });
          break;
        }
        // Asking them to sign in shows as its card, not as a step.
        if (event.kind === 'step' && (isQuietStep(event) || isSignInStep(event))) break;
        const task = info(event.task_id);
        if (!task.work) {
          task.work = emptyWork(event.task_id, event.at);
          task.workIndex = items.length;
          items.push(task.work);
          task.endIndex = items.length;
        }
        if (event.kind === 'approval' || !isWebStep(event)) task.onMac = true;
        task.work.entries.push(event.kind === 'step' ? { kind: 'step', step: event } : { kind: 'approval', approval: event });
        break;
      }
      case 'memory':
        if (event.task_id) info(event.task_id).memories.push(event);
        else items.push(memoryItem(event.id, [event]));
        break;
      case 'notice':
        items.push({ type: 'notice', key: event.id, event });
        break;
      case 'card':
        items.push({ type: 'card', key: event.id, event });
        if (event.task_id) {
          // A card answers, as words do: the typing dots and the end of the task come after it.
          const task = info(event.task_id);
          task.hasWords = true;
          task.endIndex = items.length;
        }
        break;
      case 'sign_in':
        items.push({ type: 'sign_in', key: event.id, event });
        if (event.task_id) {
          const task = info(event.task_id);
          task.asking = event.status === 'pending' || event.status === 'signing_in';
          task.endIndex = items.length;
        }
        break;
      case 'task': {
        const taskId = event.task_id ?? event.id;
        const task = info(taskId);
        task.task = event;
        if (task.endIndex === undefined) task.endIndex = items.length;
        break;
      }
    }
  }

  // Finish each task: its work (or web line), its memory line, a line for a word-only task that didn't finish, and the
  // typing dots.
  const inserts: { index: number; order: number; item: ChatItem }[] = [];
  let typing: TypingItem | null = null;
  for (const [taskId, task] of tasks) {
    let searching = false;
    if (task.work && task.workIndex !== undefined) {
      if (task.onMac) {
        finishWork(task.work, task.task);
        if (task.work.state === 'running' && task.note) {
          task.work.note = task.note;
          task.work.version += `:${task.note.length}`;
        }
      } else {
        const web = webItem(task.work, task.task);
        items[task.workIndex] = web;
        searching = web.running;
      }
    }
    const state = task.task?.status;
    const end = task.endIndex ?? items.length;
    if (task.memories.length > 0) inserts.push({ index: end, order: 0, item: memoryItem(`memory:${taskId}`, task.memories) });
    if (!task.onMac && task.task && (state === 'failed' || state === 'stopped')) {
      inserts.push({ index: end, order: 1, item: { type: 'ended', key: `ended:${taskId}`, task: task.task } });
    }
    const remembering = task.memories.some((memory) => memory.status === 'running');
    if (state === 'running' && !task.onMac && !task.streaming && !searching && !remembering && !task.asking) {
      typing = {
        type: 'typing',
        key: 'typing',
        taskId,
        afterWords: task.hasWords || !!task.work || task.memories.length > 0,
        position: 'single',
      };
    }
  }
  inserts
    .sort((a, b) => b.index - a.index || b.order - a.order)
    .forEach(({ index, item }) => items.splice(index, 0, item));

  // Under Hench's reply to what came before: the dots, then messages waiting for their turn, then messages still on
  // this phone, until the Mac's own copy is here.
  if (typing) items.push(typing);
  for (const event of waiting) items.push(mineItem(event));
  for (const message of outbox) {
    if (message.eventId && seen.has(message.eventId)) continue;
    items.push({
      type: 'mine',
      key: message.localId,
      text: message.text,
      images: message.images,
      at: message.at,
      state: message.state === 'failed' ? 'failed' : 'sending',
      local: message,
      position: 'single',
      showStatus: false,
    });
  }

  return withReceipt(group(withTimes(items)), events);
}

/** What counts as Hench answering, once it shows: anything from its side but the typing dots. */
const REPLIES = new Set<ChatItem['type']>(['hench', 'work', 'web', 'memory', 'ended', 'notice', 'approval', 'sign_in']);

/**
 * Marks your newest message "Delivered" (the Mac has it) or "Read" (Hench has started on it: its task began, or Hench is
 * typing), as Messages does, until Hench's reply shows under it. One still waiting or on this phone says so instead.
 */
function withReceipt(items: ChatItem[], events: readonly Event[]): ChatItem[] {
  let index = items.length - 1;
  while (index >= 0 && items[index].type !== 'mine') index -= 1;
  const item = items[index];
  if (item?.type !== 'mine' || item.state !== 'sent' || !item.event) return items;
  const after = items.slice(index + 1);
  if (after.some((next) => REPLIES.has(next.type))) return items;
  const taskId = item.event.task_id;
  const started =
    after.some((next) => next.type === 'typing') ||
    (!!taskId && events.some((event) => event.kind !== 'user' && event.task_id === taskId));
  item.receipt = started ? 'read' : 'delivered';
  return items;
}

/** How long "Delivered" shows under a message you just sent before "Read" (and Hench's typing dots) take its place. */
export const DELIVERED_BEAT_MS = 1_000;

/**
 * Messages' rhythm for a message you just sent: "Delivered" first, then "Read". Hench starts on a message at once, so
 * without this "Delivered" would flash by. For a beat after the Mac's copy came back live (`deliveredAt`, this phone's
 * clock), a "Read" receipt still says "Delivered" and the typing dots wait; `released` lists messages whose beat is
 * over. Returns the message being held and when its beat ends, so the caller releases it then. A message loaded from
 * history has no `deliveredAt`, and shows its receipt as it is.
 */
export function holdDelivered(
  items: ChatItem[],
  deliveredAt: Readonly<Record<string, number>>,
  released: ReadonlySet<string>,
): { items: ChatItem[]; held: { key: string; until: number } | null } {
  let index = items.length - 1;
  while (index >= 0 && !(items[index].type === 'mine' && (items[index] as MineItem).receipt)) index -= 1;
  if (index < 0) return { items, held: null };
  const mine = items[index] as MineItem;
  const arrived = deliveredAt[mine.key];
  if (mine.receipt !== 'read' || arrived === undefined || released.has(mine.key)) return { items, held: null };
  const shown = items
    .filter((item) => item.type !== 'typing')
    .map((item): ChatItem => (item === mine ? { ...mine, receipt: 'delivered' } : item));
  return { items: shown, held: { key: mine.key, until: arrived + DELIVERED_BEAT_MS } };
}

function mineItem(event: UserEvent): MineItem {
  return {
    type: 'mine',
    key: event.id,
    text: event.text,
    images: event.images,
    at: event.at,
    state: event.queued ? 'queued' : 'sent',
    event,
    position: 'single',
    showStatus: false,
  };
}

/**
 * The order the chat reads in. A message shows where Hench starts answering it, so a message sent while Hench was busy
 * moves below the rest of Hench's reply to what came before. One still waiting for its turn (or whose task hasn't
 * arrived yet) goes after everything: `waiting`, in the order sent.
 */
export function inTurn(events: readonly Event[]): { ordered: Event[]; waiting: UserEvent[] } {
  const starts = new Map<string, number>();
  events.forEach((event, index) => {
    if (event.kind !== 'user' && event.task_id && !starts.has(event.task_id)) starts.set(event.task_id, index);
  });
  const before = new Map<number, UserEvent[]>();
  const waiting: UserEvent[] = [];
  const moved = new Set<string>();
  events.forEach((event, index) => {
    if (event.kind !== 'user') return;
    const start = event.task_id ? starts.get(event.task_id) : undefined;
    if (event.queued || (event.task_id && start === undefined)) waiting.push(event);
    else if (start !== undefined && start > index) before.set(start, [...(before.get(start) ?? []), event]);
    else return;
    moved.add(event.id);
  });
  const ordered: Event[] = [];
  events.forEach((event, index) => {
    ordered.push(...(before.get(index) ?? []));
    if (!moved.has(event.id)) ordered.push(event);
  });
  return { ordered, waiting };
}

function isSignInStep(step: Pick<StepEvent, 'tool'>): boolean {
  return step.tool === SIGN_IN_TOOL;
}

function webItem(work: WorkItem, task?: TaskEvent): WebItem {
  const steps = work.entries.flatMap((entry) => (entry.kind === 'step' ? [entry.step] : []));
  const running = (task?.status ?? 'running') === 'running' && steps.some((step) => step.status === 'running');
  return {
    type: 'web',
    key: `web:${work.taskId}`,
    taskId: work.taskId,
    steps,
    current: steps.findLast((step) => step.status === 'running') ?? steps[steps.length - 1],
    running,
    at: work.at,
    version: `${task?.status ?? '-'}:${steps.map((step) => step.seq).join(',')}`,
  };
}

function memoryItem(key: string, events: MemoryEvent[]): MemoryItem {
  const state = events.some((event) => event.status === 'running')
    ? 'running'
    : events.some((event) => event.status === 'done')
      ? 'done'
      : 'failed';
  const files: string[] = [];
  for (const event of events) if (event.detail && !files.includes(event.detail)) files.push(event.detail);
  return { type: 'memory', key, events, state, files, at: events[0].at };
}

function emptyWork(taskId: string, at: number): WorkItem {
  return {
    type: 'work',
    key: `work:${taskId}`,
    taskId,
    steps: [],
    entries: [],
    state: 'running',
    stepCount: 0,
    apps: [],
    at,
    position: 'single',
    version: '',
  };
}

function finishWork(work: WorkItem, task?: TaskEvent) {
  const steps: StepEvent[] = [];
  for (const entry of work.entries) {
    if (entry.kind === 'step') steps.push(entry.step);
    else if (entry.approval.status === 'pending') work.pending = entry.approval;
  }
  work.steps = steps;
  work.stepCount = steps.length;
  work.apps = appsOf(steps);
  work.current = steps.findLast((step) => step.status === 'running') ?? steps.at(-1);
  work.task = task;
  if (task) {
    work.state = task.status;
    work.startedAt = task.started_at;
    if (task.ended_at != null) work.durationMs = Math.max(0, task.ended_at - task.started_at);
  } else {
    // No task event (yet): running while any step runs or an approval waits.
    work.startedAt = steps[0]?.at ?? work.at;
    work.state = steps.some((step) => step.status === 'running') || work.pending ? 'running' : 'done';
    const last = steps.at(-1);
    if (work.state !== 'running' && last) {
      work.durationMs = Math.max(0, last.at + (last.elapsed_ms ?? 0) - (steps[0]?.at ?? last.at));
    }
  }
  if (work.state !== 'running') work.pending = undefined;
  const seqs = work.entries.map((entry) => (entry.kind === 'step' ? entry.step.seq : entry.approval.seq));
  work.version = `${task?.seq ?? '-'}:${seqs.join(',')}`;
}

/** The apps steps worked in, in order of first use. */
export function appsOf(steps: readonly Pick<StepEvent, 'app'>[]): string[] {
  const apps: string[] = [];
  for (const step of steps) {
    const name = step.app?.name;
    if (name && !apps.includes(name)) apps.push(name);
  }
  return apps;
}

function itemTime(item: ChatItem): number | undefined {
  switch (item.type) {
    case 'mine':
      return item.at;
    case 'hench':
    case 'branch':
    case 'notice':
    case 'approval':
    case 'sign_in':
    case 'card':
      return item.event.at;
    case 'work':
      return item.startedAt ?? item.at;
    case 'ended':
      return item.task.ended_at ?? item.task.at;
    case 'web':
    case 'memory':
      return item.at;
    default:
      return undefined;
  }
}

/** Inserts a time before the first message and after every long gap. A side thread's opening quote needs none. */
function withTimes(items: ChatItem[]): ChatItem[] {
  const out: ChatItem[] = [];
  let previous: number | undefined;
  for (const item of items) {
    const at = item.type === 'branch' ? undefined : itemTime(item);
    if (at !== undefined && (previous === undefined || at - previous >= TIME_GAP_MS)) {
      out.push({ type: 'time', key: `time:${item.key}`, at });
    }
    if (at !== undefined) previous = Math.max(previous ?? at, at);
    out.push(item);
  }
  return out;
}

type Side = 'me' | 'hench' | null;

function sideOf(item: ChatItem): Side {
  switch (item.type) {
    case 'mine':
      return 'me';
    case 'hench':
    case 'work':
    case 'typing':
      return 'hench';
    default:
      return null;
  }
}

/** Sets each bubble's place in its run, and which queued or failed messages say so underneath. */
function group(items: ChatItem[]): ChatItem[] {
  for (let index = 0; index < items.length; index += 1) {
    const item = items[index];
    const side = sideOf(item);
    if (!side) continue;
    const before = index > 0 && sideOf(items[index - 1]) === side;
    const after = index < items.length - 1 && sideOf(items[index + 1]) === side;
    const position: GroupPosition = before ? (after ? 'middle' : 'last') : after ? 'first' : 'single';
    (item as { position: GroupPosition }).position = position;
    if (item.type === 'mine') {
      const next = items[index + 1];
      item.showStatus =
        item.state === 'failed' || (item.state === 'queued' && !(next?.type === 'mine' && next.state === 'queued'));
    }
  }
  return items;
}

// MARK: How work reads

/**
 * How a step reads, given how its task is going. A step that failed in a task that still finished was worked around
 * (Hench found another way), so it isn't shown as a failure; while the task runs it may yet be.
 */
export type StepLook = 'running' | 'done' | 'workedAround' | 'retrying' | 'failed' | 'stopped';

export function stepLook(step: Pick<StepEvent, 'status'>, taskState: TaskStatus): StepLook {
  switch (step.status) {
    case 'running':
      return taskState === 'running' ? 'running' : 'stopped';
    case 'done':
    case 'changed':
      return 'done';
    case 'failed':
      switch (taskState) {
        case 'done':
          return 'workedAround';
        case 'running':
          return 'retrying';
        case 'stopped':
          return 'stopped';
        default:
          return 'failed';
      }
  }
}

/** "in Mail", "in Mail and Safari", "in Mail, Safari and one more app", or nothing. */
export function inApps(apps: readonly string[]): string {
  if (apps.length === 0) return '';
  if (apps.length === 1) return ` in ${apps[0]}`;
  if (apps.length === 2) return ` in ${apps[0]} and ${apps[1]}`;
  const more = apps.length - 2;
  return ` in ${apps[0]}, ${apps[1]} and ${more === 1 ? 'one more app' : `${more} more apps`}`;
}

/** A task's headline: how it is going or how it ended, and where ("Done in Mail and Safari"). */
export function outcomeTitle(work: Pick<WorkItem, 'state' | 'apps'>): string {
  const where = inApps(work.apps);
  switch (work.state) {
    case 'done':
      return `Done${where}`;
    case 'failed':
      return `Couldn’t finish${where}`;
    case 'stopped':
      return 'Stopped';
    case 'waiting':
      return 'Waiting for your computer to be unlocked';
    default:
      return `Working${where}`;
  }
}

export function stepCountLabel(count: number): string {
  return `${count} ${count === 1 ? 'step' : 'steps'}`;
}

/** A finished task in one line: "Done in Mail · 4 steps". */
export function workLine(work: Pick<WorkItem, 'state' | 'apps' | 'stepCount'>): string {
  return `${outcomeTitle(work)} · ${stepCountLabel(work.stepCount)}`;
}

/** "41s", "2m 5s", "1h 4m". */
export function formatDuration(ms: number): string {
  const seconds = Math.max(0, Math.round(ms / 1000));
  if (seconds < 60) return `${seconds}s`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) {
    const rest = seconds % 60;
    return rest ? `${minutes}m ${rest}s` : `${minutes}m`;
  }
  const hours = Math.floor(minutes / 60);
  const restMinutes = minutes % 60;
  return restMinutes ? `${hours}h ${restMinutes}m` : `${hours}h`;
}

/** "0:07", "12:30": a running clock. */
export function formatClock(ms: number): string {
  const seconds = Math.max(0, Math.floor(ms / 1000));
  const minutes = Math.floor(seconds / 60);
  return `${minutes}:${String(seconds % 60).padStart(2, '0')}`;
}

/** The work still running in a thread, if any. */
export function runningWork(items: readonly ChatItem[]): WorkItem | undefined {
  for (let index = items.length - 1; index >= 0; index -= 1) {
    const item = items[index];
    if (item.type === 'work' && item.state === 'running') return item;
  }
  return undefined;
}

/** The task running in a thread (work or words), or waiting for the computer to be unlocked: what Stop stops. */
export function runningTaskId(events: readonly Event[]): string | undefined {
  for (let index = events.length - 1; index >= 0; index -= 1) {
    const event = events[index];
    if (event.kind === 'task' && (event.status === 'running' || event.status === 'waiting')) return event.task_id ?? event.id;
  }
  return undefined;
}
