import { Pressable, StyleSheet, Text, View } from 'react-native';

import type { Attention } from '@/state/hooks';

import { Icon, type SymbolName } from './Icon';
import { type, usePalette } from './theme';

const LOOK: Record<Attention['kind'], { symbol: SymbolName; title: string; tone: 'red' | 'orange' }> = {
  offline: { symbol: 'wifi.exclamationmark', title: 'Not connected', tone: 'orange' },
  revoked: { symbol: 'xmark.shield.fill', title: 'Disconnected by your Mac', tone: 'red' },
  planner: { symbol: 'sparkles', title: 'Planner unavailable', tone: 'orange' },
  permission: { symbol: 'lock.shield.fill', title: 'Permission needed on your Mac', tone: 'orange' },
};

/** Shown only when something needs the user. */
export function Banner({
  attention,
  action,
}: {
  attention: Attention;
  action?: { label: string; onPress: () => void };
}) {
  const colors = usePalette();
  const look = LOOK[attention.kind];
  const tint = look.tone === 'red' ? colors.red : colors.orange;
  return (
    <View
      style={[styles.banner, { backgroundColor: look.tone === 'red' ? colors.redSoft : colors.orangeSoft }]}
      accessibilityRole="alert"
    >
      <Icon name={look.symbol} size={20} color={tint} weight="semibold" style={styles.icon} />
      <View style={styles.text}>
        <Text style={[type.subheadline, styles.title, { color: colors.label }]}>{look.title}</Text>
        <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>{attention.message}</Text>
        {action ? (
          <Pressable onPress={action.onPress} hitSlop={8} accessibilityRole="button" style={styles.action}>
            {({ pressed }) => (
              <Text style={[type.subheadline, styles.actionText, { color: colors.accentText, opacity: pressed ? 0.5 : 1 }]}>
                {action.label}
              </Text>
            )}
          </Pressable>
        ) : null}
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  banner: { flexDirection: 'row', borderRadius: 16, padding: 14, gap: 12 },
  icon: { marginTop: 1 },
  text: { flex: 1, gap: 2 },
  title: { fontWeight: '600' },
  action: { alignSelf: 'flex-start', marginTop: 6 },
  actionText: { fontWeight: '600' },
});
