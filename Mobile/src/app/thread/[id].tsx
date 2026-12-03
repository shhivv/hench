import { router, Stack, useLocalSearchParams } from 'expo-router';
import { useEffect } from 'react';
import { ActionSheetIOS, Alert, StyleSheet, Text, View } from 'react-native';

import { link } from '@/link/controller';
import { repliesLabel, replyCount } from '@/state/events';
import { useLink } from '@/state/store';
import { ChatView } from '@/ui/chat/ChatView';
import { HeaderButton } from '@/ui/HeaderButton';
import { type, usePalette } from '@/ui/theme';

/**
 * Replies to one message, like an inline reply in Messages: the message, then the replies, in their own thread. A reply
 * thread left without a reply in it goes away, as in Messages, where a reply exists only once it's sent.
 */
export default function ReplyThread() {
  const { id } = useLocalSearchParams<{ id: string }>();
  const colors = usePalette();
  const title = useLink((state) => state.threads.find((thread) => thread.id === id)?.title);
  const count = useLink((state) => (state.loaded[id] ? replyCount(state.events[id] ?? []) : null));

  useEffect(
    () => () => {
      const state = useLink.getState();
      const thread = state.threads.find((entry) => entry.id === id);
      const empty =
        !!thread &&
        thread.status !== 'running' &&
        !!state.loaded[id] &&
        replyCount(state.events[id] ?? []) === 0 &&
        (state.outbox[id] ?? []).length === 0;
      if (empty) link.deleteThread(id).catch(() => {});
    },
    [id],
  );

  const options = () => {
    ActionSheetIOS.showActionSheetWithOptions(
      {
        title: title ?? 'Thread',
        message: 'Deleting a thread deletes its replies for good.',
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

  const heading = count ? repliesLabel(count) : 'Reply';
  return (
    <>
      <Stack.Screen
        options={{
          headerTitle: () => (
            <View
              style={styles.title}
              accessible
              accessibilityRole="header"
              accessibilityLabel={`${heading}: ${title ?? ''}`}
            >
              <Text style={[type.headline, { color: colors.label }]} maxFontSizeMultiplier={1.3}>
                {heading}
              </Text>
              {title ? (
                <Text
                  style={[type.caption, { color: colors.secondaryLabel }]}
                  numberOfLines={1}
                  maxFontSizeMultiplier={1.3}
                >
                  {title}
                </Text>
              ) : null}
            </View>
          ),
          headerRight: () => <HeaderButton symbol="ellipsis" label="Thread options" onPress={options} />,
        }}
      />
      <ChatView threadId={id} placeholder="Reply" />
    </>
  );
}

const styles = StyleSheet.create({
  title: { alignItems: 'center', maxWidth: 230 },
});
