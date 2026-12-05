import { Pressable, StyleSheet, Text, View } from 'react-native';

import type { Attention } from '@/state/hooks';

import { Icon, type SymbolName } from './Icon';
import { type, usePalette } from './theme';

/** `allow`: Hench needed something on this iPhone while it couldn't ask (docs/hench-device.md). */
type BannerKind = Attention['kind'] | 'allow';

const LOOK: Record<BannerKind, { symbol: SymbolName; title: string; tone: 'red' | 'orange' | 'accent' }> = {
  offline: { symbol: 'moon.zzz.fill', title: 'Hench is offline', tone: 'orange' },
  revoked: { symbol: 'xmark.shield.fill', title: 'This iPhone was removed', tone: 'red' },
  planner: { symbol: 'sparkles', title: 'Hench can’t answer right now', tone: 'orange' },
  allow: { symbol: 'hand.raised.fill', title: 'Use this on your iPhone?', tone: 'accent' },
};

type BannerAction = { label: string; onPress: () => void };

/** Shown only when something needs the user. */
export function Banner({
  attention,
  title,
  action,
  secondary,
}: {
  attention: { kind: BannerKind; message: string };
  /** In place of the kind's own title. */
  title?: string;
  action?: BannerAction;
  /** A second, quieter button after `action` ("Not Now"). */
  secondary?: BannerAction;
}) {
  const colors = usePalette();
  const look = LOOK[attention.kind];
  const tint = look.tone === 'red' ? colors.red : look.tone === 'accent' ? colors.accent : colors.orange;
  const soft = look.tone === 'red' ? colors.redSoft : look.tone === 'accent' ? colors.accentSoft : colors.orangeSoft;
  return (
    // The tint over the background, so it reads the same over the conversation as on its own.
    <View style={[styles.banner, { backgroundColor: colors.background }]} accessibilityRole="alert">
      <View style={[StyleSheet.absoluteFill, { backgroundColor: soft }]} />
      <Icon name={look.symbol} size={20} color={tint} weight="semibold" style={styles.icon} />
      <View style={styles.text}>
        <Text style={[type.subheadline, styles.title, { color: colors.label }]}>{title ?? look.title}</Text>
        <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>{attention.message}</Text>
        {action ? (
          <View style={styles.actions}>
            <ActionButton action={action} color={colors.accentText} strong />
            {secondary ? <ActionButton action={secondary} color={colors.secondaryLabel} /> : null}
          </View>
        ) : null}
      </View>
    </View>
  );
}

function ActionButton({ action, color, strong }: { action: BannerAction; color: string; strong?: boolean }) {
  return (
    <Pressable onPress={action.onPress} hitSlop={8} accessibilityRole="button">
      {({ pressed }) => (
        <Text style={[type.subheadline, strong && styles.actionText, { color, opacity: pressed ? 0.5 : 1 }]}>
          {action.label}
        </Text>
      )}
    </Pressable>
  );
}

const styles = StyleSheet.create({
  banner: { flexDirection: 'row', borderRadius: 16, padding: 14, gap: 12, overflow: 'hidden' },
  icon: { marginTop: 1 },
  text: { flex: 1, gap: 2 },
  title: { fontWeight: '600' },
  actions: { flexDirection: 'row', alignItems: 'center', gap: 20, marginTop: 6 },
  actionText: { fontWeight: '600' },
});
