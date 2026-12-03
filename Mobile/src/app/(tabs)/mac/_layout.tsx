import { Stack } from 'expo-router';

import { usePalette } from '@/ui/theme';

export default function MacLayout() {
  const colors = usePalette();
  return (
    <Stack
      screenOptions={{
        headerTintColor: colors.accentText,
        headerLargeTitle: true,
        headerLargeTitleShadowVisible: false,
        headerShadowVisible: false,
        headerTransparent: true,
        headerLargeStyle: { backgroundColor: 'transparent' },
        // The tint is for buttons; titles stay in the label color, as in Settings.
        headerTitleStyle: { color: colors.label },
        headerLargeTitleStyle: { color: colors.label },
        contentStyle: { backgroundColor: colors.groupedBackground },
      }}
    />
  );
}
