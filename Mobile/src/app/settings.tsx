import * as Device from 'expo-device';
import { router, Stack } from 'expo-router';
import { Alert, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';

import { link } from '@/link/controller';
import { appVersion } from '@/link/vault';
import { useLink } from '@/state/store';
import { Icon } from '@/ui/Icon';
import { type, usePalette, type Palette } from '@/ui/theme';

export default function Settings() {
  const colors = usePalette();
  const mac = useLink((state) => state.mac);
  const phase = useLink((state) => state.phase);
  const host = useLink((state) => state.host);
  const status = useLink((state) => state.status);

  const connection =
    phase === 'online'
      ? { word: 'Connected', color: colors.green }
      : phase === 'connecting'
        ? { word: 'Connecting…', color: colors.orange }
        : phase === 'revoked'
          ? { word: 'Removed on the Mac', color: colors.red }
          : { word: 'Not reachable', color: colors.secondaryLabel };

  const disconnect = () => {
    Alert.alert(
      `Disconnect from ${mac?.name ?? 'this Mac'}?`,
      'This iPhone and the Mac forget each other. To connect again, scan a new code from Aero on the Mac.',
      [
        { text: 'Cancel', style: 'cancel' },
        {
          text: 'Disconnect',
          style: 'destructive',
          onPress: async () => {
            await link.forget();
            router.dismissAll();
            router.replace('/connect');
          },
        },
      ],
    );
  };

  const planner = status?.planner;
  const plannerState = !planner
    ? null
    : planner.available && planner.signed_in
      ? { word: 'Ready', ok: true }
      : planner.available
        ? { word: 'Signed out', ok: false }
        : { word: 'Not available', ok: false };

  return (
    <ScrollView
      style={{ backgroundColor: colors.groupedBackground }}
      contentContainerStyle={styles.content}
      contentInsetAdjustmentBehavior="automatic"
    >
      <Stack.Screen
        options={{
          headerStyle: { backgroundColor: colors.groupedBackground },
          headerRight: () => (
            <Pressable onPress={() => router.back()} accessibilityRole="button" accessibilityLabel="Done" hitSlop={8}>
              <Text style={[type.headline, { color: colors.accentText }]}>Done</Text>
            </Pressable>
          ),
        }}
      />

      <View style={styles.hero}>
        <View style={[styles.macBadge, { backgroundColor: colors.accentSoft }]}>
          <Icon name="laptopcomputer" size={40} color={colors.accentText} />
        </View>
        <Text style={[type.title2, { color: colors.label }]}>{mac?.name ?? 'No Mac'}</Text>
        <View style={styles.connection}>
          <View style={[styles.dot, { backgroundColor: connection.color }]} />
          <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>{connection.word}</Text>
        </View>
      </View>

      <Section title="Mac" colors={colors}>
        <Row label="Aero version" value={status?.version ?? '—'} colors={colors} />
        <Row label="Address" value={host ?? mac?.last_host ?? mac?.hosts[0] ?? '—'} colors={colors} last />
      </Section>

      <Section
        title="Permissions on the Mac"
        footer="Aero asks for these on the Mac. Change them there in System Settings › Privacy & Security."
        colors={colors}
      >
        <PermissionRow label="Accessibility" allowed={status?.permissions.accessibility} colors={colors} />
        <PermissionRow label="Screen Recording" allowed={status?.permissions.screen_recording} colors={colors} />
        <PermissionRow label="Input Monitoring" allowed={status?.permissions.input_monitoring} colors={colors} last />
      </Section>

      <Section
        title="Memory"
        footer="Aero keeps what it learns about you as plain files on your Mac, in the Aero folder in your home folder. Open it there to read, change or delete anything."
        colors={colors}
      >
        <Row label="Kept in" value="~/Aero on your Mac" colors={colors} last />
      </Section>

      <Section
        title="Planner"
        footer={
          planner && !(planner.available && planner.signed_in)
            ? planner.detail ?? 'Aero thinks with Claude Code on the Mac. Sign in to it there.'
            : 'Aero thinks with Claude Code on the Mac, signed in with your own account.'
        }
        colors={colors}
      >
        <View style={[styles.row, { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth }]}>
          <Text style={[type.body, styles.rowLabel, { color: colors.label }]}>Claude Code</Text>
          {plannerState ? (
            <View style={styles.rowValue}>
              <Icon
                name={plannerState.ok ? 'checkmark.circle.fill' : 'exclamationmark.circle.fill'}
                size={17}
                color={plannerState.ok ? colors.green : colors.orange}
              />
              <Text style={[type.body, { color: colors.secondaryLabel }]}>{plannerState.word}</Text>
            </View>
          ) : (
            <Text style={[type.body, { color: colors.secondaryLabel }]}>—</Text>
          )}
        </View>
        <Row label="Model" value={planner?.model ?? '—'} colors={colors} last />
      </Section>

      <Section title="This iPhone" colors={colors}>
        <Row label="Name" value={Device.deviceName ?? 'iPhone'} colors={colors} />
        <Row label="Aero version" value={appVersion()} colors={colors} last />
      </Section>

      <View style={[styles.group, styles.disconnect, { backgroundColor: colors.card }]}>
        <Pressable
          onPress={disconnect}
          accessibilityRole="button"
          style={({ pressed }) => [styles.destructive, { backgroundColor: pressed ? colors.fill : 'transparent' }]}
        >
          <Text style={[type.body, { color: colors.red }]}>Disconnect</Text>
        </Pressable>
      </View>
    </ScrollView>
  );
}

function Section({
  title,
  footer,
  colors,
  children,
}: {
  title: string;
  footer?: string;
  colors: Palette;
  children: React.ReactNode;
}) {
  return (
    <View style={styles.section}>
      <Text style={[type.footnote, styles.sectionTitle, { color: colors.secondaryLabel }]}>{title}</Text>
      <View style={[styles.group, { backgroundColor: colors.card }]}>{children}</View>
      {footer ? <Text style={[type.footnote, styles.footer, { color: colors.secondaryLabel }]}>{footer}</Text> : null}
    </View>
  );
}

function Row({ label, value, colors, last }: { label: string; value: string; colors: Palette; last?: boolean }) {
  return (
    <View style={[styles.row, !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth }]}>
      <Text style={[type.body, styles.rowLabel, { color: colors.label }]}>{label}</Text>
      <Text style={[type.body, styles.rowText, { color: colors.secondaryLabel }]} numberOfLines={1}>
        {value}
      </Text>
    </View>
  );
}

function PermissionRow({
  label,
  allowed,
  colors,
  last,
}: {
  label: string;
  allowed?: boolean;
  colors: Palette;
  last?: boolean;
}) {
  return (
    <View style={[styles.row, !last && { borderBottomColor: colors.separator, borderBottomWidth: StyleSheet.hairlineWidth }]}>
      <Text style={[type.body, styles.rowLabel, { color: colors.label }]}>{label}</Text>
      {allowed === undefined ? (
        <Text style={[type.body, { color: colors.secondaryLabel }]}>—</Text>
      ) : (
        <View style={styles.rowValue}>
          <Icon
            name={allowed ? 'checkmark.circle.fill' : 'xmark.circle.fill'}
            size={17}
            color={allowed ? colors.green : colors.red}
          />
          <Text style={[type.body, { color: colors.secondaryLabel }]}>{allowed ? 'Allowed' : 'Not allowed'}</Text>
        </View>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  content: { paddingHorizontal: 16, paddingBottom: 48 },
  hero: { alignItems: 'center', paddingTop: 12, paddingBottom: 20, gap: 6 },
  macBadge: { width: 80, height: 80, borderRadius: 40, alignItems: 'center', justifyContent: 'center', marginBottom: 6 },
  connection: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  dot: { width: 8, height: 8, borderRadius: 4 },
  section: { marginTop: 22 },
  sectionTitle: { marginLeft: 16, marginBottom: 7 },
  group: { borderRadius: 14, overflow: 'hidden' },
  footer: { marginHorizontal: 16, marginTop: 7 },
  row: { flexDirection: 'row', alignItems: 'center', minHeight: 48, marginLeft: 16, paddingRight: 16, gap: 12 },
  rowLabel: { flex: 1 },
  rowText: { flexShrink: 1, textAlign: 'right' },
  rowValue: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  disconnect: { marginTop: 34 },
  destructive: { minHeight: 48, alignItems: 'center', justifyContent: 'center', marginTop: 0 },
});
