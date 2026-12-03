import * as Haptics from 'expo-haptics';
import { memo } from 'react';
import { ActivityIndicator, LayoutAnimation, Pressable, StyleSheet, Text, View } from 'react-native';

import type { FramePush } from '@/link/protocol';
import { formatClock, formatDuration, outcomeTitle, stepCountLabel, workLine, type WorkItem } from '@/state/fold';
import { useNow } from '@/state/hooks';

import { AppStack } from '../apps';
import { Icon } from '../Icon';
import { type, usePalette, type Palette } from '../theme';
import { LiveFrame, Pulse, StepList, StopButton } from '../work';

type Props = {
  work: WorkItem;
  expanded: boolean;
  highlighted: boolean;
  frame?: FramePush;
  onToggle: (key: string) => void;
  onStop: (taskId: string) => Promise<unknown>;
  onOpenLive: (taskId: string) => void;
};

/**
 * Work on the Mac, in the chat. While it runs: a compact bubble (where, the current step, how long, Stop) that opens to
 * the live picture and the steps. When it's over: one line ("Done in Mail · 4 steps") that opens to the steps.
 */
export const WorkBubble = memo(
  function WorkBubble({ work, expanded, highlighted, frame, onToggle, onStop, onOpenLive }: Props) {
    const colors = usePalette();
    const toggle = () => {
      LayoutAnimation.configureNext(LayoutAnimation.create(240, 'easeInEaseOut', 'opacity'));
      void Haptics.selectionAsync();
      onToggle(work.key);
    };
    const border = highlighted ? { borderColor: colors.accent, borderWidth: 2 } : { borderColor: 'transparent', borderWidth: 2 };
    return (
      <View style={[styles.bubble, border, { backgroundColor: colors.incoming }]}>
        {work.state === 'running' ? (
          <Running work={work} expanded={expanded} frame={frame} colors={colors} onToggle={toggle} onStop={onStop} onOpenLive={onOpenLive} />
        ) : (
          <Finished work={work} expanded={expanded} colors={colors} onToggle={toggle} />
        )}
      </View>
    );
  },
  (a, b) =>
    a.work.version === b.work.version &&
    a.work.position === b.work.position &&
    a.expanded === b.expanded &&
    a.highlighted === b.highlighted &&
    a.frame === b.frame,
);

function Running({
  work,
  expanded,
  frame,
  colors,
  onToggle,
  onStop,
  onOpenLive,
}: {
  work: WorkItem;
  expanded: boolean;
  frame?: FramePush;
  colors: Palette;
  onToggle: () => void;
  onStop: (taskId: string) => Promise<unknown>;
  onOpenLive: (taskId: string) => void;
}) {
  const now = useNow(1000);
  const elapsed = work.startedAt ? formatClock(now - work.startedAt) : '';
  const waiting = work.pending;
  const current = work.current;
  const line = waiting ? `Waiting for you: ${waiting.title}` : work.note ?? current?.title ?? 'Getting started';
  return (
    <View>
      <Pressable
        onPress={onToggle}
        accessibilityRole="button"
        accessibilityState={{ expanded }}
        accessibilityLabel={`${outcomeTitle(work)}. ${line}. ${elapsed}`}
        accessibilityHint={expanded ? 'Hides the steps' : 'Shows the steps and the live picture'}
        style={({ pressed }) => [styles.head, { opacity: pressed ? 0.7 : 1 }]}
      >
        <AppStack apps={work.apps} size={22} ring={colors.incoming} />
        <View style={styles.headText}>
          <View style={styles.titleRow}>
            <Text style={[type.subheadline, styles.title, { color: colors.label }]} numberOfLines={1}>
              {outcomeTitle(work)}
            </Text>
            <Text style={[type.footnote, styles.clock, { color: colors.secondaryLabel }]}>{elapsed}</Text>
          </View>
          <View style={styles.currentRow}>
            {waiting ? (
              <Icon name="hand.raised.fill" size={12} color={colors.orange} />
            ) : current?.status === 'running' ? (
              <Pulse color={colors.accent} size={7} />
            ) : (
              <ActivityIndicator size="small" color={colors.secondaryLabel} style={styles.smallSpinner} />
            )}
            <Text
              style={[type.footnote, { color: waiting ? colors.orange : colors.secondaryLabel, flex: 1 }]}
              numberOfLines={1}
            >
              {line}
            </Text>
          </View>
        </View>
      </Pressable>
      {expanded ? (
        <View style={styles.body}>
          {frame ? (
            <View style={styles.frame}>
              <LiveFrame frame={frame} onPress={() => onOpenLive(work.taskId)} />
            </View>
          ) : null}
          <StepList entries={work.entries} state={work.state} />
        </View>
      ) : null}
      <View style={[styles.footer, { borderTopColor: colors.separator }]}>
        <Pressable onPress={onToggle} hitSlop={8} style={styles.disclosure} accessibilityElementsHidden importantForAccessibility="no">
          <Text style={[type.footnote, { color: colors.secondaryLabel }]}>
            {expanded ? 'Hide' : stepCountLabel(work.stepCount)}
          </Text>
          <Icon name={expanded ? 'chevron.up' : 'chevron.down'} size={10} weight="semibold" color={colors.secondaryLabel} />
        </Pressable>
        <StopButton compact onStop={() => onStop(work.taskId)} />
      </View>
    </View>
  );
}

function Finished({
  work,
  expanded,
  colors,
  onToggle,
}: {
  work: WorkItem;
  expanded: boolean;
  colors: Palette;
  onToggle: () => void;
}) {
  const failed = work.state === 'failed';
  const error = failed ? work.task?.error : undefined;
  return (
    <View>
      <Pressable
        onPress={onToggle}
        accessibilityRole="button"
        accessibilityState={{ expanded }}
        accessibilityLabel={`${workLine(work)}${error ? `. ${error}` : ''}`}
        accessibilityHint={expanded ? 'Hides the steps' : 'Shows the steps'}
        style={({ pressed }) => [styles.line, { opacity: pressed ? 0.6 : 1 }]}
      >
        {failed ? (
          <Icon name="exclamationmark.circle.fill" size={20} color={colors.red} />
        ) : work.state === 'stopped' ? (
          <Icon name="stop.circle.fill" size={20} color={colors.secondaryLabel} />
        ) : (
          <AppStack apps={work.apps} size={18} ring={colors.incoming} />
        )}
        <Text style={[type.subheadline, styles.lineText, { color: colors.label }]} numberOfLines={2}>
          {outcomeTitle(work)}
          <Text style={{ color: colors.secondaryLabel }}> · {stepCountLabel(work.stepCount)}</Text>
        </Text>
        <Icon name={expanded ? 'chevron.up' : 'chevron.down'} size={11} weight="semibold" color={colors.tertiaryLabel} />
      </Pressable>
      {error ? <Text style={[type.footnote, styles.error, { color: colors.red }]}>{error}</Text> : null}
      {expanded ? (
        <View style={[styles.body, styles.finishedBody, { borderTopColor: colors.separator }]}>
          <StepList entries={work.entries} state={work.state} />
          {work.durationMs != null ? (
            <Text style={[type.footnote, styles.duration, { color: colors.secondaryLabel }]}>
              {stepCountLabel(work.stepCount)} in {formatDuration(work.durationMs)}
            </Text>
          ) : null}
        </View>
      ) : null}
    </View>
  );
}

const styles = StyleSheet.create({
  bubble: { alignSelf: 'flex-start', width: '86%', maxWidth: 380, borderRadius: 20, overflow: 'hidden' },
  head: { flexDirection: 'row', alignItems: 'center', gap: 10, paddingHorizontal: 12, paddingTop: 10, paddingBottom: 8 },
  headText: { flex: 1, gap: 2 },
  titleRow: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  title: { flex: 1, fontWeight: '600' },
  clock: { fontVariant: ['tabular-nums'] },
  currentRow: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  smallSpinner: { transform: [{ scale: 0.7 }], width: 12, height: 12 },
  body: { paddingHorizontal: 12, paddingBottom: 6 },
  frame: { marginBottom: 6 },
  footer: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    paddingLeft: 12,
    paddingRight: 8,
    paddingVertical: 7,
    borderTopWidth: StyleSheet.hairlineWidth,
  },
  disclosure: { flexDirection: 'row', alignItems: 'center', gap: 5 },
  line: { flexDirection: 'row', alignItems: 'center', gap: 10, paddingHorizontal: 12, paddingVertical: 10 },
  lineText: { flex: 1, fontWeight: '600' },
  error: { paddingLeft: 42, paddingRight: 12, marginTop: -4, paddingBottom: 10 },
  finishedBody: { borderTopWidth: StyleSheet.hairlineWidth, paddingTop: 6 },
  duration: { paddingTop: 4, paddingBottom: 4 },
});
