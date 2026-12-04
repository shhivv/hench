/**
 * Whether Hench may use something on this iPhone. `unsupported`: this iPhone can't (timers and alarms before iOS 26).
 */
export type Authorization = 'authorized' | 'denied' | 'notDetermined' | 'unsupported';

export type AlarmKind = 'timer' | 'alarm';
export type AlarmState = 'scheduled' | 'countdown' | 'paused' | 'alerting';

/** A timer or alarm Hench set, as AlarmKit has it now. Times are milliseconds since 1970. */
export type NativeAlarm = {
  id: string;
  kind: AlarmKind;
  state: AlarmState;
  label?: string;
  /** A timer's length, and when it rings while it counts down. */
  seconds?: number;
  ends_at?: number;
  /** An alarm's time of day (`HH:MM`), its weekdays (1 = Sunday … 7 = Saturday), and when it rings next. */
  time?: string;
  repeats?: number[];
  fires_at?: number;
};

/** One fix of where this iPhone is. */
export type NativeFix = { latitude: number; longitude: number; accuracy_m: number; at: number; place?: string };

/** The `code` of an error from the native side. */
export type NativeErrorCode = 'unsupported' | 'invalid' | 'denied' | 'limit' | 'timeout' | 'unavailable' | 'failed';
