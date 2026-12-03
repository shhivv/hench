import { Redirect, router, Stack } from 'expo-router';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import Animated from 'react-native-reanimated';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { MAIN_THREAD_ID } from '@/link/protocol';
import { useMacAway } from '@/state/hooks';
import { useLink, type Phase } from '@/state/store';
import { Avatar } from '@/ui/Avatar';
import { ChatView } from '@/ui/chat/ChatView';
import { Icon } from '@/ui/Icon';
import { fadeIn, fadeOut } from '@/ui/motion';
import { type, usePalette } from '@/ui/theme';

const GREETING = [
  'Hey, it’s Aero. Text me anything, like you’d text a friend.',
  'I can look things up, remember what matters to you, handle your email, and use your computer when something needs doing. I’ll check with you before anything gets sent, bought or deleted.',
];

/** The conversation with Aero: one ongoing thread, like texting a person in Messages. */
export default function Conversation() {
  const phase = useLink((state) => state.phase);
  const paired = useLink((state) => state.mac !== null);

  if (phase === 'booting') return null;
  if (phase === 'unpaired' || !paired) return <Redirect href="/connect" />;

  return (
    <>
      <Stack.Screen options={{ headerShown: false }} />
      <ChatView threadId={MAIN_THREAD_ID} placeholder="Message" greeting={GREETING} header={<AeroHeader />} />
    </>
  );
}

/** Said under Aero's name only when it matters; where Aero runs is never the point. */
function statusLine(phase: Phase, away: boolean): string | null {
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

/** Like the top of a conversation in Messages: Aero's picture and name, which open its details. */
function AeroHeader() {
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const phase = useLink((state) => state.phase);
  const away = useMacAway();
  const status = statusLine(phase, away);
  return (
    <View style={[styles.header, { paddingTop: insets.top + 2 }]}>
      <Pressable
        onPress={() => router.push('/aero')}
        accessibilityRole="button"
        accessibilityLabel={status ? `Aero, ${status}` : 'Aero'}
        accessibilityHint="Shows Aero’s details"
        hitSlop={{ left: 40, right: 40, top: 4, bottom: 4 }}
        style={({ pressed }) => [styles.who, { opacity: pressed ? 0.6 : 1 }]}
      >
        <Avatar size={44} />
        <View style={styles.name}>
          <Text style={[type.caption, styles.nameText, { color: colors.label }]} maxFontSizeMultiplier={1.4}>
            Aero
          </Text>
          <Icon name="chevron.right" size={8} weight="bold" color={colors.tertiaryLabel} />
        </View>
        {status ? (
          <Animated.Text
            key={status}
            entering={fadeIn}
            exiting={fadeOut}
            style={[type.caption, { color: colors.secondaryLabel }]}
            numberOfLines={1}
            maxFontSizeMultiplier={1.4}
            accessibilityElementsHidden
          >
            {status}
          </Animated.Text>
        ) : null}
      </Pressable>
    </View>
  );
}

const styles = StyleSheet.create({
  header: { alignItems: 'center', paddingBottom: 6 },
  who: { alignItems: 'center', gap: 3 },
  name: { flexDirection: 'row', alignItems: 'center', gap: 3 },
  nameText: { fontWeight: '500' },
});
