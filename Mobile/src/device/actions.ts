import { AppState } from 'react-native';

import type { Connection } from '@/link/client';
import type { ActionErrorCode, ActionPush, ActionResult } from '@/link/protocol';

import HenchDevice, { type NativeAlarm } from '../../modules/hench-device';
import { accessFor, requestAccess, wantAccess, type Capability } from './access';

/**
 * What the Mac's Hench asks this iPhone to do (docs/hench-device.md): set, list and cancel timers and alarms, read the
 * location, and open a link. Each `action` is run here and answered with `action.result`, on the local network or
 * through iCloud. Messages are for the planner, which tells the person in its own words.
 */

/** The Mac waits 20 seconds for an answer; finding the location gets at most this much of it. */
export const LOCATION_TIMEOUT_MS = 10_000;
/** How long an answer may take to reach the Mac before something is opened (the app leaves the front then). */
export const ANSWER_WAIT_MS = 2_000;
const MAX_TIMER_SECONDS = 24 * 60 * 60;
const MAX_LABEL = 100;
/** What `iphone_open` never opens. */
const REFUSED = ['file', 'javascript', 'data'];
/**
 * Schemes iOS lets Hench ask about first (LSApplicationQueriesSchemes in app.json): a link with one nothing opens fails.
 * Any other is opened without asking.
 */
const CHECKED = ['http', 'https', 'maps', 'shortcuts', 'workflow'];

const NOT_ASKED: Record<Capability, string> = {
  alarms:
    'Hench isn’t allowed to set timers and alarms on their iPhone yet, and can’t ask while Hench is closed there. It asks the next time they open Hench; a reminder works meanwhile.',
  location:
    'Hench isn’t allowed to use their iPhone’s location yet, and can’t ask while Hench is closed there. It asks the next time they open Hench.',
};
const DENIED: Record<Capability, string> = {
  alarms:
    'Timers and alarms are off for Hench on their iPhone. They can turn them on in Settings › Apps › Hench, or with Allow under Access in Hench’s details there.',
  location:
    'Location is off for Hench on their iPhone. They can turn it on in Settings › Privacy & Security › Location Services › Hench.',
};
const UNSUPPORTED: Record<Capability, string> = {
  alarms: 'Their iPhone needs iOS 26 or later for timers and alarms from Hench; a reminder works instead.',
  location: 'Hench can’t use the location on their iPhone.',
};
const OUTDATED = 'This version of Hench on their iPhone can’t do that; updating Hench there fixes it.';

class ActionError extends Error {
  constructor(
    readonly code: ActionErrorCode,
    message: string,
  ) {
    super(message);
  }
}

/** An action's answer, and what to do once it's on its way (open a link: the app leaves the front then). */
export type Outcome = { result: ActionResult; after?: () => Promise<void> };

/** The app is on screen: Apple's prompts can show, and links can open. */
export function isInFront(): boolean {
  return AppState.currentState === 'active';
}

/** Runs one action and says how it went. Never throws. */
export async function runAction(action: ActionPush, inFront: boolean): Promise<Outcome> {
  try {
    const { data, after } = await perform(action, inFront);
    return { result: { type: 'action.result', id: action.id, ok: true, data }, after };
  } catch (error) {
    const { code, message } =
      error instanceof ActionError ? error : new ActionError('failed', `Their iPhone couldn’t do it: ${String(error)}`);
    return { result: { type: 'action.result', id: action.id, ok: false, error: { code, message } } };
  }
}

/** An `action` pushed on the local network: runs it and answers on the same connection. */
export async function answerAction(action: ActionPush, connection: Pick<Connection, 'answer'>, inFront = isInFront()) {
  if (!firstTime(action.id)) return;
  const { result, after } = await runAction(action, inFront);
  await withTimeout(connection.answer(result), ANSWER_WAIT_MS).catch(() => undefined);
  await after?.();
}

const handled = new Map<string, number>();
const REMEMBER_MS = 10 * 60_000;

/** True the first time an action's id comes (it's never run twice, whichever way it came). */
export function firstTime(id: string, now = Date.now()): boolean {
  for (const [other, at] of handled) if (now - at > REMEMBER_MS) handled.delete(other);
  if (handled.has(id)) return false;
  handled.set(id, now);
  return true;
}

// MARK: The actions

type Done = { data: Record<string, unknown>; after?: () => Promise<void> };

async function perform(action: ActionPush, inFront: boolean): Promise<Done> {
  const { args } = action;
  switch (action.name) {
    case 'iphone_timer':
      return { data: await timer(args, inFront) };
    case 'iphone_alarm':
      return { data: await alarm(args, inFront) };
    case 'iphone_location':
      return { data: await location(inFront) };
    case 'iphone_open':
      return open(args, inFront);
    default:
      throw new ActionError('invalid', `Their iPhone doesn’t do “${action.name}”.`);
  }
}

async function timer(args: Record<string, unknown>, inFront: boolean): Promise<Record<string, unknown>> {
  const device = native();
  switch (verb(args)) {
    case 'set': {
      const seconds = typeof args.seconds === 'number' ? Math.round(args.seconds) : NaN;
      if (!(seconds >= 1 && seconds <= MAX_TIMER_SECONDS)) {
        throw new ActionError('invalid', `A timer needs \`seconds\`, from 1 to ${MAX_TIMER_SECONDS}.`);
      }
      const label = labelOf(args.label);
      await ensure('alarms', inFront);
      return timerData(await call(() => device.setTimer(seconds, label ?? null)));
    }
    case 'list': {
      if (!(await mayRead('alarms'))) return { timers: [] };
      const all = await call(() => device.alarms());
      return { timers: all.filter((entry) => entry.kind === 'timer').map(timerData) };
    }
    case 'cancel':
      return cancel(args, 'timer');
  }
}

async function alarm(args: Record<string, unknown>, inFront: boolean): Promise<Record<string, unknown>> {
  const device = native();
  switch (verb(args)) {
    case 'set': {
      const at = parseAt(args.at);
      if (!at) {
        throw new ActionError(
          'invalid',
          'An alarm needs `at`: a local time like "07:30", or a day and time like "2026-12-04T07:30".',
        );
      }
      const repeats = weekdaysOf(args.repeats);
      if (repeats.length === 0 && at.date !== undefined && at.date <= Date.now()) {
        throw new ActionError('invalid', 'That time has already passed.');
      }
      const label = labelOf(args.label);
      await ensure('alarms', inFront);
      const day = repeats.length === 0 ? (at.date ?? null) : null;
      return alarmData(await call(() => device.setAlarm(at.hour, at.minute, day, repeats, label ?? null)));
    }
    case 'list': {
      if (!(await mayRead('alarms'))) return { alarms: [] };
      const all = await call(() => device.alarms());
      return { alarms: all.filter((entry) => entry.kind === 'alarm').map(alarmData) };
    }
    case 'cancel':
      return cancel(args, 'alarm');
  }
}

async function cancel(args: Record<string, unknown>, kind: 'timer' | 'alarm'): Promise<Record<string, unknown>> {
  const id = typeof args.id === 'string' ? args.id.trim() : '';
  if (!id) throw new ActionError('invalid', `Cancelling needs the ${kind}’s \`id\`, from list.`);
  const cancelled = (await mayRead('alarms')) && (await call(() => native().cancelAlarm(id)));
  if (!cancelled) {
    throw new ActionError('invalid', `No ${kind} with that id is set on their iPhone; list shows the ones that are.`);
  }
  return { cancelled: id };
}

async function location(inFront: boolean): Promise<Record<string, unknown>> {
  const device = native();
  await ensure('location', inFront);
  // "While using the app": iOS gives the location only while Hench is open.
  if (!inFront) throw new ActionError('unavailable', 'Their iPhone shares its location only while Hench is open there.');
  const fix = await call(() => device.currentLocation(LOCATION_TIMEOUT_MS), 'location');
  return compact({
    latitude: fix.latitude,
    longitude: fix.longitude,
    accuracy_m: fix.accuracy_m,
    at: fix.at,
    place: fix.place,
  });
}

async function open(args: Record<string, unknown>, inFront: boolean): Promise<Done> {
  const device = native();
  const url = typeof args.url === 'string' ? args.url.trim() : '';
  const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(url)?.[1]?.toLowerCase();
  if (!scheme) throw new ActionError('invalid', '`url` is a link with its scheme, like https://… or maps://….');
  if (REFUSED.includes(scheme)) throw new ActionError('invalid', `Hench doesn’t open ${scheme}: links on the iPhone.`);
  if (!inFront) {
    throw new ActionError('unavailable', 'Hench can open things on their iPhone only while it’s open there.');
  }
  if (CHECKED.includes(scheme) && !(await call(() => device.canOpenURL(url)))) {
    throw new ActionError('failed', 'Nothing on their iPhone opens that link.');
  }
  return {
    data: { opened: url },
    after: async () => {
      await device.openURL(url).catch(() => false);
    },
  };
}

// MARK: Permission

/**
 * Makes sure Hench may use `capability`: asks with Apple's prompt the first time while the app is in front. Not in
 * front, it can't ask: the app offers Allow the next time it opens.
 */
async function ensure(capability: Capability, inFront: boolean) {
  const status = await accessFor(capability);
  if (status === 'authorized') return;
  if (status === 'unsupported') throw new ActionError('unsupported', UNSUPPORTED[capability]);
  if (status === 'notDetermined') {
    if (!inFront) {
      wantAccess(capability);
      throw new ActionError('permission_denied', NOT_ASKED[capability]);
    }
    if ((await requestAccess(capability)) === 'authorized') return;
  }
  throw new ActionError('permission_denied', DENIED[capability]);
}

/** Listing and cancelling don't ask: without permission there's nothing Hench set. */
async function mayRead(capability: Capability): Promise<boolean> {
  const status = await accessFor(capability);
  if (status === 'unsupported') throw new ActionError('unsupported', UNSUPPORTED[capability]);
  return status === 'authorized';
}

// MARK: Helpers

function native(): NonNullable<typeof HenchDevice> {
  if (!HenchDevice) throw new ActionError('unsupported', OUTDATED);
  return HenchDevice;
}

/** A call to the native side, its errors as the protocol's. */
async function call<T>(run: () => Promise<T>, capability: Capability = 'alarms'): Promise<T> {
  try {
    return await run();
  } catch (error) {
    const code = (error as { code?: unknown } | null)?.code;
    const message = error instanceof Error ? error.message : String(error);
    switch (code) {
      case 'denied':
        throw new ActionError('permission_denied', DENIED[capability]);
      case 'unsupported':
        throw new ActionError('unsupported', UNSUPPORTED[capability]);
      case 'invalid':
        throw new ActionError('invalid', message);
      case 'limit':
        throw new ActionError('failed', 'Their iPhone has as many alarms as it can hold; cancel one first.');
      case 'timeout':
        throw new ActionError('timeout', 'Their iPhone couldn’t tell where it is in time.');
      case 'unavailable':
        throw new ActionError('unavailable', 'Their iPhone can’t tell where it is right now.');
      default:
        throw new ActionError('failed', `Their iPhone couldn’t do it: ${message}`);
    }
  }
}

function verb(args: Record<string, unknown>): 'set' | 'list' | 'cancel' {
  const what = args.action ?? 'set';
  if (what === 'set' || what === 'list' || what === 'cancel') return what;
  throw new ActionError('invalid', '`action` is set, list or cancel.');
}

function labelOf(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined;
  const label = value.trim().slice(0, MAX_LABEL);
  return label || undefined;
}

/** Weekdays an alarm repeats on, 1 (Sunday) to 7 (Saturday), in order. */
function weekdaysOf(value: unknown): number[] {
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value) || value.some((day) => !Number.isInteger(day) || day < 1 || day > 7)) {
    throw new ActionError('invalid', '`repeats` lists weekdays, 1 (Sunday) to 7 (Saturday).');
  }
  return [...new Set(value as number[])].sort((a, b) => a - b);
}

/**
 * An alarm's `at`: a time of day ("07:30", the next time it's that time) or a local day and time
 * ("2026-12-04T07:30"; with an offset, it's that moment in this iPhone's time). Null when it's neither.
 */
export function parseAt(value: unknown): { hour: number; minute: number; date?: number } | null {
  if (typeof value !== 'string') return null;
  const text = value.trim();
  const time = /^(\d{1,2}):(\d{2})(?::\d{2}(?:\.\d+)?)?$/.exec(text);
  if (time) {
    const hour = Number(time[1]);
    const minute = Number(time[2]);
    return hour <= 23 && minute <= 59 ? { hour, minute } : null;
  }
  const full = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{1,2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?$/.exec(text);
  if (!full) return null;
  const [, year, month, day, hour, minute, second, zone] = full;
  if (Number(hour) > 23 || Number(minute) > 59) return null;
  const date = zone
    ? new Date(Date.parse(text.replace(' ', 'T')))
    : new Date(Number(year), Number(month) - 1, Number(day), Number(hour), Number(minute), Number(second ?? 0));
  if (Number.isNaN(date.getTime())) return null;
  return { hour: date.getHours(), minute: date.getMinutes(), date: date.getTime() };
}

function timerData(entry: NativeAlarm): Record<string, unknown> {
  return compact({
    id: entry.id,
    label: entry.label,
    seconds: entry.seconds,
    ends_at: entry.ends_at,
    state: entry.state,
  });
}

function alarmData(entry: NativeAlarm): Record<string, unknown> {
  return compact({
    id: entry.id,
    label: entry.label,
    time: entry.time,
    repeats: entry.repeats,
    fires_at: entry.fires_at,
    state: entry.state,
  });
}

function compact(value: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(Object.entries(value).filter(([, entry]) => entry !== undefined && entry !== null));
}

/** Settles with `promise`, or rejects after `ms`. */
export function withTimeout<T>(promise: Promise<T>, ms: number): Promise<T> {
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
