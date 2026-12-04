import { BlurView } from 'expo-blur';
import * as Haptics from 'expo-haptics';
import { useEffect, useState } from 'react';
import { Animated, Easing, Modal, Pressable, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import type { GroupPosition } from '@/state/fold';

import { Icon, type SymbolName } from '../Icon';
import { type, usePalette } from '../theme';
import { BubbleBody, type Rect, type Side } from './Bubbles';

export type MenuAction = { key: string; title: string; icon: SymbolName; run: () => void };

/** A message lifted out of the chat, with what can be done with it. */
export type MenuTarget = {
  side: Side;
  text: string;
  position: GroupPosition;
  queued?: boolean;
  rect: Rect;
  actions: MenuAction[];
};

const MENU_WIDTH = 250;
const ROW_HEIGHT = 46;
const GAP = 8;

/**
 * Like an iOS context menu: the chat blurs, the message lifts where it was, and its actions show next to it. Tapping
 * outside puts it back. An action runs once the menu has gone.
 */
export function MessageMenu({ target, onClose }: { target: MenuTarget | null; onClose: () => void }) {
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const { width: screenWidth, height: screenHeight } = useWindowDimensions();
  const [shown, setShown] = useState<MenuTarget | null>(null);
  const [progress] = useState(() => new Animated.Value(0));

  if (target && target !== shown) setShown(target);

  useEffect(() => {
    if (!target) return;
    progress.setValue(0);
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
    Animated.spring(progress, { toValue: 1, damping: 18, stiffness: 260, mass: 0.9, useNativeDriver: true }).start();
  }, [target, progress]);

  const close = (then?: () => void) => {
    Animated.timing(progress, { toValue: 0, duration: 160, easing: Easing.in(Easing.quad), useNativeDriver: true }).start(
      () => {
        setShown(null);
        onClose();
        then?.();
      },
    );
  };

  if (!shown) return null;
  const { rect, actions } = shown;
  const menuHeight = actions.length * ROW_HEIGHT;
  const top = insets.top + GAP;
  const bottom = screenHeight - insets.bottom - GAP;
  let menuTop = rect.y + rect.height + GAP;
  if (menuTop + menuHeight > bottom) menuTop = rect.y - GAP - menuHeight;
  menuTop = Math.min(Math.max(menuTop, top), bottom - menuHeight);
  const above = menuTop < rect.y;
  const preferredLeft = shown.side === 'me' ? rect.x + rect.width - MENU_WIDTH : rect.x;
  const menuLeft = Math.min(Math.max(preferredLeft, 12), screenWidth - 12 - MENU_WIDTH);

  const lift = progress.interpolate({ inputRange: [0, 1], outputRange: [1, 1.035] });
  const menuScale = progress.interpolate({ inputRange: [0, 1], outputRange: [0.6, 1] });
  // Grow from the corner nearest the message.
  const originX = (shown.side === 'me' ? 1 : -1) * (MENU_WIDTH / 2);
  const originY = (above ? 1 : -1) * (menuHeight / 2);

  return (
    <Modal visible transparent animationType="none" statusBarTranslucent onRequestClose={() => close()}>
      <Pressable style={StyleSheet.absoluteFill} onPress={() => close()} accessibilityLabel="Close menu" accessibilityRole="button">
        <Animated.View style={[StyleSheet.absoluteFill, { opacity: progress }]}>
          <BlurView intensity={28} tint={colors.scheme === 'dark' ? 'dark' : 'light'} style={StyleSheet.absoluteFill} />
          <View style={[StyleSheet.absoluteFill, { backgroundColor: colors.scheme === 'dark' ? 'rgba(0,0,0,0.25)' : 'rgba(0,0,0,0.08)' }]} />
        </Animated.View>
      </Pressable>
      <Animated.View
        pointerEvents="none"
        style={[
          styles.lifted,
          { left: rect.x, top: rect.y, width: rect.width, transform: [{ scale: lift }] },
          shown.side === 'me' ? styles.alignEnd : styles.alignStart,
        ]}
      >
        <BubbleBody
          side={shown.side}
          text={shown.text}
          position="single"
          queued={shown.queued}
          colors={colors}
          tail={false}
        />
      </Animated.View>
      <Animated.View
        accessibilityViewIsModal
        style={[
          styles.menu,
          {
            left: menuLeft,
            top: menuTop,
            opacity: progress,
            transform: [
              { translateX: originX },
              { translateY: originY },
              { scale: menuScale },
              { translateX: -originX },
              { translateY: -originY },
            ],
          },
        ]}
      >
        <BlurView
          intensity={90}
          tint={colors.scheme === 'dark' ? 'systemThickMaterialDark' : 'systemThickMaterialLight'}
          style={styles.menuBlur}
        >
          {actions.map((action, index) => (
            <Pressable
              key={action.key}
              onPress={() => close(action.run)}
              accessibilityRole="button"
              accessibilityLabel={action.title}
              style={({ pressed }) => [
                styles.row,
                index > 0 && { borderTopColor: colors.separator, borderTopWidth: StyleSheet.hairlineWidth },
                pressed && { backgroundColor: colors.fill },
              ]}
            >
              <Text style={[type.body, { color: colors.label }]}>{action.title}</Text>
              <Icon name={action.icon} size={18} color={colors.label} />
            </Pressable>
          ))}
        </BlurView>
      </Animated.View>
    </Modal>
  );
}

const styles = StyleSheet.create({
  lifted: { position: 'absolute' },
  alignEnd: { alignItems: 'flex-end' },
  alignStart: { alignItems: 'flex-start' },
  menu: {
    position: 'absolute',
    width: MENU_WIDTH,
    borderRadius: 14,
    overflow: 'hidden',
    shadowColor: '#000000',
    shadowOpacity: 0.18,
    shadowRadius: 24,
    shadowOffset: { width: 0, height: 8 },
  },
  menuBlur: { borderRadius: 14, overflow: 'hidden' },
  row: {
    height: ROW_HEIGHT,
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    paddingHorizontal: 16,
  },
});
