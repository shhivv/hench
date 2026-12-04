import * as Haptics from 'expo-haptics';
import { Image } from 'expo-image';
import { forwardRef, useImperativeHandle, useRef, useState } from 'react';
import { ActivityIndicator, Pressable, ScrollView, StyleSheet, TextInput, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { choosePhotos, localPhoto, MOST_PHOTOS, preparePhoto, type Photo } from '@/state/photos';

import { Glass } from './Glass';
import { Icon } from './Icon';
import { PressableScale, Swap } from './Moving';
import { type, usePalette } from './theme';

export type ComposerHandle = { setText: (text: string) => void; focus: () => void };

/**
 * The message field, as Messages has it on iOS 26: a round glass button for adding photos, then a glass capsule with
 * the field, and the blue send arrow inside it once there is something to send (no voice button). Sending clears it at
 * once (the message shows in the chat straight away, and waits its turn if Hench
 * is busy), so it is never blocked by work in progress. While Hench works in this thread and the field is empty, the
 * button stops it instead.
 */
export const Composer = forwardRef<
  ComposerHandle,
  {
    onSend: (text: string, photos: Photo[]) => void;
    /** Stops the task running in this thread; offered when there is one. */
    onStop?: () => Promise<unknown>;
    /** Not connected: typing is fine, sending waits. */
    offline?: boolean;
    placeholder?: string;
    keyboardOpen?: boolean;
    /** Offers adding photos to a message. */
    photos?: boolean;
  }
>(function Composer({ onSend, onStop, offline, placeholder = 'Message', keyboardOpen, photos: allowPhotos }, ref) {
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const input = useRef<React.ComponentRef<typeof TextInput>>(null);
  const [text, setText] = useState('');
  const [stopping, setStopping] = useState(false);
  /** Photos chosen for the next message, and how many are still being readied. */
  const [attached, setAttached] = useState<Photo[]>([]);
  const [preparing, setPreparing] = useState(0);

  useImperativeHandle(ref, () => ({
    setText: (value) => {
      setText(value);
      input.current?.focus();
    },
    focus: () => input.current?.focus(),
  }));

  const trimmed = text.trim();
  const hasSomething = trimmed.length > 0 || attached.length > 0 || preparing > 0;
  const canSend = (trimmed.length > 0 || attached.length > 0) && preparing === 0 && !offline;
  const button = hasSomething ? 'send' : onStop ? 'stop' : 'none';

  const send = () => {
    if (!canSend) return;
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
    onSend(trimmed, attached);
    setText('');
    setAttached([]);
  };

  const attach = async () => {
    const room = MOST_PHOTOS - attached.length - preparing;
    if (room <= 0) return;
    const chosen = await choosePhotos(room).catch(() => []);
    if (!chosen.length) return;
    setPreparing((count) => count + chosen.length);
    for (const uri of chosen) {
      try {
        const photo = await preparePhoto(uri);
        setAttached((list) => [...list, photo]);
      } catch {
        void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Error);
      } finally {
        setPreparing((count) => count - 1);
      }
    }
    input.current?.focus();
  };

  const stop = async () => {
    if (!onStop || stopping) return;
    setStopping(true);
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
    try {
      await onStop();
    } catch {
      // Hench didn't take it; the button stays.
    } finally {
      setStopping(false);
    }
  };

  const bottom = keyboardOpen ? 8 : Math.max(insets.bottom, 10);

  return (
    <View style={[styles.wrap, { paddingBottom: bottom }]}>
      {allowPhotos ? (
        <Glass interactive style={styles.attach}>
          <PressableScale
            scaleTo={0.9}
            onPress={() => void attach()}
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
        {attached.length || preparing ? (
          <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.thumbs}>
            {attached.map((photo) => (
              <View key={photo.id} style={styles.thumb}>
                <Image source={{ uri: localPhoto(photo.id) ?? undefined }} style={StyleSheet.absoluteFill} contentFit="cover" />
                <Pressable
                  onPress={() => setAttached((list) => list.filter((item) => item.id !== photo.id))}
                  accessibilityRole="button"
                  accessibilityLabel="Remove photo"
                  hitSlop={8}
                  style={[styles.remove, { backgroundColor: colors.background }]}
                >
                  <Icon name="xmark" size={9} weight="bold" color={colors.label} />
                </Pressable>
              </View>
            ))}
            {Array.from({ length: preparing }, (_, index) => (
              <View key={`preparing-${index}`} style={[styles.thumb, { backgroundColor: colors.fill }]}>
                <ActivityIndicator color={colors.secondaryLabel} />
              </View>
            ))}
          </ScrollView>
        ) : null}
        <View style={styles.row}>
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
        </View>
      </Glass>
    </View>
  );
});

const styles = StyleSheet.create({
  wrap: { flexDirection: 'row', alignItems: 'flex-end', gap: 10, paddingHorizontal: 16, paddingTop: 6 },
  attach: { width: 42, height: 42, borderRadius: 21 },
  attachHit: { flex: 1, alignItems: 'center', justifyContent: 'center' },
  field: { flex: 1, borderRadius: 21, minHeight: 42, overflow: 'hidden' },
  row: { flexDirection: 'row', alignItems: 'flex-end', paddingLeft: 16, paddingRight: 5 },
  thumbs: { gap: 8, paddingHorizontal: 10, paddingTop: 10 },
  thumb: { width: 72, height: 72, borderRadius: 14, overflow: 'hidden', alignItems: 'center', justifyContent: 'center' },
  remove: {
    position: 'absolute',
    top: 5,
    right: 5,
    width: 20,
    height: 20,
    borderRadius: 10,
    alignItems: 'center',
    justifyContent: 'center',
    opacity: 0.85,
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
