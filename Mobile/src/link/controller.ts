import * as Haptics from 'expo-haptics';
import { AppState, type AppStateStatus } from 'react-native';

import { refreshAccess } from '@/device/access';
import { answerAction } from '@/device/actions';
import { startCloudActions } from '@/device/cloudActions';
import { applyEvent, mergeSnapshot, sortThreads, summarize } from '@/state/events';
import type { SignInValues } from '@/state/signIn';
import { initialData, macNow, useLink, type OutboxMessage } from '@/state/store';
import { applyToTasks, sortTasks } from '@/state/tasks';

import { CLIENT_ERRORS, connectToMac as connectOnLocalNetwork, LinkError, type Connection } from './client';
import { CLOUD_HOST, cloud, type CloudMac } from './cloud';
import { openCloudConnection } from './cloudSocket';
import { DEMO_HOST, DEMO_MAC, endDemo, openDemoConnection } from './demo';
import { askForNotifications, keepNotificationsCurrent } from './notifications';
import type { PairingOffer } from './pairing';
import {
  DEFAULT_PORT,
  isWorkStep,
  MAIN_THREAD_ID,
  type Event,
  type EventPush,
  type FramePush,
  type Push,
  type Requests,
  type RequestType,
  type ThreadSummary,
} from './protocol';
import { connectToMac } from './transport';
import {
  appVersion,
  deviceId,
  deviceInfo,
  forgetPairing,
  adoptEarlierKeys,
  loadPairing,
  saveCloudMac,
  saveMac,
  savePairing,
  type MacRecord,
} from './vault';
import { withdraw } from '@/state/consent';
import { photoData, preparePhoto, type Photo } from '@/state/photos';

const HEARTBEAT_MS = 20_000;
const HEARTBEAT_TIMEOUT_MS = 8_000;
const MAX_BACKOFF_MS = 30_000;
/** Through iCloud: how often to see whether the Mac is on this network now. */
const PROBE_MS = 30_000;
/** Through iCloud a watch lasts 45 seconds; it is renewed this often while the picture is on screen. */
const WATCH_RENEW_MS = 30_000;
/**
 * Through iCloud, the `Device` record is renewed this often while the app is in front: the Mac asks a phone seen in the
 * last 2 minutes to do things (docs/hench-device.md).
 */
const DEVICE_RENEW_MS = 60_000;

const set = useLink.setState;
const get = useLink.getState;

/**
 * Keeps one authenticated connection to the paired Mac and mirrors what it says into the store: reconnects with
 * backoff and on returning to the foreground, re-requests status, the threads, the Mac's work and the open threads
 * afterwards, applies pushed events by id, sends messages through an outbox (so they show at once), and keeps
 * `live.watch` in step with the screens that show a running task. Through iCloud it also gets a local-network
 * credential (`device.link`) and moves to the local network as soon as the Mac is there.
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
  /** Through iCloud: looking for the Mac on the local network, and renewing the watch. */
  private probeTimer: ReturnType<typeof setInterval> | null = null;
  private probing = false;
  private watchTimer: ReturnType<typeof setInterval> | null = null;
  private stopFollowingMac: (() => void) | null = null;
  private linking = false;
  private deviceTimer: ReturnType<typeof setInterval> | null = null;
  /** A message from this iPhone went through since launch: Hench's answer is the moment to offer notifications. */
  private sentThisSession = false;
  /** Sending what was shared from other apps while Hench was closed. */
  private sharing = false;

  /** Screens showing each thread (ref-counted), refreshed after every reconnect. */
  private viewers = new Map<string, number>();
  /** Screens showing each task's live picture (ref-counted). */
  private watchers = new Map<string, number>();
  private watching: string | null = null;

  async boot() {
    if (this.booted) return;
    this.booted = true;
    AppState.addEventListener('change', (state) => this.onAppState(state));
    void refreshAccess();
    // Before anything reads the vault: a failure leaves the earlier keys for the next launch.
    await adoptEarlierKeys().catch(() => undefined);
    await deviceId();
    void keepNotificationsCurrent();
    const saved = await loadPairing();
    if (!saved) {
      set({ phase: 'unpaired' });
      return;
    }
    this.token = saved.token;
    set({ mac: saved.mac, phase: 'connecting' });
    void startCloudActions();
    void this.connect();
  }

  // MARK: Pairing

  /** Pairs with the Mac that offered `offer`. Rejects with a `LinkError` whose message is fit to show. */
  async pair(offer: PairingOffer): Promise<MacRecord> {
    const fromDemo = get().mac?.demo === true;
    this.stop();
    const generation = this.generation;
    let connection: Connection;
    try {
      connection = await connectToMac(
        { hosts: offer.hosts, port: offer.port, fingerprint: offer.fingerprint },
        () => generation !== this.generation,
      );
    } catch (error) {
      if (fromDemo) void this.resumeDemo();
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
      if (previous?.demo) endDemo();
      if (previous && previous.id !== mac.id) set({ ...initialData });
      set({ mac, phase: 'online', host: connection.host, lastError: null });
      this.attempts = 0;
      this.adopt(connection);
      void this.refreshAll();
      void startCloudActions();
      return mac;
    } catch (error) {
      connection.close('pairing failed');
      if (fromDemo) void this.resumeDemo();
      throw explainPairingError(error, offer.macName);
    }
  }

  /**
   * Sets up Hench with a Mac found in the person's iCloud: the Apple ID is the pairing, so there's no code to scan. Then
   * it asks the Mac for a local-network credential, to connect straight to it whenever they share a network. Rejects
   * with a `LinkError` whose message is fit to show.
   */
  async connectThroughCloud(found: CloudMac): Promise<MacRecord> {
    this.stop();
    const generation = this.generation;
    const previous = get().mac;
    const id = await deviceId();
    let connection: Connection;
    try {
      connection = await openCloudConnection({ macId: found.id, deviceId: id }, () => generation !== this.generation);
      // From the demo (setting up in the conversation): it has no credential worth sending.
      await connection.hello(previous?.device_id ?? id, previous?.demo ? '' : (this.token ?? ''), appVersion());
    } catch (error) {
      // The demo carries on (its conversation too) until a computer is set up.
      if (previous?.demo) void this.resumeDemo();
      throw explainCloudError(error, found.name);
    }
    // Already paired with this Mac (by its code): keep the local-network credential.
    const kept = previous?.id === found.id && this.token !== null ? previous : null;
    const mac: MacRecord = kept
      ? { ...kept, name: found.name, icloud: true }
      : {
          id: found.id,
          name: found.name,
          hosts: [],
          port: found.lan?.port ?? DEFAULT_PORT,
          fingerprint: '',
          last_host: CLOUD_HOST,
          paired_at: Date.now(),
          icloud: true,
        };
    if (kept) {
      await saveMac(mac);
    } else {
      await saveCloudMac(mac);
      this.token = null;
    }
    if (previous?.demo) endDemo();
    if (previous && previous.id !== mac.id) set({ ...initialData });
    set({ mac, phase: 'online', host: CLOUD_HOST, lastError: null, forgotten: false });
    this.attempts = 0;
    this.adopt(connection);
    void this.refreshAll();
    void startCloudActions();
    return mac;
  }

  /**
   * Starts the demo: Hench without a computer, answered by a stand-in inside the app (`demo.ts`). Nothing is saved, and
   * nothing leaves the iPhone.
   */
  async startDemo(): Promise<MacRecord> {
    this.stop();
    const mac: MacRecord = { ...DEMO_MAC, hosts: [], port: 0, fingerprint: '', last_host: DEMO_HOST, paired_at: Date.now(), demo: true };
    this.token = 'demo';
    const connection = openDemoConnection();
    await connection.hello(await deviceId(), this.token, appVersion());
    // A computer forgotten stays forgotten: iCloud doesn't set it up again by itself.
    set({ ...initialData, mac, phase: 'online', host: DEMO_HOST, lastError: null, forgotten: get().forgotten });
    this.attempts = 0;
    this.adopt(connection);
    void this.refreshAll();
    return mac;
  }

  /** Setting up a computer from the demo failed: the demo carries on, or, if it can't, it's back to Set Up. */
  private async resumeDemo() {
    try {
      await this.startDemo();
    } catch {
      set({ ...initialData, mac: null, phase: 'unpaired' });
    }
  }

  /**
   * Forgets the pairing: asks the Mac to forget this iPhone too (when it can be reached; otherwise it stays listed on the
   * Mac until removed there), closes the connection and deletes the Mac's record and the token. The agreement to send
   * what they text to Claude goes with it, so Set Up asks again before connecting (the privacy policy's way to take it
   * back).
   */
  async forget() {
    if (get().mac?.demo) {
      this.stop();
      this.token = null;
      endDemo();
      cloud.endLiveWork();
      // A pairing saved before the demo stays.
      const saved = await loadPairing();
      if (saved) {
        this.token = saved.token;
        set({ ...initialData, mac: saved.mac, phase: 'connecting' });
        void startCloudActions();
        void this.connect();
      } else {
        // Leaving the demo: back to Set Up.
        set({ ...initialData, mac: null, phase: 'unpaired' });
      }
      return;
    }
    if (this.connection?.isOpen && get().phase === 'online') {
      await withTimeout(this.connection.request('device.unpair', {}), 3000).catch(() => undefined);
    }
    this.stop();
    this.token = null;
    await forgetPairing();
    await withdraw();
    cloud.setShareTarget(null);
    cloud.endLiveWork();
    set({ ...initialData, mac: null, phase: 'unpaired', forgotten: true });
  }

  // MARK: Requests

  async request<K extends RequestType>(type: K, fields: Requests[K]['fields']): Promise<Requests[K]['data']> {
    const connection = this.connection;
    if (!connection?.isOpen || get().phase !== 'online') {
      throw new LinkError(CLIENT_ERRORS.disconnected, 'Hench is offline.');
    }
    return connection.request(type, fields);
  }

  /**
   * Sends a message. It shows in the thread at once (from the outbox) and gives way to the Mac's `user` event when that
   * arrives; if the Mac doesn't take it, it stays, marked as not delivered, to send again or delete.
   */
  send(text: string, threadId: string = MAIN_THREAD_ID, images: Photo[] = []) {
    const message: OutboxMessage = {
      localId: `local-${Date.now().toString(36)}-${++this.localIds}`,
      threadId,
      text,
      ...(images.length ? { images } : {}),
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
      // Each photo goes up on its own first, so every request stays small; the message then names them.
      const images = message.images ?? [];
      for (const photo of images) {
        await this.request('image.upload', { image_id: photo.id, data: await photoData(photo.id) });
      }
      const result = await this.request('message.send', {
        text: message.text,
        ...(threadId === MAIN_THREAD_ID ? {} : { thread_id: threadId }),
        ...(images.length ? { images: images.map((photo) => photo.id) } : {}),
      });
      this.sentThisSession = true;
      const arrived = (get().events[threadId] ?? []).some((event) => event.id === result.event_id);
      patchOutbox(threadId, (list) =>
        arrived
          ? list.filter((entry) => entry.localId !== localId)
          : list.map((entry) => (entry.localId === localId ? { ...entry, state: 'sent', eventId: result.event_id } : entry)),
      );
      this.refreshThreadsSoon();
    } catch (error) {
      const reason = error instanceof Error ? error.message : 'Your computer didn’t take it.';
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

  /**
   * Sends what they entered to sign in, for the card's `attempt`, straight to the Mac: nothing here keeps it. Rejects
   * with a `LinkError`; `not_found` when the sign-in is over or this attempt was already sent.
   */
  signIn(signInId: string, attempt: number, values: SignInValues) {
    return this.request('sign_in.respond', { sign_in_id: signInId, attempt, ...values });
  }

  cancelSignIn(signInId: string) {
    return this.request('sign_in.cancel', { sign_in_id: signInId });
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
    // A Live Activity showing work that changed, or ended, while the app was away catches up.
    const mac = get().mac;
    if (threadId === MAIN_THREAD_ID && mac) cloud.liveEvents(mac.id, thread.events.slice(-120), false);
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
    // Through iCloud the connection is there; what may be new is in iCloud.
    if (this.connection?.isOpen && this.connection.host === CLOUD_HOST) void cloud.fetchNow().catch(() => {});
    void this.connect();
  }

  // MARK: Connection

  private async connect() {
    const { mac, phase } = get();
    if (!mac || (!this.token && !mac.icloud) || this.inBackground || phase === 'revoked' || this.connecting) return;
    if (this.connection?.isOpen) return;
    this.clearRetry();
    const generation = ++this.generation;
    const cancelled = () => generation !== this.generation;
    this.connecting = true;
    if (phase !== 'offline') set({ phase: 'connecting' });
    let connection: Connection | null = null;
    try {
      const id = await deviceId();
      connection = mac.demo
        ? openDemoConnection()
        : await connectToMac(
            {
              // Without a token the local network can't be used: iCloud alone, until `device.link` gives one.
              hosts: this.token ? mac.hosts : [],
              port: mac.port,
              fingerprint: mac.fingerprint,
              lastHost: mac.last_host,
              cloud: { macId: mac.id, deviceId: id },
            },
            cancelled,
          );
      const hello = await connection.hello(mac.device_id ?? id, this.token ?? '', appVersion());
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
        // The Mac no longer takes this iPhone's local-network credential; through iCloud the Apple ID still counts.
        if (mac.icloud && this.token) {
          await this.dropLocalCredential();
          this.connecting = false;
          void this.connect();
          return;
        }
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
    const previous = this.connection;
    this.connection = connection;
    this.watching = null;
    // After the switch, so its closing isn't taken for a drop.
    previous?.close('replaced');
    connection.attach({
      onPush: (push) => this.onPush(push, connection),
      onClose: () => this.onClose(connection),
    });
    this.startHeartbeat();
    this.stopCloudWork();
    if (connection.host === CLOUD_HOST) this.startCloudWork(connection);
    void this.updateShareTarget();
    void this.sendShared();
  }

  /** Tells the share extension where to send: this Mac, straight through iCloud when the Mac takes iPhones there. */
  private async updateShareTarget() {
    const mac = get().mac;
    if (!mac || mac.demo) {
      cloud.setShareTarget(null);
      return;
    }
    const id = await deviceId();
    cloud.setShareTarget({ mac: mac.id, device: id, name: mac.name, cloud: cloud.mac(mac.id)?.allowsPhones === true });
  }

  /** What was shared to Hench from other apps that the extension couldn't send itself: sent now, as their messages. */
  private async sendShared() {
    if (this.sharing || get().mac?.demo || get().phase !== 'online') return;
    const items = cloud.sharedItems();
    if (items.length === 0) return;
    this.sharing = true;
    try {
      for (const item of items) {
        const photos: Photo[] = [];
        for (const path of item.photos) {
          try {
            photos.push(await preparePhoto(path.startsWith('file://') ? path : `file://${path}`));
          } catch {
            // A photo that can't be read is left out; the rest goes.
          }
        }
        cloud.removeShared(item.id);
        if (item.text.trim() || photos.length > 0) this.send(item.text, MAIN_THREAD_ID, photos);
      }
    } finally {
      this.sharing = false;
    }
  }

  private onClose(connection: Connection) {
    if (this.connection !== connection) return;
    this.connection = null;
    this.watching = null;
    this.stopHeartbeat();
    this.stopCloudWork();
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
    this.stopCloudWork();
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
      // Allowed or turned off in Settings meanwhile, perhaps.
      void refreshAccess();
      if (!get().mac || get().phase === 'revoked') return;
      if (!get().mac?.demo) void startCloudActions();
      if (this.connection?.isOpen) {
        void this.beat();
        void this.updateShareTarget();
        void this.sendShared();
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
      // Through iCloud the Mac may not have said yet: the rest still loads.
      const status = await this.request('status', {}).catch((error: unknown) => {
        if (error instanceof LinkError && error.code === 'not_found') return null;
        throw error;
      });
      if (status) {
        set({ status });
        cloud.settleLiveWork(status.running_task?.task_id ?? null);
      }
      const threadIds = new Set([MAIN_THREAD_ID, ...this.viewers.keys()]);
      if (status?.running_task) threadIds.add(status.running_task.thread_id);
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
    this.renewWatch(connection, wanted);
    if (wanted === this.watching) return;
    this.watching = wanted;
    if (wanted) connection.request('live.watch', { task_id: wanted }).catch(() => {});
    else connection.request('live.unwatch', {}).catch(() => {});
  }

  // MARK: Through iCloud

  /** A connection through iCloud: say which iPhone this is, get a local-network credential, and look for the Mac. */
  private startCloudWork(connection: Connection) {
    const mac = get().mac;
    if (!mac) return;
    void this.saveDevice();
    this.deviceTimer = setInterval(() => void this.saveDevice(), DEVICE_RENEW_MS);
    if (!this.token) void this.linkLocalNetwork();
    this.probeTimer = setInterval(() => void this.probe(connection), PROBE_MS);
    const follow = () => set({ seenAt: cloud.mac(mac.id)?.seenAt ?? null });
    follow();
    this.stopFollowingMac = cloud.subscribe((change) => {
      if (change.kind === 'records' && change.changed.some((record) => record.name === `mac.${mac.id}`)) follow();
    });
  }

  private stopCloudWork() {
    if (this.probeTimer) clearInterval(this.probeTimer);
    this.probeTimer = null;
    if (this.watchTimer) clearInterval(this.watchTimer);
    this.watchTimer = null;
    if (this.deviceTimer) clearInterval(this.deviceTimer);
    this.deviceTimer = null;
    this.stopFollowingMac?.();
    this.stopFollowingMac = null;
    if (get().seenAt !== null) set({ seenAt: null });
  }

  /** `device.link`: a local-network credential for this iPhone, kept like a paired Mac's. */
  private async linkLocalNetwork() {
    if (this.linking) return;
    this.linking = true;
    try {
      const link = await this.request('device.link', {});
      const current = get().mac;
      if (!current || !link.token || !link.fingerprint || !Array.isArray(link.hosts) || link.hosts.length === 0) return;
      const mac: MacRecord = {
        ...current,
        hosts: link.hosts,
        port: link.port || DEFAULT_PORT,
        fingerprint: link.fingerprint,
        device_id: link.device_id || undefined,
        icloud: true,
      };
      await savePairing(mac, link.token);
      this.token = link.token;
      set({ mac });
      // Maybe the Mac is right here.
      const connection = this.connection;
      if (connection?.host === CLOUD_HOST) void this.probe(connection);
    } catch {
      // The Mac may be asleep: asked again on the next connection through iCloud.
    } finally {
      this.linking = false;
    }
  }

  /** Forgets a local-network credential the Mac no longer takes; iCloud then gets a new one. */
  private async dropLocalCredential() {
    const mac = get().mac;
    if (!mac) return;
    const updated: MacRecord = { ...mac, last_host: CLOUD_HOST, device_id: undefined };
    this.token = null;
    await saveCloudMac(updated);
    set({ mac: updated });
  }

  /** Is the Mac on this network now? Then move there: instant, with the live picture. */
  private async probe(current: Connection) {
    const mac = get().mac;
    if (this.probing || this.inBackground || !mac || !this.token || mac.hosts.length === 0) return;
    if (this.connection !== current) return;
    this.probing = true;
    const generation = this.generation;
    const cancelled = () => generation !== this.generation || this.connection !== current;
    let connection: Connection | null = null;
    try {
      connection = await connectOnLocalNetwork(
        { hosts: mac.hosts, port: mac.port, fingerprint: mac.fingerprint, lastHost: mac.last_host },
        cancelled,
      );
      await connection.hello(mac.device_id ?? (await deviceId()), this.token, appVersion());
      if (cancelled()) {
        connection.close('cancelled');
        return;
      }
      const updated: MacRecord = { ...mac, last_host: connection.host };
      void saveMac(updated);
      set({ mac: updated, host: connection.host });
      this.adopt(connection);
      void this.refreshAll();
    } catch (error) {
      connection?.close('failed');
      if (error instanceof LinkError && error.code === 'unauthorized' && mac.icloud && !cancelled()) {
        await this.dropLocalCredential();
        void this.linkLocalNetwork();
      }
    } finally {
      this.probing = false;
    }
  }

  /**
   * Lets the Mac list the iPhones that reach it through iCloud, and see this one is there now (its `seenAt`): saved when
   * a connection through iCloud opens, and every minute while it's open.
   */
  private async saveDevice() {
    const info = await deviceInfo();
    await cloud
      .saveDevice(info.id, { id: info.id, name: info.name, model: info.model, os: info.os, app: info.app_version })
      .catch(() => undefined);
  }

  /** Through iCloud, the watch is renewed while the picture is on screen (it lapses on its own otherwise). */
  private renewWatch(connection: Connection, wanted: string | null) {
    if (this.watchTimer) clearInterval(this.watchTimer);
    this.watchTimer = null;
    if (!wanted || connection.host !== CLOUD_HOST) return;
    this.watchTimer = setInterval(() => {
      if (this.connection === connection && connection.isOpen) {
        connection.request('live.watch', { task_id: wanted }).catch(() => {});
      }
    }, WATCH_RENEW_MS);
  }

  // MARK: Pushes

  private onPush(push: Push, connection: Connection) {
    switch (push.type) {
      case 'event':
        this.onEvent(push);
        break;
      case 'frame':
        this.onFrame(push);
        break;
      case 'status':
        set({ status: push.status });
        cloud.settleLiveWork(push.status.running_task?.task_id ?? null);
        break;
      case 'action':
        // Something to do on this iPhone, answered on the same connection.
        void answerAction(push, connection);
        break;
    }
  }

  private onEvent({ thread_id, event }: EventPush) {
    // Work on the computer shows as a Live Activity, started now that the app is in front.
    const mac = get().mac;
    if (thread_id === MAIN_THREAD_ID && mac) cloud.liveEvents(mac.id, [event], !this.inBackground);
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
      outbox:
        event.kind === 'user'
          ? withoutArrived(previous ? state.outbox : withoutDelivered(state.outbox, thread_id, event.text), thread_id, after)
          : state.outbox,
      deliveredAt:
        event.kind === 'user' && !previous ? { ...state.deliveredAt, [event.id]: Date.now() } : state.deliveredAt,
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
    // Not in the demo: nothing there texts them.
    if (event.kind === 'assistant' && !event.streaming && event.text.trim() && this.sentThisSession && !get().mac?.demo) {
      // After the first exchange, not at launch: notifications are worth it once Hench has answered.
      setTimeout(() => void askForNotifications(), 1_500);
    }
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
  if (!thread.some((other) => other.kind === 'step' && other.task_id === event.task_id && isWorkStep(other))) return;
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

/**
 * The outbox without the oldest message marked as not delivered whose words just arrived as the Mac's `user` event:
 * through iCloud, a message that timed out may still reach the Mac later (it handles commands when it wakes).
 */
function withoutDelivered(
  outbox: Record<string, readonly OutboxMessage[]>,
  threadId: string,
  text: string,
): Record<string, readonly OutboxMessage[]> {
  const list = outbox[threadId];
  const index = list?.findIndex((entry) => entry.state === 'failed' && !entry.eventId && entry.text === text) ?? -1;
  if (!list || index < 0) return outbox;
  return { ...outbox, [threadId]: list.filter((_, at) => at !== index) };
}

function explainPairingError(error: unknown, macName: string): LinkError {
  if (!(error instanceof LinkError)) return new LinkError('internal', 'Something went wrong. Try again.');
  switch (error.code) {
    case 'pairing_expired':
      return new LinkError(error.code, 'This code has expired. Show a new one in Hench on your computer and scan it again.');
    case 'unauthorized':
      return new LinkError(error.code, 'This code was already used. Show a new one in Hench on your computer and scan it again.');
    case CLIENT_ERRORS.pinMismatch:
      return new LinkError(
        error.code,
        `Something answered at ${macName}’s address, but it isn’t the computer that showed this code. Nothing was sent.`,
      );
    case CLIENT_ERRORS.unreachable:
    case CLIENT_ERRORS.timeout:
    case CLIENT_ERRORS.disconnected:
      return new LinkError(
        error.code,
        `Couldn’t reach ${macName}. Check that this iPhone is on the same network, and that Hench is open on it.`,
      );
    default:
      return error;
  }
}

/** Why setting up through iCloud failed, fit to show. */
function explainCloudError(error: unknown, macName: string): LinkError {
  if (!(error instanceof LinkError)) return new LinkError('internal', 'Something went wrong. Try again.');
  if (error.code === 'icloud_off' || error.code === 'cancelled') return error;
  return new LinkError(error.code, `Couldn’t reach ${macName} through iCloud. Check that this iPhone is online, and try again.`);
}

function explainConnectionError(error: unknown, macName: string): string {
  if (error instanceof LinkError && error.code === CLIENT_ERRORS.pinMismatch) {
    return `Something answered at ${macName}’s address with another identity, so Hench didn’t connect.`;
  }
  if (error instanceof LinkError && error.code === 'icloud_off') return error.message;
  return `${macName} may be asleep or offline, or Hench isn’t open on it.`;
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
