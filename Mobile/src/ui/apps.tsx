import { StyleSheet, View } from 'react-native';

import { Icon, type SymbolName } from './Icon';

type AppLook = { symbol: SymbolName; tint: string };

/** A recognisable tile per Mac app: its kind of glyph on its usual colour. */
const APPS: Record<string, AppLook> = {
  mail: { symbol: 'envelope.fill', tint: '#1A8CF7' },
  safari: { symbol: 'safari.fill', tint: '#1A8CF7' },
  finder: { symbol: 'folder.fill', tint: '#1E9BF0' },
  messages: { symbol: 'message.fill', tint: '#30C452' },
  facetime: { symbol: 'video.fill', tint: '#30C452' },
  calendar: { symbol: 'calendar', tint: '#FF3B30' },
  notes: { symbol: 'note.text', tint: '#F5B800' },
  reminders: { symbol: 'checklist', tint: '#FF8A00' },
  music: { symbol: 'music.note', tint: '#FA2D48' },
  photos: { symbol: 'photo.fill', tint: '#FF8A00' },
  maps: { symbol: 'map.fill', tint: '#30C452' },
  pages: { symbol: 'doc.richtext.fill', tint: '#FF8A00' },
  numbers: { symbol: 'tablecells.fill', tint: '#30C452' },
  keynote: { symbol: 'play.rectangle.fill', tint: '#1A8CF7' },
  preview: { symbol: 'doc.viewfinder.fill', tint: '#1A8CF7' },
  terminal: { symbol: 'terminal.fill', tint: '#3A3A3C' },
  'system settings': { symbol: 'gearshape.fill', tint: '#8E8E93' },
  'app store': { symbol: 'bag.fill', tint: '#1A8CF7' },
  contacts: { symbol: 'person.crop.circle.fill', tint: '#8E8E93' },
  slack: { symbol: 'number', tint: '#611F69' },
  'google chrome': { symbol: 'globe', tint: '#1A73E8' },
  chrome: { symbol: 'globe', tint: '#1A73E8' },
  arc: { symbol: 'globe', tint: '#F25C54' },
  firefox: { symbol: 'globe', tint: '#FF7139' },
  /** Not an app: a step that searched or read the web. */
  web: { symbol: 'globe', tint: '#5E5CE6' },
};

const FALLBACK: AppLook = { symbol: 'macwindow', tint: '#8E8E93' };

export function appLook(name?: string): AppLook {
  if (!name) return FALLBACK;
  return APPS[name.toLowerCase()] ?? FALLBACK;
}

/** A small rounded tile standing in for the app's icon. */
export function AppTile({ name, size = 24 }: { name?: string; size?: number }) {
  const look = appLook(name);
  return (
    <View
      style={[
        styles.tile,
        { width: size, height: size, borderRadius: size * 0.27, backgroundColor: look.tint },
      ]}
    >
      <Icon name={look.symbol} size={size * 0.58} color="#FFFFFF" weight="semibold" />
    </View>
  );
}

/** The apps a task worked in, as overlapping tiles (at most `max`), ringed in `ring` so they read apart. */
export function AppStack({
  apps,
  size = 24,
  ring,
  max = 3,
}: {
  apps: readonly string[];
  size?: number;
  ring: string;
  max?: number;
}) {
  const shown = apps.length > 0 ? apps.slice(0, max) : [undefined];
  return (
    <View style={styles.stack}>
      {shown.map((name, index) => (
        <View
          key={name ?? 'none'}
          style={[
            styles.ring,
            {
              borderRadius: (size + 4) * 0.27,
              backgroundColor: ring,
              marginLeft: index === 0 ? 0 : -size * 0.38,
              zIndex: shown.length - index,
            },
          ]}
        >
          <AppTile name={name} size={size} />
        </View>
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  tile: { alignItems: 'center', justifyContent: 'center' },
  stack: { flexDirection: 'row', alignItems: 'center' },
  ring: { padding: 2 },
});
