import * as Device from 'expo-device';
import { router, Stack } from 'expo-router';
import { useEffect, useMemo } from 'react';
import { ActionSheetIOS, Alert, Linking, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';

import { accessRows, openSettings, refreshAccess, requestAccess, useAccess, type AccessRow, type Capability } from '@/device/access';
import { link } from '@/link/controller';
import type { ThreadSummary } from '@/link/protocol';
import { appVersion } from '@/link/vault';
import { PRIVACY_URL, SITE_URL } from '@/state/consent';
import { isMainThread } from '@/state/events';
import { useMacAway, useMissingPermissions, useNow } from '@/state/hooks';
import { useLink } from '@/state/store';
import { Avatar } from '@/ui/Avatar';
import { plainText } from '@/ui/chat/markdown';
import { HeaderButton } from '@/ui/HeaderButton';
import { Icon, type SymbolName } from '@/ui/Icon';
import { type, usePalette, type Palette } from '@/ui/theme';
import { shortTime } from '@/ui/time';

/** Opens a reply thread over the conversation. */
function openThread(id: string) {
  router.dismissTo('/');
  router.push({ pathname: '/thread/[id]', params: { id } });
}

/** Hench's details, like a contact's in Messages: what it can use, its threads, its memory and how it thinks. */
export default function HenchDetails() {
  const colors = usePalette();
  const mac = useLink((state) => state.mac);
  const phase = useLink((state) => state.phase);
  const status = useLink((state) => state.status);
  const working = useLink((state) => state.tasks.some((task) => task.status === 'running'));
  const threads = useLink((state) => state.threads);
  const missing = useMissingPermissions();
  const away = useMacAway();
  const now = useNow(60_000);
  const side = useMemo(() => threads.filter((thread) => !isMainThread(thread)), [threads]);
  const alarms = useAccess((state) => state.alarms);
  const location = useAccess((state) => state.location);
  const onPhone = useMemo(() => accessRows({ alarms, location }), [alarms, location]);

  useEffect(() => {
    void refreshAccess();
  }, []);

  const computer =
    phase === 'online'
      ? away
        ? { word: 'Asleep or offline', color: colors.orange }
        : working
          ? { word: 'Working now', color: colors.accent }
          : missing.length > 0
            ? { word: 'Needs permission', color: colors.orange }
            : { word: 'Connected', color: colors.green }
      : phase === 'connecting'
        ? { word: 'Connecting…', color: colors.orange }
        : { word: 'Offline', color: colors.tertiaryLabel };

  const forget = () => {
    // The demo keeps nothing: leaving it is back to Set Up.
    if (mac?.demo) {
      router.dismissTo('/');
      void link.forget();
      return;
    }
    Alert.alert(
      'Forget this iPhone?',
      `${mac?.name ?? 'Your computer'} stops talking to this iPhone. Your conversation and Hench’s memory stay on it. To text Hench here again, set it up ${mac?.icloud ? 'again' : 'from your computer'}.`,
      [
        { text: 'Cancel', style: 'cancel' },
        {
          text: 'Forget',
          style: 'destructive',
          // Back to the conversation, which goes to Set Up once this iPhone is forgotten.
          onPress: () => {
            router.dismissTo('/');
            void link.forget();
          },
        },
      ],
    );
  };

  const confirmDelete = (thread: ThreadSummary) => {
    ActionSheetIOS.showActionSheetWithOptions(
      {
        title: thread.title,
        message: 'Deleting a thread deletes its replies for good.',
        options: ['Delete Thread', 'Cancel'],
        destructiveButtonIndex: 0,
        cancelButtonIndex: 1,
      },
      (index) => {
        if (index !== 0) return;
        link.deleteThread(thread.id).catch((error: unknown) => {
          Alert.alert('Couldn’t delete the thread', error instanceof Error ? error.message : 'Try again.');
        });
      },
    );
  };

  const planner = status?.planner;
  const plannerState = !planner
    ? null
    : planner.available && planner.signed_in
      ? { word: 'Ready', ok: true }
      : planner.available
        ? { word: 'Signed out', ok: false }
        : { word: 'Not available', ok: false };

  return (
    <ScrollView
      style={{ backgroundColor: colors.groupedBackground }}
      contentContainerStyle={styles.content}
      contentInsetAdjustmentBehavior="automatic"
    >
      <Stack.Screen
        options={{
          // Closes like a sheet on iOS 26: a symbol in the system's round glass, not text squeezed into it.
          headerRight: () => <HeaderButton symbol="xmark" label="Close" onPress={() => router.back()} />,
        }}
      />

      <View style={styles.hero} accessible accessibilityRole="header" accessibilityLabel="Hench, your personal concierge">
        <Avatar size={96} />
        <Text style={[type.title1, styles.heroName, { color: colors.label }]}>Hench</Text>
        <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>Your personal concierge</Text>
      </View>

      <Section
        title="Access"
        footer="Hench always asks before it sends, buys or deletes anything."
        colors={colors}
      >
        <NavRow
          symbol="laptopcomputer"
          label={mac?.name ?? 'Computer'}
          detail={computer.word}
          dot={computer.color}
          colors={colors}
          onPress={() => router.push('/hench/computer')}
          hint="Shows what Hench has done on it, and its permissions"
        />
        {onPhone.map((row, index) => (
          <PhoneRow key={row.capability} row={row} colors={colors} last={index === onPhone.length - 1} />
        ))}
      </Section>

      {side.length > 0 ? (
        <Section
          title="Threads"
          footer="Touch and hold a thread to delete it."
          colors={colors}
        >
          {side.map((thread, index) => (
            <ThreadRow
              key={thread.id}
              thread={thread}
              now={now}
              colors={colors}
              last={index === side.length - 1}
              onPress={() => openThread(thread.id)}
              onLongPress={() => confirmDelete(thread)}
            />
          ))}
        </Section>
      ) : null}

      <Section
        title="Memory"
        footer="Hench keeps its notes about you in the Hench folder on your computer."
        colors={colors}
      >
        <Row label="Kept in" value="~/Hench on your computer" colors={colors} last />
      </Section>

      <Section
        title="Thinking"
        footer={
          planner && !(planner.available && planner.signed_in)
            ? (planner.detail ?? 'Sign in to Claude Code on your computer.')
            : planner?.kind === 'claude_api'
              ? 'Using the API key saved on your computer.'
              : 'Using your own Claude account, on your computer.'
        }
        colors={colors}
      >
        <View
          style={[styles.row, { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth }]}
        >
          <Text style={[type.body, styles.rowLabel, { color: colors.label }]}>
            {planner?.kind === 'claude_api' ? 'Claude API' : 'Claude Code'}
          </Text>
          {plannerState ? (
            <View style={styles.rowValue}>
              <Icon
                name={plannerState.ok ? 'checkmark.circle.fill' : 'exclamationmark.circle.fill'}
                size={17}
                color={plannerState.ok ? colors.green : colors.orange}
              />
              <Text style={[type.body, { color: colors.secondaryLabel }]}>{plannerState.word}</Text>
            </View>
          ) : (
            <Text style={[type.body, { color: colors.secondaryLabel }]}>—</Text>
          )}
        </View>
        <Row label="Model" value={planner?.model ?? '—'} colors={colors} last />
      </Section>

      <View style={styles.section}>
        <View style={[styles.group, { backgroundColor: colors.card }]}>
          <LinkRow label="Hench for Mac" url={SITE_URL} colors={colors} />
          <LinkRow label="Privacy Policy" url={PRIVACY_URL} colors={colors} last />
        </View>
      </View>

      <View style={styles.section}>
        <View style={[styles.group, { backgroundColor: colors.card }]}>
          <Pressable
            onPress={forget}
            accessibilityRole="button"
            style={({ pressed }) => [styles.destructive, { backgroundColor: pressed ? colors.fill : 'transparent' }]}
          >
            <Text style={[type.body, { color: colors.red }]}>{mac?.demo ? 'Leave the Demo' : 'Forget This iPhone'}</Text>
          </Pressable>
        </View>
        <Text style={[type.footnote, styles.footer, styles.center, { color: colors.secondaryLabel }]}>
          Hench {appVersion()} on {Device.deviceName ?? 'this iPhone'}
        </Text>
      </View>
    </ScrollView>
  );
}

function Section({
  title,
  footer,
  colors,
  children,
}: {
  title: string;
  footer?: string;
  colors: Palette;
  children: React.ReactNode;
}) {
  return (
    <View style={styles.section}>
      <Text style={[type.footnote, styles.sectionTitle, { color: colors.secondaryLabel }]} accessibilityRole="header">
        {title.toUpperCase()}
      </Text>
      <View style={[styles.group, { backgroundColor: colors.card }]}>{children}</View>
      {footer ? <Text style={[type.footnote, styles.footer, { color: colors.secondaryLabel }]}>{footer}</Text> : null}
    </View>
  );
}

/** A page on Hench's site, opened in Safari. */
function LinkRow({ label, url, colors, last }: { label: string; url: string; colors: Palette; last?: boolean }) {
  return (
    <Pressable
      onPress={() => void Linking.openURL(url).catch(() => undefined)}
      accessibilityRole="link"
      style={({ pressed }) => [
        styles.row,
        { opacity: pressed ? 0.5 : 1 },
        !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth },
      ]}
    >
      <Text style={[type.body, styles.rowLabel, { color: colors.label }]}>{label}</Text>
      <Icon name="chevron.right" size={12} weight="semibold" color={colors.tertiaryLabel} />
    </Pressable>
  );
}

function Row({ label, value, colors, last }: { label: string; value: string; colors: Palette; last?: boolean }) {
  return (
    <View
      style={[
        styles.row,
        !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth },
      ]}
    >
      <Text style={[type.body, styles.rowLabel, { color: colors.label }]}>{label}</Text>
      <Text style={[type.body, styles.rowText, { color: colors.secondaryLabel }]} numberOfLines={1}>
        {value}
      </Text>
    </View>
  );
}

/** A row that opens another screen: an icon, a name, and how it is ("Connected"). */
function NavRow({
  symbol,
  label,
  detail,
  dot,
  colors,
  onPress,
  hint,
  last,
}: {
  symbol: SymbolName;
  label: string;
  detail: string;
  dot: string;
  colors: Palette;
  onPress: () => void;
  hint?: string;
  last?: boolean;
}) {
  return (
    <Pressable
      onPress={onPress}
      accessibilityRole="button"
      accessibilityLabel={`${label}, ${detail}`}
      accessibilityHint={hint}
      style={({ pressed }) => [styles.navRow, { backgroundColor: pressed ? colors.fill : 'transparent' }]}
    >
      <View style={[styles.tile, { backgroundColor: colors.accent }]}>
        <Icon name={symbol} size={17} color={colors.onAccent} />
      </View>
      <View
        style={[
          styles.navInner,
          !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth },
        ]}
      >
        <View style={styles.navText}>
          <Text style={[type.body, { color: colors.label }]} numberOfLines={1}>
            {label}
          </Text>
          <View style={styles.detail}>
            <View style={[styles.dot, { backgroundColor: dot }]} />
            <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{detail}</Text>
          </View>
        </View>
        <Icon name="chevron.right" size={12} weight="semibold" color={colors.tertiaryLabel} />
      </View>
    </Pressable>
  );
}

const PHONE_SYMBOLS: Record<Capability, SymbolName> = { alarms: 'alarm.fill', location: 'location.fill' };

/** Something Hench can use on this iPhone, how it is, and a button to allow it (Apple's prompt) or open Settings. */
function PhoneRow({ row, colors, last }: { row: AccessRow; colors: Palette; last?: boolean }) {
  const dot = row.tone === 'ok' ? colors.green : row.tone === 'off' ? colors.orange : colors.tertiaryLabel;
  const act = () => {
    if (row.action?.kind === 'settings') void openSettings();
    else if (row.action?.kind === 'allow') void requestAccess(row.capability);
  };
  return (
    <View style={styles.navRow}>
      <View style={[styles.tile, { backgroundColor: colors.accent }]}>
        <Icon name={PHONE_SYMBOLS[row.capability]} size={17} color={colors.onAccent} />
      </View>
      <View
        style={[
          styles.navInner,
          !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth },
        ]}
      >
        <View style={styles.navText} accessible accessibilityLabel={`${row.label}, ${row.detail}`}>
          <Text style={[type.body, { color: colors.label }]} numberOfLines={1}>
            {row.label}
          </Text>
          <View style={styles.detail}>
            <View style={[styles.dot, { backgroundColor: dot }]} />
            <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{row.detail}</Text>
          </View>
        </View>
        {row.action ? (
          <Pressable
            onPress={act}
            accessibilityRole="button"
            accessibilityLabel={row.action.kind === 'allow' ? `Set up ${row.label}` : `Open Settings for ${row.label}`}
            hitSlop={8}
            style={({ pressed }) => [styles.pill, { backgroundColor: pressed ? colors.fill : colors.secondaryFill }]}
          >
            <Text style={[type.subheadline, styles.pillText, { color: colors.accentText }]}>{row.action.label}</Text>
          </Pressable>
        ) : null}
      </View>
    </View>
  );
}

function ThreadRow({
  thread,
  now,
  colors,
  last,
  onPress,
  onLongPress,
}: {
  thread: ThreadSummary;
  now: number;
  colors: Palette;
  last: boolean;
  onPress: () => void;
  onLongPress: () => void;
}) {
  const working = thread.status === 'running';
  return (
    <Pressable
      onPress={onPress}
      onLongPress={onLongPress}
      accessibilityRole="button"
      accessibilityLabel={`${thread.title}. ${working ? 'Hench is answering. ' : ''}${plainText(thread.preview)}`}
      accessibilityHint="Opens the replies"
      accessibilityActions={[{ name: 'delete', label: 'Delete Thread' }]}
      onAccessibilityAction={(event) => {
        if (event.nativeEvent.actionName === 'delete') onLongPress();
      }}
      style={({ pressed }) => [styles.threadRow, { backgroundColor: pressed ? colors.fill : 'transparent' }]}
    >
      <View
        style={[
          styles.threadInner,
          !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth },
        ]}
      >
        <View style={styles.threadTop}>
          <Text style={[type.headline, styles.rowLabel, { color: colors.label }]} numberOfLines={1}>
            {thread.title}
          </Text>
          <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>
            {working ? 'Answering…' : shortTime(thread.updated_at, now)}
          </Text>
          <Icon name="chevron.right" size={12} weight="semibold" color={colors.tertiaryLabel} />
        </View>
        {thread.preview ? (
          <Text style={[type.subheadline, { color: colors.secondaryLabel }]} numberOfLines={2}>
            {plainText(thread.preview)}
          </Text>
        ) : null}
      </View>
    </Pressable>
  );
}

const styles = StyleSheet.create({
  content: { paddingHorizontal: 16, paddingBottom: 48 },
  hero: { alignItems: 'center', paddingTop: 4, paddingBottom: 8, gap: 4 },
  heroName: { fontWeight: '600', marginTop: 8 },
  section: { marginTop: 24 },
  sectionTitle: { marginLeft: 16, marginBottom: 7 },
  group: { borderRadius: 14, overflow: 'hidden' },
  footer: { marginHorizontal: 16, marginTop: 7 },
  center: { textAlign: 'center' },
  row: { flexDirection: 'row', alignItems: 'center', minHeight: 48, marginLeft: 16, paddingRight: 16, gap: 12 },
  rowLabel: { flex: 1 },
  rowText: { flexShrink: 1, textAlign: 'right' },
  rowValue: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  navRow: { flexDirection: 'row', alignItems: 'center', paddingLeft: 16, gap: 12 },
  tile: { width: 30, height: 30, borderRadius: 7, alignItems: 'center', justifyContent: 'center' },
  navInner: { flex: 1, flexDirection: 'row', alignItems: 'center', paddingVertical: 10, paddingRight: 16, gap: 8 },
  navText: { flex: 1, gap: 2 },
  detail: { flexDirection: 'row', alignItems: 'center', gap: 5 },
  dot: { width: 7, height: 7, borderRadius: 3.5 },
  pill: { borderRadius: 14, paddingHorizontal: 14, paddingVertical: 5 },
  pillText: { fontWeight: '600' },
  threadRow: { paddingLeft: 16 },
  threadInner: { paddingVertical: 11, paddingRight: 14, gap: 2 },
  threadTop: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  destructive: { minHeight: 48, alignItems: 'center', justifyContent: 'center' },
});
