import { useState, type ReactNode } from 'react';
import { Pressable, type GestureResponderEvent, type PressableProps, type StyleProp, type ViewStyle } from 'react-native';
import Animated, {
  interpolate,
  type AnimatedStyle,
  useAnimatedStyle,
  useReducedMotion,
  useSharedValue,
  withSpring,
  withTiming,
} from 'react-native-reanimated';

import { entrance, SPRING } from './motion';

const AnimatedPressable = Animated.createAnimatedComponent(Pressable);

/** Quick on the way in, as a finger lands; the release springs back. */
const PRESS_IN = { duration: 90 };

/**
 * A button that gives a little under the finger, as Apple's do: it shrinks a touch while held and springs back when let
 * go. With Reduce Motion it dims instead.
 */
export function PressableScale({
  scaleTo = 0.96,
  style,
  onPressIn,
  onPressOut,
  children,
  ...rest
}: Omit<PressableProps, 'style' | 'children'> & {
  /** How small it gets while held. */
  scaleTo?: number;
  style?: StyleProp<AnimatedStyle<ViewStyle>>;
  children?: ReactNode;
}) {
  const reduced = useReducedMotion();
  const held = useSharedValue(0);
  const feedback = useAnimatedStyle(() =>
    reduced
      ? { opacity: interpolate(held.value, [0, 1], [1, 0.6]) }
      : { transform: [{ scale: interpolate(held.value, [0, 1], [1, scaleTo]) }] },
  );
  return (
    <AnimatedPressable
      {...rest}
      onPressIn={(event: GestureResponderEvent) => {
        held.set(withTiming(1, PRESS_IN));
        onPressIn?.(event);
      }}
      onPressOut={(event: GestureResponderEvent) => {
        held.set(withSpring(0, SPRING));
        onPressOut?.(event);
      }}
      style={[style, feedback]}
    >
      {children}
    </AnimatedPressable>
  );
}

/**
 * Something that changes in place, as a spinner giving way to a checkmark: the first one just shows, and each one
 * after it pops in where the last was (or fades in, with Reduce Motion).
 */
export function Swap({ state, style, children }: { state: string; style?: StyleProp<ViewStyle>; children: ReactNode }) {
  const reduced = useReducedMotion();
  const [first] = useState(state);
  return (
    <Animated.View key={state} entering={state === first ? undefined : entrance('pop', reduced)} style={style}>
      {children}
    </Animated.View>
  );
}
