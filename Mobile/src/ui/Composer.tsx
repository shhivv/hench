import * as Haptics from 'expo-haptics';
import { forwardRef, useImperativeHandle, useRef, useState } from 'react';
import { Pressable, StyleSheet, TextInput, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { Icon } from './Icon';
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
    /** Space below the field when the keyboard is down (the home indicator, or a tab bar). */
    bottomInset?: number;
  }
>(function Composer({ onSend, onStop, offline, placeholder = 'Message', keyboardOpen, bottomInset }, ref) {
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
      // The Mac didn't take it; the button stays.
    } finally {
      setStopping(false);
    }
  };

  const bottom = keyboardOpen ? 8 : Math.max(bottomInset ?? insets.bottom, 10);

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
          accessibilityHint={offline ? 'Not connected to your Mac. You can type, and send once it’s back.' : undefined}
          submitBehavior="newline"
        />
        {showStop ? (
          <Pressable
            onPress={stop}
            disabled={stopping}
            accessibilityRole="button"
            accessibilityLabel="Stop Aero"
            accessibilityHint="Stops what Aero is doing in this conversation"
            hitSlop={8}
            style={({ pressed }) => [
              styles.button,
              { backgroundColor: colors.label, opacity: pressed || stopping ? 0.5 : 1 },
            ]}
          >
            <Icon name="stop.fill" size={12} color={colors.background} />
          </Pressable>
        ) : (
          <Pressable
            onPress={send}
            disabled={!canSend}
            accessibilityRole="button"
            accessibilityLabel="Send"
            accessibilityState={{ disabled: !canSend }}
            hitSlop={8}
            style={({ pressed }) => [
              styles.button,
              { backgroundColor: canSend ? colors.accent : colors.fill, opacity: pressed ? 0.7 : 1 },
            ]}
          >
            <Icon name="arrow.up" size={16} weight="bold" color={canSend ? colors.onAccent : colors.background} />
          </Pressable>
        )}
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
