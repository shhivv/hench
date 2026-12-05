import * as Clipboard from 'expo-clipboard';
import * as Haptics from 'expo-haptics';
import { router, useIsFocused } from 'expo-router';
import { useCallback, useEffect, useMemo, useRef, useState, type ComponentRef, type ReactNode } from 'react';
import {
  ActionSheetIOS,
  ActivityIndicator,
  Alert,
  KeyboardAvoidingView,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  View,
  type FlatList,
  type ListRenderItem,
} from 'react-native';
import Animated from 'react-native-reanimated';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import Svg, { Defs, LinearGradient, Rect as SvgRect, Stop } from 'react-native-svg';

import { allowAll, dismissWanted, useAllowOffer } from '@/device/access';
import { link } from '@/link/controller';
import { showingThread } from '@/link/notifications';
import { MAIN_THREAD_ID, type AssistantEvent } from '@/link/protocol';
import { repliesLabel, repliesTo, type Replies } from '@/state/events';
import { runningTaskId, runningWork, type ChatItem, type GroupPosition, type MineItem } from '@/state/fold';
import { useAttention, useChatItems, useNow } from '@/state/hooks';
import { useLink } from '@/state/store';

import { Banner } from '../Banner';
import { Composer } from '../Composer';
import { ApprovalLine, NoticeCard } from '../Messages';
import { fadeIn, fadeOut, layoutSpring } from '../motion';
import { fadeStops } from './fade';
import { type, usePalette } from '../theme';
import { useKeyboardOpen } from '../useKeyboardOpen';
import {
  HenchBubble,
  BranchQuote,
  EndedLine,
  LocalHenchBubble,
  MemoryLine,
  MineBubble,
  TimeLine,
  TypingBubble,
  WebLine,
  type Rect,
} from './Bubbles';
import { Appear, arrive, NO_ARRIVALS, rowKey, type Arrivals } from './Appear';
import { plainText } from './markdown';
import { MessageMenu, type MenuAction, type MenuTarget } from './MessageMenu';
import { CardView } from './cards/CardView';
import { SignInCard } from './SignInCard';
import { WorkBubble } from './WorkBubble';

type Row =
  | ChatItem
  | { type: 'greeting'; key: string; text: string; position: GroupPosition }
  | { type: 'intro'; key: string };

const NO_EVENTS: readonly never[] = [];

/**
 * One thread as a conversation, newest at the bottom like Messages: bubbles, Hench's work on the computer, and the
 * composer. Used for the conversation with Hench and for reply threads.
 */
export function ChatView({
  threadId,
  placeholder,
  greeting,
  intro,
  suggestions,
  header,
}: {
  threadId: string;
  placeholder: string;
  /** Hench’s first message, at the top of the conversation: composed here, not history. */
  greeting?: string[];
  /** Under the greeting, part of Hench's first message: setting up, while there's no computer yet. */
  intro?: ReactNode;
  /** Things to text, over the composer: a tap sends one. */
  suggestions?: Suggestion[];
  /** A bar over the top of the chat, which scrolls under it (with any banner below it). */
  header?: ReactNode;
}) {
  const colors = usePalette();
  const items = useChatItems(threadId);
  const insets = useSafeAreaInsets();
  const events = useLink((state) => state.events[threadId] ?? NO_EVENTS);
  const loaded = useLink((state) => !!state.loaded[threadId]);
  const phase = useLink((state) => state.phase);
  const threads = useLink((state) => state.threads);
  const runningThread = useLink((state) => state.status?.running_task?.thread_id);
  const focus = useLink((state) => state.focus);
  const attention = useAttention();
  const offer = useAllowOffer();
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
  // The height of the bar over the chat, if it has one.
  const [overlay, setOverlay] = useState(0);

  useEffect(() => link.viewThread(threadId), [threadId]);
  // A notification about what's on screen would only repeat it.
  useEffect(() => (isFocused ? showingThread(threadId) : undefined), [isFocused, threadId]);

  const live = runningWork(items);
  const liveKey = live?.key;
  const liveTaskId = live?.taskId;
  const frame = useLink((state) => (liveTaskId ? state.frames[liveTaskId] : undefined));
  // The live picture streams only while someone looks at it.
  const watchId = liveKey && liveTaskId && expanded.has(liveKey) && isFocused ? liveTaskId : undefined;
  useEffect(() => (watchId ? link.watch(watchId) : undefined), [watchId]);

  const running = runningTaskId(events);
  // The replies to each message, as a string so it changes only when they do (events stream in all the time).
  const repliesKey = useLink((state) => JSON.stringify(repliesTo(state.threads, threadId, state.events, state.loaded)));
  const replies = useMemo(() => JSON.parse(repliesKey) as Record<string, Replies>, [repliesKey]);
  const labels = useMemo(() => {
    const out: Record<string, string> = {};
    for (const [eventId, entry] of Object.entries(replies)) {
      if (entry.count !== 0) out[eventId] = repliesLabel(entry.count);
    }
    return out;
  }, [replies]);
  // To count the replies to a message, its reply threads are loaded.
  const unloaded = useMemo(
    () => Object.values(replies).flatMap((entry) => (entry.count === null ? entry.threadIds : [])).join(' '),
    [replies],
  );
  useEffect(() => {
    if (phase !== 'online' || !unloaded) return;
    const { loaded: done } = useLink.getState();
    for (const id of unloaded.split(' ')) if (!done[id]) link.loadThread(id).catch(() => {});
  }, [unloaded, phase]);

  const waitingNote =
    runningThread && runningThread !== threadId
      ? `Waiting · Hench’s busy in ${runningThread === MAIN_THREAD_ID ? 'the conversation' : 'another thread'}`
      : 'Waiting for Hench';

  // The greeting is Hench's first message: it stays at the top once the conversation starts, under its first time.
  const showGreeting = !!greeting && (items.length > 0 || loaded || (phase !== 'online' && phase !== 'connecting'));
  const hasIntro = intro !== undefined && intro !== null;
  const rows = useMemo<Row[]>(() => {
    if (!showGreeting || !greeting) return items.slice().reverse();
    const greetingRows = greeting.map(
      (text, index): Row => ({
        type: 'greeting',
        key: `greeting:${index}`,
        text,
        position:
          greeting.length === 1 ? 'single' : index === 0 ? 'first' : index === greeting.length - 1 ? 'last' : 'middle',
      }),
    );
    if (hasIntro) greetingRows.push({ type: 'intro', key: 'intro' });
    const lead = items[0]?.type === 'time' ? 1 : 0;
    return [...items.slice(0, lead), ...greetingRows, ...items.slice(lead)].reverse();
  }, [items, showGreeting, greeting, hasIntro]);

  // What arrives while the chat is on screen comes in with a little motion; history doesn't.
  const [arrivals, setArrivals] = useState<Arrivals<Row>>(NO_ARRIVALS);
  if (arrivals.rows !== rows) setArrivals(arrive(arrivals, rows));
  const fresh = arrivals.fresh;

  // A request from elsewhere (the computer's history) to show one item: scroll to it, open it, and mark it for a moment.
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
        Alert.alert('Couldn’t reply', error instanceof Error ? error.message : 'Try again.');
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
              title: 'Reply',
              icon: 'arrowshape.turn.up.left' as const,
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

  // Only a message the Mac has, and that isn't waiting, can be replied to.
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
  const onHenchMenu = useCallback(
    (event: AssistantEvent, position: GroupPosition, rect: Rect) =>
      setMenu({
        side: 'hench',
        text: event.text,
        position,
        rect,
        // Copying Hench's words gives the words, not the markdown symbols around them.
        actions: actionsFor(plainText(event.text), event.streaming ? undefined : event.id),
      }),
    [actionsFor],
  );
  const onHenchAction = useCallback(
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
          title: 'Replies to this message',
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
    if (!parent || parent.thread_id === MAIN_THREAD_ID) return 'the conversation';
    const title = threads.find((thread) => thread.id === parent.thread_id)?.title;
    return title ? `“${title}”` : 'another thread';
  }, [threads, threadId]);

  const renderItem: ListRenderItem<Row> = useCallback(
    ({ item }) => {
      const enter = fresh.has(item.key);
      switch (item.type) {
        case 'greeting':
          return (
            <Appear enter={enter} kind="settle" origin="left bottom">
              <LocalHenchBubble text={item.text} position={item.position} />
            </Appear>
          );
        case 'intro':
          return (
            <Appear enter={enter} kind="settle" origin="left bottom">
              <View style={styles.block}>{intro}</View>
            </Appear>
          );
        case 'mine':
          // A copy shown while it was sent, whose place the Mac's own just took: it would only show it twice.
          if (item.state === 'sending' && arrivals.displaced.has(item.key)) return null;
          return (
            <Appear enter={enter} kind={item.local ? 'rise' : 'lift'} origin="right bottom">
              <MineBubble
                item={item}
                replies={item.event ? labels[item.event.id] : undefined}
                waitingNote={waitingNote}
                canBranch={!!branchable(item)}
                onMenu={onMineMenu}
                onAction={onMineAction}
                onPressFailed={onPressFailed}
                onOpenThreads={onOpenThreads}
              />
            </Appear>
          );
        case 'hench':
          return (
            <Appear enter={enter} kind="settle" origin="left bottom">
              <HenchBubble
                event={item.event}
                position={item.position}
                replies={labels[item.event.id]}
                onMenu={onHenchMenu}
                onAction={onHenchAction}
                onOpenThreads={onOpenThreads}
              />
            </Appear>
          );
        case 'work':
          return (
            <Appear
              enter={enter}
              kind="lift"
              style={item.position === 'middle' || item.position === 'last' ? styles.workTight : styles.work}
            >
              <WorkBubble
                work={item}
                expanded={expanded.has(item.key)}
                highlighted={highlight === item.key}
                frame={item.key === liveKey ? frame : undefined}
                onToggle={toggle}
                onStop={onStop}
                onOpenLive={onOpenLive}
              />
            </Appear>
          );
        case 'typing':
          // It pops in by itself, when it shows.
          return <TypingBubble position={item.position} delayed={item.afterWords} />;
        case 'web':
          return (
            <Appear enter={enter} kind="lift">
              <WebLine item={item} />
            </Appear>
          );
        case 'memory':
          return (
            <Appear enter={enter} kind="lift">
              <MemoryLine item={item} />
            </Appear>
          );
        case 'ended':
          return (
            <Appear enter={enter} kind="lift">
              <EndedLine task={item.task} />
            </Appear>
          );
        case 'branch':
          return <BranchQuote event={item.event} from={parentTitle} onPress={openParent} />;
        case 'notice':
          return (
            <Appear enter={enter} kind="lift" style={styles.block}>
              <NoticeCard event={item.event} />
            </Appear>
          );
        case 'approval':
          return (
            <Appear enter={enter} kind="lift" style={styles.block}>
              <ApprovalLine event={item.event} />
            </Appear>
          );
        case 'card':
          return (
            <Appear enter={enter} kind="settle" origin="left bottom">
              <CardView event={item.event} />
            </Appear>
          );
        case 'sign_in':
          // How it comes in is left to the chat's motion.
          return (
            <View style={styles.block}>
              <SignInCard event={item.event} />
            </View>
          );
        case 'time':
          return (
            <Appear enter={enter} kind="fade">
              <TimeLine at={item.at} now={now} />
            </Appear>
          );
      }
    },
    [
      fresh,
      arrivals.displaced,
      labels,
      waitingNote,
      onMineMenu,
      onMineAction,
      onPressFailed,
      onOpenThreads,
      onHenchMenu,
      onHenchAction,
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
      intro,
    ],
  );

  const bannerAction =
    attention?.kind === 'offline'
      ? { label: 'Try again', onPress: () => link.retryNow() }
      : attention?.kind === 'revoked'
        ? { label: 'Pair again', onPress: () => void link.forget() }
        : undefined;

  // What Hench needed on this iPhone while the app was closed: asked here, in the conversation.
  const allow =
    offer && threadId === MAIN_THREAD_ID ? (
      <Animated.View entering={fadeIn} exiting={fadeOut} style={styles.banner}>
        <Banner
          attention={{ kind: 'allow', message: offer.message }}
          title={offer.title}
          action={{ label: 'Continue', onPress: () => void allowAll(offer.capabilities) }}
          secondary={{ label: 'Not Now', onPress: dismissWanted }}
        />
      </Animated.View>
    ) : null;

  const banner =
    attention || allow ? (
      <>
        {attention ? (
          <Animated.View key={attention.kind} entering={fadeIn} exiting={fadeOut} style={styles.banner}>
            <Banner attention={attention} action={bannerAction} />
          </Animated.View>
        ) : null}
        {allow}
      </>
    ) : null;
  // With a bar over it, the chat scrolls under the bar.
  const under = header ? overlay : 0;

  return (
    <View
      ref={area}
      style={[styles.screen, { backgroundColor: colors.background }]}
      onLayout={() => area.current?.measureInWindow((_x, y) => setTop(Math.max(0, Math.round(y))))}
    >
      <KeyboardAvoidingView behavior="padding" keyboardVerticalOffset={top} style={styles.screen}>
        {header ? null : banner}
        {rows.length === 0 ? (
          <View style={[styles.loading, { paddingTop: under }]}>
            {phase === 'online' || phase === 'connecting' ? <ActivityIndicator color={colors.secondaryLabel} /> : null}
          </View>
        ) : (
          <Animated.FlatList
            ref={list}
            inverted
            data={rows}
            keyExtractor={(row) => rowKey(arrivals, row)}
            renderItem={renderItem}
            // Rows make room for what arrives, and move when one grows, rather than jump.
            itemLayoutAnimation={layoutSpring}
            contentInsetAdjustmentBehavior="never"
            automaticallyAdjustKeyboardInsets={false}
            keyboardDismissMode="interactive"
            keyboardShouldPersistTaps="handled"
            // Inverted: its bottom is the top of the screen.
            contentContainerStyle={[styles.content, { paddingBottom: styles.content.paddingBottom + under }]}
            scrollIndicatorInsets={{ bottom: under }}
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
        {suggestions && phase === 'online' ? (
          <Suggestions
            items={suggestions}
            onPick={(text) => {
              link.send(text, threadId);
              list.current?.scrollToOffset({ offset: 0, animated: true });
            }}
          />
        ) : null}
        <Composer
          onSend={(text, photos) => {
            link.send(text, threadId, photos);
            // Like Messages: what you just sent is in view.
            list.current?.scrollToOffset({ offset: 0, animated: true });
          }}
          // Work on the computer has its own Stop, on the bubble.
          onStop={running && !live ? () => link.stopTask(running) : undefined}
          offline={phase !== 'online'}
          placeholder={placeholder}
          keyboardOpen={keyboardOpen}
          photos
        />
        <MessageMenu target={menu} onClose={() => setMenu(null)} />
      </KeyboardAvoidingView>
      {header ? (
        <Animated.View
          // It grows and shrinks as a banner or a line under Hench's name comes and goes.
          layout={layoutSpring}
          style={styles.overlay}
          onLayout={(event) => setOverlay(Math.round(event.nativeEvent.layout.height))}
        >
          {/* As in Messages on iOS 26: no bar or line, the conversation fades out gradually under the header. */}
          <Svg style={StyleSheet.absoluteFill} pointerEvents="none">
            <Defs>
              <LinearGradient id="headerFade" x1="0" y1="0" x2="0" y2="1">
                {fadeStops(overlay, insets.top).map(([offset, opacity]) => (
                  <Stop key={offset} offset={offset} stopColor={colors.background} stopOpacity={opacity} />
                ))}
              </LinearGradient>
            </Defs>
            <SvgRect x="0" y="0" width="100%" height="100%" fill="url(#headerFade)" />
          </Svg>
          {header}
          {banner}
        </Animated.View>
      ) : null}
    </View>
  );
}

/** How far the fade runs on past the header's contents. */
const FADE = 40;

export type Suggestion = { label: string; text: string };

/** A row of things to text, over the composer, as Messages offers replies: a tap sends one. */
function Suggestions({ items, onPick }: { items: Suggestion[]; onPick: (text: string) => void }) {
  const colors = usePalette();
  return (
    <ScrollView
      horizontal
      showsHorizontalScrollIndicator={false}
      keyboardShouldPersistTaps="handled"
      contentContainerStyle={styles.suggestions}
      style={styles.suggestionsRow}
    >
      {items.map((item) => (
        <Pressable
          key={item.label}
          onPress={() => {
            void Haptics.selectionAsync();
            onPick(item.text);
          }}
          accessibilityRole="button"
          accessibilityHint="Sends it to Hench"
          style={({ pressed }) => [styles.suggestion, { borderColor: colors.separator, opacity: pressed ? 0.6 : 1 }]}
        >
          <Text style={[type.subheadline, { color: colors.label }]} maxFontSizeMultiplier={1.4}>
            {item.label}
          </Text>
        </Pressable>
      ))}
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  banner: { paddingHorizontal: 12, paddingTop: 6, paddingBottom: 6 },
  overlay: { position: 'absolute', top: 0, left: 0, right: 0, paddingBottom: FADE },
  loading: { flex: 1, alignItems: 'center', justifyContent: 'center' },
  // Inverted: the top padding is at the bottom of the screen.
  content: { paddingHorizontal: 12, paddingTop: 10, paddingBottom: 16 },
  work: { marginTop: 10 },
  workTight: { marginTop: 3 },
  block: { marginTop: 10 },
  suggestionsRow: { flexGrow: 0 },
  suggestions: { gap: 8, paddingHorizontal: 12, paddingTop: 6, paddingBottom: 4 },
  suggestion: { height: 34, paddingHorizontal: 14, borderRadius: 17, borderWidth: 1, justifyContent: 'center' },
});
