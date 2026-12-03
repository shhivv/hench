import * as Haptics from 'expo-haptics';
import { AppState, type AppStateStatus } from 'react-native';

import { applyEvent, mergeSnapshot, sortThreads, summarize } from '@/state/events';
import { initialData, macNow, useLink, type OutboxMessage } from '@/state/store';
import { applyToTasks, sortTasks } from '@/state/tasks';

import { CLIENT_ERRORS, LinkError, type Connection } from './client';
import type { PairingOffer } from './pairing';
import {
  isWebStep,
  MAIN_THREAD_ID,
  type Event,
  type EventPush,
  type FramePush,
  type Push,
  type Requests,
  type RequestType,
  type ThreadSummary,
} from './protocol';
import { connectToMac, relayForOffer, savedRelay } from './transport';
import { appVersion, deviceId, deviceInfo, forgetPairing, loadPairing, saveMac, savePairing, type MacRecord } from './vault';

const HEARTBEAT_MS = 20_000;
const HEARTBEAT_TIMEOUT_MS = 8_000;
const MAX_BACKOFF_MS = 30_000;

const set = useLink.setState;
const get = useLink.getState;

/**
 * Keeps one authenticated connection to the paired Mac and mirrors what it says into the store: reconnects with
 * backoff and on returning to the foreground, re-requests status, the threads, the Mac's work and the open threads
 * afterwards, applies pushed events by id, sends messages through an outbox (so they show at once), and keeps
 * `live.watch` in step with the screens that show a running task.
 */
class LinkController {
  private connection: Connection | null = null;
  private token: string | null = null;
  /** Bumped to cancel an attempt in flight. */
  private generation = 0;
  private connecting = false;
  private attempts = 0;
  private retryTimer: ReturnType<typeof setTimeout> | null = null;
  private heartbeatTimer: ReturnType<typeof setInterval> | null = null;
  private threadsTimer: ReturnType<typeof setTimeout> | null = null;
  private tasksTimer: ReturnType<typeof setTimeout> | null = null;
  private localIds = 0;
  private inBackground = AppState.currentState === 'background';
  private booted = false;

  /** Screens showing each thread (ref-counted), refreshed after every reconnect. */
  private viewers = new Map<string, number>();
  /** Screens showing each task's live picture (ref-counted). */
  private watchers = new Map<string, number>();
  private watching: string | null = null;

  async boot() {
    if (this.booted) return;
    this.booted = true;
    AppState.addEventListener('change', (state) => this.onAppState(state));
    await deviceId();
    const saved = await loadPairing();
    if (!saved) {
      set({ phase: 'unpaired' });
      return;
    }
    this.token = saved.token;
    set({ mac: saved.mac, phase: 'connecting' });
    void this.connect();
  }

  // MARK: Pairing

  /** Pairs with the Mac that offered `offer`. Rejects with a `LinkError` whose message is fit to show. */
  async pair(offer: PairingOffer): Promise<MacRecord> {
    this.stop();
    const generation = this.generation;
    let connection: Connection;
    try {
      connection = await connectToMac(
        { hosts: offer.hosts, port: offer.port, fingerprint: offer.fingerprint, relay: relayForOffer(offer) },
        () => generation !== this.generation,
      );
    } catch (error) {
      throw explainPairingError(error, offer.macName);
    }
    try {
      const result = await connection.pair(offer.code, await deviceInfo());
      const previous = get().mac;
      const mac: MacRecord = {
        id: result.mac?.id || offer.macId,
        name: result.mac?.name || offer.macName,
        hosts: offer.hosts,
        port: offer.port,
        fingerprint: offer.fingerprint,
        last_host: connection.host,
        paired_at: Date.now(),
      };
      await savePairing(mac, result.device_token);
      this.token = result.device_token;
      if (previous && previous.id !== mac.id) set({ ...initialData });
      set({ mac, phase: 'online', host: connection.host, lastError: null });
      this.attempts = 0;
      this.adopt(connection);
      void this.refreshAll();
      return mac;
    } catch (error) {
      connection.close('pairing failed');
      throw explainPairingError(error, offer.macName);
    }
  }

  /**
   * Forgets the pairing: asks the Mac to forget this iPhone too (when it can be reached; otherwise it stays listed on the
   * Mac until removed there), closes the connection and deletes the Mac's record and the token.
   */
  async forget() {
    if (this.connection?.isOpen && get().phase === 'online') {
      await withTimeout(this.connection.request('device.unpair', {}), 3000).catch(() => undefined);
    }
    this.stop();
    this.token = null;
    await forgetPairing();
    set({ ...initialData, mac: null, phase: 'unpaired' });
  }

  // MARK: Requests

  async request<K extends RequestType>(type: K, fields: Requests[K]['fields']): Promise<Requests[K]['data']> {
    const connection = this.connection;
    if (!connection?.isOpen || get().phase !== 'online') {
      throw new LinkError(CLIENT_ERRORS.disconnected, `Not connected to ${get().mac?.name ?? 'your Mac'}.`);
    }
    return connection.request(type, fields);
  }

  /**
   * Sends a message. It shows in the thread at once (from the outbox) and gives way to the Mac's `user` event when that
   * arrives; if the Mac doesn't take it, it stays, marked as not delivered, to send again or delete.
   */
  send(text: string, threadId: string = MAIN_THREAD_ID) {
    const message: OutboxMessage = {
      localId: `local-${Date.now().toString(36)}-${++this.localIds}`,
      threadId,
      text,
      at: macNow(),
      state: 'sending',
    };
    patchOutbox(threadId, (list) => [...list, message]);
    void this.deliver(message);
  }

  /** Sends a message that wasn't delivered again. */
  resend(threadId: string, localId: string) {
    const message = get().outbox[threadId]?.find((entry) => entry.localId === localId);
    if (!message || message.state !== 'failed') return;
    // To the end, as a new message would be.
    const again: OutboxMessage = { ...message, state: 'sending', error: undefined, at: macNow() };
    patchOutbox(threadId, (list) => [...list.filter((entry) => entry.localId !== localId), again]);
    void this.deliver(again);
  }

  /** Deletes a message that wasn't delivered. */
  discard(threadId: string, localId: string) {
    patchOutbox(threadId, (list) => list.filter((entry) => entry.localId !== localId));
  }

  private async deliver(message: OutboxMessage) {
    const { threadId, localId } = message;
    try {
      const result = await this.request(
        'message.send',
        threadId === MAIN_THREAD_ID ? { text: message.text } : { text: message.text, thread_id: threadId },
      );
      const arrived = (get().events[threadId] ?? []).some((event) => event.id === result.event_id);
      patchOutbox(threadId, (list) =>
        arrived
          ? list.filter((entry) => entry.localId !== localId)
          : list.map((entry) => (entry.localId === localId ? { ...entry, state: 'sent', eventId: result.event_id } : entry)),
      );
      this.refreshThreadsSoon();
    } catch (error) {
      const reason = error instanceof Error ? error.message : 'Your Mac didn’t take it.';
      patchOutbox(threadId, (list) =>
        list.map((entry) => (entry.localId === localId ? { ...entry, state: 'failed', error: reason } : entry)),
      );
    }
  }

  /** Starts a side thread from a message, and returns it. */
  async branch(threadId: string, eventId: string): Promise<ThreadSummary> {
    const { thread } = await this.request('thread.branch', { thread_id: threadId, event_id: eventId });
    set((state) => ({ threads: sortThreads([thread, ...state.threads.filter((existing) => existing.id !== thread.id)]) }));
    return thread;
  }

  /** Asks the screen showing `threadId` to scroll to one of its items (a task's work: `work:<task id>`). */
  focus(threadId: string, key: string) {
    set({ focus: { threadId, key, nonce: Date.now() } });
  }

  stopTask(taskId: string) {
    return this.request('task.stop', { task_id: taskId });
  }

  async respond(approvalId: string, decision: 'approve' | 'deny') {
    set((state) => ({ answered: { ...state.answered, [approvalId]: true } }));
    try {
      await this.request('approval.respond', { approval_id: approvalId, decision });
    } catch (error) {
      // `not_found`: already decided elsewhere or expired. Anything else: let the sheet ask again.
      if (!(error instanceof LinkError && error.code === 'not_found')) {
        set((state) => {
          const answered = { ...state.answered };
          delete answered[approvalId];
          return { answered };
        });
      }
      throw error;
    }
  }

  /** Stops asking about an approval on this phone (it expired here). */
  dismissApproval(approvalId: string) {
    set((state) => ({ answered: { ...state.answered, [approvalId]: true } }));
  }

  async deleteThread(threadId: string) {
    await this.request('thread.delete', { thread_id: threadId });
    set((state) => {
      const events = { ...state.events };
      delete events[threadId];
      const outbox = { ...state.outbox };
      delete outbox[threadId];
      return {
        events,
        outbox,
        threads: state.threads.filter((thread) => thread.id !== threadId),
        tasks: state.tasks.filter((task) => task.thread_id !== threadId),
      };
    });
  }

  async refreshThreads() {
    const { threads } = await this.request('threads.list', { limit: 100 });
    set({ threads: sortThreads(threads), threadsLoaded: true });
  }

  async refreshTasks() {
    const { tasks } = await this.request('tasks.list', { limit: 100 });
    set({ tasks: sortTasks(tasks), tasksLoaded: true });
  }

  async loadThread(threadId: string) {
    const thread = await this.request('thread.get', { thread_id: threadId });
    const { events: _events, ...summary } = thread;
    set((state) => {
      const events = mergeSnapshot(state.events[threadId] ?? [], thread.events);
      return {
        events: { ...state.events, [threadId]: events },
        loaded: state.loaded[threadId] ? state.loaded : { ...state.loaded, [threadId]: true },
        outbox: withoutArrived(state.outbox, threadId, events),
        threads: sortThreads([summary, ...state.threads.filter((existing) => existing.id !== threadId)]),
      };
    });
  }

  /** A screen started showing a thread. Returns the matching `close`. */
  viewThread(threadId: string) {
    this.viewers.set(threadId, (this.viewers.get(threadId) ?? 0) + 1);
    if (get().phase === 'online') this.loadThread(threadId).catch(() => {});
    return () => {
      const count = (this.viewers.get(threadId) ?? 1) - 1;
      if (count <= 0) this.viewers.delete(threadId);
      else this.viewers.set(threadId, count);
    };
  }

  /** A screen started showing a running task's live picture. Returns the matching `unwatch`. */
  watch(taskId: string) {
    this.watchers.set(taskId, (this.watchers.get(taskId) ?? 0) + 1);
    this.syncWatch();
    return () => {
      const count = (this.watchers.get(taskId) ?? 1) - 1;
      if (count <= 0) this.watchers.delete(taskId);
      else this.watchers.set(taskId, count);
      this.syncWatch();
    };
  }

  retryNow() {
    this.attempts = 0;
    void this.connect();
  }

  // MARK: Connection

  private async connect() {
    const { mac, phase } = get();
    if (!mac || !this.token || this.inBackground || phase === 'revoked' || this.connecting) return;
    if (this.connection?.isOpen) return;
    this.clearRetry();
    const generation = ++this.generation;
    const cancelled = () => generation !== this.generation;
    this.connecting = true;
    if (phase !== 'offline') set({ phase: 'connecting' });
    let connection: Connection | null = null;
    try {
      connection = await connectToMac(
        {
          hosts: mac.hosts,
          port: mac.port,
          fingerprint: mac.fingerprint,
          lastHost: mac.last_host,
          relay: await savedRelay(mac.id),
        },
        cancelled,
      );
      const hello = await connection.hello(await deviceId(), this.token, appVersion());
      if (cancelled()) {
        connection.close('cancelled');
        return;
      }
      const current = get().mac ?? mac;
      const updated: MacRecord = { ...current, name: hello.mac?.name || current.name, last_host: connection.host };
      if (updated.name !== current.name || updated.last_host !== current.last_host) {
        void saveMac(updated);
      }
      this.attempts = 0;
      set({ mac: updated, phase: 'online', host: connection.host, lastError: null });
      this.adopt(connection);
      void this.refreshAll();
    } catch (error) {
      connection?.close('failed');
      if (cancelled()) return;
      if (error instanceof LinkError && error.code === 'unauthorized') {
        set({ phase: 'revoked', host: null, lastError: error.message });
        return;
      }
      set({ phase: 'offline', host: null, lastError: explainConnectionError(error, mac.name) });
      this.scheduleRetry();
    } finally {
      // A newer attempt (after `stop()`) owns the flag now.
      if (!cancelled()) this.connecting = false;
    }
  }

  private adopt(connection: Connection) {
    this.connection?.close('replaced');
    this.connection = connection;
    this.watching = null;
    connection.attach({
      onPush: (push) => this.onPush(push),
      onClose: () => this.onClose(connection),
    });
    this.startHeartbeat();
  }

  private onClose(connection: Connection) {
    if (this.connection !== connection) return;
    this.connection = null;
    this.watching = null;
    this.stopHeartbeat();
    if (this.inBackground || !get().mac || get().phase === 'revoked') return;
    set({ phase: 'connecting', host: null });
    this.attempts = 0;
    // Reconnect at once; a second failure backs off.
    setTimeout(() => void this.connect(), 300);
  }

  /** Cancels any attempt, closes the connection and stops timers. */
  private stop() {
    this.generation += 1;
    this.connecting = false;
    this.clearRetry();
    this.stopHeartbeat();
    const connection = this.connection;
    this.connection = null;
    this.watching = null;
    connection?.close('stopped');
  }

  private scheduleRetry() {
    this.clearRetry();
    const base = Math.min(MAX_BACKOFF_MS, 1_000 * 2 ** this.attempts);
    this.attempts += 1;
    const delay = base * (0.8 + Math.random() * 0.4);
    this.retryTimer = setTimeout(() => {
      this.retryTimer = null;
      void this.connect();
    }, delay);
  }

  private clearRetry() {
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.retryTimer = null;
  }

  private onAppState(state: AppStateStatus) {
    if (state === 'background') {
      this.inBackground = true;
      // iOS suspends the app soon; close cleanly and start fresh on return.
      this.stop();
      if (get().mac && get().phase !== 'revoked') set({ phase: 'connecting', host: null });
    } else if (state === 'active') {
      const wasInBackground = this.inBackground;
      this.inBackground = false;
      if (!get().mac || get().phase === 'revoked') return;
      if (this.connection?.isOpen) {
        void this.beat();
      } else if (wasInBackground || get().phase === 'offline') {
        this.attempts = 0;
        void this.connect();
      }
    }
  }

  private startHeartbeat() {
    this.stopHeartbeat();
    void this.beat();
    this.heartbeatTimer = setInterval(() => void this.beat(), HEARTBEAT_MS);
  }

  private stopHeartbeat() {
    if (this.heartbeatTimer) clearInterval(this.heartbeatTimer);
    this.heartbeatTimer = null;
  }

  /** `ping`: proves the connection is alive and measures the Mac's clock. */
  private async beat() {
    const connection = this.connection;
    if (!connection?.isOpen) return;
    const sent = Date.now();
    try {
      const { at } = await connection.request('ping', {}, HEARTBEAT_TIMEOUT_MS);
      const received = Date.now();
      if (typeof at === 'number' && received - sent < 2_000) {
        set({ clockOffset: Math.round(at - (sent + received) / 2) });
      }
    } catch (error) {
      if (error instanceof LinkError && error.code === CLIENT_ERRORS.timeout) connection.close('heartbeat');
    }
  }

  /**
   * After (re)connecting: status, the threads, the Mac's work, the main thread, every thread on screen and the one
   * running, and the live view.
   */
  private async refreshAll() {
    try {
      const status = await this.request('status', {});
      set({ status });
      const threadIds = new Set([MAIN_THREAD_ID, ...this.viewers.keys()]);
      if (status.running_task) threadIds.add(status.running_task.thread_id);
      await Promise.all([
        this.refreshThreads(),
        this.refreshTasks().catch(() => {}),
        ...[...threadIds].map((threadId) => this.loadThread(threadId).catch(() => {})),
      ]);
      this.syncWatch();
    } catch {
      // The connection dropped mid-way; the next connection refreshes again.
    }
  }

  private refreshThreadsSoon() {
    if (this.threadsTimer) clearTimeout(this.threadsTimer);
    this.threadsTimer = setTimeout(() => {
      this.threadsTimer = null;
      this.refreshThreads().catch(() => {});
    }, 400);
  }

  private refreshTasksSoon() {
    if (this.tasksTimer) clearTimeout(this.tasksTimer);
    this.tasksTimer = setTimeout(() => {
      this.tasksTimer = null;
      this.refreshTasks().catch(() => {});
    }, 600);
  }

  private syncWatch() {
    const connection = this.connection;
    if (!connection?.isOpen || get().phase !== 'online') return;
    const wanted = [...this.watchers.keys()].pop() ?? null;
    if (wanted === this.watching) return;
    this.watching = wanted;
    if (wanted) connection.request('live.watch', { task_id: wanted }).catch(() => {});
    else connection.request('live.unwatch', {}).catch(() => {});
  }

  // MARK: Pushes

  private onPush(push: Push) {
    switch (push.type) {
      case 'event':
        this.onEvent(push);
        break;
      case 'frame':
        this.onFrame(push);
        break;
      case 'status':
        set({ status: push.status });
        break;
    }
  }

  private onEvent({ thread_id, event }: EventPush) {
    const state = get();
    const before = state.events[thread_id] ?? [];
    const after = applyEvent(before, event);
    if (after === before) return;
    const previous = before.find((existing) => existing.id === event.id);
    const summary = state.threads.find((thread) => thread.id === thread_id);
    const frames = event.kind === 'task' && event.status !== 'running' ? withoutFrame(state.frames, event) : state.frames;
    const tasks = applyToTasks(state.tasks, { threadId: thread_id, event, isNew: !previous, threadEvents: after });
    set({
      events: { ...state.events, [thread_id]: after },
      outbox: event.kind === 'user' ? withoutArrived(state.outbox, thread_id, after) : state.outbox,
      threads: summary
        ? sortThreads(state.threads.map((thread) => (thread.id === thread_id ? summarize(thread, event) : thread)))
        : state.threads,
      tasks,
      frames,
    });
    if (!summary || event.kind === 'task') this.refreshThreadsSoon();
    // A task this phone hadn't seen started (it connected mid-way): the Mac's list has its title.
    if (tasks !== state.tasks && tasks.some((task) => task.task_id === event.task_id && !task.title)) {
      this.refreshTasksSoon();
    }
    celebrate(previous, event, after);
  }

  private onFrame(frame: FramePush) {
    const existing = get().frames[frame.task_id];
    if (existing && existing.seq >= frame.seq) return;
    set((state) => ({ frames: { ...state.frames, [frame.task_id]: frame } }));
  }
}

function withoutFrame(frames: Record<string, FramePush>, event: Event) {
  if (!event.task_id || !frames[event.task_id]) return frames;
  const next = { ...frames };
  delete next[event.task_id];
  return next;
}

/**
 * A haptic when work on the Mac the user watched finishes. A task that was only words (or a web search, or a memory) is
 * just a reply: no buzz.
 */
function celebrate(previous: Event | undefined, event: Event, thread: readonly Event[]) {
  if (event.kind !== 'task' || previous?.kind !== 'task' || previous.status !== 'running') return;
  if (!thread.some((other) => other.kind === 'step' && other.task_id === event.task_id && !isWebStep(other))) return;
  if (event.status === 'done') void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success);
  else if (event.status === 'failed') void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Error);
}

function patchOutbox(threadId: string, change: (list: readonly OutboxMessage[]) => readonly OutboxMessage[]) {
  set((state) => ({ outbox: { ...state.outbox, [threadId]: change(state.outbox[threadId] ?? []) } }));
}

/** The outbox without messages whose `user` event is now in the thread. */
function withoutArrived(
  outbox: Record<string, readonly OutboxMessage[]>,
  threadId: string,
  events: readonly Event[],
): Record<string, readonly OutboxMessage[]> {
  const list = outbox[threadId];
  if (!list?.some((entry) => entry.eventId)) return outbox;
  const kept = list.filter((entry) => !entry.eventId || !events.some((event) => event.id === entry.eventId));
  return kept.length === list.length ? outbox : { ...outbox, [threadId]: kept };
}

function explainPairingError(error: unknown, macName: string): LinkError {
  if (!(error instanceof LinkError)) return new LinkError('internal', 'Something went wrong. Try again.');
  switch (error.code) {
    case 'pairing_expired':
      return new LinkError(error.code, 'This code has expired. Show a new one on your Mac and scan it again.');
    case 'unauthorized':
      return new LinkError(error.code, 'This code was already used. Show a new one on your Mac and scan it again.');
    case CLIENT_ERRORS.pinMismatch:
      return new LinkError(
        error.code,
        `Something answered at ${macName}’s address, but it isn’t the Mac that showed this code. Nothing was sent.`,
      );
    case CLIENT_ERRORS.unreachable:
    case CLIENT_ERRORS.timeout:
    case CLIENT_ERRORS.disconnected:
      return new LinkError(
        error.code,
        `Couldn’t reach ${macName}. Check that this iPhone is on the same network, and that Aero is open on the Mac.`,
      );
    default:
      return error;
  }
}

function explainConnectionError(error: unknown, macName: string): string {
  if (error instanceof LinkError && error.code === CLIENT_ERRORS.pinMismatch) {
    return `Something answered at ${macName}’s address with another identity, so Aero didn’t connect.`;
  }
  return `Can’t reach ${macName}. Make sure it’s awake, on the same network, and Aero is open.`;
}

export const link = new LinkController();

/** Settles with `promise`, or rejects after `ms`. */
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
