import * as Clipboard from 'expo-clipboard';
import * as Haptics from 'expo-haptics';
import { router, useIsFocused } from 'expo-router';
import { useCallback, useEffect, useMemo, useRef, useState, type ComponentRef } from 'react';
import {
  ActionSheetIOS,
  ActivityIndicator,
  Alert,
  FlatList,
  KeyboardAvoidingView,
  StyleSheet,
  View,
  type ListRenderItem,
} from 'react-native';

import { link } from '@/link/controller';
import { MAIN_THREAD_ID, type AssistantEvent } from '@/link/protocol';
import { branchCounts } from '@/state/events';
import { runningTaskId, runningWork, type ChatItem, type GroupPosition, type MineItem } from '@/state/fold';
import { useAttention, useChatItems, useNow } from '@/state/hooks';
import { useLink } from '@/state/store';

import { Banner } from '../Banner';
import { Composer } from '../Composer';
import { ApprovalLine, NoticeCard } from '../Messages';
import { usePalette } from '../theme';
import { useKeyboardOpen } from '../useKeyboardOpen';
import {
  AeroBubble,
  BranchQuote,
  EndedLine,
  LocalAeroBubble,
  MemoryLine,
  MineBubble,
  TimeLine,
  TypingBubble,
  WebLine,
  type Rect,
} from './Bubbles';
import { MessageMenu, type MenuAction, type MenuTarget } from './MessageMenu';
import { WorkBubble } from './WorkBubble';

type Row = ChatItem | { type: 'greeting'; key: string; text: string; position: GroupPosition };

const NO_EVENTS: readonly never[] = [];

/**
 * One thread as a conversation, newest at the bottom like Messages: bubbles, Aero's work on the Mac, and the composer.
 * Used for the main chat and for side threads.
 */
export function ChatView({
  threadId,
  placeholder,
  greeting,
  bottomInset,
}: {
  threadId: string;
  placeholder: string;
  /** Shown from Aero's side while the thread is empty: composed here, not history. */
  greeting?: string[];
  /** Space under the composer when the keyboard is down (a tab bar). */
  bottomInset?: number;
}) {
  const colors = usePalette();
  const items = useChatItems(threadId);
  const events = useLink((state) => state.events[threadId] ?? NO_EVENTS);
  const loaded = useLink((state) => !!state.loaded[threadId]);
  const phase = useLink((state) => state.phase);
  const threads = useLink((state) => state.threads);
  const runningThread = useLink((state) => state.status?.running_task?.thread_id);
  const focus = useLink((state) => state.focus);
  const attention = useAttention();
  const keyboardOpen = useKeyboardOpen();
  const isFocused = useIsFocused();
  const now = useNow(60_000);
  const list = useRef<FlatList<Row>>(null);
  const [expanded, setExpanded] = useState<ReadonlySet<string>>(() => new Set());
  const [highlight, setHighlight] = useState<string | null>(null);
  const [menu, setMenu] = useState<MenuTarget | null>(null);
  // Where the chat starts on screen (under the header): the keyboard is measured from the top of the window.
  const area = useRef<ComponentRef<typeof View>>(null);
  const [top, setTop] = useState(0);

  useEffect(() => link.viewThread(threadId), [threadId]);

  const live = runningWork(items);
  const liveKey = live?.key;
  const liveTaskId = live?.taskId;
  const frame = useLink((state) => (liveTaskId ? state.frames[liveTaskId] : undefined));
  // The live picture streams only while someone looks at it.
  const watchId = liveKey && liveTaskId && expanded.has(liveKey) && isFocused ? liveTaskId : undefined;
  useEffect(() => (watchId ? link.watch(watchId) : undefined), [watchId]);

  const running = runningTaskId(events);
  const counts = useMemo(() => branchCounts(threads, threadId), [threads, threadId]);
  const waitingNote =
    runningThread && runningThread !== threadId
      ? `Waiting · Aero’s busy in ${runningThread === MAIN_THREAD_ID ? 'the main chat' : 'another thread'}`
      : 'Waiting for Aero';

  const showGreeting = !!greeting && items.length === 0 && (loaded || (phase !== 'online' && phase !== 'connecting'));
  const rows = useMemo<Row[]>(() => {
    if (showGreeting && greeting) {
      return greeting
        .map((text, index): Row => ({
          type: 'greeting',
          key: `greeting:${index}`,
          text,
          position:
            greeting.length === 1
              ? 'single'
              : index === 0
                ? 'first'
                : index === greeting.length - 1
                  ? 'last'
                  : 'middle',
        }))
        .reverse();
    }
    return items.slice().reverse();
  }, [items, showGreeting, greeting]);

  // A request from elsewhere (the Mac tab) to show one item: scroll to it, open it, and mark it for a moment.
  useEffect(() => {
    if (!focus || focus.threadId !== threadId) return;
    const index = rows.findIndex((row) => row.key === focus.key);
    if (index < 0) return;
    // Clearing the request runs this effect again, so the frame isn't cancelled on cleanup.
    useLink.setState({ focus: null });
    requestAnimationFrame(() => {
      setExpanded((current) => new Set(current).add(focus.key));
      setHighlight(focus.key);
      list.current?.scrollToIndex({ index, viewPosition: 0.5, animated: true });
    });
  }, [focus, rows, threadId]);

  useEffect(() => {
    if (!highlight) return;
    const timer = setTimeout(() => setHighlight(null), 1800);
    return () => clearTimeout(timer);
  }, [highlight]);

  const toggle = useCallback((key: string) => {
    setExpanded((current) => {
      const next = new Set(current);
      if (next.has(key)) next.delete(key);
      else next.add(key);
      return next;
    });
  }, []);

  const openThread = useCallback((id: string) => {
    router.push({ pathname: '/thread/[id]', params: { id } });
  }, []);

  const branch = useCallback(
    async (eventId: string) => {
      try {
        const thread = await link.branch(threadId, eventId);
        openThread(thread.id);
      } catch (error) {
        Alert.alert('Couldn’t start a thread', error instanceof Error ? error.message : 'Try again.');
      }
    },
    [threadId, openThread],
  );

  const copy = useCallback((text: string) => {
    void Clipboard.setStringAsync(text);
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
  }, []);

  const actionsFor = useCallback(
    (text: string, eventId?: string): MenuAction[] => [
      ...(eventId
        ? [
            {
              key: 'reply',
              title: 'Reply in New Thread',
              icon: 'bubble.left.and.bubble.right' as const,
              run: () => void branch(eventId),
            },
          ]
        : []),
      {
        key: 'copy',
        title: 'Copy',
        icon: 'doc.on.doc' as const,
        run: () => copy(text),
      },
    ],
    [branch, copy],
  );

  // Only a message the Mac has, and that isn't waiting, can start a thread.
  const branchable = (item: MineItem) => (item.state === 'sent' && item.event ? item.event.id : undefined);

  const onMineMenu = useCallback(
    (item: MineItem, rect: Rect) =>
      setMenu({
        side: 'me',
        text: item.text,
        position: item.position,
        queued: item.state === 'queued',
        rect,
        actions: actionsFor(item.text, branchable(item)),
      }),
    [actionsFor],
  );
  const onMineAction = useCallback(
    (item: MineItem, action: 'reply' | 'copy') => {
      const eventId = branchable(item);
      if (action === 'reply' && eventId) void branch(eventId);
      else copy(item.text);
    },
    [branch, copy],
  );
  const onAeroMenu = useCallback(
    (event: AssistantEvent, position: GroupPosition, rect: Rect) =>
      setMenu({
        side: 'aero',
        text: event.text,
        position,
        rect,
        actions: actionsFor(event.text, event.streaming ? undefined : event.id),
      }),
    [actionsFor],
  );
  const onAeroAction = useCallback(
    (event: AssistantEvent, action: 'reply' | 'copy') => {
      if (action === 'reply' && !event.streaming) void branch(event.id);
      else copy(event.text);
    },
    [branch, copy],
  );

  const onPressFailed = useCallback(
    (item: MineItem) => {
      const local = item.local;
      if (!local) return;
      ActionSheetIOS.showActionSheetWithOptions(
        {
          title: local.error ?? 'This message wasn’t delivered.',
          options: ['Try Again', 'Delete Message', 'Cancel'],
          destructiveButtonIndex: 1,
          cancelButtonIndex: 2,
        },
        (index) => {
          if (index === 0) link.resend(threadId, local.localId);
          else if (index === 1) link.discard(threadId, local.localId);
        },
      );
    },
    [threadId],
  );

  const onOpenThreads = useCallback(
    (eventId: string) => {
      const branches = useLink
        .getState()
        .threads.filter((thread) => thread.parent?.thread_id === threadId && thread.parent.event_id === eventId);
      if (branches.length === 1) {
        openThread(branches[0].id);
        return;
      }
      ActionSheetIOS.showActionSheetWithOptions(
        {
          title: 'Threads from this message',
          options: [...branches.map((thread) => thread.title), 'Cancel'],
          cancelButtonIndex: branches.length,
        },
        (index) => {
          if (index < branches.length) openThread(branches[index].id);
        },
      );
    },
    [threadId, openThread],
  );

  const onStop = useCallback((taskId: string) => link.stopTask(taskId), []);
  const onOpenLive = useCallback((taskId: string) => {
    router.push({ pathname: '/live/[taskId]', params: { taskId } });
  }, []);

  const openParent = useCallback(() => {
    const parent = useLink.getState().threads.find((thread) => thread.id === threadId)?.parent;
    if (!parent) return;
    link.focus(parent.thread_id, parent.event_id);
    if (parent.thread_id === MAIN_THREAD_ID) router.dismissTo('/');
    else openThread(parent.thread_id);
  }, [threadId, openThread]);

  const parentTitle = useMemo(() => {
    const parent = threads.find((thread) => thread.id === threadId)?.parent;
    if (!parent || parent.thread_id === MAIN_THREAD_ID) return 'the main chat';
    const title = threads.find((thread) => thread.id === parent.thread_id)?.title;
    return title ? `“${title}”` : 'another thread';
  }, [threads, threadId]);

  const renderItem: ListRenderItem<Row> = useCallback(
    ({ item }) => {
      switch (item.type) {
        case 'greeting':
          return <LocalAeroBubble text={item.text} position={item.position} />;
        case 'mine':
          return (
            <MineBubble
              item={item}
              threadCount={item.event ? (counts[item.event.id] ?? 0) : 0}
              waitingNote={waitingNote}
              canBranch={!!branchable(item)}
              onMenu={onMineMenu}
              onAction={onMineAction}
              onPressFailed={onPressFailed}
              onOpenThreads={onOpenThreads}
            />
          );
        case 'aero':
          return (
            <AeroBubble
              event={item.event}
              position={item.position}
              threadCount={counts[item.event.id] ?? 0}
              onMenu={onAeroMenu}
              onAction={onAeroAction}
              onOpenThreads={onOpenThreads}
            />
          );
        case 'work':
          return (
            <View style={item.position === 'middle' || item.position === 'last' ? styles.workTight : styles.work}>
              <WorkBubble
                work={item}
                expanded={expanded.has(item.key)}
                highlighted={highlight === item.key}
                frame={item.key === liveKey ? frame : undefined}
                onToggle={toggle}
                onStop={onStop}
                onOpenLive={onOpenLive}
              />
            </View>
          );
        case 'typing':
          return <TypingBubble position={item.position} delayed={item.afterWords} />;
        case 'web':
          return <WebLine item={item} />;
        case 'memory':
          return <MemoryLine item={item} />;
        case 'ended':
          return <EndedLine task={item.task} />;
        case 'branch':
          return <BranchQuote event={item.event} from={parentTitle} onPress={openParent} />;
        case 'notice':
          return (
            <View style={styles.block}>
              <NoticeCard event={item.event} />
            </View>
          );
        case 'approval':
          return (
            <View style={styles.block}>
              <ApprovalLine event={item.event} />
            </View>
          );
        case 'time':
          return <TimeLine at={item.at} now={now} />;
      }
    },
    [
      counts,
      waitingNote,
      onMineMenu,
      onMineAction,
      onPressFailed,
      onOpenThreads,
      onAeroMenu,
      onAeroAction,
      expanded,
      highlight,
      liveKey,
      frame,
      toggle,
      onStop,
      onOpenLive,
      parentTitle,
      openParent,
      now,
    ],
  );

  const bannerAction =
    attention?.kind === 'offline'
      ? { label: 'Try again', onPress: () => link.retryNow() }
      : attention?.kind === 'revoked'
        ? { label: 'Pair again', onPress: () => void link.forget() }
        : undefined;

  return (
    <View
      ref={area}
      style={[styles.screen, { backgroundColor: colors.background }]}
      onLayout={() => area.current?.measureInWindow((_x, y) => setTop(Math.max(0, Math.round(y))))}
    >
      <KeyboardAvoidingView behavior="padding" keyboardVerticalOffset={top} style={styles.screen}>
        {attention ? (
          <View style={styles.banner}>
            <Banner attention={attention} action={bannerAction} />
          </View>
        ) : null}
        {rows.length === 0 ? (
          <View style={styles.loading}>
            {phase === 'online' || phase === 'connecting' ? <ActivityIndicator color={colors.secondaryLabel} /> : null}
          </View>
        ) : (
          <FlatList
            ref={list}
            inverted
            data={rows}
            keyExtractor={(row) => row.key}
            renderItem={renderItem}
            contentInsetAdjustmentBehavior="never"
            automaticallyAdjustKeyboardInsets={false}
            keyboardDismissMode="interactive"
            keyboardShouldPersistTaps="handled"
            contentContainerStyle={styles.content}
            initialNumToRender={24}
            maxToRenderPerBatch={16}
            windowSize={15}
            onScrollToIndexFailed={({ index, averageItemLength }) => {
              list.current?.scrollToOffset({
                offset: averageItemLength * index,
                animated: false,
              });
              setTimeout(
                () =>
                  list.current?.scrollToIndex({
                    index,
                    viewPosition: 0.5,
                    animated: true,
                  }),
                120,
              );
            }}
          />
        )}
        <Composer
          onSend={(text) => {
            link.send(text, threadId);
            // Like Messages: what you just sent is in view.
            list.current?.scrollToOffset({ offset: 0, animated: true });
          }}
          // Work on the Mac has its own Stop, on the bubble.
          onStop={running && !live ? () => link.stopTask(running) : undefined}
          offline={phase !== 'online'}
          placeholder={placeholder}
          keyboardOpen={keyboardOpen}
          bottomInset={bottomInset}
        />
        <MessageMenu target={menu} onClose={() => setMenu(null)} />
      </KeyboardAvoidingView>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  banner: { paddingHorizontal: 12, paddingTop: 6, paddingBottom: 4 },
  loading: { flex: 1, alignItems: 'center', justifyContent: 'center' },
  // Inverted: the top padding is at the bottom of the screen.
  content: { paddingHorizontal: 12, paddingTop: 10, paddingBottom: 16 },
  work: { marginTop: 10 },
  workTight: { marginTop: 3 },
  block: { marginTop: 10 },
});
