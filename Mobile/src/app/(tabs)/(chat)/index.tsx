import { router, Stack } from 'expo-router';
import { StyleSheet, Text, View } from 'react-native';

import { MAIN_THREAD_ID } from '@/link/protocol';
import { useLink, type Phase } from '@/state/store';
import { ChatView } from '@/ui/chat/ChatView';
import { HeaderButton } from '@/ui/HeaderButton';
import { type, usePalette } from '@/ui/theme';

const GREETING = [
  'Hey — I’m on your Mac. Text me anything.',
  'If something needs doing there, I’ll do it in your own apps, and check with you before I send, buy or delete anything.',
];

/** The conversation with Aero: one ongoing chat, like texting a person. */
export default function AeroChat() {
  return (
    <>
      <Stack.Screen
        options={{
          title: 'Aero',
          headerTitle: () => <AeroTitle />,
          headerLeft: () => (
            <HeaderButton
              symbol="bubble.left.and.bubble.right"
              label="Threads"
              hint="Lists the side threads"
              onPress={() => router.push('/threads')}
            />
          ),
          headerRight: () => (
            <HeaderButton symbol="gearshape" label="Settings" onPress={() => router.push('/settings')} />
          ),
        }}
      />
      <ChatView threadId={MAIN_THREAD_ID} placeholder="Message Aero" greeting={GREETING} />
    </>
  );
}

function subtitle(phase: Phase, macName: string, busy: boolean) {
  switch (phase) {
    case 'online':
      return { text: busy ? `Working on ${macName}` : `On ${macName}`, dot: 'green' as const };
    case 'connecting':
    case 'booting':
      return { text: 'Connecting…', dot: 'orange' as const };
    case 'revoked':
      return { text: 'Disconnected', dot: 'red' as const };
    default:
      return { text: 'Not connected', dot: 'tertiaryLabel' as const };
  }
}

/** "Aero", and where it is: "On MacBook Pro", "Connecting…". */
function AeroTitle() {
  const colors = usePalette();
  const phase = useLink((state) => state.phase);
  const macName = useLink((state) => state.mac?.name ?? 'your Mac');
  // Working on the Mac, not only thinking or texting back: a running task with steps there.
  const busy = useLink((state) => !!state.status?.busy && state.tasks.some((task) => task.status === 'running'));
  const { text, dot } = subtitle(phase, macName, busy);
  return (
    <View style={styles.title} accessible accessibilityRole="header" accessibilityLabel={`Aero, ${text}`}>
      {/* Two lines in a bar of fixed height: they grow with Dynamic Type only so far, like the system's titles. */}
      <Text style={[type.headline, { color: colors.label }]} maxFontSizeMultiplier={1.3}>
        Aero
      </Text>
      <View style={styles.status}>
        <View style={[styles.dot, { backgroundColor: colors[dot] }]} />
        <Text style={[type.caption, { color: colors.secondaryLabel }]} numberOfLines={1} maxFontSizeMultiplier={1.3}>
          {text}
        </Text>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  title: { alignItems: 'center', maxWidth: 220 },
  status: { flexDirection: 'row', alignItems: 'center', gap: 4 },
  dot: { width: 6, height: 6, borderRadius: 3 },
});
