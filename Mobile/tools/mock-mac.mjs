#!/usr/bin/env node
// A stand-in for Hench.app's Link server (docs/hench-link.md), for building the iPhone app without the real Mac side.
//
//   npm run mock-mac            listen on 127.0.0.1's port 47800 (or the next free one up to 47809)
//   npm run mock-mac -- --lan   also list this Mac's LAN addresses in the pairing link, for a physical iPhone
//
// Environment: MOCK_MAC_NAME (default "MacBook Pro"), APPROVAL_SECONDS (default 300), MOCK_PACE (default 1; 3 runs
// three times slower), MOCK_READ_SECONDS (default 0.6: how long a message is only delivered before Hench starts on it),
// PORT.
// It keeps its certificate and state in tools/.mock-mac/ (gitignored). Type "help" while it runs for commands.
//
// Like the Mac, it is one conversation: a main thread that is always there, and side threads branched from a message
// (`thread.branch`, whose first event is a `branch`). It does one task at a time across threads; a message sent while
// it's busy waits (`queued: true`) and is sent again with its task when its turn comes, together with any other message
// waiting in the same thread. Most replies are only words. "Email Sam…", "order…" and "clean up/delete…" work in Mail,
// Safari and Finder (with an approval each; the order retries one step); the weather or "look up…" searches the web;
// "remember…" saves to memory; "check my GitHub notifications" asks them to sign in from the iPhone, then for a code
// (a password "wrong" or the code 000000 doesn't work). "Set a timer for 10 minutes", "wake me at 7:30", "where am I?" and "directions to the
// Ferry Building" ask the iPhone (docs/hench-device.md), as quiet steps. Only work in the apps is in `tasks.list`.

import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import https from 'node:https';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

import { WebSocketServer } from 'ws';

const here = path.dirname(fileURLToPath(import.meta.url));
const stateDir = path.join(here, '.mock-mac');
const framesDir = path.join(here, 'frames');
const statePath = path.join(stateDir, 'state.json');
const certPath = path.join(stateDir, 'cert.pem');
const keyPath = path.join(stateDir, 'key.pem');

const MAC_NAME = process.env.MOCK_MAC_NAME || 'MacBook Pro';
const APPROVAL_MS = Number(process.env.APPROVAL_SECONDS || 300) * 1000;
/** Slows every run down (MOCK_PACE=3 is three times slower), to watch or screenshot it. */
const PACE = Math.max(0.1, Number(process.env.MOCK_PACE || 1));
/** How long a message is delivered before Hench starts on it (its task begins): "Delivered", then "Read" on the phone. */
const READ_MS = Number(process.env.MOCK_READ_SECONDS ?? 0.6) * 1000 * PACE;
const PAIRING_MS = 5 * 60 * 1000;
const AUTH_TIMEOUT_MS = 10_000;
const PROTOCOL = 1;
const withLan = process.argv.includes('--lan');

// MARK: Certificate

fs.mkdirSync(stateDir, { recursive: true });
if (!fs.existsSync(certPath) || !fs.existsSync(keyPath)) {
  console.log('Making a self-signed ECDSA P-256 certificate…');
  execFileSync('openssl', ['ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', keyPath], { stdio: 'inherit' });
  execFileSync(
    'openssl',
    ['req', '-new', '-x509', '-sha256', '-key', keyPath, '-out', certPath, '-days', '3650', '-subj', '/CN=Hench Link'],
    { stdio: 'inherit' },
  );
  fs.chmodSync(keyPath, 0o600);
}
const certPem = fs.readFileSync(certPath);
const keyPem = fs.readFileSync(keyPath);
/** SHA-256 of the certificate's DER, base64url without padding. */
const fingerprint = crypto.createHash('sha256').update(new crypto.X509Certificate(certPem).raw).digest('base64url');

// MARK: State

const STATE_VERSION = 2;
const MAIN = 'main';

const blank = () => ({ version: STATE_VERSION, mac_id: crypto.randomUUID().toUpperCase(), devices: {}, threads: {} });
let state = blank();
try {
  const saved = JSON.parse(fs.readFileSync(statePath, 'utf8'));
  // Threads from before the conversation (version 1) don't fit it: keep the Mac and its paired devices, start talking anew.
  state = saved.version === STATE_VERSION ? { ...blank(), ...saved } : { ...blank(), mac_id: saved.mac_id ?? blank().mac_id, devices: saved.devices ?? {} };
} catch {}
if (!state.threads[MAIN]) {
  const now = Date.now();
  state.threads[MAIN] = { id: MAIN, title: 'Hench', kind: 'main', created_at: now, updated_at: now, status: 'idle', preview: '', events: [], seq: 0 };
}
// A restart ends whatever was running. Messages that were waiting still wait (below, `queue`).
for (const thread of Object.values(state.threads)) {
  for (const event of thread.events) {
    if (event.kind === 'task' && event.status === 'running') {
      Object.assign(event, { status: 'stopped', ended_at: Date.now(), error: 'Hench quit while it was running.' });
    }
    if (event.kind === 'step' && event.status === 'running') Object.assign(event, { status: 'failed', error: 'Stopped.' });
    if (event.kind === 'memory' && event.status === 'running') event.status = 'failed';
    if (event.kind === 'approval' && event.status === 'pending') event.status = 'expired';
    if (event.kind === 'sign_in' && (event.status === 'pending' || event.status === 'signing_in')) event.status = 'cancelled';
    if (event.kind === 'assistant') event.streaming = false;
  }
  if (thread.status === 'running') thread.status = 'idle';
}

let saveTimer = null;
function save() {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => {
    const copy = structuredClone(state);
    for (const thread of Object.values(copy.threads)) {
      for (const event of thread.events) delete event.image;
    }
    fs.writeFileSync(statePath, JSON.stringify(copy, null, 2));
  }, 200);
}

save(); // keeps the Mac id from the first run on

/** Messages waiting for Hench to be free, oldest first: `{ threadId, eventId }`. */
const queue = Object.values(state.threads)
  .flatMap((thread) => thread.events.filter((event) => event.kind === 'user' && event.queued).map((event) => ({ threadId: thread.id, eventId: event.id, at: event.at })))
  .sort((a, b) => a.at - b.at)
  .map(({ threadId, eventId }) => ({ threadId, eventId }));

const status = {
  mac: { id: state.mac_id, name: MAC_NAME },
  version: '1.0.0 (mock)',
  permissions: { accessibility: true, screen_recording: true, input_monitoring: true },
  planner: { kind: 'claude_code', available: true, signed_in: true, model: 'claude-opus-5-5' },
  busy: false,
  queued: queue.length,
};

function statusSnapshot() {
  return structuredClone(status);
}

function setStatus(patch) {
  Object.assign(status, patch);
  if (!status.busy) delete status.running_task;
  broadcast({ type: 'status', status: statusSnapshot() });
}

// MARK: Pairing codes

let pairing = null;
function newPairingCode() {
  pairing = { code: crypto.randomBytes(16).toString('base64url'), expires: Date.now() + PAIRING_MS, used: false };
  return pairing;
}

function lanAddresses() {
  const addresses = [];
  for (const entries of Object.values(os.networkInterfaces())) {
    for (const entry of entries ?? []) {
      if (entry.family === 'IPv4' && !entry.internal) addresses.push(entry.address);
    }
  }
  const tailscale = addresses.filter((a) => /^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\./.test(a));
  return [...addresses.filter((a) => !tailscale.includes(a)), ...tailscale];
}

function pairingLink() {
  const hosts = withLan ? [`${os.hostname().replace(/\.local$/, '')}.local`, ...lanAddresses(), '127.0.0.1'] : ['127.0.0.1'];
  const params = [
    ['v', '1'],
    ['id', state.mac_id],
    ['n', MAC_NAME],
    ['h', hosts.map(encodeURIComponent).join(',')],
    ['p', String(port)],
    ['fp', fingerprint],
    ['c', pairing.code],
  ];
  return `hench://pair?${params.map(([k, v]) => `${k}=${k === 'h' ? v : encodeURIComponent(v)}`).join('&')}`;
}

function printPairing() {
  newPairingCode();
  const link = pairingLink();
  console.log(`
  Pairing code  ${pairing.code}  (valid 5 minutes, one use)
  Link          ${link}

  Pair the booted simulator:
    xcrun simctl openurl booted "${link}"
`);
}

// MARK: Server

const sha256 = (text) => crypto.createHash('sha256').update(text).digest('hex');
const id = (prefix) => `${prefix}_${crypto.randomBytes(6).toString('base64url')}`;

/** Every connection: { ws, address, device, watch } */
const connections = new Set();
const failures = new Map(); // address -> [times]
const blocked = new Map(); // address -> until

function noteFailure(address) {
  const now = Date.now();
  const recent = (failures.get(address) ?? []).filter((t) => now - t < 60_000);
  recent.push(now);
  failures.set(address, recent);
  if (recent.length >= 5) {
    blocked.set(address, now + 60_000);
    console.log(`  ${address} blocked for a minute after 5 failed attempts`);
  }
}

function send(conn, message) {
  if (conn.ws.readyState === 1) conn.ws.send(JSON.stringify(message));
}

function broadcast(message) {
  for (const conn of connections) if (conn.device) send(conn, message);
}

function ok(conn, requestId, data = {}) {
  send(conn, { type: 'result', id: requestId, ok: true, data });
}

function fail(conn, requestId, code, message) {
  send(conn, { type: 'result', id: requestId, ok: false, error: { code, message } });
}

const server = https.createServer({ cert: certPem, key: keyPem, minVersion: 'TLSv1.2' });
const wss = new WebSocketServer({ server, path: '/v1', maxPayload: 16 * 1024 * 1024 });
// `ws` re-emits the server's errors; `listen()` below handles them (a taken port moves to the next one).
wss.on('error', () => {});

wss.on('connection', (ws, request) => {
  const address = request.socket.remoteAddress ?? '?';
  if ((blocked.get(address) ?? 0) > Date.now()) {
    ws.close(1008, 'unauthorized');
    return;
  }
  const conn = { ws, address, device: null, watch: undefined };
  connections.add(conn);
  const authTimer = setTimeout(() => {
    if (!conn.device) ws.close(1008, 'unauthorized');
  }, AUTH_TIMEOUT_MS);

  ws.on('message', (raw, isBinary) => {
    let message;
    try {
      if (isBinary) throw new Error('binary');
      message = JSON.parse(String(raw));
    } catch {
      if (!conn.device) return ws.close(1008, 'unauthorized');
      return;
    }
    if (!conn.device) {
      clearTimeout(authTimer);
      return authenticate(conn, message);
    }
    handle(conn, message).catch((error) => fail(conn, message.id, 'internal', String(error?.message ?? error)));
  });
  ws.on('close', () => {
    clearTimeout(authTimer);
    connections.delete(conn);
    if (conn.device) console.log(`  ${conn.device.name} disconnected`);
  });
});

function authenticate(conn, message) {
  const refuse = (code, text) => {
    console.log(`  Refused ${message.type ?? 'a message'} from ${conn.address}: ${code}`);
    noteFailure(conn.address);
    fail(conn, message.id, code, text);
    setTimeout(() => conn.ws.close(1008, 'unauthorized'), 50);
  };
  if (message.type === 'pair') {
    if (!pairing || pairing.code !== message.code) {
      return refuse('unauthorized', 'That pairing code isn’t right.');
    }
    if (pairing.used || Date.now() > pairing.expires) {
      return refuse('pairing_expired', 'This pairing code has expired. Show a new one in Hench on the computer.');
    }
    const device = message.device ?? {};
    if (!device.id) return refuse('invalid_request', 'The pair request has no device.');
    pairing.used = true;
    const token = crypto.randomBytes(32).toString('base64url');
    state.devices[device.id] = { ...device, token_sha256: sha256(token), paired_at: Date.now() };
    save();
    conn.device = state.devices[device.id];
    console.log(`  Paired with ${device.name} (${device.model}, ${device.os})`);
    ok(conn, message.id, { device_token: token, mac: status.mac, protocol: PROTOCOL });
    return;
  }
  if (message.type === 'hello') {
    const device = state.devices[message.device_id];
    if (!device || typeof message.token !== 'string' || device.token_sha256 !== sha256(message.token)) {
      return refuse('unauthorized', 'This iPhone isn’t paired with this Mac.');
    }
    conn.device = device;
    device.last_seen = Date.now();
    save();
    console.log(`  ${device.name} connected`);
    ok(conn, message.id, { mac: status.mac, protocol: PROTOCOL });
    return;
  }
  refuse('unauthorized', 'Pair or say hello first.');
}

// MARK: Threads

function summary(thread) {
  const { events, seq, ...rest } = thread;
  return rest;
}

function emit(thread, event) {
  thread.seq += 1;
  const stored = { ...event, seq: thread.seq, at: event.at ?? Date.now() };
  const index = thread.events.findIndex((existing) => existing.id === stored.id);
  if (index >= 0) thread.events[index] = stored;
  else thread.events.push(stored);
  thread.updated_at = Date.now();
  if (stored.kind === 'user' || stored.kind === 'assistant' || stored.kind === 'branch') thread.preview = stored.text;
  if (stored.kind === 'task') {
    thread.status = stored.status === 'running' ? 'running' : stored.status === 'failed' ? 'failed' : 'idle';
  }
  broadcast({ type: 'event', thread_id: thread.id, event: stored });
  save();
  return stored;
}

function update(thread, eventId, patch) {
  const existing = thread.events.find((event) => event.id === eventId);
  return emit(thread, { ...existing, ...patch, at: existing.at });
}

function titleFor(text) {
  const firstLine = text.trim().split(/[\n.!?]/)[0].trim() || text.trim();
  const title = firstLine.length > 44 ? `${firstLine.slice(0, 43).trimEnd()}…` : firstLine;
  return title.charAt(0).toUpperCase() + title.slice(1);
}

/** The main thread first, then side threads, newest first. */
function threadList(limit) {
  const side = Object.values(state.threads)
    .filter((thread) => thread.id !== MAIN)
    .sort((a, b) => b.updated_at - a.updated_at);
  return [state.threads[MAIN], ...side].slice(0, limit).map(summary);
}

const WEB_TOOLS = ['web_search', 'web_fetch', 'WebSearch', 'WebFetch'];

/** Work on the Mac, across threads, newest first: tasks with at least one step that isn't on the web. */
function taskList(limit) {
  const tasks = [];
  for (const thread of Object.values(state.threads)) {
    const byTask = new Map();
    for (const event of thread.events) {
      if (!event.task_id) continue;
      let entry = byTask.get(event.task_id);
      if (!entry) byTask.set(event.task_id, (entry = { task: null, steps: [], asked: null }));
      if (event.kind === 'task') entry.task = event;
      if (event.kind === 'step' && !WEB_TOOLS.includes(event.tool)) entry.steps.push(event);
      if (event.kind === 'user' && !entry.asked) entry.asked = event;
    }
    for (const [taskId, { task, steps, asked }] of byTask) {
      if (!task || steps.length === 0) continue;
      const apps = [];
      for (const step of steps) if (step.app?.name && !apps.includes(step.app.name)) apps.push(step.app.name);
      tasks.push({
        task_id: taskId,
        thread_id: thread.id,
        title: asked?.text ?? '',
        status: task.status,
        started_at: task.started_at,
        ...(task.ended_at ? { ended_at: task.ended_at } : {}),
        step_count: steps.length,
        apps,
      });
    }
  }
  return tasks.sort((a, b) => b.started_at - a.started_at).slice(0, limit);
}

// MARK: Requests

async function handle(conn, message) {
  const rid = message.id;
  switch (message.type) {
    case 'action.result':
      return answered(conn, message);
    case 'ping':
      return ok(conn, rid, { at: Date.now() });
    case 'device.unpair': {
      const id = conn.device.id;
      delete state.devices[id];
      save();
      ok(conn, rid, {});
      setTimeout(() => conn.ws.close(1000, 'unpaired'), 500);
      console.log(`  ${conn.device.name} unpaired itself`);
      return;
    }
    case 'status':
      return ok(conn, rid, statusSnapshot());
    case 'message.send':
      return sendMessage(conn, message);
    case 'threads.list':
      return ok(conn, rid, { threads: threadList(Number(message.limit ?? 50)) });
    case 'thread.get': {
      const thread = state.threads[message.thread_id];
      if (!thread) return fail(conn, rid, 'not_found', 'That thread no longer exists.');
      return ok(conn, rid, { ...summary(thread), events: thread.events });
    }
    case 'thread.branch':
      return branch(conn, message);
    case 'thread.delete': {
      const thread = state.threads[message.thread_id];
      if (!thread) return fail(conn, rid, 'not_found', 'That thread no longer exists.');
      if (thread.id === MAIN) return fail(conn, rid, 'invalid_request', 'The main chat can’t be deleted.');
      if (thread.status === 'running') return fail(conn, rid, 'busy', 'Stop what Hench is doing there first.');
      for (let index = queue.length - 1; index >= 0; index -= 1) if (queue[index].threadId === thread.id) queue.splice(index, 1);
      delete state.threads[message.thread_id];
      save();
      setStatus({ queued: queue.length });
      return ok(conn, rid);
    }
    case 'tasks.list':
      return ok(conn, rid, { tasks: taskList(Number(message.limit ?? 50)) });
    case 'task.stop': {
      if (!running || running.taskId !== message.task_id) {
        return fail(conn, rid, 'not_found', 'That isn’t running.');
      }
      console.log(`  ${conn.device.name}: stop ${message.task_id}`);
      running.stop();
      return ok(conn, rid);
    }
    case 'sign_in.respond':
    case 'sign_in.cancel': {
      const signIn = signIns.get(message.sign_in_id);
      if (!signIn) return fail(conn, rid, 'not_found', 'This sign-in is over.');
      if (message.type === 'sign_in.cancel') {
        signIn.resolve({ cancelled: true });
        console.log(`  ${conn.device.name}: cancelled signing in to ${signIn.site}`);
        return ok(conn, rid);
      }
      if (message.attempt !== signIn.attempt || signIn.busy) return fail(conn, rid, 'not_found', 'This was already sent.');
      const missing = signIn.fields.filter((field) => !message[field]);
      if (missing.length > 0) return fail(conn, rid, 'invalid_request', `Fill in ${missing.join(' and ')} first.`);
      // Only whether it was right: what they entered is never printed or kept.
      signIn.resolve({ right: message.password !== 'wrong' && message.code !== '000000' });
      console.log(`  ${conn.device.name}: sent a sign-in to ${signIn.site}`);
      return ok(conn, rid);
    }
    case 'approval.respond': {
      const approval = approvals.get(message.approval_id);
      if (!approval) return fail(conn, rid, 'not_found', 'That was already answered, or it expired.');
      if (message.decision !== 'approve' && message.decision !== 'deny') {
        return fail(conn, rid, 'invalid_request', 'The decision must be approve or deny.');
      }
      approval.resolve(message.decision === 'approve' ? 'approved' : 'denied');
      console.log(`  ${conn.device.name}: ${message.decision} ${message.approval_id}`);
      return ok(conn, rid);
    }
    case 'live.watch':
      conn.watch = message.task_id ?? '*';
      ok(conn, rid);
      if (running && (conn.watch === '*' || conn.watch === running.taskId) && running.frame) {
        sendFrame(conn, running);
      }
      return;
    case 'live.unwatch':
      conn.watch = undefined;
      return ok(conn, rid);
    default:
      return fail(conn, rid, 'invalid_request', `Unknown request “${message.type}”.`);
  }
}

// MARK: Asking the iPhone (docs/hench-device.md)

/** Actions sent to a phone, waiting for its `action.result`. */
const asked = new Map();
/** The Mac waits this long for the phone's answer. */
const ACTION_WAIT_MS = 20_000;

/** Asks the iPhone the person texted from most recently to do something; resolves with its `action.result`. */
function askPhone(name, args) {
  const conn = [...connections].reverse().find((candidate) => candidate.device && candidate.ws.readyState === 1);
  if (!conn) {
    return Promise.resolve({
      ok: false,
      error: { code: 'unavailable', message: 'Their iPhone isn’t reachable right now; it may be locked with Hench closed.' },
    });
  }
  const actionId = crypto.randomUUID();
  return new Promise((resolve) => {
    const timer = setTimeout(() => {
      asked.delete(actionId);
      resolve({ ok: false, error: { code: 'timeout', message: 'Their iPhone didn’t answer in time.' } });
    }, ACTION_WAIT_MS);
    asked.set(actionId, (result) => {
      clearTimeout(timer);
      resolve(result);
    });
    send(conn, { type: 'action', id: actionId, name, args });
    console.log(`  Asked ${conn.device.name}: ${name} ${JSON.stringify(args)}`);
  });
}

function answered(conn, message) {
  const resolve = asked.get(message.id);
  console.log(`  ${conn.device.name} answered: ${JSON.stringify(message.ok ? message.data : message.error)}`);
  if (!resolve) return fail(conn, message.id, 'not_found', 'Hench no longer waits for that.');
  asked.delete(message.id);
  ok(conn, message.id, {});
  resolve(message);
}

/** The next time it's `hour`:`minute` here, as the Mac sends an alarm's `at`: local `yyyy-MM-ddTHH:mm:ss`. */
function nextLocal(hour, minute) {
  const when = new Date();
  when.setHours(hour, minute, 0, 0);
  if (when <= new Date()) when.setDate(when.getDate() + 1);
  const pad = (value) => String(value).padStart(2, '0');
  return `${when.getFullYear()}-${pad(when.getMonth() + 1)}-${pad(when.getDate())}T${pad(hour)}:${pad(minute)}:00`;
}

/** `message.send`: the message is in the thread at once; it's answered now, or waits its turn. */
function sendMessage(conn, message) {
  const text = typeof message.text === 'string' ? message.text.trim() : '';
  if (!text) return fail(conn, message.id, 'invalid_request', 'Say something.');
  const thread = state.threads[message.thread_id ?? MAIN];
  if (!thread) return fail(conn, message.id, 'not_found', 'That thread no longer exists.');
  if (!status.planner.available || !status.planner.signed_in) {
    return fail(conn, message.id, 'planner_unavailable', status.planner.detail ?? 'Claude Code isn’t available on this Mac.');
  }
  if (running || queue.length > 0) {
    const event = emit(thread, { id: id('ev'), kind: 'user', text, queued: true });
    queue.push({ threadId: thread.id, eventId: event.id });
    setStatus({ queued: queue.length });
    console.log(`  Queued in ${thread.id}: “${text}”`);
    return ok(conn, message.id, { thread_id: thread.id, event_id: event.id });
  }
  const taskId = id('tk');
  const event = emit(thread, { id: id('ev'), kind: 'user', text, task_id: taskId });
  ok(conn, message.id, { thread_id: thread.id, event_id: event.id, task_id: taskId });
  void run(thread, taskId, [text]);
}

/** Starts the next task: the oldest waiting message, with every other message waiting in its thread. */
function startNext() {
  if (running || queue.length === 0) return;
  const threadId = queue[0].threadId;
  const thread = state.threads[threadId];
  const mine = queue.filter((entry) => entry.threadId === threadId);
  for (const entry of mine) queue.splice(queue.indexOf(entry), 1);
  setStatus({ queued: queue.length });
  if (!thread) return startNext();
  const taskId = id('tk');
  const texts = [];
  for (const entry of mine) {
    const event = thread.events.find((existing) => existing.id === entry.eventId);
    if (!event) continue;
    update(thread, event.id, { queued: false, task_id: taskId });
    texts.push(event.text);
  }
  if (texts.length === 0) return startNext();
  void run(thread, taskId, texts);
}

/** `thread.branch`: a side thread from one message, which it carries as its first event. */
function branch(conn, message) {
  const parent = state.threads[message.thread_id];
  if (!parent) return fail(conn, message.id, 'not_found', 'That thread no longer exists.');
  const from = parent.events.find((event) => event.id === message.event_id);
  if (!from || (from.kind !== 'user' && from.kind !== 'assistant')) {
    return fail(conn, message.id, 'invalid_request', 'A thread starts from something you or Hench said.');
  }
  if (from.kind === 'assistant' && from.streaming) {
    return fail(conn, message.id, 'invalid_request', 'Wait for Hench to finish that message.');
  }
  const now = Date.now();
  const thread = {
    id: id('th'),
    title: titleFor(from.text),
    kind: 'side',
    parent: { thread_id: parent.id, event_id: from.id },
    created_at: now,
    updated_at: now,
    status: 'idle',
    preview: from.text,
    events: [],
    seq: 0,
  };
  state.threads[thread.id] = thread;
  emit(thread, {
    id: id('ev'),
    kind: 'branch',
    from: { thread_id: parent.id, event_id: from.id },
    role: from.kind === 'user' ? 'user' : 'assistant',
    text: from.text,
  });
  console.log(`  New thread ${thread.id} from ${parent.id}/${from.id}`);
  return ok(conn, message.id, { thread: summary(thread) });
}

// MARK: Tasks

let running = null; // { taskId, thread, stopped, stop(), frame, frameSeq, sleepers }
const approvals = new Map(); // approval_id -> { resolve }
const signIns = new Map(); // sign_in_id -> { site, fields, attempt, busy, resolve }

class Stopped extends Error {}
/** The task can't go on: it ends `failed` with this message. */
class Failure extends Error {}

/** Answers one or more messages of a thread, as one task. */
async function run(thread, taskId, texts) {
  const text = texts.join('\n');
  const task = { id: id('ev'), kind: 'task', task_id: taskId, status: 'running', started_at: Date.now() };
  const ctx = {
    taskId,
    thread,
    stopped: false,
    frame: null,
    frameSeq: 0,
    sleepers: new Set(),
    stop() {
      this.stopped = true;
      for (const wake of this.sleepers) wake();
    },
  };
  running = ctx;
  setStatus({ busy: true, running_task: { task_id: taskId, thread_id: thread.id } });
  // Hench starts on it a moment after it arrives: until then the message is only delivered.
  if (READ_MS > 0) await new Promise((resolve) => setTimeout(resolve, READ_MS));
  task.started_at = Date.now();
  emit(thread, task);
  console.log(`  Task ${taskId} in ${thread.id}: “${texts.join(' / ')}”`);

  const sleep = (ms) =>
    new Promise((resolve, reject) => {
      if (ctx.stopped) return reject(new Stopped());
      const wake = () => {
        clearTimeout(timer);
        ctx.sleepers.delete(wake);
        if (ctx.stopped) reject(new Stopped());
        else resolve();
      };
      const timer = setTimeout(wake, ms * PACE);
      ctx.sleepers.add(wake);
    });

  let currentStep = null;
  let onMac = false;
  const touchMac = () => {
    // Notices about the Mac come only once a task first works there, never for words.
    if (onMac) return;
    onMac = true;
    if (!status.permissions.accessibility) {
      emit(thread, {
        id: id('ev'),
        kind: 'notice',
        task_id: taskId,
        level: 'error',
        text: 'Hench needs Accessibility on this Mac to work in your apps.',
        action: { kind: 'open_settings_on_mac', pane: 'accessibility' },
      });
      throw new Failure('Hench needs Accessibility on your computer to do that.');
    }
    if (!status.permissions.screen_recording) {
      emit(thread, {
        id: id('ev'),
        kind: 'notice',
        task_id: taskId,
        level: 'warning',
        text: 'Hench can’t show you the window it’s working in until Screen Recording is allowed on the computer.',
        action: { kind: 'open_settings_on_mac', pane: 'screen_recording' },
      });
    }
  };
  const api = {
    sleep,
    /** Hench thinking before it writes: the phone shows it typing. */
    think: (ms = 700) => sleep(ms + Math.random() * 400),
    async say(words) {
      const eventId = id('ev');
      const parts = words.split(/(?<=\s)/);
      let sofar = '';
      for (let i = 0; i < parts.length; i += 3) {
        sofar += parts.slice(i, i + 3).join('');
        emit(thread, { id: eventId, kind: 'assistant', task_id: taskId, text: sofar, streaming: i + 3 < parts.length });
        if (i + 3 < parts.length) await sleep(60 + Math.random() * 50);
      }
    },
    /** A card in the conversation (docs/hench-link.md, Cards), as show_card makes one. */
    card(name) {
      const sample = SAMPLE_CARDS[name];
      if (sample) emit(thread, { id: id('ev'), kind: 'card', task_id: taskId, card: sample.card, text: sample.text });
    },
    async step(tool, title, app, { ms = 900, frame, fail: failure, window } = {}) {
      touchMac();
      const began = Date.now();
      const event = { id: id('ev'), kind: 'step', task_id: taskId, tool, title, app: { name: app, bundle_id: bundleIds[app] }, status: 'running' };
      if (window) event.detail = window;
      currentStep = emit(thread, event);
      if (frame) showFrame(ctx, app, window ?? app, frame);
      await sleep(ms);
      if (failure) {
        currentStep = null;
        update(thread, event.id, { status: 'failed', error: failure, elapsed_ms: Date.now() - began });
        return;
      }
      update(thread, event.id, { status: tool === 'observe' ? 'done' : 'changed', elapsed_ms: Date.now() - began });
      currentStep = null;
    },
    /** Searching or reading the web: a step, but not work on the Mac. */
    async web(tool, title, ms = 1200) {
      const began = Date.now();
      const event = emit(thread, { id: id('ev'), kind: 'step', task_id: taskId, tool, title, status: 'running' });
      currentStep = event;
      await sleep(ms);
      update(thread, event.id, { status: 'done', elapsed_ms: Date.now() - began });
      currentStep = null;
    },
    /** Asking the iPhone: a quiet step (the chat doesn't show it), and the phone's answer. */
    async phone(tool, title, args) {
      const began = Date.now();
      const event = emit(thread, { id: id('ev'), kind: 'step', task_id: taskId, tool, title, status: 'running' });
      const result = await askPhone(tool, args);
      update(thread, event.id, {
        status: result.ok ? 'done' : 'failed',
        ...(result.ok ? {} : { error: result.error?.message }),
        elapsed_ms: Date.now() - began,
      });
      return result;
    },
    /** Saving to memory (~/Hench/memory): one `memory` event, running then done. */
    async remember(file, ms = 600) {
      const event = emit(thread, { id: id('ev'), kind: 'memory', task_id: taskId, tool: 'write_file', title: 'Memory updated', detail: file, status: 'running' });
      await sleep(ms);
      update(thread, event.id, { status: 'done' });
    },
    async approve({ title, detail, risks, app, image, step }) {
      touchMac();
      const began = Date.now();
      const stepEvent = emit(thread, { id: id('ev'), kind: 'step', task_id: taskId, tool: 'click', title: step, app: { name: app, bundle_id: bundleIds[app] }, status: 'running' });
      currentStep = stepEvent;
      const approvalId = id('ap');
      const event = emit(thread, {
        id: id('ev'),
        kind: 'approval',
        task_id: taskId,
        approval_id: approvalId,
        title,
        detail,
        risks,
        app: { name: app, bundle_id: bundleIds[app] },
        status: 'pending',
        expires_at: Date.now() + APPROVAL_MS,
        image: fs.readFileSync(path.join(framesDir, `${image}.jpg`)).toString('base64'),
      });
      console.log(`  Waiting for approval ${approvalId}: ${title}`);
      const decision = await new Promise((resolve) => {
        const timer = setTimeout(() => finish('expired'), APPROVAL_MS);
        const wake = () => finish('expired');
        ctx.sleepers.add(wake);
        function finish(result) {
          clearTimeout(timer);
          ctx.sleepers.delete(wake);
          approvals.delete(approvalId);
          resolve(result);
        }
        approvals.set(approvalId, { resolve: finish });
      });
      update(thread, event.id, { status: decision });
      if (decision !== 'approved') {
        update(thread, stepEvent.id, {
          status: 'failed',
          error: decision === 'denied' ? 'You didn’t allow it.' : ctx.stopped ? 'Stopped.' : 'No one answered in time.',
          elapsed_ms: Date.now() - began,
        });
        currentStep = null;
        if (ctx.stopped) throw new Stopped();
        return false;
      }
      await sleep(600);
      update(thread, stepEvent.id, { status: 'changed', elapsed_ms: Date.now() - began });
      currentStep = null;
      return true;
    },
    /**
     * Asks them to sign in to `site` from the iPhone (`request_sign_in`, a step the phone doesn't show, and a `sign_in`
     * card). A password "wrong" or the code 000000 doesn't work, up to 3 tries. Resolves `signed_in`, `sent` (the site
     * asks for more), `failed`, `cancelled` or `expired`.
     */
    async signIn({ site, reason, fields, next = false }) {
      const began = Date.now();
      const title = fields.includes('password') ? `Sign in to ${site}` : `Enter the code for ${site}`;
      const step = emit(thread, { id: id('ev'), kind: 'step', task_id: taskId, tool: 'request_sign_in', title: `Waiting for you to sign in to ${site} on your iPhone`, detail: reason, status: 'running' });
      currentStep = step;
      const signInId = id('si');
      const event = emit(thread, {
        id: `${taskId}-signin-${signInId}`,
        kind: 'sign_in',
        task_id: taskId,
        sign_in_id: signInId,
        site,
        title,
        detail: reason,
        fields,
        attempt: 1,
        status: 'pending',
        expires_at: Date.now() + APPROVAL_MS,
      });
      console.log(`  Waiting for a sign-in to ${site}`);
      const entry = { site, fields, attempt: 1, busy: false, resolve: () => {} };
      signIns.set(signInId, entry);
      const answer = () =>
        new Promise((resolve) => {
          const timer = setTimeout(() => finish({ expired: true }), event.expires_at - Date.now());
          const wake = () => finish({ stopped: true });
          ctx.sleepers.add(wake);
          function finish(result) {
            clearTimeout(timer);
            ctx.sleepers.delete(wake);
            entry.resolve = () => {};
            resolve(result);
          }
          entry.resolve = finish;
        });
      let status = 'failed';
      for (;;) {
        const result = await answer();
        if (result.expired) status = 'expired';
        else if (result.cancelled || result.stopped) status = 'cancelled';
        if (!('right' in result)) break;
        entry.busy = true;
        entry.attempt += 1;
        update(thread, event.id, { status: 'signing_in', attempt: entry.attempt, note: undefined });
        await new Promise((resolve) => setTimeout(resolve, 1200 * PACE));
        entry.busy = false;
        if (result.right) {
          status = next ? 'sent' : 'signed_in';
          break;
        }
        if (entry.attempt > 3) break;
        update(thread, event.id, { status: 'pending', note: 'Didn’t work, try again' });
      }
      signIns.delete(signInId);
      update(thread, event.id, { status });
      const words = { signed_in: `Signed in to ${site}`, sent: `Signed in to ${site}`, failed: `Couldn’t sign in to ${site}`, cancelled: `Didn’t sign in to ${site}`, expired: `No sign-in to ${site} in time` };
      update(thread, step.id, { status: status === 'signed_in' || status === 'sent' ? 'done' : 'failed', title: words[status], elapsed_ms: Date.now() - began });
      currentStep = null;
      if (ctx.stopped) throw new Stopped();
      return status;
    },
    frame: (app, window, name) => showFrame(ctx, app, window, name),
  };

  let outcome = { status: 'done' };
  try {
    outcome = (await pick(text)(api, text, texts)) ?? { status: 'done' };
  } catch (error) {
    if (error instanceof Stopped) {
      if (currentStep) update(thread, currentStep.id, { status: 'failed', error: 'Stopped.' });
      outcome = { status: 'stopped' };
    } else if (error instanceof Failure) {
      outcome = { status: 'failed', error: error.message };
    } else {
      console.error(error);
      outcome = { status: 'failed', error: 'Something went wrong on the computer.' };
    }
    for (const event of thread.events) {
      if (event.task_id === taskId && event.kind === 'assistant' && event.streaming) update(thread, event.id, { streaming: false });
      if (event.task_id === taskId && event.kind === 'memory' && event.status === 'running') update(thread, event.id, { status: 'failed' });
    }
  }
  update(thread, task.id, { ...outcome, ended_at: Date.now() });
  console.log(`  Task ${taskId} ${outcome.status}`);
  running = null;
  setStatus({ busy: false });
  startNext();
}

const bundleIds = { Mail: 'com.apple.mail', Safari: 'com.apple.Safari', Finder: 'com.apple.finder' };

function showFrame(ctx, app, window, name) {
  if (!status.permissions.screen_recording) return;
  ctx.frameSeq += 1;
  ctx.frame = {
    type: 'frame',
    task_id: ctx.taskId,
    app,
    window,
    width: 900,
    height: 600,
    format: 'jpeg',
    data: fs.readFileSync(path.join(framesDir, `${name}.jpg`)).toString('base64'),
    seq: ctx.frameSeq,
    at: Date.now(),
  };
  for (const conn of connections) {
    if (conn.device && (conn.watch === '*' || conn.watch === ctx.taskId)) sendFrame(conn, ctx);
  }
}

function sendFrame(conn, ctx) {
  send(conn, { ...ctx.frame, at: Date.now() });
}

// MARK: Scenarios
//
// Most messages are only words, as with a person. Work on the Mac happens only when a message needs it: an email, an
// order, tidying files. Several messages answered together are read as one.

/** One of each card, as Hench fills them in. */
const SAMPLE_CARDS = {
  flight: {
    card: {
      kind: 'flight', number: 'BA 287', airline: 'British Airways', date: 'Sat 5 Dec', status: 'delayed', delay_minutes: 35,
      from: { code: 'SFO', city: 'San Francisco', time: '7:45 PM', terminal: 'I', gate: 'A9' },
      to: { code: 'LHR', city: 'London', time: '2:10 PM', terminal: '5' },
      duration: '10h 25m', seat: '32K', confirmation: 'XK4P2Q',
    },
    text: 'British Airways BA 287 San Francisco (SFO) → London (LHR). Sat 5 Dec, departs 7:45 PM, arrives 2:10 PM. Delayed.',
  },
  weather: {
    card: {
      kind: 'weather', place: 'San Francisco', now: '64°', condition: 'Foggy', high: '71°', low: '55°', feels_like: '62°',
      hourly: [
        { time: 'Now', temp: '64°', condition: 'Fog' }, { time: '1 PM', temp: '67°', condition: 'Partly cloudy' },
        { time: '2 PM', temp: '70°', condition: 'Sunny' }, { time: '3 PM', temp: '71°', condition: 'Sunny' },
        { time: '4 PM', temp: '69°', condition: 'Partly cloudy' }, { time: '5 PM', temp: '66°', condition: 'Cloudy' },
      ],
    },
    text: 'San Francisco: 64°, foggy. High 71°, low 55°.',
  },
  place: {
    card: {
      kind: 'place', name: 'Zuni Café', category: 'Mediterranean', price: '$$$', distance: '0.8 mi', rating: 4.5, reviews: 3812,
      hours: 'Open until 11 PM', address: '1658 Market St, San Francisco', phone: '+1 415 552 2522', url: 'https://zunicafe.com',
    },
    text: 'Zuni Café. 4.5★, $$$, Open until 11 PM. 1658 Market St, San Francisco',
  },
  event: {
    card: { kind: 'event', title: 'Dinner with Sam', date: 'Sat 6 Dec', time: '7:30 PM', location: 'Zuni Café', address: '1658 Market St' },
    text: 'Dinner with Sam: Sat 6 Dec, 7:30 PM, at Zuni Café.',
  },
};

/** Hench showing a card: what show_card does, with a line after it. */
async function cardScenario(s, text) {
  const t = text.toLowerCase();
  const name = /\bflight\b/.test(t) ? 'flight' : /\b(dinner|restaurant|place|cafe|café)\b/.test(t) ? 'place' : 'event';
  await s.think(400);
  await s.web('web_search', name === 'flight' ? 'Searching the web for “BA 287 status”' : 'Searching the web');
  await s.think(300);
  s.card(name);
  await s.sleep(200);
  await s.say(name === 'flight' ? 'It’s running 35 minutes late. Want me to push your car back?' : 'Here you go.');
}

function pick(text) {
  const t = text.toLowerCase();
  if (/\b(flight|dinner spot|restaurant|my calendar|what's on)\b/.test(t)) return cardScenario;
  if (/\b(github|sign in|log in|login)\b/.test(t)) return signInScenario;
  if (/\b(timer|alarm|wake me|where am i|where i am|directions|navigate|take me to)\b/.test(t)) return phoneScenario;
  if (/\b(buy|order|purchase|checkout)\b/.test(t)) return safariScenario;
  if (/\b(delete|trash|clean|clear out|tidy)\b/.test(t)) return finderScenario;
  if (/\b(e-?mail|write to|reply to|tell)\s+(sam|him|her|them)\b/.test(t)) return mailScenario;
  if (/\b(weather|forecast|look up|search|google|news|who won|score)\b/.test(t)) return webScenario;
  if (/\b(remember|don'?t forget|my name is|call me|i('| a)m allergic|i (like|love|prefer|hate))\b/.test(t)) return memoryScenario;
  return wordsScenario;
}

const oneOf = (options) => options[Math.floor(Math.random() * options.length)];

async function wordsScenario(s, text) {
  const t = text.toLowerCase().trim();
  await s.think();
  if (/^(hi|hey|hello|yo|sup|hiya|good (morning|afternoon|evening))\b/.test(t)) {
    await s.say(oneOf(['Hey! What can I take off your plate?', 'Hi — what’s up?', 'Hey. What do you need?']));
    return;
  }
  if (/\b(thanks|thank you|thx|ty|cheers)\b/.test(t)) {
    await s.say(oneOf(['Anytime.', 'Of course.', 'Happy to.']));
    return;
  }
  if (/\bhow are you\b|\bhow'?s it going\b/.test(t)) {
    await s.say('All good here, and ready when you are.');
    return;
  }
  if (/\b(what can you do|help|who are you)\b/.test(t)) {
    await s.say('Text me like you’d text a friend: questions, plans, things to remember.');
    await s.sleep(400);
    await s.say('When something needs doing (an email, an order, tidying files) I’ll use your computer, in your own apps, and check with you before anything gets sent, bought or deleted.');
    return;
  }
  if (/\b(ok|okay|cool|nice|great|sounds good|got it|perfect)\b/.test(t) && t.length < 24) {
    await s.say(oneOf(['👍', 'Nice.', 'Great.']));
    return;
  }
  await s.say('I’m the mock Hench, so I only know a few tricks.');
  await s.sleep(300);
  await s.say('Try “email Sam that I’m running late”, “order The Overstory”, “clean up my Downloads”, “what’s the weather?” or “remember that Sam is vegetarian”.');
}

async function memoryScenario(s, text) {
  await s.think(500);
  const t = text.toLowerCase();
  const person = /\bsam\b/.test(t) ? 'people/sam.md' : /\bmaya\b/.test(t) ? 'people/maya.md' : 'me.md';
  await s.say(oneOf(['Got it. I’ll remember that.', 'Noted — I’ll keep that in mind.']));
  await s.remember(person);
}

async function webScenario(s, text) {
  await s.think(400);
  const t = text.toLowerCase();
  if (/\b(weather|forecast)\b/.test(t)) {
    await s.say('Let me check.');
    await s.sleep(300);
    await s.web('web_search', 'Searching the web for “San Francisco weather today”');
    await s.web('web_fetch', 'Reading forecast.weather.gov', 900);
    await s.think(300);
    await s.say('64° and foggy in San Francisco right now, clearing to 71° by mid-afternoon. No rain today.');
    return;
  }
  const query = titleFor(text.replace(/^(look up|search( for)?|google)\s+/i, '')).replace(/\?$/, '');
  await s.web('web_search', `Searching the web for “${query}”`);
  await s.think(300);
  await s.say(`I looked up “${query}”, but I’m the mock Hench, so I can only pretend. The real one would tell you what it found.`);
}

/** A site Hench's browser isn't signed in to: they sign in from the phone, then enter the code it asks for. */
async function signInScenario(s) {
  await s.think(400);
  await s.say('Checking GitHub.');
  await s.web('web_open', 'Opening github.com/notifications', 900);
  await s.web('web_read', 'Reading the page', 600);
  const reason = 'To check your GitHub notifications';
  const first = await s.signIn({ site: 'github.com', reason, fields: ['username', 'password'], next: true });
  const second = first === 'sent' ? await s.signIn({ site: 'github.com', reason, fields: ['code'] }) : first;
  if (second !== 'signed_in') {
    await s.say(
      second === 'expired'
        ? 'You didn’t get to sign in to GitHub, so I stopped there. Ask me again when you have a sec.'
        : 'Okay, I didn’t sign in to GitHub.',
    );
    return { status: 'done', summary: 'Didn’t sign in to GitHub' };
  }
  await s.web('web_read', 'Reading your notifications', 900);
  await s.think(300);
  await s.say('You have 3: Priya asked for your review on “Fix sync on wake”, CI failed on main, and Sam mentioned you in #412.');
  return { status: 'done', summary: 'Checked GitHub notifications' };
}

/** What only the iPhone can do: a timer or an alarm, where they are, directions in Maps. */
async function phoneScenario(s, text) {
  const t = text.toLowerCase();
  await s.think(400);
  const tell = async (result, done) => {
    await s.say(result.ok ? done(result.data) : `I couldn’t: ${result.error.message}`);
  };
  const minutes = /(\d+)\s*(min|minute)/.exec(t);
  const seconds = /(\d+)\s*(s|sec|second)/.exec(t);
  const hours = /(\d+)\s*(h|hr|hour)/.exec(t);
  if (/\btimer\b/.test(t)) {
    const total = (hours ? Number(hours[1]) * 3600 : 0) + (minutes ? Number(minutes[1]) * 60 : 0) + (seconds ? Number(seconds[1]) : 0);
    const length = total || 600;
    const label = /\bfor (the )?(pasta|eggs|tea|laundry|oven)\b/.exec(t)?.[2];
    const result = await s.phone('iphone_timer', 'Setting a timer', { action: 'set', seconds: length, ...(label ? { label: label[0].toUpperCase() + label.slice(1) } : {}) });
    await tell(result, () => `Timer set, ${length >= 60 ? `${Math.round(length / 60)} minutes` : `${length} seconds`}.`);
    return;
  }
  if (/\b(alarm|wake me)\b/.test(t)) {
    const time = /(\d{1,2})(?::(\d{2}))?\s*(am|pm)?/.exec(t);
    let hour = time ? Number(time[1]) : 7;
    const minute = time?.[2] ? Number(time[2]) : 0;
    if (time?.[3] === 'pm' && hour < 12) hour += 12;
    if (time?.[3] === 'am' && hour === 12) hour = 0;
    const repeats = /\bweekdays\b/.test(t) ? [2, 3, 4, 5, 6] : undefined;
    const at = nextLocal(hour, minute);
    const result = await s.phone('iphone_alarm', 'Setting an alarm', { action: 'set', at, ...(repeats ? { repeats } : {}) });
    await tell(result, () => `Alarm set for ${at.slice(11, 16)}${repeats ? ' on weekdays' : ''}.`);
    return;
  }
  if (/\bwhere (am i|i am)\b/.test(t)) {
    const result = await s.phone('iphone_location', 'Finding where you are', {});
    await tell(result, (data) => (data.place ? `You’re around ${data.place}.` : `You’re at ${data.latitude.toFixed(4)}, ${data.longitude.toFixed(4)}.`));
    return;
  }
  const place = /\b(?:directions to|navigate to|take me to)\s+(.+?)[.?!]*$/.exec(text)?.[1] ?? 'the Ferry Building';
  const result = await s.phone('iphone_open', 'Opening Maps', { url: `maps://?daddr=${encodeURIComponent(place)}` });
  await tell(result, () => `Opened directions to ${place} in Maps.`);
}

async function mailScenario(s) {
  await s.think();
  await s.say('On it — I’ll email Sam from Mail that you’re running about 15 minutes late.');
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
  await s.say('Sent. Sam knows you’re about 15 minutes late and can order without you.');
  return { status: 'done', summary: 'Emailed Sam Rivera' };
}

async function safariScenario(s) {
  await s.think();
  await s.say('I’ll order the paperback of The Overstory from Harbor Books.');
  await s.sleep(500);
  await s.step('open_app', 'Opening Safari', 'Safari', { frame: 'safari-1-product', window: 'The Overstory – Harbor Books', ms: 1200 });
  await s.step('observe', 'Reading Safari’s page', 'Safari', { ms: 1000, window: 'The Overstory – Harbor Books' });
  await s.step('click', 'Clicking “Add to Cart”', 'Safari', {
    frame: 'safari-2-add',
    window: 'The Overstory – Harbor Books',
    ms: 900,
    fail: 'The button wasn’t ready yet; the page was still loading.',
  });
  await s.step('observe', 'Looking at Safari', 'Safari', { ms: 800, window: 'The Overstory – Harbor Books' });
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
  await s.say('Ordered. It arrives Tuesday; the total was $22.98.');
  return { status: 'done', summary: 'Ordered The Overstory' };
}

async function finderScenario(s) {
  await s.think();
  await s.say('I’ll move the old installers in Downloads, and a stray screenshot, to the Trash.');
  await s.sleep(500);
  await s.step('open_app', 'Opening Finder', 'Finder', { frame: 'finder-1-list', window: 'Downloads', ms: 1000 });
  await s.step('observe', 'Looking at Finder', 'Finder', { ms: 900, window: 'Downloads' });
  await s.step('click', 'Selecting 3 items', 'Finder', { frame: 'finder-2-selected', window: 'Downloads', ms: 1200 });
  const allowed = await s.approve({
    step: 'Running File › Move to Trash',
    title: 'Delete in Finder?',
    detail: 'Moves 3 items in “Downloads” to the Trash',
    risks: ['delete'],
    app: 'Finder',
    image: 'finder-2-selected-small',
  });
  if (!allowed) {
    await s.say('I left everything where it was.');
    return { status: 'stopped', summary: 'Didn’t move anything' };
  }
  s.frame('Finder', 'Downloads', 'finder-3-done');
  await s.say('Done: two installers and a screenshot are in the Trash, if you want them back.');
  return { status: 'done', summary: 'Moved 3 items to the Trash' };
}

/** Hench texting first (the `say` command): a task in the main thread that is only words. */
async function texting(words) {
  if (running) return console.log('  Busy; try again when Hench is free.');
  const thread = state.threads[MAIN];
  const taskId = id('tk');
  running = { taskId, thread, stopped: false, sleepers: new Set(), stop() {} };
  setStatus({ busy: true, running_task: { task_id: taskId, thread_id: MAIN } });
  const task = emit(thread, { id: id('ev'), kind: 'task', task_id: taskId, status: 'running', started_at: Date.now() });
  emit(thread, { id: id('ev'), kind: 'assistant', task_id: taskId, text: words, streaming: false });
  update(thread, task.id, { status: 'done', ended_at: Date.now() });
  running = null;
  setStatus({ busy: false });
  startNext();
}

// MARK: Console

function help() {
  console.log(`
  Commands:
    code           make a new pairing code and print its link
    say <words>    Hench texts first, in the main chat
    card [kind]    Hench shows a card: flight, weather, place, event, or all
    action <name> [json]  ask the iPhone to do something, e.g. action iphone_timer {"seconds":60}
    planner        make the planner unavailable / available
    perm <name>    toggle a permission: accessibility, screen_recording, input_monitoring
    kick           close every connection (the app should reconnect)
    revoke         forget every paired device and close their connections
    devices        list paired devices
    quit
`);
}

readline.createInterface({ input: process.stdin }).on('line', (line) => {
  const [command, ...rest] = line.trim().split(/\s+/);
  const arg = rest[0];
  switch (command) {
    case 'code':
      printPairing();
      break;
    case 'say':
      if (rest.length) void texting(rest.join(' '));
      break;
    case 'card': {
      // Hench shows cards in the main chat: card flight|weather|place|event, or all.
      const names = !arg || arg === 'all' ? Object.keys(SAMPLE_CARDS) : [arg];
      const thread = state.threads[MAIN];
      for (const name of names) {
        const sample = SAMPLE_CARDS[name];
        if (!sample) return console.log('  card flight|weather|place|event|all');
        emit(thread, { id: id('ev'), kind: 'card', card: sample.card, text: sample.text });
      }
      break;
    }
    case 'action': {
      if (!arg) return console.log('  action iphone_timer|iphone_alarm|iphone_location|iphone_open [json args]');
      let args = {};
      try {
        args = rest.length > 1 ? JSON.parse(rest.slice(1).join(' ')) : {};
      } catch {
        return console.log('  The arguments are JSON, e.g. {"action":"set","seconds":60}');
      }
      void askPhone(arg, args).then((result) => console.log(`  → ${JSON.stringify(result.ok ? result.data : result.error)}`));
      break;
    }
    case 'planner': {
      const available = !status.planner.available;
      setStatus({
        planner: available
          ? { kind: 'claude_code', available: true, signed_in: true, model: 'claude-opus-5-5' }
          : {
              kind: 'claude_code',
              available: false,
              signed_in: false,
              model: 'claude-opus-5-5',
              detail: 'Claude Code is signed out on this Mac. Run “claude” in Terminal to sign in.',
            },
      });
      console.log(`  Planner ${available ? 'available' : 'unavailable'}`);
      break;
    }
    case 'perm': {
      if (!(arg in status.permissions)) return console.log('  perm accessibility|screen_recording|input_monitoring');
      setStatus({ permissions: { ...status.permissions, [arg]: !status.permissions[arg] } });
      console.log(`  ${arg}: ${status.permissions[arg]}`);
      break;
    }
    case 'kick':
      for (const conn of connections) conn.ws.terminate();
      console.log('  Closed every connection');
      break;
    case 'revoke':
      state.devices = {};
      save();
      for (const conn of connections) if (conn.device) conn.ws.close(1008, 'unauthorized');
      console.log('  Forgot every device');
      break;
    case 'devices':
      for (const device of Object.values(state.devices)) console.log(`  ${device.name} · ${device.model} · ${device.os}`);
      break;
    case 'quit':
    case 'exit':
      process.exit(0);
      break;
    case '':
      break;
    default:
      help();
  }
});

// Messages that were waiting when the mock last stopped are answered once it's up.
setTimeout(startNext, 1500);

// MARK: Listen

let port = Number(process.env.PORT || 47800);
server.on('error', (error) => {
  if (error.code === 'EADDRINUSE' && port < 47809 && !process.env.PORT) {
    port += 1;
    server.listen(port, '0.0.0.0');
  } else {
    console.error(error.message);
    process.exit(1);
  }
});
server.once('listening', () => {
  console.log(`
  Hench mock Mac · ${MAC_NAME}
  Listening     wss://0.0.0.0:${port}/v1
  Fingerprint   ${fingerprint}`);
  printPairing();
  console.log('  Type “help” for commands.\n');
});
server.listen(port, '0.0.0.0');
