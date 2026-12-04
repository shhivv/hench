import { Stack } from 'expo-router';

import { ApprovalHost } from '@/ui/ApprovalSheet';
import { usePalette } from '@/ui/theme';

export const unstable_settings = { anchor: 'index' };

/** Hench's details, over the conversation like a contact's in Messages, with the computer it uses pushed inside. */
export default function HenchLayout() {
  const colors = usePalette();
  return (
    <>
      <Stack
        screenOptions={{
          headerShadowVisible: false,
          headerBackButtonDisplayMode: 'minimal',
          headerTintColor: colors.accentText,
          headerTitleStyle: { color: colors.label },
          headerStyle: { backgroundColor: colors.groupedBackground },
          contentStyle: { backgroundColor: colors.groupedBackground },
        }}
      >
        {/* No title over Hench's name and picture, as in Messages; VoiceOver reads "Hench" for the way back to them. */}
        <Stack.Screen name="index" options={{ title: '' }} />
        {/* A large title, as in Settings, in the label color (the tint is for buttons). */}
        <Stack.Screen
          name="computer"
          options={{
            headerBackTitle: 'Hench',
            headerLargeTitle: true,
            headerLargeTitleShadowVisible: false,
            headerTransparent: true,
            headerLargeStyle: { backgroundColor: 'transparent' },
            headerLargeTitleStyle: { color: colors.label },
          }}
        />
      </Stack>
      <ApprovalHost />
    </>
  );
}
