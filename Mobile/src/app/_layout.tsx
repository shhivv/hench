import { DarkTheme, DefaultTheme, Stack, ThemeProvider } from 'expo-router';
import * as SplashScreen from 'expo-splash-screen';
import { StatusBar } from 'expo-status-bar';
import { useEffect, useMemo } from 'react';

import { link } from '@/link/controller';
import { useLink } from '@/state/store';
import { ApprovalHost } from '@/ui/ApprovalSheet';
import { usePalette } from '@/ui/theme';

void SplashScreen.preventAutoHideAsync();

export const unstable_settings = { anchor: 'index' };

/**
 * One conversation with Aero, as in Messages, with reply threads pushed over it, Aero's details (and the computer it
 * uses) as a sheet, the live picture, and Set Up. The approval sheet sits above everything, whatever is on screen.
 */
export default function RootLayout() {
  const colors = usePalette();
  const phase = useLink((state) => state.phase);
  const paired = useLink((state) => state.mac !== null);

  useEffect(() => {
    void link.boot();
  }, []);

  useEffect(() => {
    if (phase !== 'booting') void SplashScreen.hideAsync();
  }, [phase]);

  const theme = useMemo(() => {
    const base = colors.scheme === 'dark' ? DarkTheme : DefaultTheme;
    return {
      ...base,
      colors: {
        ...base.colors,
        primary: colors.accentText,
        background: colors.background,
        card: colors.background,
        text: colors.label,
        border: colors.separator,
      },
    };
  }, [colors]);

  return (
    <ThemeProvider value={theme}>
      <Stack
        screenOptions={{
          headerShadowVisible: false,
          headerBackButtonDisplayMode: 'minimal',
          headerTintColor: colors.accentText,
          headerTitleStyle: { color: colors.label },
          headerStyle: { backgroundColor: colors.background },
          contentStyle: { backgroundColor: colors.background },
        }}
      >
        {/* Its title is what VoiceOver reads for the back button of a reply thread. */}
        <Stack.Screen name="index" options={{ headerShown: false, title: 'Aero' }} />
        <Stack.Screen name="connect" options={{ headerShown: false, gestureEnabled: false, animation: 'fade' }} />
        <Stack.Screen name="thread/[id]" options={{ title: '' }} />
        <Stack.Screen name="aero" options={{ presentation: 'modal', headerShown: false }} />
        <Stack.Screen
          name="live/[taskId]"
          options={{ presentation: 'fullScreenModal', headerShown: false, animation: 'fade' }}
        />
      </Stack>
      {paired ? <ApprovalHost base /> : null}
      <StatusBar style="auto" />
    </ThemeProvider>
  );
}
