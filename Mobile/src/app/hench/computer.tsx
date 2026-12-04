import { router, Stack, useIsFocused } from 'expo-router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import { Pressable, RefreshControl, SectionList, StyleSheet, Text, useWindowDimensions, View } from 'react-native';

import { CLOUD_HOST } from '@/link/cloud';
import { link } from '@/link/controller';
import { isWebStep, MAIN_THREAD_ID, type StepEvent, type TaskSummary } from '@/link/protocol';
import { formatClock, formatDuration, inApps, stepCountLabel } from '@/state/fold';
import { PERMISSION_NAMES, useMacAway, useMissingPermissions, useNow } from '@/state/hooks';
import { useLink, type LinkState } from '@/state/store';
import { AppStack, AppTile } from '@/ui/apps';
import { Icon } from '@/ui/Icon';
import { type, usePalette, type Palette } from '@/ui/theme';
import { dayHeading, shortTime } from '@/ui/time';
import { LiveFrame, Pulse, StopButton } from '@/ui/work';

/** Closes Hench's details on the conversation (or the reply thread) a task ran in, scrolled to its work. */
function openTask(task: TaskSummary) {
  link.focus(task.thread_id, `work:${task.task_id}`);
  router.dismissTo('/');
  if (task.thread_id !== MAIN_THREAD_ID) router.push({ pathname: '/thread/[id]', params: { id: task.thread_id } });
}

function latestStep(state: LinkState, taskId: string): StepEvent | undefined {
  for (const events of Object.values(state.events)) {
    for (let index = events.length - 1; index >= 0; index -= 1) {
      const event = events[index];
      if (event.kind === 'step' && event.task_id === taskId && !isWebStep(event)) return event;
    }
  }
  return undefined;
}

function pendingApprovalTitle(state: LinkState, taskId: string): string | undefined {
  for (const events of Object.values(state.events)) {
    for (const event of events) {
      if (event.kind === 'approval' && event.task_id === taskId && event.status === 'pending') return event.title;
    }
  }
  return undefined;
}

type Section = { title: string; data: TaskSummary[] };

/**
 * The computer Hench uses: what it does there now (with its live picture), the permissions it has there, what it has
 * done, by day, and the Mac's version and address.
 */
export default function Computer() {
  const colors = usePalette();
  const mac = useLink((state) => state.mac);
  const phase = useLink((state) => state.phase);
  const host = useLink((state) => state.host);
  const status = useLink((state) => state.status);
  const tasks = useLink((state) => state.tasks);
  const loaded = useLink((state) => state.tasksLoaded);
  const missing = useMissingPermissions();
  const away = useMacAway();
  const isFocused = useIsFocused();
  const now = useNow(60_000);
  const [refreshing, setRefreshing] = useState(false);

  const running = tasks.find((task) => task.status === 'running');
  const runningId = running?.task_id;
  // The picture streams while this screen is in front (through iCloud, a screenshot every few seconds).
  useEffect(() => (runningId && isFocused ? link.watch(runningId) : undefined), [runningId, isFocused]);

  const sections = useMemo<Section[]>(() => {
    const out: Section[] = [];
    for (const task of tasks) {
      if (task.status === 'running') continue;
      const title = dayHeading(task.started_at, now);
      const last = out[out.length - 1];
      if (last?.title === title) last.data.push(task);
      else out.push({ title, data: [task] });
    }
    return out;
  }, [tasks, now]);

  const refresh = useCallback(async () => {
    setRefreshing(true);
    await link.refreshTasks().catch(() => {});
    setRefreshing(false);
  }, []);

  const address = host ?? mac?.last_host ?? mac?.hosts[0];
  const connected = host === CLOUD_HOST ? 'Connected through iCloud' : 'Connected';
  const connection =
    phase === 'online'
      ? away
        ? { word: 'Asleep or offline · Hench gets your messages once it’s back', color: colors.orange }
        : { word: running ? `${connected} · Hench is working on it` : connected, color: colors.green }
      : phase === 'connecting'
        ? { word: 'Connecting…', color: colors.orange }
        : { word: 'Offline', color: colors.tertiaryLabel };

  return (
    <>
      <Stack.Screen options={{ title: mac?.name ?? 'Computer' }} />
      <SectionList
        style={{ backgroundColor: colors.groupedBackground }}
        sections={sections}
        keyExtractor={(task) => task.task_id}
        contentInsetAdjustmentBehavior="automatic"
        contentContainerStyle={styles.content}
        stickySectionHeadersEnabled={false}
        refreshControl={phase === 'online' ? <RefreshControl refreshing={refreshing} onRefresh={refresh} /> : undefined}
        ListHeaderComponent={
          <View style={styles.header}>
            <View style={styles.connection} accessible accessibilityLabel={connection.word}>
              <View style={[styles.dot, { backgroundColor: connection.color }]} />
              <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>{connection.word}</Text>
            </View>
            {running ? <NowCard task={running} colors={colors} /> : null}
            <Permissions permissions={status?.permissions} missing={missing} colors={colors} />
            {loaded && tasks.length === 0 ? <Empty colors={colors} /> : null}
          </View>
        }
        ListFooterComponent={
          <View style={styles.about}>
            <Text
              style={[type.footnote, styles.sectionTitle, { color: colors.secondaryLabel }]}
              accessibilityRole="header"
            >
              ABOUT
            </Text>
            <View style={[styles.group, { backgroundColor: colors.card }]}>
              <InfoRow label="Hench on the computer" value={status?.version ?? '—'} colors={colors} />
              <InfoRow
                label="Address"
                value={address === CLOUD_HOST ? 'Through iCloud' : (address ?? '—')}
                colors={colors}
                last
              />
            </View>
          </View>
        }
        renderSectionHeader={({ section }) => (
          <Text
            style={[type.footnote, styles.sectionTitle, { color: colors.secondaryLabel }]}
            accessibilityRole="header"
          >
            {section.title.toUpperCase()}
          </Text>
        )}
        renderItem={({ item, index, section }) => (
          <TaskRow task={item} first={index === 0} last={index === section.data.length - 1} colors={colors} now={now} />
        )}
      />
    </>
  );
}

/** The work running now: its live picture, the message it answers, the current step, and Stop. */
function NowCard({ task, colors }: { task: TaskSummary; colors: Palette }) {
  const frame = useLink((state) => state.frames[task.task_id]);
  const step = useLink((state) => latestStep(state, task.task_id));
  const waiting = useLink((state) => pendingApprovalTitle(state, task.task_id));
  const now = useNow(1000);
  const line = waiting ? `Waiting for you: ${waiting}` : (step?.title ?? 'Getting started');
  return (
    <View style={[styles.now, { backgroundColor: colors.card }]}>
      <View style={styles.nowHead}>
        <Pulse color={colors.accent} />
        <Text style={[type.footnote, styles.nowLabel, { color: colors.accentText }]}>WORKING NOW</Text>
        <Text style={[type.footnote, styles.clock, { color: colors.secondaryLabel }]}>
          {formatClock(now - task.started_at)}
        </Text>
      </View>
      {frame ? (
        <LiveFrame
          frame={frame}
          radius={12}
          onPress={() => router.push({ pathname: '/live/[taskId]', params: { taskId: task.task_id } })}
        />
      ) : null}
      <Text style={[type.headline, { color: colors.label }]} numberOfLines={3}>
        {task.title || 'Working on your computer'}
      </Text>
      <View style={styles.nowStep} accessible accessibilityLabel={line}>
        {waiting ? (
          <Icon name="hand.raised.fill" size={16} color={colors.orange} />
        ) : (
          <AppTile name={step?.app?.name ?? task.apps.at(-1)} size={20} />
        )}
        <Text
          style={[type.subheadline, { color: waiting ? colors.orange : colors.secondaryLabel, flex: 1 }]}
          numberOfLines={2}
        >
          {line}
        </Text>
      </View>
      <View style={styles.nowActions}>
        <Pressable
          onPress={() => openTask(task)}
          accessibilityRole="button"
          accessibilityHint="Opens the conversation it’s part of"
          hitSlop={8}
          style={({ pressed }) => [styles.open, { opacity: pressed ? 0.5 : 1 }]}
        >
          <Text style={[type.subheadline, styles.openText, { color: colors.accentText }]}>Show in Conversation</Text>
          <Icon name="chevron.right" size={11} weight="semibold" color={colors.accentText} />
        </Pressable>
        <StopButton onStop={() => link.stopTask(task.task_id)} />
      </View>
    </View>
  );
}

const STATUS: Record<TaskSummary['status'], (task: TaskSummary) => string> = {
  running: (task) => `Working${inApps(task.apps)}`,
  done: (task) => `Done${inApps(task.apps)}`,
  failed: (task) => `Couldn’t finish${inApps(task.apps)}`,
  stopped: () => 'Stopped',
  waiting: () => 'Waiting for your computer to be unlocked',
};

function TaskRow({
  task,
  first,
  last,
  colors,
  now,
}: {
  task: TaskSummary;
  first: boolean;
  last: boolean;
  colors: Palette;
  now: number;
}) {
  const status = STATUS[task.status](task);
  const detail = `${stepCountLabel(task.step_count)}${
    task.ended_at ? ` · ${formatDuration(task.ended_at - task.started_at)}` : ''
  }`;
  const statusColor = task.status === 'failed' ? colors.red : colors.secondaryLabel;
  const large = useWindowDimensions().fontScale >= 1.6;
  return (
    <Pressable
      onPress={() => openTask(task)}
      accessibilityRole="button"
      accessibilityLabel={`${task.title}. ${status}, ${detail}. ${shortTime(task.started_at, now)}`}
      accessibilityHint="Opens it in the conversation"
      style={({ pressed }) => [
        styles.row,
        {
          backgroundColor: pressed ? colors.fill : colors.card,
          borderTopLeftRadius: first ? 14 : 0,
          borderTopRightRadius: first ? 14 : 0,
          borderBottomLeftRadius: last ? 14 : 0,
          borderBottomRightRadius: last ? 14 : 0,
        },
      ]}
    >
      <View style={styles.rowIcon}>
        <AppStack apps={task.apps} size={26} ring={colors.card} max={2} />
      </View>
      <View
        style={[
          styles.rowInner,
          !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth },
        ]}
      >
        <View style={[styles.rowTop, large && styles.rowTopStacked]}>
          <Text style={[type.body, styles.rowTitle, { color: colors.label }]} numberOfLines={large ? 4 : 2}>
            {task.title || 'Work on your computer'}
          </Text>
          <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{shortTime(task.started_at, now)}</Text>
        </View>
        <View style={styles.rowStatus}>
          {task.status === 'failed' ? (
            <Icon name="exclamationmark.circle.fill" size={12} color={colors.red} />
          ) : task.status === 'stopped' ? (
            <Icon name="stop.circle" size={12} color={colors.secondaryLabel} />
          ) : null}
          <Text style={[type.footnote, { color: statusColor, flexShrink: 1 }]} numberOfLines={large ? 2 : 1}>
            {status}
            <Text style={{ color: colors.secondaryLabel }}> · {detail}</Text>
          </Text>
        </View>
      </View>
      <Icon name="chevron.right" size={12} weight="semibold" color={colors.tertiaryLabel} style={styles.chevron} />
    </Pressable>
  );
}

function Empty({ colors }: { colors: Palette }) {
  return (
    <View style={styles.empty}>
      <Icon name="laptopcomputer" size={40} color={colors.tertiaryLabel} />
      <Text style={[type.headline, styles.center, { color: colors.label }]}>Nothing done on it yet</Text>
      <Text style={[type.subheadline, styles.center, { color: colors.secondaryLabel }]}>
        When something you ask needs your computer (an email, an order, tidying files), Hench does it in your own apps,
        and it shows up here as it happens.
      </Text>
    </View>
  );
}

/** What Hench may do on the Mac. Without them it can still talk, but not use the computer. */
function Permissions({
  permissions,
  missing,
  colors,
}: {
  permissions?: Record<keyof typeof PERMISSION_NAMES, boolean>;
  missing: string[];
  colors: Palette;
}) {
  const keys = Object.keys(PERMISSION_NAMES) as (keyof typeof PERMISSION_NAMES)[];
  return (
    <View>
      <Text
        style={[type.footnote, styles.sectionTitle, styles.firstTitle, { color: colors.secondaryLabel }]}
        accessibilityRole="header"
      >
        PERMISSIONS ON THIS MAC
      </Text>
      <View style={[styles.group, { backgroundColor: colors.card }]}>
        {keys.map((key, index) => {
          const allowed = permissions?.[key];
          return (
            <View
              key={key}
              style={[
                styles.info,
                index < keys.length - 1 && {
                  borderBottomColor: colors.separator,
                  borderBottomWidth: StyleSheet.hairlineWidth,
                },
              ]}
            >
              <Text style={[type.body, styles.infoLabel, { color: colors.label }]}>{PERMISSION_NAMES[key]}</Text>
              {allowed === undefined ? (
                <Text style={[type.body, { color: colors.secondaryLabel }]}>—</Text>
              ) : (
                <View style={styles.infoValue}>
                  <Icon
                    name={allowed ? 'checkmark.circle.fill' : 'xmark.circle.fill'}
                    size={17}
                    color={allowed ? colors.green : colors.red}
                  />
                  <Text style={[type.body, { color: colors.secondaryLabel }]}>
                    {allowed ? 'Allowed' : 'Not allowed'}
                  </Text>
                </View>
              )}
            </View>
          );
        })}
      </View>
      <Text
        style={[type.footnote, styles.footer, { color: missing.length > 0 ? colors.orange : colors.secondaryLabel }]}
      >
        {missing.length > 0
          ? 'Hench can still talk, but needs these to use your computer. Allow them on the computer in System Settings › Privacy & Security.'
          : 'Hench needs these to use your computer. Change them on the computer in System Settings › Privacy & Security.'}
      </Text>
    </View>
  );
}

function InfoRow({ label, value, colors, last }: { label: string; value: string; colors: Palette; last?: boolean }) {
  return (
    <View
      style={[
        styles.info,
        !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth },
      ]}
    >
      <Text style={[type.body, styles.infoLabel, { color: colors.label }]}>{label}</Text>
      <Text style={[type.body, styles.infoText, { color: colors.secondaryLabel }]} numberOfLines={1}>
        {value}
      </Text>
    </View>
  );
}

const styles = StyleSheet.create({
  content: { paddingHorizontal: 16, paddingBottom: 32 },
  header: { gap: 14, paddingBottom: 4 },
  connection: { flexDirection: 'row', alignItems: 'center', gap: 6, marginLeft: 4, marginTop: 2 },
  dot: { width: 8, height: 8, borderRadius: 4 },
  now: { borderRadius: 18, padding: 14, gap: 10 },
  nowHead: { flexDirection: 'row', alignItems: 'center', gap: 7 },
  nowLabel: { flex: 1, fontWeight: '600', letterSpacing: 0.3 },
  clock: { fontVariant: ['tabular-nums'] },
  nowStep: { flexDirection: 'row', alignItems: 'center', gap: 9 },
  nowActions: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginTop: 2 },
  open: { flexDirection: 'row', alignItems: 'center', gap: 4 },
  openText: { fontWeight: '600' },
  sectionTitle: { marginTop: 22, marginBottom: 7, marginLeft: 16 },
  row: { flexDirection: 'row', alignItems: 'center', paddingLeft: 12 },
  rowIcon: { width: 56, alignItems: 'flex-start' },
  rowInner: { flex: 1, paddingVertical: 11, paddingRight: 8, gap: 3 },
  rowTop: { flexDirection: 'row', alignItems: 'flex-start', gap: 8 },
  rowTopStacked: { flexDirection: 'column', gap: 2 },
  rowTitle: { flex: 1 },
  rowStatus: { flexDirection: 'row', alignItems: 'center', gap: 5 },
  chevron: { marginRight: 12 },
  empty: { alignItems: 'center', gap: 8, paddingTop: 28, paddingHorizontal: 24 },
  firstTitle: { marginTop: 8 },
  group: { borderRadius: 14, overflow: 'hidden' },
  footer: { marginHorizontal: 16, marginTop: 7 },
  info: { flexDirection: 'row', alignItems: 'center', minHeight: 48, marginLeft: 16, paddingRight: 16, gap: 12 },
  infoLabel: { flex: 1 },
  infoText: { flexShrink: 1, textAlign: 'right' },
  infoValue: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  about: { marginTop: 8 },
  center: { textAlign: 'center' },
});
