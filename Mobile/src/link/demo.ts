import { Connection } from './client';
import { DEMO_FRAMES } from './demoFrames';
import {
  MAIN_THREAD_ID,
  PROTOCOL_VERSION,
  type ApprovalEvent,
  type Card,
  type Event,
  type ImageRef,
  type Risk,
  type Status,
  type StepEvent,
  type TaskSummary,
  type Thread,
} from './protocol';

/**
 * The demo: Hench without a computer, for trying the app (and for App Review). A stand-in Mac runs inside the app and
 * answers the same protocol the real one does, so every screen is the real one: messages, steps, the live picture,
 * approvals (Face ID for a purchase) and cards. Nothing leaves the iPhone; what's said is kept only while the app runs.
 * It knows a few things: an email to Sam, ordering a book, the weather, a place for dinner, remembering something.
 */

export const DEMO_HOST = 'demo';
export const DEMO_MAC = { id: 'demo', name: 'Demo Mac' };
const APPROVAL_MS = 10 * 60_000;
/** How long a message is only delivered before Hench starts on it. */
const READ_MS = 600;

const bundleIds: Record<string, string> = { Mail: 'com.apple.mail', Safari: 'com.apple.Safari' };

type Socket = { send: (text: string) => boolean; close: () => void };

class Stopped extends Error {}

/** One step of a scenario: what the demo's Hench can do, as the real one does it. */
type Script = {
  sleep: (ms: number) => Promise<void>;
  think: (ms?: number) => Promise<void>;
  say: (words: string) => Promise<void>;
  card: (card: Card, text: string) => void;
  step: (tool: string, title: string, app: string, options?: { ms?: number; frame?: string; window?: string; fail?: string }) => Promise<void>;
  web: (tool: string, title: string, ms?: number) => Promise<void>;
  remember: (file: string) => Promise<void>;
  frame: (app: string, window: string, name: string) => void;
  approve: (options: { step: string; title: string; detail: string; risks: Risk[]; app: string; image: string }) => Promise<boolean>;
};

type Outcome = { status: 'done' | 'stopped' | 'failed'; summary?: string; error?: string };

/** The demo's computer: its one conversation, kept while the app runs, and whoever is connected to it. */
class DemoMac {
  private thread: Thread;
  private seq = 0;
  private ids = 0;
  private connection: Connection | null = null;
  private running: { taskId: string; stopped: boolean; wakers: Set<() => void>; frame: string | null } | null = null;
  private waiting: { eventId: string; text: string }[] = [];
  private approvals = new Map<string, (decision: 'approved' | 'denied' | 'expired') => void>();
  private watching: string | null = null;
  private frameSeq = 0;
  private images = new Map<string, ImageRef>();

  constructor() {
    const now = Date.now();
    this.thread = { id: MAIN_THREAD_ID, title: 'Hench', kind: 'main', created_at: now, updated_at: now, status: 'idle', preview: '', events: [] };
    this.emit({
      id: this.id('ev'),
      kind: 'assistant',
      text:
        'Hi! This is a demo, so I’m pretending to be on a computer. With Hench for Mac I work on yours, in your own apps.\n\n' +
        'Try “email Sam that I’m running late”, “order The Overstory”, “what’s the weather?”, “find a dinner spot” or “remember that Sam is vegetarian”.',
      streaming: false,
    } as Event);
  }

  /** A connection to the demo, as a socket to the real Mac would give. */
  open(): Connection {
    let connection: Connection | null = null;
    const socket: Socket = {
      send: (text) => {
        setTimeout(() => connection && this.handle(connection, text), 30);
        return true;
      },
      close: () => {
        if (this.connection === connection) this.connection = null;
      },
    };
    connection = new Connection(socket, DEMO_HOST);
    this.connection = connection;
    this.watching = null;
    return connection;
  }

  // MARK: Requests

  private handle(connection: Connection, text: string) {
    let message: Record<string, unknown>;
    try {
      message = JSON.parse(text) as Record<string, unknown>;
    } catch {
      return;
    }
    const id = String(message.id);
    const reply = (data: unknown = {}) => connection.receive(JSON.stringify({ type: 'result', id, ok: true, data }));
    const fail = (code: string, words: string) =>
      connection.receive(JSON.stringify({ type: 'result', id, ok: false, error: { code, message: words } }));
    switch (message.type) {
      case 'hello':
      case 'pair':
        return reply({ mac: DEMO_MAC, protocol: PROTOCOL_VERSION, device_token: 'demo' });
      case 'ping':
        return reply({ at: Date.now() });
      case 'status':
        return reply(this.status());
      case 'threads.list':
        return reply({ threads: [this.summary()] });
      case 'thread.get':
        return message.thread_id === MAIN_THREAD_ID ? reply({ ...this.summary(), events: this.thread.events }) : fail('not_found', 'That thread no longer exists.');
      case 'tasks.list':
        return reply({ tasks: this.tasks() });
      case 'image.upload': {
        const data = String(message.data ?? '');
        const size = jpegSize(data) ?? { width: 1024, height: 768 };
        const image = { id: String(message.image_id), ...size };
        this.images.set(image.id, image);
        return reply({ image_id: image.id, ...size });
      }
      case 'message.send':
        return this.received(message, reply, fail);
      case 'approval.respond': {
        const answer = this.approvals.get(String(message.approval_id));
        if (!answer) return fail('not_found', 'That was already answered, or it expired.');
        answer(message.decision === 'approve' ? 'approved' : 'denied');
        return reply();
      }
      case 'task.stop':
        if (!this.running || this.running.taskId !== message.task_id) return fail('not_found', 'That isn’t running.');
        this.running.stopped = true;
        for (const wake of this.running.wakers) wake();
        return reply();
      case 'live.watch':
        this.watching = typeof message.task_id === 'string' ? message.task_id : '*';
        reply();
        if (this.running?.frame) this.sendFrame();
        return;
      case 'live.unwatch':
        this.watching = null;
        return reply();
      case 'device.unpair':
        return reply();
      case 'thread.branch':
      case 'thread.delete':
        return fail('invalid_request', 'Replies in a thread of their own aren’t in the demo. With Hench for Mac they are.');
      case 'device.link':
      case 'image.get':
      case 'sign_in.respond':
      case 'sign_in.cancel':
        return fail('not_found', 'That isn’t in the demo.');
      default:
        return fail('invalid_request', `Unknown request “${String(message.type)}”.`);
    }
  }

  private received(message: Record<string, unknown>, reply: (data?: unknown) => void, fail: (code: string, words: string) => void) {
    const text = typeof message.text === 'string' ? message.text.trim() : '';
    const images = Array.isArray(message.images) ? message.images.map(String) : [];
    if (!text && images.length === 0) return fail('invalid_request', 'Say something.');
    if (message.thread_id && message.thread_id !== MAIN_THREAD_ID) return fail('not_found', 'That thread no longer exists.');
    const refs = images.map((id) => this.images.get(id) ?? { id, width: 1024, height: 768 });
    const base = { id: this.id('ev'), kind: 'user', text, ...(refs.length ? { images: refs } : {}) };
    if (this.running) {
      const event = this.emit({ ...base, queued: true } as Event);
      this.waiting.push({ eventId: event.id, text });
      this.pushStatus();
      return reply({ thread_id: MAIN_THREAD_ID, event_id: event.id });
    }
    const taskId = this.id('tk');
    const event = this.emit({ ...base, task_id: taskId } as Event);
    reply({ thread_id: MAIN_THREAD_ID, event_id: event.id, task_id: taskId });
    void this.run(taskId, text || 'a photo', refs.length > 0);
  }

  // MARK: Running a task

  private async run(taskId: string, text: string, photo: boolean) {
    const running = { taskId, stopped: false, wakers: new Set<() => void>(), frame: null as string | null };
    this.running = running;
    this.pushStatus();
    await new Promise((resolve) => setTimeout(resolve, READ_MS));
    const task = this.emit({ id: this.id('ev'), kind: 'task', task_id: taskId, status: 'running', started_at: Date.now() } as Event);

    const sleep = (ms: number) =>
      new Promise<void>((resolve, reject) => {
        if (running.stopped) return reject(new Stopped());
        const wake = () => {
          clearTimeout(timer);
          running.wakers.delete(wake);
          if (running.stopped) reject(new Stopped());
          else resolve();
        };
        const timer = setTimeout(wake, ms);
        running.wakers.add(wake);
      });
    let current: Event | null = null;

    const script: Script = {
      sleep,
      think: (ms = 700) => sleep(ms + Math.random() * 400),
      say: async (words) => {
        const id = this.id('ev');
        const parts = words.split(/(?<=\s)/);
        let sofar = '';
        for (let i = 0; i < parts.length; i += 3) {
          sofar += parts.slice(i, i + 3).join('');
          this.emit({ id, kind: 'assistant', task_id: taskId, text: sofar, streaming: i + 3 < parts.length } as Event);
          if (i + 3 < parts.length) await sleep(55 + Math.random() * 45);
        }
      },
      card: (card, words) => {
        this.emit({ id: this.id('ev'), kind: 'card', task_id: taskId, card, text: words } as Event);
      },
      step: async (tool, title, app, { ms = 900, frame, window, fail } = {}) => {
        const began = Date.now();
        const event = { id: this.id('ev'), kind: 'step', task_id: taskId, tool, title, app: { name: app, bundle_id: bundleIds[app] }, status: 'running', ...(window ? { detail: window } : {}) } as StepEvent;
        current = this.emit(event);
        if (frame) script.frame(app, window ?? app, frame);
        await sleep(ms);
        current = null;
        this.update(event.id, fail ? { status: 'failed', error: fail, elapsed_ms: Date.now() - began } : { status: tool === 'observe' ? 'done' : 'changed', elapsed_ms: Date.now() - began });
      },
      web: async (tool, title, ms = 1200) => {
        const began = Date.now();
        const event = this.emit({ id: this.id('ev'), kind: 'step', task_id: taskId, tool, title, status: 'running' } as Event);
        current = event;
        await sleep(ms);
        current = null;
        this.update(event.id, { status: 'done', elapsed_ms: Date.now() - began });
      },
      remember: async (file) => {
        const event = this.emit({ id: this.id('ev'), kind: 'memory', task_id: taskId, tool: 'write_file', title: 'Memory updated', detail: file, status: 'running' } as Event);
        await sleep(600);
        this.update(event.id, { status: 'done' });
      },
      frame: (app, window, name) => {
        running.frame = JSON.stringify({ app, window, name });
        this.sendFrame();
      },
      approve: async ({ step, title, detail, risks, app, image }) => {
        const began = Date.now();
        const stepEvent = this.emit({ id: this.id('ev'), kind: 'step', task_id: taskId, tool: 'click', title: step, app: { name: app, bundle_id: bundleIds[app] }, status: 'running' } as Event);
        current = stepEvent;
        const approvalId = this.id('ap');
        const approval = this.emit({
          id: this.id('ev'),
          kind: 'approval',
          task_id: taskId,
          approval_id: approvalId,
          title,
          detail,
          risks,
          app: { name: app, bundle_id: bundleIds[app] },
          status: 'pending',
          expires_at: Date.now() + APPROVAL_MS,
          image: DEMO_FRAMES[image],
        } as ApprovalEvent);
        const decision = await new Promise<'approved' | 'denied' | 'expired'>((resolve) => {
          const timer = setTimeout(() => finish('expired'), APPROVAL_MS);
          const wake = () => finish('expired');
          running.wakers.add(wake);
          const finish = (result: 'approved' | 'denied' | 'expired') => {
            clearTimeout(timer);
            running.wakers.delete(wake);
            this.approvals.delete(approvalId);
            resolve(result);
          };
          this.approvals.set(approvalId, finish);
        });
        this.update(approval.id, { status: decision });
        if (decision !== 'approved') {
          current = null;
          this.update(stepEvent.id, {
            status: 'failed',
            error: decision === 'denied' ? 'You didn’t allow it.' : running.stopped ? 'Stopped.' : 'No one answered in time.',
            elapsed_ms: Date.now() - began,
          });
          if (running.stopped) throw new Stopped();
          return false;
        }
        await sleep(600);
        current = null;
        this.update(stepEvent.id, { status: 'changed', elapsed_ms: Date.now() - began });
        return true;
      },
    };

    let outcome: Outcome = { status: 'done' };
    try {
      outcome = (await (photo ? photoScenario : pick(text))(script, text)) ?? { status: 'done' };
    } catch (error) {
      if (current) this.update((current as Event).id, { status: 'failed', error: 'Stopped.' });
      outcome = error instanceof Stopped ? { status: 'stopped' } : { status: 'failed', error: 'Something went wrong.' };
      for (const event of this.thread.events) {
        if (event.task_id === taskId && event.kind === 'assistant' && event.streaming) this.update(event.id, { streaming: false });
      }
    }
    this.update(task.id, { ...outcome, ended_at: Date.now() });
    this.running = null;
    this.pushStatus();
    this.startNext();
  }

  /** The messages that waited, answered together. */
  private startNext() {
    if (this.running || this.waiting.length === 0) return;
    const waiting = this.waiting.splice(0);
    const taskId = this.id('tk');
    for (const entry of waiting) this.update(entry.eventId, { queued: false, task_id: taskId });
    this.pushStatus();
    void this.run(taskId, waiting.map((entry) => entry.text).join('\n'), false);
  }

  // MARK: The conversation

  private id(prefix: string) {
    this.ids += 1;
    return `${prefix}_demo${Date.now().toString(36)}${this.ids}`;
  }

  private emit(event: Event): Event {
    this.seq += 1;
    const stored = { ...event, seq: this.seq, at: event.at ?? Date.now() } as Event;
    const events = this.thread.events;
    const index = events.findIndex((existing) => existing.id === stored.id);
    if (index >= 0) events[index] = stored;
    else events.push(stored);
    this.thread.updated_at = Date.now();
    if (stored.kind === 'user' || stored.kind === 'assistant') this.thread.preview = stored.text;
    if (stored.kind === 'task') this.thread.status = stored.status === 'running' ? 'running' : stored.status === 'failed' ? 'failed' : 'idle';
    this.push({ type: 'event', thread_id: MAIN_THREAD_ID, event: stored });
    return stored;
  }

  private update(eventId: string, patch: Record<string, unknown>) {
    const existing = this.thread.events.find((event) => event.id === eventId);
    if (existing) this.emit({ ...existing, ...patch, at: existing.at } as Event);
  }

  private summary() {
    const { events: _events, ...rest } = this.thread;
    return rest;
  }

  private status(): Status {
    return {
      mac: DEMO_MAC,
      version: 'Demo',
      permissions: { accessibility: true, screen_recording: true, input_monitoring: true },
      planner: { kind: 'claude_code', available: true, signed_in: true, model: 'Demo' },
      busy: this.running !== null,
      ...(this.running ? { running_task: { task_id: this.running.taskId, thread_id: MAIN_THREAD_ID } } : {}),
      queued: this.waiting.length,
    };
  }

  /** Work in the apps, newest first: tasks with a step that isn't on the web. */
  private tasks(): TaskSummary[] {
    const byTask = new Map<string, { task?: Event; steps: StepEvent[]; asked?: string }>();
    for (const event of this.thread.events) {
      if (!event.task_id) continue;
      const entry = byTask.get(event.task_id) ?? { steps: [] };
      byTask.set(event.task_id, entry);
      if (event.kind === 'task') entry.task = event;
      if (event.kind === 'step' && event.app) entry.steps.push(event);
      if (event.kind === 'user' && entry.asked === undefined) entry.asked = event.text;
    }
    const tasks: TaskSummary[] = [];
    for (const [taskId, { task, steps, asked }] of byTask) {
      if (!task || task.kind !== 'task' || steps.length === 0) continue;
      const apps = [...new Set(steps.map((step) => step.app?.name).filter((name): name is string => !!name))];
      tasks.push({
        task_id: taskId,
        thread_id: MAIN_THREAD_ID,
        title: asked ?? '',
        status: task.status,
        started_at: task.started_at,
        ...(task.ended_at ? { ended_at: task.ended_at } : {}),
        step_count: steps.length,
        apps,
      });
    }
    return tasks.sort((a, b) => b.started_at - a.started_at);
  }

  private push(message: unknown) {
    this.connection?.receive(JSON.stringify(message));
  }

  private pushStatus() {
    this.push({ type: 'status', status: this.status() });
  }

  private sendFrame() {
    const running = this.running;
    if (!running?.frame || !this.watching || (this.watching !== '*' && this.watching !== running.taskId)) return;
    const { app, window, name } = JSON.parse(running.frame) as { app: string; window: string; name: string };
    const data = DEMO_FRAMES[name];
    if (!data) return;
    this.frameSeq += 1;
    this.push({ type: 'frame', task_id: running.taskId, app, window, width: 900, height: 600, format: 'jpeg', data, seq: this.frameSeq, at: Date.now() });
  }
}

let demo: DemoMac | null = null;

/** A connection to the demo's computer (made on first use, kept while the app runs). */
export function openDemoConnection(): Connection {
  demo ??= new DemoMac();
  return demo.open();
}

/** Ends the demo: the next one starts afresh. */
export function endDemo() {
  demo = null;
}

// MARK: What the demo's Hench knows

const oneOf = <T,>(options: T[]) => options[Math.floor(Math.random() * options.length)];

export function pick(text: string): (s: Script, text: string) => Promise<Outcome | void> {
  const t = text.toLowerCase();
  if (/\b(buy|order|purchase|checkout|overstory)\b/.test(t)) return orderScenario;
  if (/\b(e-?mail|write to|reply to|tell|text)\b.*\b(sam|him|her|them)\b|\brunning late\b/.test(t)) return mailScenario;
  if (/\b(weather|forecast|rain|umbrella)\b/.test(t)) return weatherScenario;
  if (/\b(dinner|restaurant|lunch|place to eat|somewhere to eat|cafe|café)\b/.test(t)) return placeScenario;
  if (/\b(remember|don'?t forget|my name is|call me|i'?m allergic|i (like|love|prefer|hate))\b/.test(t)) return memoryScenario;
  return wordsScenario;
}

async function wordsScenario(s: Script, text: string) {
  const t = text.toLowerCase().trim();
  await s.think();
  if (/^(hi|hey|hello|yo|hiya|good (morning|afternoon|evening))\b/.test(t)) {
    await s.say(oneOf(['Hey! What can I take off your plate?', 'Hi! What do you need?']));
    return;
  }
  if (/\b(thanks|thank you|thx|ty|cheers)\b/.test(t)) {
    await s.say(oneOf(['Anytime.', 'Of course.', 'Happy to.']));
    return;
  }
  if (/\b(what can you do|help|who are you|how does this work)\b/.test(t)) {
    await s.say('Text me like you’d text a friend: questions, plans, things to remember.');
    await s.sleep(400);
    await s.say(
      'When something needs doing (an email, an order, a booking) I do it on your computer, in your own apps, and check with you before anything gets sent, bought or deleted.',
    );
    return;
  }
  await s.say('In the demo I only know a few things.');
  await s.sleep(300);
  await s.say('Try “email Sam that I’m running late”, “order The Overstory”, “what’s the weather?”, “find a dinner spot” or “remember that Sam is vegetarian”.');
}

async function photoScenario(s: Script) {
  await s.think();
  await s.say('Nice photo! In the demo I can’t look at it, but with Hench for Mac I can read it: a receipt to file, a flyer to add to your calendar, a page to summarize.');
}

async function memoryScenario(s: Script, text: string) {
  await s.think(500);
  await s.say(oneOf(['Got it. I’ll remember that.', 'Noted. I’ll keep that in mind.']));
  await s.remember(/\bsam\b/i.test(text) ? 'people/sam.md' : 'me.md');
}

async function weatherScenario(s: Script) {
  await s.think(400);
  await s.web('web_search', 'Searching the web for “San Francisco weather today”');
  await s.think(300);
  s.card(
    {
      kind: 'weather',
      place: 'San Francisco',
      now: '64°',
      condition: 'Foggy',
      high: '71°',
      low: '55°',
      feels_like: '62°',
      hourly: [
        { time: 'Now', temp: '64°', condition: 'Fog' },
        { time: '1 PM', temp: '67°', condition: 'Partly cloudy' },
        { time: '2 PM', temp: '70°', condition: 'Sunny' },
        { time: '3 PM', temp: '71°', condition: 'Sunny' },
        { time: '4 PM', temp: '69°', condition: 'Partly cloudy' },
      ],
    },
    'San Francisco: 64°, foggy. High 71°, low 55°.',
  );
  await s.sleep(200);
  await s.say('Foggy this morning, clearing to 71° by mid-afternoon. No rain today.');
}

async function placeScenario(s: Script) {
  await s.think(400);
  await s.web('web_search', 'Searching the web for “dinner near Hayes Valley”');
  await s.think(300);
  s.card(
    {
      kind: 'place',
      name: 'Zuni Café',
      category: 'Mediterranean',
      price: '$$$',
      distance: '0.8 mi',
      rating: 4.5,
      reviews: 3812,
      hours: 'Open until 11 PM',
      address: '1658 Market St, San Francisco',
    },
    'Zuni Café. 4.5★, $$$, open until 11 PM. 1658 Market St, San Francisco',
  );
  await s.sleep(200);
  await s.say('Zuni has a table at 7:30 tonight. Want me to book it?');
}

async function mailScenario(s: Script): Promise<Outcome> {
  await s.think();
  await s.say('On it. I’ll email Sam from Mail that you’re running about 15 minutes late.');
  await s.sleep(500);
  await s.step('open_app', 'Opening Mail', 'Mail', { frame: 'mail-1-inbox', window: 'Inbox – iCloud', ms: 1100 });
  await s.step('observe', 'Looking at Mail', 'Mail', { ms: 800, window: 'Inbox – iCloud' });
  await s.step('press', 'Pressing ⌘N', 'Mail', { frame: 'mail-2-compose', window: 'New Message', ms: 900 });
  await s.step('type', 'Typing in “To”', 'Mail', { frame: 'mail-3-to', window: 'New Message', ms: 1300 });
  await s.step('type', 'Typing in “Subject”', 'Mail', { frame: 'mail-4-subject', window: 'New Message', ms: 1000 });
  await s.step('type', 'Typing the message', 'Mail', { frame: 'mail-5-body', window: 'New Message', ms: 1800 });
  s.frame('Mail', 'New Message', 'mail-6-send');
  const allowed = await s.approve({
    step: 'Clicking “Send”',
    title: 'Send in Mail?',
    detail: 'Clicks “Send” in “Running late”, to Sam Rivera',
    risks: ['send'],
    app: 'Mail',
    image: 'mail-6-send-small',
  });
  if (!allowed) {
    await s.say('Okay, I didn’t send it. The draft is still open in Mail if you want to change anything.');
    return { status: 'stopped', summary: 'Didn’t send the email' };
  }
  s.frame('Mail', 'Inbox – iCloud', 'mail-7-sent');
  await s.step('observe', 'Looking at Mail', 'Mail', { ms: 700, window: 'Inbox – iCloud' });
  await s.say('Sent. Sam knows you’re about 15 minutes late. (It’s the demo, so no email really went anywhere.)');
  return { status: 'done', summary: 'Emailed Sam Rivera' };
}

async function orderScenario(s: Script): Promise<Outcome> {
  await s.think();
  await s.say('I’ll order the paperback of The Overstory from Harbor Books.');
  await s.sleep(500);
  await s.step('open_app', 'Opening Safari', 'Safari', { frame: 'safari-1-product', window: 'The Overstory – Harbor Books', ms: 1200 });
  await s.step('observe', 'Reading Safari’s page', 'Safari', { ms: 1000, window: 'The Overstory – Harbor Books' });
  await s.step('click', 'Clicking “Add to Cart”', 'Safari', { frame: 'safari-2-add', window: 'The Overstory – Harbor Books', ms: 900 });
  await s.step('click', 'Clicking “Cart”', 'Safari', { frame: 'safari-3-cart', window: 'Cart – Harbor Books', ms: 1100 });
  s.frame('Safari', 'Cart – Harbor Books', 'safari-4-order');
  const allowed = await s.approve({
    step: 'Clicking “Place order”',
    title: 'Buy in Safari?',
    detail: 'Clicks “Place order” on harborbooks.example for $22.98',
    risks: ['purchase'],
    app: 'Safari',
    image: 'safari-4-order-small',
  });
  if (!allowed) {
    await s.say('I didn’t place the order. The book is still in your cart at Harbor Books.');
    return { status: 'stopped', summary: 'Didn’t place the order' };
  }
  s.frame('Safari', 'Order confirmed – Harbor Books', 'safari-5-done');
  await s.step('observe', 'Reading Safari’s page', 'Safari', { ms: 800, window: 'Order confirmed – Harbor Books' });
  await s.say('Ordered. It arrives Tuesday; the total was $22.98. (It’s the demo: nothing was bought and nothing was charged.)');
  return { status: 'done', summary: 'Ordered The Overstory' };
}

// MARK: Photos

/** A JPEG's size, from its base64, or null when it isn't one this can read. */
export function jpegSize(base64: string): { width: number; height: number } | null {
  let bytes: Uint8Array;
  try {
    const binary = globalThis.atob(base64.slice(0, 200_000));
    bytes = Uint8Array.from(binary, (char) => char.charCodeAt(0));
  } catch {
    return null;
  }
  if (bytes[0] !== 0xff || bytes[1] !== 0xd8) return null;
  let index = 2;
  while (index + 9 < bytes.length) {
    if (bytes[index] !== 0xff) return null;
    const marker = bytes[index + 1];
    const length = (bytes[index + 2] << 8) | bytes[index + 3];
    if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
      return { height: (bytes[index + 5] << 8) | bytes[index + 6], width: (bytes[index + 7] << 8) | bytes[index + 8] };
    }
    index += 2 + length;
  }
  return null;
}
