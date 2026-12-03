import { Stack } from 'expo-router';

import { usePalette } from '@/ui/theme';

export default function ChatLayout() {
  const colors = usePalette();
  return (
    <Stack
      screenOptions={{
        headerShadowVisible: false,
        headerTintColor: colors.accentText,
        headerStyle: { backgroundColor: colors.background },
        contentStyle: { backgroundColor: colors.background },
      }}
    />
  );
}
