import { Redirect } from 'expo-router';
import { NativeTabs } from 'expo-router/native-tabs';

import { useLink } from '@/state/store';
import { usePalette } from '@/ui/theme';

/** Two tabs: the conversation with Aero, and what Aero does on the Mac. */
export default function TabsLayout() {
  const colors = usePalette();
  const phase = useLink((state) => state.phase);
  const paired = useLink((state) => state.mac !== null);
  const working = useLink((state) => state.tasks.some((task) => task.status === 'running'));

  if (phase === 'booting') return null;
  if (phase === 'unpaired' || !paired) return <Redirect href="/connect" />;

  return (
    <NativeTabs tintColor={colors.accentText} minimizeBehavior="never">
      <NativeTabs.Trigger name="(chat)" disableAutomaticContentInsets>
        <NativeTabs.Trigger.Icon sf={{ default: 'message', selected: 'message.fill' }} />
        <NativeTabs.Trigger.Label>Aero</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
      <NativeTabs.Trigger name="mac" accessibilityLabel={working ? 'Mac, working now' : 'Mac'}>
        <NativeTabs.Trigger.Icon sf="laptopcomputer" />
        <NativeTabs.Trigger.Label>Mac</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
    </NativeTabs>
  );
}
