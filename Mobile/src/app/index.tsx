import { Redirect, router, Stack } from 'expo-router';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import Animated from 'react-native-reanimated';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { MAIN_THREAD_ID } from '@/link/protocol';
import { useMacAway } from '@/state/hooks';
import { useLink, type Phase } from '@/state/store';
import { Avatar } from '@/ui/Avatar';
import { Glass } from '@/ui/Glass';
import { ChatView, type Suggestion } from '@/ui/chat/ChatView';
import { Icon } from '@/ui/Icon';
import { fadeIn, fadeOut } from '@/ui/motion';
import { SetupCards } from '@/ui/setup/SetupCards';
import { type, usePalette } from '@/ui/theme';

const GREETING = [
  'Hi, I’m Hench. Whatever you need, just text me.',
  'I’ll look things up, keep track of what matters to you, handle your email, and take care of things on your computer. I’ll always check with you before I send, buy or delete anything.',
];

/** The demo (chosen on Set Up): Hench without a computer, with setting one up under its first message. */
const DEMO_GREETING = [
  'Hi, I’m Hench, your personal concierge. Text me whatever you need, and I’ll take care of it, on your Mac when it has to be.',
  'This is a demo, so nothing here is real. Try me, and set up your Mac below when you’re ready.',
];

/** What the demo knows (link/demo.ts). */
const DEMO_SUGGESTIONS: Suggestion[] = [
  { label: 'Email Sam I’m running late', text: 'Email Sam that I’m running late' },
  { label: 'Order The Overstory', text: 'Order The Overstory' },
  { label: 'What’s the weather?', text: 'What’s the weather?' },
  { label: 'Find a dinner spot', text: 'Find a dinner spot' },
];

/**
 * The conversation with Hench: one ongoing thread, like texting a person in Messages. With no computer yet, Set Up
 * (`connect.tsx`) comes first; in the demo, setting one up is under Hench's first message.
 */
export default function Conversation() {
  const phase = useLink((state) => state.phase);
  const paired = useLink((state) => state.mac !== null);
  const demo = useLink((state) => state.mac?.demo === true);

  if (phase === 'booting') return null;
  if (phase === 'unpaired' || !paired) return <Redirect href="/connect" />;

  return (
    <>
      <Stack.Screen options={{ headerShown: false }} />
      <ChatView
        threadId={MAIN_THREAD_ID}
        placeholder="Message"
        greeting={demo ? DEMO_GREETING : GREETING}
        intro={demo ? <SetupCards /> : undefined}
        suggestions={demo ? DEMO_SUGGESTIONS : undefined}
        header={<HenchHeader />}
      />
    </>
  );
}

/** Said under Hench's name only when it matters; where Hench runs is never the point. */
function statusLine(phase: Phase, away: boolean, demo: boolean): string | null {
  if (demo) return 'Demo';
  if (phase === 'online' && away) return 'Offline';
  switch (phase) {
    case 'connecting':
      return 'Connecting…';
    case 'offline':
    case 'revoked':
      return 'Offline';
    default:
      return null;
  }
}

/**
 * Like the top of a conversation in Messages on iOS 26: Hench's picture, its name in a glass pill over it, both
 * opening its details, and a glass button for its settings where Messages has FaceTime. No back button: this is the
 * one conversation.
 */
function HenchHeader() {
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const phase = useLink((state) => state.phase);
  const away = useMacAway();
  const demo = useLink((state) => state.mac?.demo === true);
  const status = statusLine(phase, away, demo);
  const open = () => router.push('/hench');
  return (
    <View style={[styles.header, { paddingTop: insets.top + 4 }]}>
      <View style={styles.side} />
      <Pressable
        onPress={open}
        accessibilityRole="button"
        accessibilityLabel={status ? `Hench, ${status}` : 'Hench'}
        accessibilityHint="Shows Hench’s details"
        style={({ pressed }) => [styles.who, { opacity: pressed ? 0.7 : 1 }]}
      >
        <Avatar size={58} />
        <Glass style={styles.pill}>
          <Text style={[styles.name, { color: colors.label }]} maxFontSizeMultiplier={1.3}>
            Hench
          </Text>
          <Icon name="chevron.right" size={10} weight="semibold" color={colors.secondaryLabel} />
        </Glass>
        {status ? (
          <Animated.Text
            key={status}
            entering={fadeIn}
            exiting={fadeOut}
            // Outlined in the background colour: the conversation can show behind it.
            style={[type.caption, styles.status, { color: colors.secondaryLabel, textShadowColor: colors.background }]}
            numberOfLines={1}
            maxFontSizeMultiplier={1.4}
            accessibilityElementsHidden
          >
            {status}
          </Animated.Text>
        ) : null}
      </Pressable>
      <View style={styles.side}>
        <Glass interactive style={styles.circle}>
          <Pressable
            onPress={open}
            accessibilityRole="button"
            accessibilityLabel="Settings"
            accessibilityHint="Shows what Hench can use, its memory and how it thinks"
            hitSlop={6}
            style={styles.circleHit}
          >
            <Icon name="gearshape" size={20} color={colors.label} />
          </Pressable>
        </Glass>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  header: { flexDirection: 'row', alignItems: 'flex-start', paddingHorizontal: 16, paddingBottom: 8 },
  side: { width: 48, alignItems: 'flex-end', paddingTop: 12 },
  who: { flex: 1, alignItems: 'center' },
  pill: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 4,
    marginTop: -12,
    paddingLeft: 14,
    paddingRight: 11,
    height: 32,
    borderRadius: 16,
  },
  name: { fontSize: 17, fontWeight: '600' },
  status: { marginTop: 4, textShadowOffset: { width: 0, height: 0 }, textShadowRadius: 6 },
  circle: { width: 46, height: 46, borderRadius: 23 },
  circleHit: { flex: 1, alignItems: 'center', justifyContent: 'center' },
});
