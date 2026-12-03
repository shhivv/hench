import { useColorScheme, type TextStyle } from 'react-native';

/** iOS system colors, plus Aero's one accent. Hex so they can be mixed with alpha where needed. */
const light = {
  scheme: 'light' as 'light' | 'dark',
  background: '#FFFFFF',
  groupedBackground: '#F2F2F7',
  /** A cell on a grouped background, or a card on the plain one. */
  card: '#FFFFFF',
  raised: '#F2F2F7',
  label: '#000000',
  secondaryLabel: 'rgba(60,60,67,0.6)',
  tertiaryLabel: 'rgba(60,60,67,0.3)',
  separator: 'rgba(60,60,67,0.18)',
  fill: 'rgba(120,120,128,0.2)',
  secondaryFill: 'rgba(120,120,128,0.16)',
  tertiaryFill: 'rgba(118,118,128,0.12)',
  accent: '#3461E0',
  accentText: '#2F5AD6',
  accentSoft: 'rgba(52,97,224,0.12)',
  onAccent: '#FFFFFF',
  /** Aero's bubbles, like an incoming message. */
  incoming: '#E9E9EB',
  /** A message waiting for Aero to be free. */
  queued: 'rgba(52,97,224,0.45)',
  green: '#34C759',
  red: '#FF3B30',
  redSoft: 'rgba(255,59,48,0.12)',
  orange: '#FF9500',
  orangeSoft: 'rgba(255,149,0,0.14)',
  sheetBackground: '#FFFFFF',
  scrim: 'rgba(0,0,0,0.32)',
  imageBorder: 'rgba(0,0,0,0.08)',
};

export type Palette = typeof light;

const dark: Palette = {
  scheme: 'dark',
  background: '#000000',
  groupedBackground: '#000000',
  card: '#1C1C1E',
  raised: '#1C1C1E',
  label: '#FFFFFF',
  secondaryLabel: 'rgba(235,235,245,0.6)',
  tertiaryLabel: 'rgba(235,235,245,0.3)',
  separator: 'rgba(84,84,88,0.55)',
  fill: 'rgba(120,120,128,0.36)',
  secondaryFill: 'rgba(120,120,128,0.32)',
  tertiaryFill: 'rgba(118,118,128,0.24)',
  accent: '#3D6BF0',
  accentText: '#7C9BFF',
  accentSoft: 'rgba(92,134,255,0.2)',
  onAccent: '#FFFFFF',
  incoming: '#262629',
  queued: 'rgba(61,107,240,0.45)',
  green: '#30D158',
  red: '#FF453A',
  redSoft: 'rgba(255,69,58,0.18)',
  orange: '#FF9F0A',
  orangeSoft: 'rgba(255,159,10,0.18)',
  sheetBackground: '#1C1C1E',
  scrim: 'rgba(0,0,0,0.55)',
  imageBorder: 'rgba(255,255,255,0.1)',
};

export function usePalette(): Palette {
  return useColorScheme() === 'dark' ? dark : light;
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
} satisfies Record<string, TextStyle>;

export const space = { xs: 4, s: 8, m: 12, l: 16, xl: 20, xxl: 28 } as const;
