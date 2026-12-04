import { GlassView, isGlassEffectAPIAvailable } from 'expo-glass-effect';
import { View, type StyleProp, type ViewProps, type ViewStyle } from 'react-native';

import { usePalette } from './theme';

/** Whether this iPhone draws Liquid Glass (iOS 26 and later; some early betas lack the API). */
const glassAvailable = (() => {
  try {
    return isGlassEffectAPIAvailable();
  } catch {
    return false;
  }
})();

/**
 * A surface of the system's Liquid Glass, as Messages uses for its header and its message field: plain dark grey
 * where the iPhone doesn't draw glass.
 */
export function Glass({
  style,
  interactive,
  children,
  ...rest
}: ViewProps & { style?: StyleProp<ViewStyle>; interactive?: boolean }) {
  const colors = usePalette();
  if (!glassAvailable) {
    return (
      <View style={[style, { backgroundColor: colors.glass }]} {...rest}>
        {children}
      </View>
    );
  }
  return (
    <GlassView glassEffectStyle="regular" colorScheme="dark" isInteractive={interactive} style={style} {...rest}>
      {children}
    </GlassView>
  );
}
