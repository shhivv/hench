import { NativeModule, requireOptionalNativeModule } from 'expo';

import type { Authorization, NativeAlarm, NativeFix } from './HenchDevice.types';

declare class HenchDeviceModule extends NativeModule<Record<never, never>> {
  alarmsAuthorization(): Promise<Authorization>;
  /** Apple's prompt for timers and alarms (iOS asks once). */
  requestAlarms(): Promise<Authorization>;
  /** A countdown of `seconds` that rings at the end, with Repeat. */
  setTimer(seconds: number, label: string | null): Promise<NativeAlarm>;
  /**
   * An alarm at `hour`:`minute`, on `weekdays` (1 = Sunday … 7 = Saturday) every week, or once: on `date` (ms) when
   * given, otherwise the next time it's that time.
   */
  setAlarm(
    hour: number,
    minute: number,
    date: number | null,
    weekdays: number[],
    label: string | null,
  ): Promise<NativeAlarm>;
  /** Every timer and alarm Hench set that is still there. */
  alarms(): Promise<NativeAlarm[]>;
  /** False when there's none with that id. */
  cancelAlarm(id: string): Promise<boolean>;

  locationAuthorization(): Promise<Authorization>;
  /** Apple's prompt for the location while Hench is open (iOS asks once). */
  requestLocation(): Promise<Authorization>;
  /** One fix to about a hundred meters, with the place's name when it can be looked up. */
  currentLocation(timeoutMs: number): Promise<NativeFix>;

  canOpenURL(url: string): Promise<boolean>;
  openURL(url: string): Promise<boolean>;
  /** Hench's page in Settings. */
  openSettings(): Promise<boolean>;

  /** What Hench needed while it couldn't ask, kept until it does. */
  wanted(): string[];
  setWanted(list: string[]): void;
}

/** Null where the native side isn't built in (an older build, tests): then Hench can't do these things here. */
export default requireOptionalNativeModule<HenchDeviceModule>('HenchDevice');
