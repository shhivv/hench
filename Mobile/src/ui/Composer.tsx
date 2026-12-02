import * as Haptics from 'expo-haptics';
import { forwardRef, useImperativeHandle, useRef, useState } from 'react';
import { ActivityIndicator, Pressable, StyleSheet, Text, TextInput, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { Icon } from './Icon';
import { type, usePalette } from './theme';

export type ComposerHandle = { setText: (text: string) => void; focus: () => void };

/** The "Ask your Mac to…" field. `onSend` resolves when the Mac accepted the task; a thrown message is shown above. */
export const Composer = forwardRef<
  ComposerHandle,
  {
    onSend: (text: string) => Promise<void>;
    disabled?: boolean;
    placeholder?: string;
    keyboardOpen?: boolean;
    /** The field's fill: `card` on a grouped background, `raised` on a plain one. */
    surface?: 'card' | 'raised';
  }
>(function Composer({ onSend, disabled, placeholder = 'Ask your Mac to…', keyboardOpen, surface = 'raised' }, ref) {
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const input = useRef<React.ComponentRef<typeof TextInput>>(null);
  const [text, setText] = useState('');
  const [sending, setSending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useImperativeHandle(ref, () => ({
    setText: (value) => {
      setText(value);
      input.current?.focus();
    },
    focus: () => input.current?.focus(),
  }));

  const trimmed = text.trim();
  const canSend = trimmed.length > 0 && !sending && !disabled;

  const send = async () => {
    if (!canSend) return;
    setSending(true);
    setError(null);
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
    try {
      await onSend(trimmed);
      setText('');
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    } finally {
      setSending(false);
    }
  };

  return (
    <View style={[styles.wrap, { paddingBottom: keyboardOpen ? 8 : Math.max(insets.bottom, 12) }]}>
      {error ? (
        <Text style={[type.footnote, styles.error, { color: colors.red }]} accessibilityLiveRegion="polite">
          {error}
        </Text>
      ) : null}
      <View style={[styles.field, { backgroundColor: colors[surface], borderColor: colors.separator }]}>
        <TextInput
          ref={input}
          value={text}
          onChangeText={(value) => {
            setText(value);
            if (error) setError(null);
          }}
          placeholder={placeholder}
          placeholderTextColor={colors.secondaryLabel}
          multiline
          editable={!sending}
          style={[type.body, styles.input, { color: colors.label }]}
          accessibilityLabel="Ask your Mac"
          submitBehavior="newline"
        />
        <Pressable
          onPress={send}
          disabled={!canSend}
          accessibilityRole="button"
          accessibilityLabel="Send"
          hitSlop={8}
          style={({ pressed }) => [
            styles.send,
            { backgroundColor: canSend ? colors.accent : colors.fill, opacity: pressed ? 0.7 : 1 },
          ]}
        >
          {sending ? (
            <ActivityIndicator size="small" color={colors.onAccent} />
          ) : (
            <Icon name="arrow.up" size={17} weight="bold" color={canSend ? colors.onAccent : colors.background} />
          )}
        </Pressable>
      </View>
    </View>
  );
});

const styles = StyleSheet.create({
  wrap: { paddingHorizontal: 12, paddingTop: 8 },
  field: {
    flexDirection: 'row',
    alignItems: 'flex-end',
    borderRadius: 23,
    borderWidth: StyleSheet.hairlineWidth,
    paddingLeft: 16,
    paddingRight: 5,
    minHeight: 46,
  },
  input: { flex: 1, paddingTop: 11, paddingBottom: 11, maxHeight: 140 },
  send: {
    width: 34,
    height: 34,
    borderRadius: 17,
    alignItems: 'center',
    justifyContent: 'center',
    marginBottom: 6,
    marginLeft: 8,
  },
  error: { marginHorizontal: 8, marginBottom: 8 },
});
