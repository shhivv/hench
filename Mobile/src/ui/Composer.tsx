import * as Haptics from 'expo-haptics';
import { forwardRef, useImperativeHandle, useRef, useState } from 'react';
import { StyleSheet, TextInput, View } from 'react-native';
import { useAnimatedStyle, withTiming } from 'react-native-reanimated';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { Icon } from './Icon';
import { PressableScale, Swap } from './Moving';
import { type, usePalette } from './theme';

export type ComposerHandle = { setText: (text: string) => void; focus: () => void };

/**
 * The message field. Sending clears it at once (the message shows in the chat straight away, and waits its turn if Aero
 * is busy), so it is never blocked by work in progress. While Aero works in this thread and the field is empty, the
 * button stops it instead.
 */
export const Composer = forwardRef<
  ComposerHandle,
  {
    onSend: (text: string) => void;
    /** Stops the task running in this thread; offered when there is one. */
    onStop?: () => Promise<unknown>;
    /** Not connected: typing is fine, sending waits. */
    offline?: boolean;
    placeholder?: string;
    keyboardOpen?: boolean;
  }
>(function Composer({ onSend, onStop, offline, placeholder = 'Message', keyboardOpen }, ref) {
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const input = useRef<React.ComponentRef<typeof TextInput>>(null);
  const [text, setText] = useState('');
  const [stopping, setStopping] = useState(false);

  useImperativeHandle(ref, () => ({
    setText: (value) => {
      setText(value);
      input.current?.focus();
    },
    focus: () => input.current?.focus(),
  }));

  const trimmed = text.trim();
  const canSend = trimmed.length > 0 && !offline;
  const showStop = trimmed.length === 0 && !!onStop;

  const send = () => {
    if (!canSend) return;
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
    onSend(trimmed);
    setText('');
  };

  const stop = async () => {
    if (!onStop || stopping) return;
    setStopping(true);
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
    try {
      await onStop();
    } catch {
      // Aero didn't take it; the button stays.
    } finally {
      setStopping(false);
    }
  };

  const bottom = keyboardOpen ? 8 : Math.max(insets.bottom, 10);
  // The send button lights up as there's something to send.
  const sendColor = canSend ? colors.myBubble : colors.fill;
  const sendLight = useAnimatedStyle(() => ({ backgroundColor: withTiming(sendColor, { duration: 150 }) }));

  return (
    <View style={[styles.wrap, { paddingBottom: bottom }]}>
      <View style={[styles.field, { backgroundColor: colors.background, borderColor: colors.separator }]}>
        <TextInput
          ref={input}
          value={text}
          onChangeText={setText}
          placeholder={placeholder}
          placeholderTextColor={colors.secondaryLabel}
          multiline
          style={[type.body, styles.input, { color: colors.label }]}
          accessibilityHint={offline ? 'Hench is offline. You can type, and send once it’s back.' : undefined}
          submitBehavior="newline"
        />
        <Swap state={showStop ? 'stop' : 'send'}>
          {showStop ? (
            <PressableScale
              scaleTo={0.86}
              onPress={stop}
              disabled={stopping}
              accessibilityRole="button"
              accessibilityLabel="Stop Hench"
              accessibilityHint="Stops what Hench is doing in this conversation"
              hitSlop={8}
              style={[styles.button, { backgroundColor: colors.label, opacity: stopping ? 0.5 : 1 }]}
            >
              <Icon name="stop.fill" size={12} color={colors.background} />
            </PressableScale>
          ) : (
            <PressableScale
              scaleTo={0.86}
              onPress={send}
              disabled={!canSend}
              accessibilityRole="button"
              accessibilityLabel="Send"
              accessibilityState={{ disabled: !canSend }}
              hitSlop={8}
              style={[styles.button, sendLight]}
            >
              <Icon name="arrow.up" size={16} weight="bold" color={canSend ? colors.onMyBubble : colors.background} />
            </PressableScale>
          )}
        </Swap>
      </View>
    </View>
  );
});

const styles = StyleSheet.create({
  wrap: { paddingHorizontal: 12, paddingTop: 6 },
  field: {
    flexDirection: 'row',
    alignItems: 'flex-end',
    borderRadius: 21,
    borderWidth: StyleSheet.hairlineWidth,
    paddingLeft: 14,
    paddingRight: 4,
    minHeight: 40,
  },
  input: { flex: 1, paddingTop: 8, paddingBottom: 8, maxHeight: 140 },
  button: {
    width: 32,
    height: 32,
    borderRadius: 16,
    alignItems: 'center',
    justifyContent: 'center',
    marginBottom: 4,
    marginLeft: 6,
  },
});
