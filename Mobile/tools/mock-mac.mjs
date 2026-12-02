#!/usr/bin/env node
// A stand-in for Aero.app's Link server (docs/aero-link.md), for building the iPhone app without the real Mac side.
//
//   npm run mock-mac            listen on 127.0.0.1's port 47800 (or the next free one up to 47809)
//   npm run mock-mac -- --lan   also list this Mac's LAN addresses in the pairing link, for a physical iPhone
//
// Environment: MOCK_MAC_NAME (default "MacBook Pro"), APPROVAL_SECONDS (default 300), MOCK_PACE (default 1; 3 runs
// three times slower), PORT.
// It keeps its certificate and state in tools/.mock-mac/ (gitignored). Type "help" while it runs for commands.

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
    ['req', '-new', '-x509', '-sha256', '-key', keyPath, '-out', certPath, '-days', '3650', '-subj', '/CN=Aero Link'],
    { stdio: 'inherit' },
  );
  fs.chmodSync(keyPath, 0o600);
}
const certPem = fs.readFileSync(certPath);
const keyPem = fs.readFileSync(keyPath);
/** SHA-256 of the certificate's DER, base64url without padding. */
const fingerprint = crypto.createHash('sha256').update(new crypto.X509Certificate(certPem).raw).digest('base64url');

// MARK: State

const blank = () => ({ mac_id: crypto.randomUUID().toUpperCase(), devices: {}, threads: {} });
let state = blank();
try {
  state = { ...blank(), ...JSON.parse(fs.readFileSync(statePath, 'utf8')) };
} catch {}
// A restart ends whatever was running.
for (const thread of Object.values(state.threads)) {
  for (const event of thread.events) {
    if (event.kind === 'task' && event.status === 'running') {
      Object.assign(event, { status: 'stopped', ended_at: Date.now(), error: 'Aero quit while it was running.' });
    }
    if (event.kind === 'step' && event.status === 'running') Object.assign(event, { status: 'failed', error: 'Stopped.' });
    if (event.kind === 'approval' && event.status === 'pending') event.status = 'expired';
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

const status = {
  mac: { id: state.mac_id, name: MAC_NAME },
  version: '1.0.0 (mock)',
  permissions: { accessibility: true, screen_recording: true, input_monitoring: true },
  planner: { kind: 'claude_code', available: true, signed_in: true, model: 'claude-opus-5-5' },
  busy: false,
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
  return `aero://pair?${params.map(([k, v]) => `${k}=${k === 'h' ? v : encodeURIComponent(v)}`).join('&')}`;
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
      return refuse('pairing_expired', 'This pairing code has expired. Show a new one on the Mac.');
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
  if (stored.kind === 'user' || stored.kind === 'assistant') thread.preview = stored.text;
  if (stored.kind === 'task') {
    thread.status = stored.status === 'running' ? 'running' : stored.status === 'failed' ? 'failed' : 'idle';
  }
  broadcast({ type: 'event', thread_id: thread.id, event: stored });
  save();
  return stored;
}

function update(thread, eventId, patch) {
  const existing = thread.events.find((event) => event.id === eventId);
  return emit(thread, { ...existing, ...patch });
}

function titleFor(text) {
  const firstLine = text.trim().split(/[\n.!?]/)[0].trim();
  const title = firstLine.length > 44 ? `${firstLine.slice(0, 43).trimEnd()}…` : firstLine;
  return title.charAt(0).toUpperCase() + title.slice(1);
}

// MARK: Requests

async function handle(conn, message) {
  const rid = message.id;
  switch (message.type) {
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
    case 'threads.list': {
      const limit = Number(message.limit ?? 50);
      const threads = Object.values(state.threads)
        .sort((a, b) => b.updated_at - a.updated_at)
        .slice(0, limit)
        .map(summary);
      return ok(conn, rid, { threads });
    }
    case 'thread.get': {
      const thread = state.threads[message.thread_id];
      if (!thread) return fail(conn, rid, 'not_found', 'That conversation no longer exists.');
      return ok(conn, rid, { ...summary(thread), events: thread.events });
    }
    case 'thread.delete': {
      const thread = state.threads[message.thread_id];
      if (!thread) return fail(conn, rid, 'not_found', 'That conversation no longer exists.');
      if (thread.status === 'running') return fail(conn, rid, 'busy', 'Stop the task before deleting this.');
      delete state.threads[message.thread_id];
      save();
      return ok(conn, rid);
    }
    case 'task.start':
      return startTask(conn, message);
    case 'task.stop': {
      if (!running || running.taskId !== message.task_id) {
        return fail(conn, rid, 'not_found', 'That task isn’t running.');
      }
      console.log(`  ${conn.device.name}: stop ${message.task_id}`);
      running.stop();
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

// MARK: Tasks

let running = null; // { taskId, thread, stopped, stop(), frame, frameSeq, waiters }
const approvals = new Map(); // approval_id -> { resolve }

function startTask(conn, message) {
  const text = typeof message.text === 'string' ? message.text.trim() : '';
  if (!text) return fail(conn, message.id, 'invalid_request', 'Say what to do.');
  if (running) return fail(conn, message.id, 'busy', 'Aero is already working on a task.');
  if (!status.planner.available || !status.planner.signed_in) {
    return fail(conn, message.id, 'planner_unavailable', status.planner.detail ?? 'Claude Code isn’t available on this Mac.');
  }
  if (!status.permissions.accessibility) {
    return fail(conn, message.id, 'permission_missing', 'Aero needs Accessibility permission on this Mac.');
  }
  let thread = message.thread_id ? state.threads[message.thread_id] : null;
  if (message.thread_id && !thread) return fail(conn, message.id, 'not_found', 'That conversation no longer exists.');
  if (!thread) {
    const now = Date.now();
    thread = { id: id('th'), title: titleFor(text), created_at: now, updated_at: now, status: 'idle', preview: text, events: [], seq: 0 };
    state.threads[thread.id] = thread;
  }
  const taskId = id('tk');
  emit(thread, { id: id('ev'), kind: 'user', text, task_id: taskId });
  ok(conn, message.id, { thread_id: thread.id, task_id: taskId });
  void run(thread, taskId, text);
}

function pick(text) {
  const t = text.toLowerCase();
  if (/\b(buy|order|purchase|checkout)\b/.test(t)) return safariScenario;
  if (/\b(delete|trash|clean|clear|remove)\b/.test(t)) return finderScenario;
  return mailScenario;
}

class Stopped extends Error {}

async function run(thread, taskId, text) {
  const startedAt = Date.now();
  const task = { id: id('ev'), kind: 'task', task_id: taskId, status: 'running', started_at: startedAt };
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
  emit(thread, task);
  console.log(`  Task ${taskId}: “${text}”`);

  const sleep = (ms) =>
    new Promise((resolve, reject) => {
      if (ctx.stopped) return reject(new Stopped());
      const wake = () => {
        clearTimeout(timer);
        ctx.sleepers.delete(wake);
        ctx.stopped ? reject(new Stopped()) : resolve();
      };
      const timer = setTimeout(wake, ms * PACE);
      ctx.sleepers.add(wake);
    });

  let currentStep = null;
  const api = {
    sleep,
    async say(words) {
      const eventId = id('ev');
      const parts = words.split(/(?<=\s)/);
      let sofar = '';
      for (let i = 0; i < parts.length; i += 3) {
        sofar += parts.slice(i, i + 3).join('');
        emit(thread, { id: eventId, kind: 'assistant', task_id: taskId, text: sofar, streaming: i + 3 < parts.length });
        if (i + 3 < parts.length) await sleep(70 + Math.random() * 60);
      }
    },
    async step(tool, title, app, { ms = 900, frame, fail: failure, window } = {}) {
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
    async approve({ title, detail, risks, app, image, step }) {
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
    frame: (app, window, name) => showFrame(ctx, app, window, name),
  };

  let outcome = { status: 'done' };
  try {
    if (!status.permissions.screen_recording) {
      emit(thread, {
        id: id('ev'),
        kind: 'notice',
        task_id: taskId,
        level: 'warning',
        text: 'Aero can’t show you the window it’s working in until Screen Recording is allowed on the Mac.',
        action: { kind: 'open_settings_on_mac', pane: 'screen_recording' },
      });
    }
    outcome = await pick(text)(api);
  } catch (error) {
    if (!(error instanceof Stopped)) {
      console.error(error);
      outcome = { status: 'failed', error: 'Something went wrong on the Mac.' };
    } else {
      if (currentStep) update(thread, currentStep.id, { status: 'failed', error: 'Stopped.' });
      for (const event of thread.events) {
        if (event.kind === 'assistant' && event.streaming) update(thread, event.id, { streaming: false });
      }
      outcome = { status: 'stopped' };
    }
  }
  update(thread, task.id, { ...outcome, ended_at: Date.now() });
  console.log(`  Task ${taskId} ${outcome.status}`);
  running = null;
  setStatus({ busy: false });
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

async function mailScenario(s) {
  await s.say('I’ll write to Sam in Mail and let him know you’re running about 15 minutes late.');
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
  await s.say('Sent. Sam will see that you’re about 15 minutes late and that they can order without you.');
  return { status: 'done', summary: 'Emailed Sam Rivera' };
}

async function safariScenario(s) {
  await s.say('I’ll find The Overstory at Harbor Books and order the paperback.');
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
  await s.say('Ordered. The Overstory arrives Tuesday, and the total was $22.98.');
  return { status: 'done', summary: 'Ordered The Overstory' };
}

async function finderScenario(s) {
  await s.say('I’ll move the old installers in your Downloads folder, and a stray screenshot, to the Trash.');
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
  await s.say('Moved 3 items to the Trash: two installers and a screenshot. You can put them back from the Trash.');
  return { status: 'done', summary: 'Moved 3 items to the Trash' };
}

// MARK: Console

function help() {
  console.log(`
  Commands:
    code           make a new pairing code and print its link
    planner        make the planner unavailable / available
    perm <name>    toggle a permission: accessibility, screen_recording, input_monitoring
    kick           close every connection (the app should reconnect)
    revoke         forget every paired device and close their connections
    devices        list paired devices
    quit
`);
}

readline.createInterface({ input: process.stdin }).on('line', (line) => {
  const [command, arg] = line.trim().split(/\s+/);
  switch (command) {
    case 'code':
      printPairing();
      break;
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
  Aero mock Mac · ${MAC_NAME}
  Listening     wss://0.0.0.0:${port}/v1
  Fingerprint   ${fingerprint}`);
  printPairing();
  console.log('  Type “help” for commands.\n');
});
server.listen(port, '0.0.0.0');
