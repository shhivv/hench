import { Redirect, router, Stack } from 'expo-router';
import { useRef } from 'react';
import { ActionSheetIOS, ActivityIndicator, FlatList, KeyboardAvoidingView, Pressable, StyleSheet, Text, View } from 'react-native';

import { link } from '@/link/controller';
import type { ThreadSummary } from '@/link/protocol';
import { useAttention, useNow } from '@/state/hooks';
import { useLink, type Phase } from '@/state/store';
import { AppTile } from '@/ui/apps';
import { Banner } from '@/ui/Banner';
import { Composer, type ComposerHandle } from '@/ui/Composer';
import { Icon } from '@/ui/Icon';
import { type, usePalette, type Palette } from '@/ui/theme';
import { shortTime } from '@/ui/time';
import { useKeyboardOpen } from '@/ui/useKeyboardOpen';

const SUGGESTIONS = [
  { app: 'Mail', text: 'Email Sam that I’m running 15 minutes late' },
  { app: 'Finder', text: 'Clear the old installers out of Downloads' },
  { app: 'Safari', text: 'Order The Overstory from Harbor Books' },
];

export default function Home() {
  const colors = usePalette();
  const phase = useLink((state) => state.phase);
  const mac = useLink((state) => state.mac);
  const threads = useLink((state) => state.threads);
  const threadsLoaded = useLink((state) => state.threadsLoaded);
  const attention = useAttention();
  const keyboardOpen = useKeyboardOpen();
  const composer = useRef<ComposerHandle>(null);
  const now = useNow(60_000);

  if (phase === 'booting') return null;
  if (phase === 'unpaired' || !mac) return <Redirect href="/connect" />;

  const start = async (text: string) => {
    const { thread_id } = await link.startTask(text);
    router.push({ pathname: '/thread/[id]', params: { id: thread_id, title: text } });
  };

  const confirmDelete = (thread: ThreadSummary) => {
    ActionSheetIOS.showActionSheetWithOptions(
      {
        title: thread.title,
        options: ['Delete Conversation', 'Cancel'],
        destructiveButtonIndex: 0,
        cancelButtonIndex: 1,
      },
      (index) => {
        if (index === 0) link.deleteThread(thread.id).catch(() => {});
      },
    );
  };

  const bannerAction =
    attention?.kind === 'offline'
      ? { label: 'Try again', onPress: () => link.retryNow() }
      : attention?.kind === 'revoked'
        ? { label: 'Pair again', onPress: () => void link.forget() }
        : undefined;

  return (
    <KeyboardAvoidingView behavior="padding" style={[styles.screen, { backgroundColor: colors.groupedBackground }]}>
      <Stack.Screen
        options={{
          headerTitle: () => <MacTitle name={mac.name} phase={phase} colors={colors} />,
          headerRight: () => (
            <Pressable
              onPress={() => router.push('/settings')}
              accessibilityRole="button"
              accessibilityLabel="Settings"
              hitSlop={10}
              style={styles.headerButton}
            >
              <Icon name="gearshape" size={20} color={colors.label} />
            </Pressable>
          ),
        }}
      />
      <FlatList
        data={threads}
        keyExtractor={(thread) => thread.id}
        contentInsetAdjustmentBehavior="automatic"
        keyboardDismissMode="interactive"
        keyboardShouldPersistTaps="handled"
        contentContainerStyle={styles.list}
        ListHeaderComponent={
          <View>
            {attention ? (
              <View style={styles.banner}>
                <Banner attention={attention} action={bannerAction} />
              </View>
            ) : null}
            {threads.length > 0 ? (
              <Text style={[type.title3, styles.heading, { color: colors.label }]} accessibilityRole="header">
                Recent
              </Text>
            ) : null}
          </View>
        }
        ListEmptyComponent={
          threadsLoaded || phase !== 'online' ? (
            <Welcome colors={colors} macName={mac.name} onPick={(text) => composer.current?.setText(text)} />
          ) : (
            <ActivityIndicator style={styles.loading} color={colors.secondaryLabel} />
          )
        }
        renderItem={({ item, index }) => (
          <ThreadRow
            thread={item}
            first={index === 0}
            last={index === threads.length - 1}
            colors={colors}
            now={now}
            onPress={() => router.push({ pathname: '/thread/[id]', params: { id: item.id, title: item.title } })}
            onLongPress={() => confirmDelete(item)}
          />
        )}
      />
      <Composer
        ref={composer}
        onSend={start}
        disabled={phase !== 'online'}
        keyboardOpen={keyboardOpen}
        surface="card"
      />
    </KeyboardAvoidingView>
  );
}

function MacTitle({ name, phase, colors }: { name: string; phase: Phase; colors: Palette }) {
  const dot =
    phase === 'online'
      ? { color: colors.green, label: 'Connected' }
      : phase === 'connecting'
        ? { color: colors.orange, label: 'Connecting' }
        : phase === 'revoked'
          ? { color: colors.red, label: 'Disconnected' }
          : { color: colors.tertiaryLabel, label: 'Not connected' };
  return (
    <Pressable
      onPress={() => router.push('/settings')}
      style={styles.title}
      accessibilityRole="button"
      accessibilityLabel={`${name}, ${dot.label}`}
    >
      <View style={[styles.dot, { backgroundColor: dot.color }]} />
      <Text style={[type.headline, { color: colors.label }]} numberOfLines={1}>
        {name}
      </Text>
    </Pressable>
  );
}

function ThreadRow({
  thread,
  first,
  last,
  colors,
  now,
  onPress,
  onLongPress,
}: {
  thread: ThreadSummary;
  first: boolean;
  last: boolean;
  colors: Palette;
  now: number;
  onPress: () => void;
  onLongPress: () => void;
}) {
  return (
    <Pressable
      onPress={onPress}
      onLongPress={onLongPress}
      accessibilityRole="button"
      accessibilityHint="Opens the conversation"
      style={({ pressed }) => [
        styles.row,
        {
          backgroundColor: pressed ? colors.fill : colors.card,
          borderTopLeftRadius: first ? 18 : 0,
          borderTopRightRadius: first ? 18 : 0,
          borderBottomLeftRadius: last ? 18 : 0,
          borderBottomRightRadius: last ? 18 : 0,
        },
      ]}
    >
      <View style={[styles.rowInner, !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth }]}>
        <View style={styles.rowTop}>
          <Text style={[type.headline, styles.rowTitle, { color: colors.label }]} numberOfLines={1}>
            {thread.title}
          </Text>
          {thread.status === 'running' ? (
            <View style={styles.rowState}>
              <ActivityIndicator size="small" color={colors.accentText} />
              <Text style={[type.subheadline, { color: colors.accentText }]}>Working</Text>
            </View>
          ) : (
            <View style={styles.rowState}>
              {thread.status === 'failed' ? (
                <Icon name="exclamationmark.circle.fill" size={15} color={colors.red} />
              ) : null}
              <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>{shortTime(thread.updated_at, now)}</Text>
            </View>
          )}
        </View>
        {thread.preview ? (
          <Text style={[type.subheadline, { color: colors.secondaryLabel }]} numberOfLines={2}>
            {thread.preview}
          </Text>
        ) : null}
      </View>
    </Pressable>
  );
}

function Welcome({ colors, macName, onPick }: { colors: Palette; macName: string; onPick: (text: string) => void }) {
  return (
    <View style={styles.welcome}>
      <Text style={[type.title2, styles.center, { color: colors.label }]}>What should {macName} do?</Text>
      <Text style={[type.subheadline, styles.center, styles.welcomeBody, { color: colors.secondaryLabel }]}>
        Aero works in your own apps on the Mac, where you’re already signed in. It asks you here before it sends, buys or
        deletes anything.
      </Text>
      <View style={[styles.suggestions, { backgroundColor: colors.card }]}>
        {SUGGESTIONS.map((suggestion, index) => (
          <Pressable
            key={suggestion.text}
            onPress={() => onPick(suggestion.text)}
            accessibilityRole="button"
            accessibilityHint="Puts this in the message field"
            style={({ pressed }) => [styles.suggestion, { backgroundColor: pressed ? colors.fill : 'transparent' }]}
          >
            <AppTile name={suggestion.app} size={28} />
            <View
              style={[
                styles.suggestionText,
                index < SUGGESTIONS.length - 1 && {
                  borderBottomColor: colors.separator,
                  borderBottomWidth: StyleSheet.hairlineWidth,
                },
              ]}
            >
              <Text style={[type.body, { color: colors.label, flex: 1 }]}>{suggestion.text}</Text>
            </View>
          </Pressable>
        ))}
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  headerButton: { width: 36, height: 36, alignItems: 'center', justifyContent: 'center' },
  title: { flexDirection: 'row', alignItems: 'center', gap: 7, maxWidth: 240 },
  dot: { width: 8, height: 8, borderRadius: 4 },
  list: { paddingHorizontal: 16, paddingBottom: 16, flexGrow: 1 },
  banner: { marginTop: 8, marginBottom: 4 },
  heading: { marginTop: 16, marginBottom: 10, marginLeft: 4 },
  loading: { marginTop: 80 },
  row: { paddingLeft: 16 },
  rowInner: { paddingVertical: 12, paddingRight: 16, gap: 3 },
  rowTop: { flexDirection: 'row', alignItems: 'center', gap: 10 },
  rowTitle: { flex: 1 },
  rowState: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  welcome: { paddingTop: 56 },
  center: { textAlign: 'center' },
  welcomeBody: { marginTop: 8, marginBottom: 28, paddingHorizontal: 12 },
  suggestions: { borderRadius: 18, overflow: 'hidden' },
  suggestion: { flexDirection: 'row', alignItems: 'center', gap: 14, paddingLeft: 16 },
  suggestionText: { flex: 1, paddingVertical: 15, paddingRight: 16 },
});
