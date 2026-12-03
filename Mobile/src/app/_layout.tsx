import { DarkTheme, DefaultTheme, Stack, ThemeProvider } from 'expo-router';
import * as SplashScreen from 'expo-splash-screen';
import { StatusBar } from 'expo-status-bar';
import { useEffect, useMemo } from 'react';

import { link } from '@/link/controller';
import { useLink } from '@/state/store';
import { ApprovalSheet } from '@/ui/ApprovalSheet';
import { usePalette } from '@/ui/theme';

void SplashScreen.preventAutoHideAsync();

/**
 * The tabs (Aero's chat, and the Mac), with side threads, the live picture, Settings and Connect over them. The
 * approval sheet sits above everything, whatever is on screen.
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
        {/* Its title is what VoiceOver reads for the back button of screens pushed over the tabs. */}
        <Stack.Screen name="(tabs)" options={{ headerShown: false, title: 'Back' }} />
        <Stack.Screen name="connect" options={{ headerShown: false, gestureEnabled: false, animation: 'fade' }} />
        <Stack.Screen name="thread/[id]" options={{ title: '' }} />
        <Stack.Screen name="threads" options={{ title: 'Threads' }} />
        <Stack.Screen name="settings" options={{ presentation: 'modal', title: 'Settings' }} />
        <Stack.Screen
          name="live/[taskId]"
          options={{ presentation: 'fullScreenModal', headerShown: false, animation: 'fade' }}
        />
      </Stack>
      {paired ? <ApprovalSheet /> : null}
      <StatusBar style="auto" />
    </ThemeProvider>
  );
}
