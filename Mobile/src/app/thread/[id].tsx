import { router, Stack, useLocalSearchParams } from 'expo-router';
// expo-router bundles React Navigation; this is its header-height hook.
import { useHeaderHeight } from 'expo-router/build/react-navigation/elements/index';
import { useCallback, useEffect, useRef } from 'react';
import {
  ActivityIndicator,
  FlatList,
  KeyboardAvoidingView,
  StyleSheet,
  View,
  type LayoutChangeEvent,
  type NativeScrollEvent,
  type NativeSyntheticEvent,
} from 'react-native';

import { link } from '@/link/controller';
import { runningTask, type ThreadItem } from '@/state/fold';
import { useThreadItems } from '@/state/hooks';
import { useLink } from '@/state/store';
import { ActivityCard } from '@/ui/ActivityCard';
import { Composer } from '@/ui/Composer';
import { ApprovalLine, AssistantText, NoticeCard, UserBubble } from '@/ui/Messages';
import { usePalette } from '@/ui/theme';
import { useKeyboardOpen } from '@/ui/useKeyboardOpen';

export default function ThreadScreen() {
  const { id, title: titleParam } = useLocalSearchParams<{ id: string; title?: string }>();
  const colors = usePalette();
  const items = useThreadItems(id);
  const title = useLink((state) => state.threads.find((thread) => thread.id === id)?.title);
  const phase = useLink((state) => state.phase);
  const live = runningTask(items);
  const liveTaskId = live?.taskId;
  const frame = useLink((state) => (liveTaskId ? state.frames[liveTaskId] : undefined));
  const keyboardOpen = useKeyboardOpen();
  const headerHeight = useHeaderHeight();
  const list = useRef<FlatList<ThreadItem>>(null);
  const pinnedToBottom = useRef(true);
  const scrolledOnce = useRef(false);

  useEffect(() => link.viewThread(id), [id]);

  // `live.watch` while this screen shows a running task; `live.unwatch` when it leaves or the task ends.
  useEffect(() => {
    if (!liveTaskId) return;
    return link.watch(liveTaskId);
  }, [liveTaskId]);

  const onScroll = useCallback((event: NativeSyntheticEvent<NativeScrollEvent>) => {
    const { contentOffset, contentSize, layoutMeasurement, contentInset } = event.nativeEvent;
    const bottom = contentOffset.y + layoutMeasurement.height - (contentInset?.bottom ?? 0);
    pinnedToBottom.current = bottom >= contentSize.height - 60;
  }, []);

  const onContentSizeChange = useCallback(() => {
    if (!pinnedToBottom.current) return;
    list.current?.scrollToEnd({ animated: scrolledOnce.current });
    scrolledOnce.current = true;
  }, []);

  // The list gets shorter when the keyboard or the composer's error line appears: stay at the bottom.
  const listHeight = useRef(0);
  const onLayout = useCallback((event: LayoutChangeEvent) => {
    const { height } = event.nativeEvent.layout;
    const shrank = height < listHeight.current;
    listHeight.current = height;
    if (shrank && pinnedToBottom.current) list.current?.scrollToEnd({ animated: false });
  }, []);

  const renderItem = useCallback(
    ({ item, index }: { item: ThreadItem; index: number }) => {
      switch (item.type) {
        case 'user':
          // A new request starts a new turn: a little more room above it.
          return (
            <View style={index > 0 ? styles.turn : undefined}>
              <UserBubble event={item.event} />
            </View>
          );
        case 'assistant':
          return <AssistantText event={item.event} />;
        case 'approval':
          return <ApprovalLine event={item.event} />;
        case 'notice':
          return <NoticeCard event={item.event} />;
        case 'task':
          return (
            <ActivityCard
              block={item}
              frame={item.taskId === liveTaskId ? frame : undefined}
              onStop={async () => {
                await link.stopTask(item.taskId);
              }}
              onOpenLive={() => router.push({ pathname: '/live/[taskId]', params: { taskId: item.taskId } })}
            />
          );
      }
    },
    [frame, liveTaskId],
  );

  return (
    <KeyboardAvoidingView behavior="padding" style={[styles.screen, { backgroundColor: colors.background }]}>
      <Stack.Screen options={{ title: title ?? titleParam ?? 'Conversation' }} />
      <FlatList
        ref={list}
        data={items}
        keyExtractor={(item) => item.key}
        renderItem={renderItem}
        extraData={frame}
        ItemSeparatorComponent={Separator}
        // Padded by hand rather than `automatic`: `scrollToEnd` ignores iOS's automatic inset and would pull a short
        // thread up under the header.
        contentInsetAdjustmentBehavior="never"
        scrollIndicatorInsets={{ top: headerHeight }}
        keyboardDismissMode="interactive"
        keyboardShouldPersistTaps="handled"
        contentContainerStyle={[styles.content, { paddingTop: headerHeight + 12 }]}
        onScroll={onScroll}
        scrollEventThrottle={100}
        onContentSizeChange={onContentSizeChange}
        onLayout={onLayout}
        ListEmptyComponent={<ActivityIndicator style={styles.loading} color={colors.secondaryLabel} />}
      />
      <Composer
        onSend={async (text) => {
          pinnedToBottom.current = true;
          await link.startTask(text, id);
        }}
        disabled={phase !== 'online'}
        placeholder={live ? 'Ask your Mac to do something next…' : 'Ask your Mac to…'}
        keyboardOpen={keyboardOpen}
      />
    </KeyboardAvoidingView>
  );
}

function Separator() {
  return <View style={styles.separator} />;
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  content: { paddingHorizontal: 16, paddingBottom: 20 },
  separator: { height: 14 },
  turn: { marginTop: 14 },
  loading: { marginTop: 120 },
});
