import { BlurView } from 'expo-blur';
import { Image } from 'expo-image';
import { router, useLocalSearchParams } from 'expo-router';
import { StatusBar } from 'expo-status-bar';
import { useEffect, useState } from 'react';
import { ActivityIndicator, Pressable, ScrollView, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { link } from '@/link/controller';
import type { FramePush, StepEvent } from '@/link/protocol';
import { useLivePicture } from '@/state/hooks';
import { useLink, type LinkState } from '@/state/store';
import { AppTile } from '@/ui/apps';
import { ApprovalHost } from '@/ui/ApprovalSheet';
import { Icon } from '@/ui/Icon';
import { type } from '@/ui/theme';

function latestStep(state: LinkState, taskId: string): StepEvent | undefined {
  for (const events of Object.values(state.events)) {
    for (let index = events.length - 1; index >= 0; index -= 1) {
      const event = events[index];
      if (event.kind === 'step' && event.task_id === taskId) return event;
    }
  }
  return undefined;
}

/**
 * The window being worked in, full screen. Pinch to zoom; it keeps updating while the task runs (through iCloud, every
 * few seconds).
 */
export default function LiveView() {
  const { taskId } = useLocalSearchParams<{ taskId: string }>();
  const live = useLivePicture();
  const { width, height } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const frame = useLink((state) => state.frames[taskId]);
  const step = useLink((state) => latestStep(state, taskId));
  // The newest frame, kept after the task ends (when the Mac stops sending them).
  const [shown, setShown] = useState<FramePush | undefined>(frame);
  if (frame && frame !== shown) setShown(frame);

  useEffect(() => link.watch(taskId), [taskId]);

  const finished = !frame && !!shown;

  return (
    <View style={styles.screen}>
      <StatusBar style="light" />
      <ScrollView
        style={StyleSheet.absoluteFill}
        contentContainerStyle={{ width, height }}
        maximumZoomScale={5}
        minimumZoomScale={1}
        centerContent
        bouncesZoom
        showsHorizontalScrollIndicator={false}
        showsVerticalScrollIndicator={false}
        contentInsetAdjustmentBehavior="never"
      >
        {shown ? (
          <Image
            source={{ uri: `data:image/jpeg;base64,${shown.data}` }}
            style={{ width, height }}
            contentFit="contain"
            transition={150}
            cachePolicy="none"
            accessibilityLabel={`${shown.app}, ${shown.window}`}
          />
        ) : (
          <View style={[styles.waiting, { width, height }]}>
            <ActivityIndicator color="#FFFFFF" />
          </View>
        )}
      </ScrollView>

      <View style={[styles.top, { paddingTop: insets.top + 8 }]} pointerEvents="box-none">
        <Pressable onPress={() => router.back()} accessibilityRole="button" accessibilityLabel="Close" hitSlop={8}>
          <BlurView intensity={50} tint="dark" style={styles.close}>
            <Icon name="xmark" size={15} weight="semibold" color="#FFFFFF" />
          </BlurView>
        </Pressable>
        {shown ? (
          <BlurView intensity={50} tint="dark" style={styles.caption}>
            <AppTile name={shown.app} size={20} />
            <View style={styles.captionText}>
              <Text style={[type.footnote, styles.app]} numberOfLines={1}>
                {shown.app}
              </Text>
              {shown.window && shown.window !== shown.app ? (
                <Text style={[type.caption, styles.window]} numberOfLines={1}>
                  {shown.window}
                </Text>
              ) : null}
              {live ? null : (
                <Text style={[type.caption, styles.window]} numberOfLines={1}>
                  Every few seconds
                </Text>
              )}
            </View>
          </BlurView>
        ) : null}
        <View style={styles.close} />
      </View>

      {step || finished ? (
        <View style={[styles.bottom, { paddingBottom: insets.bottom + 16 }]} pointerEvents="none">
          <BlurView intensity={50} tint="dark" style={styles.stepPill}>
            {finished ? (
              <Icon name="checkmark.circle.fill" size={16} color="#30D158" />
            ) : step?.status === 'running' ? (
              <ActivityIndicator size="small" color="#FFFFFF" />
            ) : step?.status === 'failed' ? (
              <Icon name="xmark.circle.fill" size={16} color="#FF453A" />
            ) : (
              <Icon name="checkmark.circle.fill" size={16} color="#30D158" />
            )}
            <Text style={[type.subheadline, styles.stepText]} numberOfLines={1}>
              {finished ? 'Finished' : step?.title}
            </Text>
          </BlurView>
        </View>
      ) : null}
      <ApprovalHost />
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, backgroundColor: '#000000' },
  waiting: { alignItems: 'center', justifyContent: 'center' },
  top: {
    position: 'absolute',
    left: 0,
    right: 0,
    top: 0,
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    paddingHorizontal: 16,
  },
  close: { width: 36, height: 36, borderRadius: 18, overflow: 'hidden', alignItems: 'center', justifyContent: 'center' },
  caption: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    paddingLeft: 8,
    paddingRight: 14,
    paddingVertical: 6,
    borderRadius: 18,
    overflow: 'hidden',
    maxWidth: '70%',
  },
  captionText: { flexShrink: 1 },
  app: { color: '#FFFFFF', fontWeight: '600' },
  window: { color: 'rgba(255,255,255,0.7)' },
  bottom: { position: 'absolute', left: 0, right: 0, bottom: 0, alignItems: 'center' },
  stepPill: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    paddingHorizontal: 16,
    height: 40,
    borderRadius: 20,
    overflow: 'hidden',
    maxWidth: '86%',
  },
  stepText: { color: '#FFFFFF', fontWeight: '600', flexShrink: 1 },
});
