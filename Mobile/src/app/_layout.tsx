import { DarkTheme, DefaultTheme, router, Stack, ThemeProvider } from 'expo-router';
import * as SplashScreen from 'expo-splash-screen';
import { StatusBar } from 'expo-status-bar';
import { useEffect, useMemo } from 'react';

import { link } from '@/link/controller';
import { onNotificationOpened } from '@/link/notifications';
import { MAIN_THREAD_ID } from '@/link/protocol';
import { useLink, type LinkState } from '@/state/store';
import { ApprovalHost } from '@/ui/ApprovalSheet';
import { usePalette } from '@/ui/theme';

void SplashScreen.preventAutoHideAsync();

export const unstable_settings = { anchor: 'index' };

/** Runs `action` once this iPhone knows its Mac: at once, or when launching is done. */
function whenPaired(action: () => void) {
  const ready = (state: LinkState) => state.phase !== 'booting' && state.mac !== null;
  if (ready(useLink.getState())) {
    action();
    return;
  }
  const unsubscribe = useLink.subscribe((state) => {
    if (!ready(state)) return;
    unsubscribe();
    action();
  });
}

function openThread(thread: string | undefined) {
  router.dismissTo('/');
  if (thread && thread !== MAIN_THREAD_ID) router.push({ pathname: '/thread/[id]', params: { id: thread } });
}

/**
 * One conversation with Hench, as in Messages, with reply threads pushed over it, Hench's details (and the computer it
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

  // A tapped notification opens the conversation, or the thread it's about.
  useEffect(() => onNotificationOpened(({ thread }) => whenPaired(() => openThread(thread))), []);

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
        <Stack.Screen name="index" options={{ headerShown: false, title: 'Hench', animation: 'fade' }} />
        <Stack.Screen name="connect" options={{ headerShown: false, gestureEnabled: false, animation: 'fade' }} />
        <Stack.Screen name="thread/[id]" options={{ title: '' }} />
        <Stack.Screen name="hench" options={{ presentation: 'modal', headerShown: false }} />
        <Stack.Screen
          name="live/[taskId]"
          options={{ presentation: 'fullScreenModal', headerShown: false, animation: 'fade' }}
        />
      </Stack>
      {paired ? <ApprovalHost base /> : null}
      <StatusBar style="light" />
    </ThemeProvider>
  );
}
