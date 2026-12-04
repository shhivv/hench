import { useState, type ReactNode } from 'react';
import type { StyleProp, ViewStyle } from 'react-native';
import Animated, { useReducedMotion } from 'react-native-reanimated';

import { entrance, type Entrance } from '../motion';

/**
 * A row of the chat. One that arrived while the chat was on screen comes in once, the way its kind does (your message
 * rises from the composer, Hench's reply settles where it typed); history, and rows scrolled back into view, just show.
 */
export function Appear({
  enter,
  kind,
  origin,
  style,
  children,
}: {
  enter: boolean;
  kind: Entrance;
  /** Where it grows from, as `transformOrigin`. */
  origin?: 'left bottom' | 'right bottom';
  style?: StyleProp<ViewStyle>;
  children: ReactNode;
}) {
  const reduced = useReducedMotion();
  // Only the first render counts: a row enters once.
  const [entering] = useState(() => (enter ? entrance(kind, reduced) : undefined));
  return (
    <Animated.View entering={entering} style={[style, origin ? { transformOrigin: origin } : null]}>
      {children}
    </Animated.View>
  );
}

/** A row: what `arrive` needs to know of it. */
type Keyed = { key: string; type: string; text?: string; local?: unknown; event?: unknown };

export type Arrivals<Row extends Keyed> = {
  rows: readonly Row[] | null;
  seen: ReadonlySet<string>;
  /** The rows that just arrived, to animate in. */
  fresh: ReadonlySet<string>;
  /**
   * Your messages that came back from the Mac, to the key of the copy shown while they were sent: the message stays
   * the same row (and finishes rising) rather than being replaced by another.
   */
  alias: ReadonlyMap<string, string>;
  /** Copies still shown after the Mac's message took their place: they're the new row now, for the moment left. */
  displaced: ReadonlySet<string>;
};

const NONE: ReadonlySet<string> = new Set();

export const NO_ARRIVALS: Arrivals<never> = { rows: null, seen: NONE, fresh: NONE, alias: new Map(), displaced: NONE };

/** The key a row keeps on screen. */
export function rowKey<Row extends Keyed>(arrivals: Arrivals<Row>, row: Row): string {
  if (arrivals.displaced.has(row.key)) return `${row.key}:displaced`;
  return arrivals.alias.get(row.key) ?? row.key;
}

/** More rows than this at once is history arriving (the thread loading), not the conversation going on. */
const AT_ONCE = 3;

/** Which rows arrived since `previous`. The first rows are history. */
export function arrive<Row extends Keyed>(previous: Arrivals<Row>, rows: readonly Row[]): Arrivals<Row> {
  if (rows.length === 0) return { ...previous, rows, fresh: NONE };
  if (previous.seen.size === 0) return { ...previous, rows, seen: new Set(rows.map((row) => row.key)), fresh: NONE };
  const added = rows.filter((row) => !previous.seen.has(row.key));
  if (added.length === 0) return { ...previous, rows, fresh: NONE };
  const seen = new Set(previous.seen);
  for (const row of added) seen.add(row.key);

  // The copies of your messages shown while they were sent, that the Mac's own haven't taken the place of yet.
  const taken = new Set(previous.alias.values());
  const copies = (previous.rows ?? []).filter((row) => row.type === 'mine' && row.local && !taken.has(row.key));
  const present = new Set(rows.map((row) => row.key));
  const alias = new Map(previous.alias);
  const displaced = new Set(previous.displaced);
  const fresh = new Set<string>();
  for (const row of added) {
    const index = row.type === 'mine' && row.event ? copies.findIndex((copy) => copy.text === row.text) : -1;
    if (index < 0) {
      fresh.add(row.key);
      continue;
    }
    const copy = copies.splice(index, 1)[0];
    alias.set(row.key, copy.key);
    if (present.has(copy.key)) displaced.add(copy.key);
  }
  return { rows, seen, fresh: added.length > AT_ONCE ? NONE : fresh, alias, displaced };
}
