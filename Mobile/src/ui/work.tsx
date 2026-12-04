import { BlurView } from 'expo-blur';
import * as Haptics from 'expo-haptics';
import { Image } from 'expo-image';
import { useEffect, useState } from 'react';
import { ActivityIndicator, Pressable, StyleSheet, Text, View } from 'react-native';
import Animated, {
  cancelAnimation,
  Easing,
  useAnimatedStyle,
  useReducedMotion,
  useSharedValue,
  withRepeat,
  withTiming,
} from 'react-native-reanimated';

import { isWebStep, type ApprovalEvent, type FramePush, type StepEvent, type TaskStatus } from '@/link/protocol';
import { stepLook, type StepLook, type WorkEntry } from '@/state/fold';
import { useLivePicture } from '@/state/hooks';

import { AppTile } from './apps';
import { Icon, type SymbolName } from './Icon';
import { entrance, fadeIn } from './motion';
import { Swap } from './Moving';
import { type, usePalette, type Palette } from './theme';

/**
 * The newest picture of the window being worked in: live on the local network, a screenshot every few seconds through
 * iCloud (no live dot then). Tapping it opens it full screen.
 */
export function LiveFrame({ frame, onPress, radius = 14 }: { frame: FramePush; onPress: () => void; radius?: number }) {
  const colors = usePalette();
  const live = useLivePicture();
  const aspect = frame.width > 0 && frame.height > 0 ? frame.width / frame.height : 1.5;
  return (
    <Pressable
      onPress={onPress}
      accessibilityRole="imagebutton"
      accessibilityLabel={`${live ? 'Live picture' : 'Picture'} of ${frame.app}${frame.window && frame.window !== frame.app ? `, ${frame.window}` : ''}`}
      accessibilityHint="Opens it full screen"
      style={({ pressed }) => ({ opacity: pressed ? 0.85 : 1 })}
    >
      <Image
        source={{ uri: `data:image/jpeg;base64,${frame.data}` }}
        style={[
          styles.frame,
          { aspectRatio: aspect, borderRadius: radius, borderColor: colors.imageBorder, backgroundColor: colors.fill },
        ]}
        contentFit="cover"
        transition={180}
        cachePolicy="none"
      />
      <BlurView intensity={60} tint="systemChromeMaterialDark" style={styles.caption}>
        {live ? <View style={[styles.liveDot, { backgroundColor: colors.red }]} /> : null}
        <Text style={[type.caption, styles.captionApp]} numberOfLines={1}>
          {frame.app}
        </Text>
        {frame.window && frame.window !== frame.app ? (
          <Text style={[type.caption, styles.captionWindow]} numberOfLines={1}>
            {frame.window}
          </Text>
        ) : null}
      </BlurView>
      <BlurView intensity={60} tint="systemChromeMaterialDark" style={styles.expand}>
        <Icon name="arrow.up.left.and.arrow.down.right" size={12} weight="semibold" color="#FFFFFF" />
      </BlurView>
    </Pressable>
  );
}

const VISIBLE_STEPS = 6;

/** A task's steps and the approvals they asked for, in order. Long lists start folded to the latest. */
export function StepList({ entries, state }: { entries: readonly WorkEntry[]; state: TaskStatus }) {
  const colors = usePalette();
  const reduced = useReducedMotion();
  const [showAll, setShowAll] = useState(false);
  // What was there when the list showed just shows; steps taken while it's open come in, and so do earlier ones shown.
  const [known] = useState(() => new Set(entries.slice(Math.max(0, entries.length - VISIBLE_STEPS)).map(entryId)));
  const hidden = showAll ? 0 : Math.max(0, entries.length - VISIBLE_STEPS);
  const shown = entries.slice(hidden);
  const enter = (entry: WorkEntry) => (known.has(entryId(entry)) ? undefined : entrance('lift', reduced));
  return (
    <View>
      {hidden > 0 ? (
        <Pressable
          onPress={() => setShowAll(true)}
          accessibilityRole="button"
          accessibilityLabel={`Show ${hidden} earlier ${hidden === 1 ? 'step' : 'steps'}`}
          style={styles.earlier}
          hitSlop={6}
        >
          <Icon name="chevron.up" size={11} weight="semibold" color={colors.secondaryLabel} />
          <Text style={[type.footnote, { color: colors.secondaryLabel }]}>
            {hidden} earlier {hidden === 1 ? 'step' : 'steps'}
          </Text>
        </Pressable>
      ) : null}
      {shown.map((entry) => (
        <Animated.View key={entryId(entry)} entering={enter(entry)}>
          {entry.kind === 'step' ? (
            <StepRow step={entry.step} look={stepLook(entry.step, state)} colors={colors} />
          ) : (
            <ApprovalRow approval={entry.approval} colors={colors} />
          )}
        </Animated.View>
      ))}
    </View>
  );
}

function entryId(entry: WorkEntry): string {
  return entry.kind === 'step' ? entry.step.id : entry.approval.id;
}

const STEP_LOOK: Record<StepLook, { symbol?: SymbolName; tint: keyof Palette; word: string }> = {
  running: { tint: 'secondaryLabel', word: 'in progress' },
  done: { symbol: 'checkmark.circle.fill', tint: 'green', word: 'done' },
  workedAround: { symbol: 'arrow.turn.down.right', tint: 'secondaryLabel', word: 'tried another way' },
  retrying: { symbol: 'arrow.turn.down.right', tint: 'secondaryLabel', word: 'didn’t work, trying another way' },
  failed: { symbol: 'xmark.circle.fill', tint: 'red', word: 'failed' },
  stopped: { symbol: 'minus.circle.fill', tint: 'secondaryLabel', word: 'didn’t happen' },
};

function StepRow({ step, look, colors }: { step: StepEvent; look: StepLook; colors: Palette }) {
  const { symbol, tint, word } = STEP_LOOK[look];
  const note =
    look === 'workedAround'
      ? 'Tried another way'
      : look === 'retrying'
        ? 'Trying another way'
        : look === 'failed' || look === 'stopped'
          ? step.error
          : undefined;
  const quiet = look === 'workedAround' || look === 'retrying' || look === 'stopped';
  return (
    <View
      style={styles.row}
      accessible
      accessibilityLabel={`${step.title}, ${word}${note && note !== 'Tried another way' ? `: ${note}` : ''}`}
    >
      <View style={{ opacity: quiet ? 0.55 : 1 }}>
        <AppTile name={isWebStep(step) ? 'Web' : step.app?.name} size={20} />
      </View>
      <View style={styles.rowText}>
        <Text
          style={[
            type.subheadline,
            {
              color: quiet ? colors.secondaryLabel : colors.label,
              fontWeight: look === 'running' ? '600' : '400',
            },
          ]}
        >
          {step.title}
        </Text>
        {note ? (
          <Text style={[type.footnote, { color: look === 'failed' ? colors.red : colors.secondaryLabel }]}>{note}</Text>
        ) : null}
      </View>
      <View style={styles.rowStatus}>
        <Swap state={look}>
          {look === 'running' ? (
            <ActivityIndicator size="small" color={colors.secondaryLabel} />
          ) : symbol ? (
            <Icon name={symbol} size={look === 'workedAround' || look === 'retrying' ? 13 : 16} weight="semibold" color={colors[tint]} />
          ) : null}
        </Swap>
      </View>
    </View>
  );
}

const APPROVAL_LOOK: Record<ApprovalEvent['status'], { symbol: SymbolName; tint: keyof Palette; word: string }> = {
  pending: { symbol: 'hand.raised.fill', tint: 'orange', word: 'Waiting for you' },
  approved: { symbol: 'checkmark.shield.fill', tint: 'green', word: 'You allowed it' },
  denied: { symbol: 'xmark.shield.fill', tint: 'secondaryLabel', word: 'You didn’t allow it' },
  expired: { symbol: 'clock.badge.xmark', tint: 'secondaryLabel', word: 'No answer in time' },
};

function ApprovalRow({ approval, colors }: { approval: ApprovalEvent; colors: Palette }) {
  const { symbol, tint, word } = APPROVAL_LOOK[approval.status];
  const what = approval.title.replace(/\?+\s*$/, '');
  return (
    <View style={styles.row} accessible accessibilityLabel={`${what}: ${word}`}>
      <Swap state={approval.status}>
        <View style={[styles.approvalIcon, { backgroundColor: colors.tertiaryFill }]}>
          <Icon name={symbol} size={12} color={colors[tint]} />
        </View>
      </Swap>
      <View style={styles.rowText}>
        <Text style={[type.subheadline, { color: colors.label }]}>{what}</Text>
        <Animated.Text
          key={approval.status}
          entering={fadeIn}
          style={[type.footnote, { color: approval.status === 'pending' ? colors.orange : colors.secondaryLabel }]}
        >
          {word}
        </Animated.Text>
      </View>
    </View>
  );
}

/** Stops the task. Shows "Stopping" until the Mac answers. */
export function StopButton({ onStop, compact }: { onStop: () => Promise<unknown>; compact?: boolean }) {
  const colors = usePalette();
  const [stopping, setStopping] = useState(false);
  const stop = async () => {
    if (stopping) return;
    setStopping(true);
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
    try {
      await onStop();
    } catch {
      setStopping(false);
    }
  };
  return (
    <Pressable
      onPress={stop}
      disabled={stopping}
      accessibilityRole="button"
      accessibilityLabel="Stop"
      accessibilityHint="Stops what Hench is doing on your computer"
      hitSlop={8}
      style={({ pressed }) => [
        styles.stop,
        compact && styles.stopCompact,
        { backgroundColor: colors.redSoft, opacity: pressed || stopping ? 0.6 : 1 },
      ]}
    >
      <Icon name="stop.fill" size={10} color={colors.red} />
      <Text style={[type.footnote, styles.stopText, { color: colors.red }]}>{stopping ? 'Stopping' : 'Stop'}</Text>
    </Pressable>
  );
}

/** A slow breathing dot that says "this is live", on the UI thread. */
export function Pulse({ color, size = 8 }: { color: string; size?: number }) {
  const breath = useSharedValue(0);
  useEffect(() => {
    breath.value = withRepeat(withTiming(1, { duration: 900, easing: Easing.inOut(Easing.quad) }), -1, true);
    return () => cancelAnimation(breath);
  }, [breath]);
  const style = useAnimatedStyle(() => ({ opacity: 1 - 0.7 * breath.value }));
  return <Animated.View style={[{ width: size, height: size, borderRadius: size / 2, backgroundColor: color }, style]} />;
}

const styles = StyleSheet.create({
  frame: { width: '100%', borderWidth: StyleSheet.hairlineWidth },
  caption: {
    position: 'absolute',
    left: 8,
    top: 8,
    maxWidth: '80%',
    flexDirection: 'row',
    alignItems: 'center',
    gap: 5,
    paddingHorizontal: 8,
    paddingVertical: 4,
    borderRadius: 12,
    overflow: 'hidden',
  },
  liveDot: { width: 6, height: 6, borderRadius: 3 },
  captionApp: { color: '#FFFFFF', fontWeight: '600' },
  captionWindow: { color: 'rgba(255,255,255,0.75)', flexShrink: 1 },
  expand: {
    position: 'absolute',
    right: 8,
    bottom: 8,
    width: 26,
    height: 26,
    borderRadius: 13,
    overflow: 'hidden',
    alignItems: 'center',
    justifyContent: 'center',
  },
  earlier: { flexDirection: 'row', alignItems: 'center', gap: 5, paddingVertical: 6 },
  row: { flexDirection: 'row', alignItems: 'flex-start', gap: 10, paddingVertical: 6 },
  rowText: { flex: 1, paddingTop: 1 },
  rowStatus: { width: 20, height: 22, alignItems: 'center', justifyContent: 'center' },
  approvalIcon: { width: 20, height: 20, borderRadius: 6, alignItems: 'center', justifyContent: 'center' },
  stop: { flexDirection: 'row', alignItems: 'center', gap: 5, paddingHorizontal: 12, height: 30, borderRadius: 15 },
  stopCompact: { height: 28, paddingHorizontal: 11 },
  stopText: { fontWeight: '600' },
});
