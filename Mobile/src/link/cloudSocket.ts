import * as Crypto from 'expo-crypto';

import { sortThreads } from '@/state/events';
import { sortTasks } from '@/state/tasks';

import { CLIENT_ERRORS, Connection, LinkError } from './client';
import { CLOUD_HOST, cloud, parseJSON, type CloudChange, type CloudRecord } from './cloud';
import {
  isEvent,
  isWorkStep,
  PROTOCOL_VERSION,
  type Event,
  type FramePush,
  type Push,
  type ResultMessage,
  type TaskSummary,
  type Thread,
  type ThreadSummary,
} from './protocol';

/**
 * The connection to the Mac through the person's iCloud (docs/hench-cloud.md), as a socket under the same `Connection`
 * and protocol as the local network. Reads are answered at once from the synced copy, offline and while the Mac sleeps;
 * everything else is a `Command` record, answered by the Mac's `Reply`; and records as they arrive become the pushes
 * the local network would have sent.
 */

/** A command without its reply in this long fails with `timeout`. */
export const COMMAND_TIMEOUT_MS = 30_000;
/** While the app is in front: fetch this often while Hench works (or a command waits for its reply)... */
export const BUSY_FETCH_MS = 2_000;
/** ...and this often otherwise. Pushes fetch at once in between. */
export const IDLE_FETCH_MS = 30_000;
/** How long opening waits for a first fetch when the copy doesn't have the Mac yet. */
const FIRST_FETCH_MS = 10_000;
/** Answered from the copy. Everything else goes to the Mac. */
const LOCAL = new Set(['hello', 'status', 'ping', 'threads.list', 'thread.get', 'tasks.list']);
/** What the person entered to sign in: sent from memory only (`cloud.sendSignIn`), never saved on this phone. */
const SIGN_IN_ANSWER = 'sign_in.respond';

export type CloudTarget = { macId: string; deviceId: string };

type Pending = { requestId: string; name: string; message: Record<string, unknown>; timer: ReturnType<typeof setTimeout> };

/**
 * `message.send` commands that didn't get their reply (timed out, or the app closed the connection) but may still
 * reach the Mac, which handles commands whenever it wakes. Sending the same message again takes the old one back, so it
 * isn't said twice.
 */
const unanswered = new Map<string, { name: string; text: string; images: string; threadId?: string; at: number }>();

/** A message's photos, as one string to compare: a repeat is the same words with the same photos. */
function imagesOf(message: Record<string, unknown>): string {
  return Array.isArray(message.images) ? message.images.join(',') : '';
}
const UNANSWERED_FOR_MS = 24 * 60 * 60_000;

/** Opens a connection through iCloud to the Mac `macId`; rejects when iCloud can't reach it from this iPhone. */
export async function openCloudConnection(target: CloudTarget, isCancelled: () => boolean = () => false): Promise<Connection> {
  // Only a known "no": offline, the account may not be determined, and the copy still answers.
  const account = await cloud.account();
  if (account === 'noAccount' || account === 'restricted') {
    throw new LinkError(CLIENT_ERRORS.unreachable, 'This iPhone isn’t signed in to iCloud.');
  }
  if (account === 'unsupported' || !(await cloud.start())) {
    throw new LinkError(CLIENT_ERRORS.unreachable, 'iCloud isn’t available in this version of Hench.');
  }
  if (!cloud.mac(target.macId)) await withTimeout(cloud.fetchNow(), FIRST_FETCH_MS).catch(() => undefined);
  if (isCancelled()) throw new LinkError('cancelled', 'Cancelled.');
  const mac = cloud.mac(target.macId);
  if (!mac) throw new LinkError(CLIENT_ERRORS.unreachable, 'Your computer isn’t in your iCloud.');
  if (!mac.allowsPhones) {
    throw new LinkError('icloud_off', `${mac.name} doesn’t allow iPhones on your Apple ID. Turn it on in Hench’s settings there.`);
  }
  let connection: Connection | null = null;
  const socket = new CloudSocket(target, {
    onMessage: (text) => connection?.receive(text),
    onClose: (reason) => connection?.finish(reason),
  });
  // The socket times commands out itself, with the reason; the connection's own timer is only a backstop.
  connection = new Connection(socket, CLOUD_HOST, COMMAND_TIMEOUT_MS + 5_000);
  return connection;
}

export class CloudSocket {
  private closed = false;
  private pending = new Map<string, Pending>();
  private unsubscribe: () => void;
  private fetchTimer: ReturnType<typeof setTimeout> | null = null;
  private fetchingNow = false;

  constructor(
    private readonly target: CloudTarget,
    private readonly handlers: { onMessage: (text: string) => void; onClose: (reason: string) => void },
  ) {
    this.unsubscribe = cloud.subscribe((change) => this.onChange(change));
    this.scheduleFetch(0);
  }

  send(text: string): boolean {
    if (this.closed) return false;
    const message = parseJSON<Record<string, unknown>>(text);
    if (!message || typeof message.type !== 'string' || typeof message.id !== 'string') return false;
    const { type, id } = message;
    if (LOCAL.has(type)) {
      void Promise.resolve().then(() => this.deliver(this.answer(message as LocalRequest)));
    } else if (type === 'pair') {
      void Promise.resolve().then(() =>
        this.deliver(failure(id, 'invalid_request', 'Pairing happens on the local network.')),
      );
    } else {
      void this.command(message, id);
    }
    return true;
  }

  close() {
    this.finish('closed', false);
  }

  // MARK: Answers from the copy

  private answer(request: LocalRequest): ResultMessage {
    const { macId } = this.target;
    const mac = cloud.mac(macId);
    switch (request.type) {
      case 'hello':
        return success(request.id, { mac: { id: macId, name: mac?.name ?? 'Mac' }, protocol: PROTOCOL_VERSION });
      case 'status':
        return mac?.status ? success(request.id, mac.status) : failure(request.id, 'not_found', 'Hench hasn’t said how it is yet.');
      case 'ping':
        // The Mac's clock isn't measured through iCloud; `seenAt` says whether it's there.
        return success(request.id, { at: Date.now() });
      case 'threads.list':
        return success(request.id, { threads: threadsOf(cloud.recordsOf(macId, 'Thread')).slice(0, request.limit ?? 50) });
      case 'thread.get': {
        const thread = threadOf(cloud.recordsOf(macId, 'Thread'), cloud.recordsOf(macId, 'Event'), request.thread_id);
        return thread ? success(request.id, thread) : failure(request.id, 'not_found', 'That thread isn’t here yet.');
      }
      case 'tasks.list':
        return success(request.id, { tasks: tasksOf(cloud.recordsOf(macId, 'Event')).slice(0, request.limit ?? 50) });
    }
  }

  // MARK: Commands

  private async command(message: Record<string, unknown>, requestId: string) {
    const { macId, deviceId } = this.target;
    const uuid = Crypto.randomUUID().toLowerCase();
    const name = `command.${macId}.${uuid}`;
    const timer = setTimeout(() => this.timeOut(uuid), COMMAND_TIMEOUT_MS);
    if (message.type === SIGN_IN_ANSWER) {
      // What they entered to sign in: only in memory on its way, so nothing here keeps it (not even this socket).
      this.pending.set(uuid, { requestId, name, message: { type: SIGN_IN_ANSWER }, timer });
      this.fetchSoon();
      try {
        await cloud.sendSignIn(macId, deviceId, uuid, JSON.stringify({ ...message, id: uuid }));
      } catch {
        const entry = this.pending.get(uuid);
        if (!entry) return;
        this.pending.delete(uuid);
        clearTimeout(entry.timer);
        this.deliver(failure(requestId, 'internal', 'iCloud didn’t take it. Try again.'));
      }
      return;
    }
    this.pending.set(uuid, { requestId, name, message, timer });
    this.fetchSoon();
    if (message.type === 'message.send') await this.takeBackRepeat(message);
    try {
      await cloud.saveCommand(macId, deviceId, uuid, JSON.stringify({ ...message, id: uuid }));
    } catch {
      // Not saved yet: iCloud keeps it to send when it can, and the timeout still applies.
    }
  }

  /** The same message sent again while the first may still reach the Mac: the first is taken back. */
  private async takeBackRepeat(message: Record<string, unknown>) {
    const now = Date.now();
    for (const [uuid, entry] of unanswered) {
      if (now - entry.at > UNANSWERED_FOR_MS) {
        unanswered.delete(uuid);
      } else if (entry.text === message.text && entry.threadId === message.thread_id && entry.images === imagesOf(message)) {
        unanswered.delete(uuid);
        await cloud.cancelCommand(entry.name).catch(() => undefined);
      }
    }
  }

  private timeOut(uuid: string) {
    const entry = this.pending.get(uuid);
    if (!entry) return;
    this.pending.delete(uuid);
    // A sign-in without its reply is taken back, so it can't arrive late; they can send it again.
    if (entry.message.type === SIGN_IN_ANSWER) void cloud.cancelCommand(entry.name).catch(() => undefined);
    this.remember(uuid, entry);
    this.deliver(
      failure(entry.requestId, CLIENT_ERRORS.timeout, 'Not delivered yet. Your computer may be asleep or offline.'),
    );
  }

  /** Keeps an unanswered `message.send` in mind, in case it's sent again. */
  private remember(uuid: string, entry: Pending) {
    const request = entry.message;
    if (request.type === 'message.send' && typeof request.text === 'string') {
      unanswered.set(uuid, {
        name: entry.name,
        text: request.text,
        images: imagesOf(request),
        threadId: typeof request.thread_id === 'string' ? request.thread_id : undefined,
        at: Date.now(),
      });
    }
  }

  private onReply(record: CloudRecord) {
    const { macId, deviceId } = this.target;
    if (record.fields.device !== deviceId || !record.name.startsWith(`reply.${macId}.`)) return;
    const uuid = record.name.slice(`reply.${macId}.`.length);
    void cloud.deleteReply(record.name).catch(() => undefined);
    unanswered.delete(uuid);
    const entry = this.pending.get(uuid);
    if (!entry) return;
    this.pending.delete(uuid);
    clearTimeout(entry.timer);
    const result = parseJSON<ResultMessage>(record.fields.json);
    this.deliver(
      result && result.type === 'result'
        ? { ...result, id: entry.requestId }
        : failure(entry.requestId, 'internal', 'Hench’s answer couldn’t be read.'),
    );
  }

  // MARK: Pushes

  private onChange(change: CloudChange) {
    if (this.closed) return;
    switch (change.kind) {
      case 'reset':
        this.finish('icloud reset');
        return;
      case 'account':
        if (change.status === 'noAccount' || change.status === 'restricted') this.finish('icloud signed out');
        return;
      case 'commandFailed':
        for (const [uuid, entry] of this.pending) {
          if (entry.name !== change.name) continue;
          this.pending.delete(uuid);
          clearTimeout(entry.timer);
          const why = change.message ? `: ${change.message}` : '';
          this.deliver(failure(entry.requestId, 'internal', `iCloud didn’t take it${why}. Try again.`));
        }
        return;
      case 'records':
        this.onRecords(change.changed, change.deleted);
    }
  }

  private onRecords(changed: CloudRecord[], deleted: { type: string; name: string }[]) {
    const { macId } = this.target;
    if (deleted.some((record) => record.type === 'Mac' && record.name === `mac.${macId}`)) {
      this.finish('mac removed');
      return;
    }
    const events: { thread_id: string; event: Event }[] = [];
    for (const record of changed) {
      if (!belongsTo(record, macId)) continue;
      switch (record.type) {
        case 'Mac': {
          const mac = cloud.mac(macId);
          if (mac && !mac.allowsPhones) {
            this.finish('icloud off');
            return;
          }
          if (mac?.status) this.push({ type: 'status', status: mac.status });
          break;
        }
        case 'Event': {
          const pushed = eventOf(record);
          if (pushed) events.push(pushed);
          break;
        }
        case 'Frame': {
          const frame = frameOf(record);
          if (frame) this.push(frame);
          break;
        }
        case 'Reply':
          this.onReply(record);
          break;
      }
    }
    // In the order they happened, as the local network would have sent them.
    events.sort((a, b) => a.event.at - b.event.at || a.event.seq - b.event.seq);
    for (const { thread_id, event } of events) this.push({ type: 'event', thread_id, event });
  }

  private push(push: Push) {
    this.deliver(push);
  }

  private deliver(message: ResultMessage | Push) {
    if (this.closed) return;
    this.handlers.onMessage(JSON.stringify(message));
  }

  // MARK: Fetching

  /** Fetches again soon: often while Hench works or a command waits for its reply, now and then otherwise. */
  private scheduleFetch(delay: number) {
    if (this.closed) return;
    if (this.fetchTimer) clearTimeout(this.fetchTimer);
    this.fetchTimer = setTimeout(() => void this.fetch(), delay);
  }

  private fetchSoon() {
    if (!this.fetchingNow) this.scheduleFetch(BUSY_FETCH_MS);
  }

  private async fetch() {
    this.fetchTimer = null;
    this.fetchingNow = true;
    await cloud.fetchNow().catch(() => undefined);
    this.fetchingNow = false;
    const busy = this.pending.size > 0 || !!cloud.mac(this.target.macId)?.status?.running_task;
    this.scheduleFetch(busy ? BUSY_FETCH_MS : IDLE_FETCH_MS);
  }

  private finish(reason: string, notify = true) {
    if (this.closed) return;
    this.closed = true;
    this.unsubscribe();
    if (this.fetchTimer) clearTimeout(this.fetchTimer);
    this.fetchTimer = null;
    for (const [uuid, entry] of this.pending) {
      clearTimeout(entry.timer);
      this.remember(uuid, entry);
    }
    this.pending.clear();
    if (notify) this.handlers.onClose(reason);
  }
}

// MARK: The copy, as the protocol

type LocalRequest =
  | { type: 'hello'; id: string }
  | { type: 'status'; id: string }
  | { type: 'ping'; id: string }
  | { type: 'threads.list'; id: string; limit?: number }
  | { type: 'thread.get'; id: string; thread_id: string }
  | { type: 'tasks.list'; id: string; limit?: number };

function belongsTo(record: CloudRecord, macId: string): boolean {
  if (record.type === 'Mac') return record.name === `mac.${macId}`;
  return record.fields.mac === macId || record.name.startsWith(`${record.type.toLowerCase()}.${macId}.`);
}

/** The threads as `threads.list` gives them: the main thread first, then side threads, newest first. */
export function threadsOf(records: readonly CloudRecord[]): ThreadSummary[] {
  const threads: ThreadSummary[] = [];
  for (const record of records) {
    const thread = parseJSON<ThreadSummary>(record.fields.json);
    if (thread && typeof thread.id === 'string') threads.push(thread);
  }
  return sortThreads(threads);
}

/** One thread as `thread.get` gives it: its summary and its events, in the order they happened. */
export function threadOf(threads: readonly CloudRecord[], events: readonly CloudRecord[], threadId: string): Thread | null {
  const summary = threadsOf(threads).find((thread) => thread.id === threadId);
  if (!summary) return null;
  const list: Event[] = [];
  for (const record of events) {
    if (record.fields.thread !== threadId) continue;
    const pushed = eventOf(record);
    if (pushed) list.push(pushed.event);
  }
  list.sort((a, b) => a.at - b.at || a.seq - b.seq);
  return { ...summary, events: list };
}

/** Hench's work on the Mac, as `tasks.list` gives it, from the events: the tasks that took at least one step. */
export function tasksOf(events: readonly CloudRecord[]): TaskSummary[] {
  const byTask = new Map<string, { thread: string; task?: Event; asked?: string; steps: Event[] }>();
  for (const record of events) {
    const pushed = eventOf(record);
    const event = pushed?.event;
    if (!pushed || !event?.task_id) continue;
    const entry = byTask.get(event.task_id) ?? { thread: pushed.thread_id, steps: [] };
    byTask.set(event.task_id, entry);
    if (event.kind === 'task') entry.task = event;
    else if (event.kind === 'user' && entry.asked === undefined) entry.asked = event.text;
    else if (event.kind === 'step' && isWorkStep(event)) entry.steps.push(event);
  }
  const tasks: TaskSummary[] = [];
  for (const [taskId, entry] of byTask) {
    if (entry.steps.length === 0) continue;
    const steps = entry.steps.sort((a, b) => a.at - b.at || a.seq - b.seq);
    const task = entry.task?.kind === 'task' ? entry.task : undefined;
    const apps: string[] = [];
    for (const step of steps) {
      const app = step.kind === 'step' ? step.app?.name : undefined;
      if (app && !apps.includes(app)) apps.push(app);
    }
    tasks.push({
      task_id: taskId,
      thread_id: entry.thread,
      title: entry.asked ?? '',
      status: task?.status ?? 'running',
      started_at: task?.started_at ?? steps[0].at,
      ended_at: task?.ended_at,
      step_count: steps.length,
      apps,
    });
  }
  return sortTasks(tasks);
}

function eventOf(record: CloudRecord): { thread_id: string; event: Event } | null {
  const event = parseJSON<Event>(record.fields.json);
  const threadId = record.fields.thread;
  if (!isEvent(event) || typeof threadId !== 'string') return null;
  return { thread_id: threadId, event };
}

/** A `Frame` record as the `frame` push: its fields, and the screenshot. */
function frameOf(record: CloudRecord): FramePush | null {
  const meta = parseJSON<Partial<FramePush>>(record.fields.meta);
  const data = record.fields.image;
  if (!meta || typeof meta.task_id !== 'string' || typeof data !== 'string') return null;
  const seq = record.fields.seq;
  const at = record.fields.at;
  return {
    type: 'frame',
    task_id: meta.task_id,
    app: meta.app ?? '',
    window: meta.window ?? '',
    width: meta.width ?? 0,
    height: meta.height ?? 0,
    format: 'jpeg',
    data,
    seq: typeof seq === 'number' ? seq : (meta.seq ?? 0),
    at: typeof at === 'number' ? at : (meta.at ?? Date.now()),
  };
}

function success(id: string, data: unknown): ResultMessage {
  return { type: 'result', id, ok: true, data };
}

function failure(id: string, code: string, message: string): ResultMessage {
  return { type: 'result', id, ok: false, error: { code, message } };
}

function withTimeout<T>(promise: Promise<T>, ms: number): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('timed out')), ms);
    promise.then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      (error: unknown) => {
        clearTimeout(timer);
        reject(error);
      },
    );
  });
}
