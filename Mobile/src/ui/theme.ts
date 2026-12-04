import type { TextStyle } from 'react-native';

import { palette } from './palette';

/** A colour from the palette at some opacity. */
function alpha(hex: string, opacity: number): string {
  const channel = (at: number) => parseInt(hex.slice(at, at + 2), 16);
  return `rgba(${channel(1)},${channel(3)},${channel(5)},${opacity})`;
}

/**
 * Hench's colours on the iPhone: black and white, from design/palette.json like the Mac app's. Dark only, by design.
 * Colour says how something stands (done, failed, needs you), and the conversation is iMessage's: blue and grey.
 */
const hench = {
  scheme: 'dark' as 'light' | 'dark',
  background: palette.background,
  groupedBackground: palette.background,
  /** A cell on a grouped background, or a card on the plain one. */
  card: palette.raised,
  raised: palette.raised,
  label: palette.text,
  secondaryLabel: palette.secondaryText,
  tertiaryLabel: palette.tertiaryText,
  separator: palette.border,
  fill: alpha(palette.text, 0.14),
  secondaryFill: alpha(palette.text, 0.11),
  tertiaryFill: alpha(palette.text, 0.08),
  accent: palette.accent,
  accentText: palette.accentText,
  accentSoft: alpha(palette.accent, 0.14),
  onAccent: palette.onAccent,
  /** Your bubbles and the send button: iMessage blue. */
  myBubble: palette.myBubble,
  onMyBubble: palette.onMyBubble,
  /** Hench's bubbles, like an incoming message in iMessage. */
  incoming: palette.henchBubble,
  /** A message waiting for Hench to be free. */
  queued: alpha(palette.myBubble, 0.45),
  green: palette.success,
  red: palette.failure,
  redSoft: alpha(palette.failure, 0.16),
  orange: palette.attention,
  orangeSoft: alpha(palette.attention, 0.16),
  sheetBackground: palette.surface,
  scrim: 'rgba(0,0,0,0.6)',
  imageBorder: alpha(palette.text, 0.1),
};

export type Palette = typeof hench;

export function usePalette(): Palette {
  return hench;
}

/** Apple's text styles at the default Dynamic Type size. SF's own tracking applies automatically. */
export const type = {
  largeTitle: { fontSize: 34, lineHeight: 41, fontWeight: '700' },
  title1: { fontSize: 28, lineHeight: 34, fontWeight: '700' },
  title2: { fontSize: 22, lineHeight: 28, fontWeight: '700' },
  title3: { fontSize: 20, lineHeight: 25, fontWeight: '600' },
  headline: { fontSize: 17, lineHeight: 22, fontWeight: '600' },
  body: { fontSize: 17, lineHeight: 23 },
  callout: { fontSize: 16, lineHeight: 21 },
  subheadline: { fontSize: 15, lineHeight: 20 },
  footnote: { fontSize: 13, lineHeight: 18 },
  caption: { fontSize: 12, lineHeight: 16 },
  /** A small label in tracked capitals, like a section on a menu. */
  eyebrow: { fontSize: 12, lineHeight: 16, fontWeight: '600', letterSpacing: 1.4, textTransform: 'uppercase' },
} satisfies Record<string, TextStyle>;

export const space = { xs: 4, s: 8, m: 12, l: 16, xl: 20, xxl: 28 } as const;
