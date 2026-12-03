import { Pressable, StyleSheet } from 'react-native';

import { Icon, type SymbolName } from './Icon';
import { usePalette } from './theme';

/** A symbol button for a navigation bar. */
export function HeaderButton({
  symbol,
  label,
  hint,
  onPress,
}: {
  symbol: SymbolName;
  label: string;
  hint?: string;
  onPress: () => void;
}) {
  const colors = usePalette();
  return (
    <Pressable
      onPress={onPress}
      accessibilityRole="button"
      accessibilityLabel={label}
      accessibilityHint={hint}
      hitSlop={8}
      style={({ pressed }) => [styles.button, { opacity: pressed ? 0.5 : 1 }]}
    >
      <Icon name={symbol} size={19} color={colors.label} />
    </Pressable>
  );
}

const styles = StyleSheet.create({
  button: { width: 36, height: 36, alignItems: 'center', justifyContent: 'center' },
});
