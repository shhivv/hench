import {
  Easing,
  FadeIn,
  FadeOut,
  LinearTransition,
  ReduceMotion,
  withSpring,
  withTiming,
  type EntryExitAnimationFunction,
} from 'react-native-reanimated';

/**
 * How things move in the app: quick and quiet, as in Apple's own apps. Movement is a spring that settles in about a
 * third of a second without a visible bounce; what only changes in place fades. With Reduce Motion on, nothing moves:
 * fades still play (`ReduceMotion.Never`), and layout changes and springs snap (`ReduceMotion.System`).
 */

/** Physical movement: critically damped near enough that it settles without overshooting. */
export const SPRING = { mass: 1, stiffness: 380, damping: 36 } as const;
/** A pop, as a bubble appearing: a touch livelier, still without a visible bounce. */
export const POP_SPRING = { mass: 1, stiffness: 420, damping: 33 } as const;

export const FADE_MS = 200;
const EASE_OUT = Easing.out(Easing.cubic);

export const fadeIn = FadeIn.duration(FADE_MS).easing(EASE_OUT).reduceMotion(ReduceMotion.Never);
export const fadeOut = FadeOut.duration(140).reduceMotion(ReduceMotion.Never);

/** Views moving to make room, or growing and shrinking. Snaps with Reduce Motion. */
export const layoutSpring = LinearTransition.springify().mass(SPRING.mass).stiffness(SPRING.stiffness).damping(SPRING.damping);

/** Your message, rising from the composer into place. Scale from its bottom right (`transformOrigin`). */
const rise: EntryExitAnimationFunction = () => {
  'worklet';
  return {
    initialValues: { opacity: 0, transform: [{ translateY: 40 }, { scale: 0.92 }] },
    animations: {
      opacity: withTiming(1, { duration: 110 }),
      transform: [{ translateY: withSpring(0, SPRING) }, { scale: withSpring(1, SPRING) }],
    },
  };
};

/** Hench's reply, appearing where it typed: a gentle fade and settle from its bottom left. */
const settle: EntryExitAnimationFunction = () => {
  'worklet';
  return {
    initialValues: { opacity: 0, transform: [{ translateY: 6 }, { scale: 0.97 }] },
    animations: {
      opacity: withTiming(1, { duration: 220, easing: EASE_OUT }),
      transform: [{ translateY: withSpring(0, SPRING) }, { scale: withSpring(1, SPRING) }],
    },
  };
};

/** The typing bubble, popping in from its bottom left. */
const pop: EntryExitAnimationFunction = () => {
  'worklet';
  return {
    initialValues: { opacity: 0, transform: [{ scale: 0.6 }] },
    animations: {
      opacity: withTiming(1, { duration: 140 }),
      transform: [{ scale: withSpring(1, POP_SPRING) }],
    },
  };
};

/** Quiet lines and cards: a fade with a small lift. */
const lift: EntryExitAnimationFunction = () => {
  'worklet';
  return {
    initialValues: { opacity: 0, transform: [{ translateY: 6 }] },
    animations: {
      opacity: withTiming(1, { duration: FADE_MS, easing: EASE_OUT }),
      transform: [{ translateY: withSpring(0, SPRING) }],
    },
  };
};

export type Entrance = 'rise' | 'settle' | 'pop' | 'lift' | 'fade';

const ENTRANCES = { rise, settle, pop, lift, fade: fadeIn } as const;

/** How something comes into view: as asked, or a fade with Reduce Motion. */
export function entrance(kind: Entrance, reduced: boolean) {
  return reduced ? fadeIn : ENTRANCES[kind];
}
