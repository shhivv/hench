import * as Haptics from 'expo-haptics';
import { forwardRef, useImperativeHandle, useRef, useState } from 'react';
import { StyleSheet, TextInput, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { Glass } from './Glass';
import { Icon } from './Icon';
import { PressableScale, Swap } from './Moving';
import { type, usePalette } from './theme';

export type ComposerHandle = { setText: (text: string) => void; focus: () => void };

/**
 * The message field, as Messages has it on iOS 26: a round glass button for adding photos, then a glass capsule with
 * the field, and the blue send arrow inside it once there is something to send (no voice button). Sending clears it at
 * once (the message shows in the chat straight away, and waits its turn if Aero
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
    /** Adds photos to the message; the button shows when given. */
    onAttach?: () => void;
  }
>(function Composer({ onSend, onStop, offline, placeholder = 'Message', keyboardOpen, onAttach }, ref) {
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
  const button = trimmed.length > 0 ? 'send' : onStop ? 'stop' : 'none';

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

  return (
    <View style={[styles.wrap, { paddingBottom: bottom }]}>
      {onAttach ? (
        <Glass interactive style={styles.attach}>
          <PressableScale
            scaleTo={0.9}
            onPress={onAttach}
            accessibilityRole="button"
            accessibilityLabel="Add photos"
            hitSlop={6}
            style={styles.attachHit}
          >
            <Icon name="plus" size={20} weight="medium" color={colors.label} />
          </PressableScale>
        </Glass>
      ) : null}
      <Glass style={styles.field}>
        <TextInput
          ref={input}
          value={text}
          onChangeText={setText}
          placeholder={placeholder}
          placeholderTextColor={colors.tertiaryLabel}
          multiline
          style={[type.body, styles.input, { color: colors.label }]}
          accessibilityHint={offline ? 'Hench is offline. You can type, and send once it’s back.' : undefined}
          submitBehavior="newline"
        />
        {button === 'none' ? null : (
          <Swap state={button}>
            {button === 'stop' ? (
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
                style={[styles.button, { backgroundColor: canSend ? colors.myBubble : colors.fill }]}
              >
                <Icon name="arrow.up" size={16} weight="bold" color={canSend ? colors.onMyBubble : colors.secondaryLabel} />
              </PressableScale>
            )}
          </Swap>
        )}
      </Glass>
    </View>
  );
});

const styles = StyleSheet.create({
  wrap: { flexDirection: 'row', alignItems: 'flex-end', gap: 10, paddingHorizontal: 16, paddingTop: 6 },
  attach: { width: 42, height: 42, borderRadius: 21 },
  attachHit: { flex: 1, alignItems: 'center', justifyContent: 'center' },
  field: {
    flex: 1,
    flexDirection: 'row',
    alignItems: 'flex-end',
    borderRadius: 21,
    paddingLeft: 16,
    paddingRight: 5,
    minHeight: 42,
  },
  input: { flex: 1, paddingTop: 10, paddingBottom: 10, maxHeight: 140 },
  button: {
    width: 32,
    height: 32,
    borderRadius: 16,
    alignItems: 'center',
    justifyContent: 'center',
    marginBottom: 5,
    marginLeft: 6,
  },
});
