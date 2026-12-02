import { DarkTheme, DefaultTheme, Stack, ThemeProvider } from 'expo-router';
import * as SplashScreen from 'expo-splash-screen';
import { StatusBar } from 'expo-status-bar';
import { useEffect, useMemo } from 'react';

import { link } from '@/link/controller';
import { useLink } from '@/state/store';
import { ApprovalSheet } from '@/ui/ApprovalSheet';
import { usePalette } from '@/ui/theme';

void SplashScreen.preventAutoHideAsync();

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
          contentStyle: { backgroundColor: colors.background },
        }}
      >
        <Stack.Screen name="index" options={{ headerTransparent: true, title: '' }} />
        <Stack.Screen name="connect" options={{ headerShown: false, gestureEnabled: false, animation: 'fade' }} />
        <Stack.Screen name="thread/[id]" options={{ headerTransparent: true, title: '' }} />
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
