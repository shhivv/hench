import { router } from 'expo-router';
import { useMemo } from 'react';
import { ActionSheetIOS, ActivityIndicator, Alert, FlatList, Pressable, StyleSheet, Text, View } from 'react-native';

import { link } from '@/link/controller';
import type { ThreadSummary } from '@/link/protocol';
import { isMainThread } from '@/state/events';
import { useNow } from '@/state/hooks';
import { useLink } from '@/state/store';
import { Icon } from '@/ui/Icon';
import { type, usePalette, type Palette } from '@/ui/theme';
import { shortTime } from '@/ui/time';

/** Every side thread, newest first. */
export default function Threads() {
  const colors = usePalette();
  const threads = useLink((state) => state.threads);
  const loaded = useLink((state) => state.threadsLoaded);
  const now = useNow(60_000);
  const side = useMemo(() => threads.filter((thread) => !isMainThread(thread)), [threads]);

  const confirmDelete = (thread: ThreadSummary) => {
    ActionSheetIOS.showActionSheetWithOptions(
      {
        title: thread.title,
        message: 'Deleting a thread removes it from Aero on your Mac too.',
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

  return (
    <FlatList
      style={{ backgroundColor: colors.groupedBackground }}
      data={side}
      keyExtractor={(thread) => thread.id}
      contentInsetAdjustmentBehavior="automatic"
      contentContainerStyle={styles.list}
      ListEmptyComponent={
        loaded ? (
          <View style={styles.empty}>
            <Icon name="bubble.left.and.bubble.right" size={40} color={colors.tertiaryLabel} />
            <Text style={[type.title3, styles.center, { color: colors.label }]}>No threads yet</Text>
            <Text style={[type.subheadline, styles.center, { color: colors.secondaryLabel }]}>
              To follow something up on its own, touch and hold a message in your chat with Aero, then choose Reply in New
              Thread.
            </Text>
          </View>
        ) : (
          <ActivityIndicator style={styles.loading} color={colors.secondaryLabel} />
        )
      }
      renderItem={({ item, index }) => (
        <ThreadRow
          thread={item}
          first={index === 0}
          last={index === side.length - 1}
          colors={colors}
          now={now}
          onPress={() => router.push({ pathname: '/thread/[id]', params: { id: item.id } })}
          onLongPress={() => confirmDelete(item)}
        />
      )}
    />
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
      accessibilityLabel={`${thread.title}. ${thread.status === 'running' ? 'Aero is working. ' : ''}${thread.preview}`}
      accessibilityHint="Opens the thread"
      accessibilityActions={[{ name: 'delete', label: 'Delete Thread' }]}
      onAccessibilityAction={(event) => {
        if (event.nativeEvent.actionName === 'delete') onLongPress();
      }}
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
      <View
        style={[
          styles.rowInner,
          !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth },
        ]}
      >
        <View style={styles.rowTop}>
          <Text style={[type.headline, styles.rowTitle, { color: colors.label }]} numberOfLines={1}>
            {thread.title}
          </Text>
          {thread.status === 'running' ? (
            <ActivityIndicator size="small" color={colors.secondaryLabel} />
          ) : (
            <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>{shortTime(thread.updated_at, now)}</Text>
          )}
          <Icon name="chevron.right" size={12} weight="semibold" color={colors.tertiaryLabel} />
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

const styles = StyleSheet.create({
  list: { padding: 16, flexGrow: 1 },
  loading: { marginTop: 80 },
  empty: { alignItems: 'center', gap: 10, paddingTop: 100, paddingHorizontal: 24 },
  center: { textAlign: 'center' },
  row: { paddingLeft: 16 },
  rowInner: { paddingVertical: 11, paddingRight: 14, gap: 2 },
  rowTop: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  rowTitle: { flex: 1 },
});
