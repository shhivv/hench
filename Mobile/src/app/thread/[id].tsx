import { router, Stack, useLocalSearchParams } from 'expo-router';
import { ActionSheetIOS, Alert, StyleSheet, Text, View } from 'react-native';

import { link } from '@/link/controller';
import { useLink } from '@/state/store';
import { ChatView } from '@/ui/chat/ChatView';
import { HeaderButton } from '@/ui/HeaderButton';
import { type, usePalette } from '@/ui/theme';

/** A side thread: the same chat, following one message up on its own. */
export default function SideThread() {
  const { id } = useLocalSearchParams<{ id: string }>();
  const colors = usePalette();
  const title = useLink((state) => state.threads.find((thread) => thread.id === id)?.title);

  const options = () => {
    ActionSheetIOS.showActionSheetWithOptions(
      {
        title: title ?? 'Thread',
        message: 'Deleting a thread removes it from Aero on your Mac too.',
        options: ['Delete Thread', 'Cancel'],
        destructiveButtonIndex: 0,
        cancelButtonIndex: 1,
      },
      async (index) => {
        if (index !== 0) return;
        try {
          await link.deleteThread(id);
          router.back();
        } catch (error) {
          Alert.alert('Couldn’t delete the thread', error instanceof Error ? error.message : 'Try again.');
        }
      },
    );
  };

  return (
    <>
      <Stack.Screen
        options={{
          headerTitle: () => (
            <View style={styles.title} accessible accessibilityRole="header" accessibilityLabel={`Thread: ${title ?? ''}`}>
              <Text style={[type.headline, { color: colors.label }]} numberOfLines={1} maxFontSizeMultiplier={1.3}>
                {title ?? 'Thread'}
              </Text>
              <Text style={[type.caption, { color: colors.secondaryLabel }]} maxFontSizeMultiplier={1.3}>
                Thread with Aero
              </Text>
            </View>
          ),
          headerRight: () => <HeaderButton symbol="ellipsis" label="Thread options" onPress={options} />,
        }}
      />
      <ChatView threadId={id} placeholder="Reply in thread" />
    </>
  );
}

const styles = StyleSheet.create({
  title: { alignItems: 'center', maxWidth: 230 },
});
