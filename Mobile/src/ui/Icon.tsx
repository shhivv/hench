import { SymbolView, type SymbolViewProps, type SymbolWeight } from 'expo-symbols';
import type { ColorValue, StyleProp, ViewStyle } from 'react-native';

export type SymbolName = Extract<SymbolViewProps['name'], string>;

/** An SF Symbol. Decorative: hidden from VoiceOver, so a button reads as its own label. */
export function Icon({
  name,
  size = 17,
  color,
  weight = 'regular',
  style,
  animation,
}: {
  name: SymbolName;
  size?: number;
  color: ColorValue;
  weight?: SymbolWeight;
  style?: StyleProp<ViewStyle>;
  animation?: SymbolViewProps['animationSpec'];
}) {
  return (
    <SymbolView
      name={name}
      size={size}
      tintColor={color}
      weight={weight}
      resizeMode="scaleAspectFit"
      animationSpec={animation}
      accessible={false}
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      style={[{ width: size, height: size }, style]}
    />
  );
}
