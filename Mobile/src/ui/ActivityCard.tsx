import { BlurView } from 'expo-blur';
import * as Haptics from 'expo-haptics';
import { Image } from 'expo-image';
import { useEffect, useState } from 'react';
import { ActivityIndicator, Animated, Easing, LayoutAnimation, Pressable, StyleSheet, Text, View } from 'react-native';

import type { FramePush, StepEvent } from '@/link/protocol';
import { formatClock, summaryLabel, type TaskBlock } from '@/state/fold';
import { useNow } from '@/state/hooks';

import { AppTile } from './apps';
import { Icon } from './Icon';
import { type, usePalette, type Palette } from './theme';

const VISIBLE_WHILE_RUNNING = 5;

/**
 * One task. While it runs: the newest picture of the window being worked in, the steps as a checklist, and Stop.
 * After: one line ("12 steps · 41s") that expands to the steps.
 */
export function ActivityCard({
  block,
  frame,
  onStop,
  onOpenLive,
}: {
  block: TaskBlock;
  frame?: FramePush;
  onStop: () => Promise<void>;
  onOpenLive: () => void;
}) {
  return block.state === 'running' ? (
    <LiveCard block={block} frame={frame} onStop={onStop} onOpenLive={onOpenLive} />
  ) : (
    <FinishedCard block={block} />
  );
}

function LiveCard({
  block,
  frame,
  onStop,
  onOpenLive,
}: {
  block: TaskBlock;
  frame?: FramePush;
  onStop: () => Promise<void>;
  onOpenLive: () => void;
}) {
  const colors = usePalette();
  const now = useNow(1000);
  const [stopping, setStopping] = useState(false);
  const [showAll, setShowAll] = useState(false);
  const hidden = showAll ? 0 : Math.max(0, block.steps.length - VISIBLE_WHILE_RUNNING);
  const steps = block.steps.slice(hidden);
  const elapsed = block.startedAt ? now - block.startedAt : 0;

  const stop = async () => {
    setStopping(true);
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
    try {
      await onStop();
    } catch {
      setStopping(false);
    }
  };

  return (
    <View style={[styles.card, { backgroundColor: colors.raised }]}>
      {frame ? <LiveFrame frame={frame} colors={colors} onPress={onOpenLive} /> : null}
      <View style={styles.steps}>
        {hidden > 0 ? (
          <Pressable
            onPress={() => {
              LayoutAnimation.easeInEaseOut();
              setShowAll(true);
            }}
            accessibilityRole="button"
            style={styles.earlier}
          >
            <Text style={[type.footnote, { color: colors.secondaryLabel }]}>
              {hidden} earlier {hidden === 1 ? 'step' : 'steps'}
            </Text>
            <Icon name="chevron.up" size={11} weight="semibold" color={colors.secondaryLabel} />
          </Pressable>
        ) : null}
        {steps.length === 0 ? (
          <View style={styles.stepRow}>
            <View style={[styles.placeholderTile, { backgroundColor: colors.fill }]} />
            <Text style={[type.subheadline, styles.stepTitle, { color: colors.secondaryLabel }]}>Getting started</Text>
            <ActivityIndicator size="small" color={colors.secondaryLabel} />
          </View>
        ) : (
          steps.map((step) => <StepRow key={step.id} step={step} colors={colors} live />)
        )}
      </View>
      <View style={[styles.footer, { borderTopColor: colors.separator }]}>
        <View style={styles.working}>
          <Pulse color={colors.accent} />
          <Text style={[type.footnote, { color: colors.secondaryLabel, fontVariant: ['tabular-nums'] }]}>
            Working · {formatClock(elapsed)}
          </Text>
        </View>
        <Pressable
          onPress={stop}
          disabled={stopping}
          accessibilityRole="button"
          accessibilityLabel="Stop the task"
          style={({ pressed }) => [
            styles.stop,
            { backgroundColor: colors.redSoft, opacity: pressed || stopping ? 0.6 : 1 },
          ]}
        >
          <Icon name="stop.fill" size={11} color={colors.red} />
          <Text style={[type.subheadline, styles.stopText, { color: colors.red }]}>
            {stopping ? 'Stopping' : 'Stop'}
          </Text>
        </Pressable>
      </View>
    </View>
  );
}

function LiveFrame({ frame, colors, onPress }: { frame: FramePush; colors: Palette; onPress: () => void }) {
  const aspect = frame.width > 0 && frame.height > 0 ? frame.width / frame.height : 1.5;
  return (
    <Pressable
      onPress={onPress}
      accessibilityRole="imagebutton"
      accessibilityLabel={`${frame.app}, ${frame.window}. Opens full screen.`}
      style={({ pressed }) => [styles.frameWrap, { opacity: pressed ? 0.85 : 1 }]}
    >
      <Image
        source={{ uri: `data:image/jpeg;base64,${frame.data}` }}
        style={[styles.frame, { aspectRatio: aspect, borderColor: colors.imageBorder, backgroundColor: colors.fill }]}
        contentFit="cover"
        transition={180}
        cachePolicy="none"
      />
      <BlurView intensity={60} tint="systemChromeMaterialDark" style={styles.caption}>
        <AppTile name={frame.app} size={18} />
        <Text style={[type.footnote, styles.captionApp]} numberOfLines={1}>
          {frame.app}
        </Text>
        {frame.window && frame.window !== frame.app ? (
          <Text style={[type.footnote, styles.captionWindow]} numberOfLines={1}>
            {frame.window}
          </Text>
        ) : null}
      </BlurView>
      <BlurView intensity={60} tint="systemChromeMaterialDark" style={styles.expand}>
        <Icon name="arrow.up.left.and.arrow.down.right" size={13} weight="semibold" color="#FFFFFF" />
      </BlurView>
    </Pressable>
  );
}

function FinishedCard({ block }: { block: TaskBlock }) {
  const colors = usePalette();
  const [open, setOpen] = useState(false);
  const { task } = block;
  const look =
    block.state === 'done'
      ? { symbol: 'checkmark.circle.fill' as const, tint: colors.green, title: task?.summary ?? 'Done' }
      : block.state === 'failed'
        ? { symbol: 'xmark.circle.fill' as const, tint: colors.red, title: task?.summary ?? 'Couldn’t finish' }
        : { symbol: 'stop.circle.fill' as const, tint: colors.secondaryLabel, title: task?.summary ?? 'Stopped' };

  return (
    <View style={[styles.card, { backgroundColor: colors.raised }]}>
      <Pressable
        onPress={() => {
          LayoutAnimation.configureNext(LayoutAnimation.create(220, 'easeInEaseOut', 'opacity'));
          setOpen((value) => !value);
          void Haptics.selectionAsync();
        }}
        accessibilityRole="button"
        accessibilityState={{ expanded: open }}
        accessibilityHint={open ? 'Hides the steps' : 'Shows the steps'}
        style={({ pressed }) => [styles.summary, { opacity: pressed ? 0.6 : 1 }]}
      >
        <Icon name={look.symbol} size={22} color={look.tint} />
        <View style={styles.summaryText}>
          <Text style={[type.subheadline, styles.summaryTitle, { color: colors.label }]} numberOfLines={2}>
            {look.title}
          </Text>
          <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{summaryLabel(block)}</Text>
        </View>
        <Icon name={open ? 'chevron.up' : 'chevron.down'} size={13} weight="semibold" color={colors.tertiaryLabel} />
      </Pressable>
      {block.state === 'failed' && task?.error ? (
        <Text style={[type.footnote, styles.taskError, { color: colors.red }]}>{task.error}</Text>
      ) : null}
      {open ? (
        <View style={[styles.steps, styles.finishedSteps, { borderTopColor: colors.separator }]}>
          {block.steps.map((step) => (
            <StepRow key={step.id} step={step} colors={colors} />
          ))}
        </View>
      ) : null}
    </View>
  );
}

function StepRow({ step, colors, live }: { step: StepEvent; colors: Palette; live?: boolean }) {
  const running = step.status === 'running';
  const failed = step.status === 'failed';
  const titleColor = running || failed || !live ? colors.label : colors.secondaryLabel;
  return (
    <View style={styles.stepRow} accessible accessibilityLabel={`${step.title}, ${statusWord(step)}`}>
      <AppTile name={step.app?.name} size={22} />
      <View style={styles.stepTitle}>
        <Text style={[type.subheadline, { color: titleColor, fontWeight: running ? '600' : '400' }]}>{step.title}</Text>
        {failed && step.error ? (
          <Text style={[type.footnote, { color: colors.red, marginTop: 2 }]}>{step.error}</Text>
        ) : null}
      </View>
      <View style={styles.stepStatus}>
        {running ? (
          <ActivityIndicator size="small" color={colors.secondaryLabel} />
        ) : failed ? (
          <Icon name="xmark.circle.fill" size={18} color={colors.red} />
        ) : (
          <Icon name="checkmark.circle.fill" size={18} color={colors.green} />
        )}
      </View>
    </View>
  );
}

function statusWord(step: StepEvent) {
  switch (step.status) {
    case 'running':
      return 'in progress';
    case 'failed':
      return `failed${step.error ? `: ${step.error}` : ''}`;
    default:
      return 'done';
  }
}

/** A slow breathing dot that says "this is live". */
function Pulse({ color }: { color: string }) {
  const [value] = useState(() => new Animated.Value(0));
  useEffect(() => {
    const loop = Animated.loop(
      Animated.sequence([
        Animated.timing(value, { toValue: 1, duration: 900, easing: Easing.inOut(Easing.quad), useNativeDriver: true }),
        Animated.timing(value, { toValue: 0, duration: 900, easing: Easing.inOut(Easing.quad), useNativeDriver: true }),
      ]),
    );
    loop.start();
    return () => loop.stop();
  }, [value]);
  return (
    <Animated.View
      style={[
        styles.pulse,
        { backgroundColor: color, opacity: value.interpolate({ inputRange: [0, 1], outputRange: [1, 0.35] }) },
      ]}
    />
  );
}

const styles = StyleSheet.create({
  card: { borderRadius: 22, overflow: 'hidden' },
  frameWrap: { padding: 6, paddingBottom: 0 },
  frame: { width: '100%', borderRadius: 16, borderWidth: StyleSheet.hairlineWidth },
  caption: {
    position: 'absolute',
    left: 16,
    top: 16,
    maxWidth: '78%',
    flexDirection: 'row',
    alignItems: 'center',
    gap: 6,
    paddingLeft: 5,
    paddingRight: 10,
    paddingVertical: 5,
    borderRadius: 14,
    overflow: 'hidden',
  },
  captionApp: { color: '#FFFFFF', fontWeight: '600' },
  captionWindow: { color: 'rgba(255,255,255,0.75)', flexShrink: 1 },
  expand: {
    position: 'absolute',
    right: 16,
    bottom: 10,
    width: 28,
    height: 28,
    borderRadius: 14,
    overflow: 'hidden',
    alignItems: 'center',
    justifyContent: 'center',
  },
  steps: { paddingHorizontal: 16, paddingTop: 12, paddingBottom: 4 },
  finishedSteps: { borderTopWidth: StyleSheet.hairlineWidth, paddingTop: 10, paddingBottom: 8 },
  earlier: { flexDirection: 'row', alignItems: 'center', gap: 4, paddingBottom: 8 },
  stepRow: { flexDirection: 'row', alignItems: 'flex-start', gap: 12, paddingVertical: 7 },
  placeholderTile: { width: 22, height: 22, borderRadius: 6 },
  stepTitle: { flex: 1, paddingTop: 1 },
  stepStatus: { width: 20, height: 22, alignItems: 'center', justifyContent: 'center' },
  footer: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    marginTop: 8,
    paddingHorizontal: 16,
    paddingVertical: 10,
    borderTopWidth: StyleSheet.hairlineWidth,
  },
  working: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  pulse: { width: 8, height: 8, borderRadius: 4 },
  stop: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 6,
    paddingHorizontal: 14,
    height: 32,
    borderRadius: 16,
  },
  stopText: { fontWeight: '600' },
  summary: { flexDirection: 'row', alignItems: 'center', gap: 12, paddingHorizontal: 16, paddingVertical: 14 },
  summaryText: { flex: 1, gap: 1 },
  summaryTitle: { fontWeight: '600' },
  taskError: { paddingHorizontal: 16, marginTop: -6, paddingBottom: 12, paddingLeft: 50 },
});
