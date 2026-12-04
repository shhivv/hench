import { memo, useEffect, useRef, useState, type ComponentRef } from 'react';
import {
  ActivityIndicator,
  Alert,
  Pressable,
  StyleSheet,
  Text,
  View,
  type AccessibilityActionEvent,
  type ViewStyle,
} from 'react-native';
import Animated, {
  cancelAnimation,
  Easing,
  useAnimatedStyle,
  useReducedMotion,
  useSharedValue,
  withRepeat,
  withSpring,
  withTiming,
  type SharedValue,
} from 'react-native-reanimated';
import Svg, { Path } from 'react-native-svg';

import type { AssistantEvent, BranchEvent, TaskEvent } from '@/link/protocol';
import type { GroupPosition, MemoryItem, MineItem, WebItem } from '@/state/fold';

import { Icon } from '../Icon';
import { entrance, fadeIn, fadeOut, SPRING } from '../motion';
import { type, usePalette, type Palette } from '../theme';
import { Markdown } from './MarkdownView';
import { Photos } from './Photo';
import { dayAndTime } from '../time';

export type Side = 'me' | 'hench';
export type Rect = { x: number; y: number; width: number; height: number };

/** "Photo, " or "3 photos, " before what a message says, for VoiceOver. */
function photosLabel(images: readonly unknown[] | undefined): string {
  if (!images?.length) return '';
  return images.length === 1 ? 'Photo, ' : `${images.length} photos, `;
}

/** Space above a bubble: a little within a run from one side, more between runs. */
export function gapAbove(position: GroupPosition): number {
  return position === 'middle' || position === 'last' ? 3 : 16;
}

/** The last bubble of a run has Messages' tail: it ends the run, as in a conversation in Messages. */
function hasTail(position: GroupPosition): boolean {
  return position === 'last' || position === 'single';
}

/**
 * Messages' tail on iOS 26: a curl that hangs below the bubble's bottom corner, about 8 points down and 8 in from
 * its side. Drawn for Hench's side (bottom left) and mirrored for yours. It overlaps the bubble by 3 points, so the two
 * join without a seam; where they meet, the bubble's round corner leaves the small notch Messages has.
 */
const TAIL_PATH = 'M10.5 0C11.5 4.5 11.2 8 8.2 10.6C7.9 10.9 8.3 11.1 8.7 10.9C14 10 19 7.5 24 3L24 0Z';

function Tail({ side, color }: { side: Side; color: string }) {
  return (
    <View pointerEvents="none" style={[styles.tail, side === 'me' ? styles.tailMine : styles.tailHench]}>
      <Svg width={26} height={11} viewBox="0 0 26 11">
        <Path d={TAIL_PATH} fill={color} />
      </Svg>
    </View>
  );
}

/** The bubble itself, without behaviour: used in the chat and lifted into the message menu. */
export function BubbleBody({
  side,
  text,
  position,
  queued,
  colors,
  tail = true,
}: {
  side: Side;
  text: string;
  position: GroupPosition;
  queued?: boolean;
  colors: Palette;
  /** Off where the bubble isn't on the screen's black (lifted into the message menu). */
  tail?: boolean;
}) {
  const mine = side === 'me';
  const fill = mine ? (queued ? colors.queued : colors.myBubble) : colors.incoming;
  return (
    <View style={[styles.bubble, { backgroundColor: fill }]}>
      {tail && hasTail(position) ? <Tail side={side} color={fill} /> : null}
      {mine ? (
        <Text style={[type.body, { color: colors.onMyBubble }]}>{text}</Text>
      ) : (
        // Hench writes markdown: drawn, not shown as symbols.
        <Markdown text={text} color={colors.label} colors={colors} />
      )}
    </View>
  );
}

type MenuHandler = (rect: Rect) => void;

const MESSAGE_ACTIONS = [
  { name: 'reply', label: 'Reply' },
  { name: 'copy', label: 'Copy' },
];
const COPY_ONLY = [{ name: 'copy', label: 'Copy' }];

/** A bubble that opens the message menu on a long press, and offers the same actions to VoiceOver. */
function useMenu(onMenu?: MenuHandler, onAction?: (action: 'reply' | 'copy') => void) {
  const ref = useRef<ComponentRef<typeof View>>(null);
  const open = () => {
    ref.current?.measureInWindow((x, y, width, height) => onMenu?.({ x, y, width, height }));
  };
  const onAccessibilityAction = (event: AccessibilityActionEvent) => {
    const name = event.nativeEvent.actionName;
    if (name === 'reply' || name === 'copy') onAction?.(name);
  };
  return { ref, open, onAccessibilityAction };
}

export const MineBubble = memo(function MineBubble({
  item,
  replies,
  waitingNote,
  canBranch,
  onMenu,
  onAction,
  onPressFailed,
  onOpenThreads,
}: {
  item: MineItem;
  /** "2 Replies", under a message with replies. */
  replies?: string;
  /** Under the last of a run of queued messages: why it waits. */
  waitingNote: string;
  canBranch: boolean;
  onMenu: (item: MineItem, rect: Rect) => void;
  onAction: (item: MineItem, action: 'reply' | 'copy') => void;
  onPressFailed: (item: MineItem) => void;
  onOpenThreads: (eventId: string) => void;
}) {
  const colors = usePalette();
  const { ref, open, onAccessibilityAction } = useMenu(
    (rect) => onMenu(item, rect),
    (action) => onAction(item, action),
  );
  const failed = item.state === 'failed';
  const queued = item.state === 'queued';
  const state = failed
    ? ', not delivered'
    : queued
      ? ', waiting for Hench'
      : item.receipt === 'read'
        ? ', read'
        : item.receipt === 'delivered'
          ? ', delivered'
          : '';
  return (
    <View style={[styles.mineRow, { marginTop: gapAbove(item.position) }]}>
      <View style={styles.mineLine}>
        {failed ? (
          <Pressable
            onPress={() => onPressFailed(item)}
            accessibilityRole="button"
            accessibilityLabel="Not delivered. Options"
            hitSlop={10}
            style={styles.failedIcon}
          >
            <Icon name="exclamationmark.circle.fill" size={22} color={colors.red} />
          </Pressable>
        ) : null}
        <Pressable
          ref={ref}
          onPress={failed ? () => onPressFailed(item) : undefined}
          // The menu lifts the words; photos alone have none to copy or reply to yet.
          onLongPress={item.text ? open : undefined}
          delayLongPress={280}
          style={styles.mineBubble}
          accessible
          accessibilityLabel={`You: ${photosLabel(item.images)}${item.text}${state}`}
          accessibilityActions={canBranch ? MESSAGE_ACTIONS : COPY_ONLY}
          onAccessibilityAction={onAccessibilityAction}
        >
          {/* Photos above the words, as Messages shows them; the tail goes on the words, or the photos alone. */}
          {item.images?.length ? <Photos photos={item.images} dimmed={queued} /> : null}
          {item.text ? (
            <View style={item.images?.length ? styles.afterPhotos : undefined}>
              <BubbleBody side="me" text={item.text} position={item.position} queued={queued} colors={colors} />
            </View>
          ) : null}
        </Pressable>
      </View>
      {item.showStatus ? (
        failed ? (
          <Text style={[type.caption, styles.status, { color: colors.red }]} accessibilityElementsHidden>
            Not delivered{item.local?.error ? ` · ${item.local.error}` : ''}
          </Text>
        ) : (
          <View style={styles.statusRow} accessibilityElementsHidden importantForAccessibility="no-hide-descendants">
            <Icon name="clock" size={11} color={colors.secondaryLabel} />
            <Text style={[type.caption, { color: colors.secondaryLabel }]}>{waitingNote}</Text>
          </View>
        )
      ) : item.receipt ? (
        // "Delivered" gives way to "Read" with a crossfade, as in Messages.
        <Animated.Text
          key={item.receipt}
          entering={fadeIn}
          exiting={fadeOut}
          style={[type.caption, styles.receipt, { color: colors.secondaryLabel }]}
          accessibilityElementsHidden
        >
          {item.receipt === 'read' ? 'Read' : 'Delivered'}
        </Animated.Text>
      ) : null}
      {replies && item.event ? (
        <RepliesLink label={replies} side="me" onPress={() => onOpenThreads(item.event!.id)} />
      ) : null}
    </View>
  );
});

export const HenchBubble = memo(function HenchBubble({
  event,
  position,
  replies,
  onMenu,
  onAction,
  onOpenThreads,
}: {
  event: AssistantEvent;
  position: GroupPosition;
  /** "2 Replies", under a message with replies. */
  replies?: string;
  onMenu: (event: AssistantEvent, position: GroupPosition, rect: Rect) => void;
  onAction: (event: AssistantEvent, action: 'reply' | 'copy') => void;
  onOpenThreads: (eventId: string) => void;
}) {
  const colors = usePalette();
  const { ref, open, onAccessibilityAction } = useMenu(
    (rect) => onMenu(event, position, rect),
    (action) => onAction(event, action),
  );
  return (
    <View style={[styles.henchRow, { marginTop: gapAbove(position) }]}>
      <Pressable
        ref={ref}
        onLongPress={open}
        delayLongPress={280}
        style={styles.henchBubble}
        accessible
        accessibilityLabel={`Hench: ${event.text}`}
        accessibilityActions={event.streaming ? COPY_ONLY : MESSAGE_ACTIONS}
        onAccessibilityAction={onAccessibilityAction}
      >
        <BubbleBody side="hench" text={event.text} position={position} colors={colors} />
      </Pressable>
      {replies ? <RepliesLink label={replies} side="hench" onPress={() => onOpenThreads(event.id)} /> : null}
    </View>
  );
});

/** A bubble Hench didn't send: composed on this phone (the greeting in an empty chat). */
export function LocalHenchBubble({ text, position }: { text: string; position: GroupPosition }) {
  const colors = usePalette();
  return (
    <View style={[styles.henchRow, { marginTop: gapAbove(position) }]} accessible accessibilityLabel={`Hench: ${text}`}>
      <View style={styles.henchBubble}>
        <BubbleBody side="hench" text={text} position={position} colors={colors} />
      </View>
    </View>
  );
}

/** "2 Replies" under a message, as Messages shows inline replies: opens them. */
function RepliesLink({ label, side, onPress }: { label: string; side: Side; onPress: () => void }) {
  const colors = usePalette();
  return (
    <Pressable
      onPress={onPress}
      accessibilityRole="button"
      accessibilityLabel={label}
      accessibilityHint="Opens the replies"
      hitSlop={{ top: 6, bottom: 8, left: 12, right: 12 }}
      style={({ pressed }) => [
        styles.replies,
        side === 'me' ? styles.repliesMine : styles.repliesHench,
        { opacity: pressed ? 0.5 : 1 },
      ]}
    >
      <Text style={[type.footnote, styles.repliesText, { color: colors.accentText }]}>{label}</Text>
    </Pressable>
  );
}

/** Hench is writing: three dots in a bubble. `delayed` waits a moment first, so a short pause doesn't flash them. */
export function TypingBubble({ position, delayed }: { position: GroupPosition; delayed: boolean }) {
  const colors = usePalette();
  const reduced = useReducedMotion();
  const [visible, setVisible] = useState(!delayed);
  // One clock for the three dots, on the UI thread.
  const cycle = useSharedValue(0);
  useEffect(() => {
    if (visible) return;
    const timer = setTimeout(() => setVisible(true), 900);
    return () => clearTimeout(timer);
  }, [visible]);
  useEffect(() => {
    if (!visible) return;
    cycle.value = 0;
    cycle.value = withRepeat(withTiming(1, { duration: 1200, easing: Easing.linear }), -1, false);
    return () => cancelAnimation(cycle);
  }, [visible, cycle]);
  if (!visible) return null;
  return (
    <View style={[styles.henchRow, { marginTop: gapAbove(position) }]} accessible accessibilityLabel="Hench is typing">
      <Animated.View
        entering={entrance('pop', reduced)}
        style={[styles.typing, { backgroundColor: colors.incoming }, styles.fromBottomLeft]}
      >
        {/* Messages' typing bubble trails two small rounds from its corner, like a thought. */}
        <View pointerEvents="none" style={[styles.thoughtBig, { backgroundColor: colors.incoming }]} />
        <View pointerEvents="none" style={[styles.thoughtSmall, { backgroundColor: colors.incoming }]} />
        {[0, 1, 2].map((index) => (
          <TypingDot key={index} cycle={cycle} index={index} color={colors.secondaryLabel} still={reduced} />
        ))}
      </Animated.View>
    </View>
  );
}

/** One of the dots: it brightens and swells in turn, a smooth wave across the three. `still`: brightens only. */
function TypingDot({ cycle, index, color, still }: { cycle: SharedValue<number>; index: number; color: string; still: boolean }) {
  const style = useAnimatedStyle(() => {
    const phase = (cycle.value - index * 0.18 + 1) % 1;
    const swell = phase < 0.45 ? Math.sin((phase / 0.45) * Math.PI) : 0;
    return {
      opacity: 0.35 + 0.65 * swell,
      transform: [{ scale: still ? 1 : 0.86 + 0.22 * swell }],
    };
  });
  return <Animated.View style={[styles.dot, { backgroundColor: color }, style]} />;
}

/** A chevron that turns to say open or closed, rather than swapping. */
export function Disclosure({ open, size, color }: { open: boolean; size: number; color: string }) {
  const style = useAnimatedStyle(() => ({ transform: [{ rotate: withSpring(open ? '180deg' : '0deg', SPRING) }] }));
  return (
    <Animated.View style={style}>
      <Icon name="chevron.down" size={size} weight="semibold" color={color} />
    </Animated.View>
  );
}

/** A reply thread's first item: the message it replies to, as its bubble, and where it was said. */
export function BranchQuote({
  event,
  from,
  onPress,
}: {
  event: BranchEvent;
  /** Where it was said: "the conversation", or the title of the thread it was in. */
  from: string;
  onPress?: () => void;
}) {
  const colors = usePalette();
  const side: Side = event.role === 'user' ? 'me' : 'hench';
  const who = side === 'me' ? 'You' : 'Hench';
  return (
    <Pressable
      onPress={onPress}
      disabled={!onPress}
      accessibilityRole={onPress ? 'button' : undefined}
      accessibilityLabel={`Replies to ${who === 'You' ? 'you' : 'Hench'}, in ${from}: ${event.text}`}
      accessibilityHint={onPress ? 'Shows it where it was said' : undefined}
      style={({ pressed }) => [
        side === 'me' ? styles.mineRow : styles.henchRow,
        styles.quote,
        { opacity: pressed ? 0.6 : 1 },
      ]}
    >
      <View style={side === 'me' ? styles.mineLine : styles.henchBubble}>
        <BubbleBody side={side} text={event.text} position="single" colors={colors} />
      </View>
      <View style={[styles.quoteHead, side === 'me' ? styles.repliesMine : styles.repliesHench]}>
        <Text style={[type.caption, { color: colors.secondaryLabel }]} numberOfLines={1}>
          {`In ${from}`}
        </Text>
        {onPress ? <Icon name="chevron.right" size={9} weight="semibold" color={colors.secondaryLabel} /> : null}
      </View>
    </Pressable>
  );
}

/** A task that was only words and didn't finish. */
export function EndedLine({ task }: { task: TaskEvent }) {
  const colors = usePalette();
  const failed = task.status === 'failed';
  const text = failed ? `Couldn’t answer${task.error ? `. ${task.error}` : '.'}` : 'Stopped';
  return (
    <View style={styles.ended} accessible accessibilityLabel={text}>
      <Icon
        name={failed ? 'exclamationmark.circle.fill' : 'stop.circle'}
        size={13}
        color={failed ? colors.red : colors.secondaryLabel}
      />
      <Text style={[type.footnote, styles.endedText, { color: failed ? colors.red : colors.secondaryLabel }]}>{text}</Text>
    </View>
  );
}

/** What Hench saved to its memory in a turn: a quiet line under its reply. */
export const MemoryLine = memo(function MemoryLine({ item }: { item: MemoryItem }) {
  const colors = usePalette();
  const label =
    item.state === 'running' ? 'Updating memory…' : item.state === 'failed' ? 'Couldn’t update memory' : 'Memory updated';
  const files = item.files.join(', ');
  const explain = () =>
    Alert.alert(
      label,
      `Hench keeps what it learns about you as plain files on your computer, in ~/Hench/memory${
        files ? ` (this time: ${files})` : ''
      }. You can open, change or delete them there.`,
    );
  return (
    <Pressable
      onPress={explain}
      accessibilityRole="button"
      accessibilityLabel={`${label}${files ? `: ${files}` : ''}`}
      accessibilityHint="Explains where Hench keeps its memory"
      hitSlop={6}
      style={({ pressed }) => [styles.quiet, { opacity: pressed ? 0.5 : 1 }]}
    >
      <Icon name="brain" size={12} color={item.state === 'failed' ? colors.orange : colors.secondaryLabel} />
      <Text style={[type.footnote, styles.quietText, { color: colors.secondaryLabel }]} numberOfLines={1}>
        {label}
        {files && item.state !== 'running' ? <Text style={{ color: colors.tertiaryLabel }}> · {files}</Text> : null}
      </Text>
    </Pressable>
  );
});

/** A turn that looked things up on the web (and did no work on the Mac): a quiet line that opens to what it read. */
export const WebLine = memo(function WebLine({ item }: { item: WebItem }) {
  const colors = usePalette();
  const [open, setOpen] = useState(false);
  const label = item.running ? item.current.title : 'Searched the web';
  const count = item.steps.length;
  return (
    <View style={styles.webWrap}>
      <Pressable
        onPress={() => {
          if (item.running) return;
          setOpen((value) => !value);
        }}
        accessibilityRole={item.running ? undefined : 'button'}
        accessibilityState={item.running ? undefined : { expanded: open }}
        accessibilityLabel={item.running ? label : `Searched the web: ${item.steps.map((step) => step.title).join(', ')}`}
        hitSlop={6}
        style={({ pressed }) => [styles.quiet, { opacity: pressed ? 0.5 : 1 }]}
      >
        <Icon name="globe" size={12} color={colors.secondaryLabel} />
        <Text style={[type.footnote, styles.quietText, { color: colors.secondaryLabel }]} numberOfLines={1}>
          {label}
          {!item.running && count > 1 ? <Text style={{ color: colors.tertiaryLabel }}> · {count}</Text> : null}
        </Text>
        {item.running ? (
          <ActivityIndicator size="small" color={colors.secondaryLabel} style={styles.quietSpinner} />
        ) : (
          <Disclosure open={open} size={9} color={colors.tertiaryLabel} />
        )}
      </Pressable>
      {open && !item.running ? (
        <Animated.View entering={fadeIn} exiting={fadeOut} style={styles.webSteps}>
          {item.steps.map((step) => (
            <Text key={step.id} style={[type.footnote, { color: colors.secondaryLabel }]} numberOfLines={2}>
              {step.title}
            </Text>
          ))}
        </Animated.View>
      ) : null}
    </View>
  );
});

/** "Today 9:41 AM", between messages, as Messages shows it. */
export function TimeLine({ at, now }: { at: number; now: number }) {
  const colors = usePalette();
  const { day, time } = dayAndTime(at, now);
  return (
    <Text style={[type.caption, styles.time, { color: colors.secondaryLabel }]} accessibilityRole="header">
      <Text style={styles.timeDay}>{day}</Text> {time}
    </Text>
  );
}

const styles = StyleSheet.create({
  bubble: { borderRadius: 19, paddingHorizontal: 13, paddingVertical: 8 },
  tail: { position: 'absolute', bottom: -8, width: 26, height: 11 },
  afterPhotos: { marginTop: 3, alignItems: 'flex-end' },
  thoughtBig: { position: 'absolute', left: -1, bottom: -3, width: 14, height: 14, borderRadius: 7 },
  thoughtSmall: { position: 'absolute', left: -6, bottom: -9, width: 6, height: 6, borderRadius: 3 },
  tailHench: { left: 0 },
  tailMine: { right: 0, transform: [{ scaleX: -1 }] },
  mineRow: { alignItems: 'flex-end' },
  mineLine: { flexDirection: 'row', alignItems: 'center', justifyContent: 'flex-end', maxWidth: '80%' },
  mineBubble: { flexShrink: 1 },
  failedIcon: { marginRight: 8 },
  henchRow: { alignItems: 'flex-start' },
  henchBubble: { maxWidth: '80%' },
  // Below the tail, which hangs 8 points under the bubble.
  status: { marginTop: 10, marginRight: 4, marginLeft: 48, textAlign: 'right' },
  receipt: { marginTop: 10, marginRight: 4, fontWeight: '500' },
  statusRow: { flexDirection: 'row', alignItems: 'center', gap: 4, marginTop: 10, marginRight: 4 },
  replies: { marginTop: 4, paddingVertical: 2 },
  repliesMine: { alignSelf: 'flex-end', marginRight: 6 },
  repliesHench: { alignSelf: 'flex-start', marginLeft: 6 },
  repliesText: { fontWeight: '600' },
  typing: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 5,
    borderRadius: 19,
    paddingHorizontal: 15,
    height: 38,
  },
  dot: { width: 8, height: 8, borderRadius: 4 },
  fromBottomLeft: { transformOrigin: 'left bottom' },
  quote: { marginTop: 4, marginBottom: 4 },
  quoteHead: { flexDirection: 'row', alignItems: 'center', gap: 4, marginTop: 4 },
  ended: { flexDirection: 'row', alignItems: 'center', gap: 6, marginTop: 6, marginLeft: 4 },
  endedText: { flexShrink: 1 },
  time: { textAlign: 'center', marginTop: 16, marginBottom: 2 },
  quiet: { flexDirection: 'row', alignItems: 'center', gap: 5, alignSelf: 'flex-start', marginTop: 6, marginLeft: 6 },
  quietText: { flexShrink: 1 },
  quietSpinner: { transform: [{ scale: 0.6 }], width: 14, height: 14 },
  webWrap: { alignItems: 'flex-start' },
  webSteps: { marginLeft: 23, marginTop: 4, gap: 3, maxWidth: '85%' },
  timeDay: { fontWeight: '600' },
});
