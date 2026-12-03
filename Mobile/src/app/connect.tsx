import { CameraView, useCameraPermissions } from 'expo-camera';
import * as Haptics from 'expo-haptics';
import { Image } from 'expo-image';
import { router, useFocusEffect } from 'expo-router';
import { useCallback, useEffect, useRef, useState } from 'react';
import { ActivityIndicator, Linking, Pressable, ScrollView, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { link } from '@/link/controller';
import { isPairingLink, parsePairingLink, type PairingOffer } from '@/link/pairing';
import { useLink } from '@/state/store';
import { Icon } from '@/ui/Icon';
import { type, usePalette, type Palette } from '@/ui/theme';

type Step =
  | { kind: 'scan'; hint?: string }
  | { kind: 'confirm'; offer: PairingOffer }
  | { kind: 'connecting'; offer: PairingOffer }
  | { kind: 'done'; name: string }
  | { kind: 'error'; title: string; message: string };

const ICON = require('../../assets/images/icon.png');

export default function Connect() {
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const offer = useLink((state) => state.offer);
  const currentMac = useLink((state) => state.mac);
  const [step, setStep] = useState<Step>({ kind: 'scan' });
  const [focused, setFocused] = useState(true);

  useFocusEffect(
    useCallback(() => {
      setFocused(true);
      return () => setFocused(false);
    }, []),
  );

  // A pairing link that arrived by deep link (or the camera app): show it, then take it out of the store so it's used once.
  const [takenOffer, setTakenOffer] = useState<typeof offer>(null);
  if (offer && offer !== takenOffer) {
    setTakenOffer(offer);
    setStep(
      offer.result.ok
        ? { kind: 'confirm', offer: offer.result.offer }
        : { kind: 'error', title: 'That code didn’t work', message: offer.result.message },
    );
  }
  useEffect(() => {
    if (offer) useLink.setState({ offer: null });
  }, [offer]);

  const onScanned = useCallback((data: string) => {
    setStep((current) => {
      if (current.kind !== 'scan') return current;
      if (!isPairingLink(data)) {
        return current.hint ? current : { kind: 'scan', hint: 'That isn’t a code from Aero. Look for Pair iPhone on your Mac.' };
      }
      const result = parsePairingLink(data);
      void Haptics.selectionAsync();
      return result.ok
        ? { kind: 'confirm', offer: result.offer }
        : { kind: 'error', title: 'That code didn’t work', message: result.message };
    });
  }, []);

  const connect = async (pairing: PairingOffer) => {
    setStep({ kind: 'connecting', offer: pairing });
    try {
      const mac = await link.pair(pairing);
      void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success);
      setStep({ kind: 'done', name: mac.name });
    } catch (error) {
      void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Error);
      setStep({
        kind: 'error',
        title: 'Couldn’t connect',
        message: error instanceof Error ? error.message : 'Something went wrong. Try again.',
      });
    }
  };

  useEffect(() => {
    if (step.kind !== 'done') return;
    // Home becomes the only screen: when a link opened Connect over an earlier Home, going "back" from the new Home
    // would land on the Mac it just replaced.
    const timer = setTimeout(() => {
      if (router.canDismiss()) router.dismissAll();
      router.replace('/');
    }, 1500);
    return () => clearTimeout(timer);
  }, [step.kind]);

  const canLeave = currentMac !== null && step.kind !== 'connecting' && step.kind !== 'done';
  const leave = () => (router.canGoBack() ? router.back() : router.replace('/'));

  return (
    <View style={[styles.screen, { backgroundColor: colors.background, paddingTop: insets.top, paddingBottom: insets.bottom + 12 }]}>
      {canLeave ? (
        <Pressable
          onPress={leave}
          accessibilityRole="button"
          hitSlop={10}
          style={styles.cancel}
        >
          <Text style={[type.body, { color: colors.accentText }]}>Cancel</Text>
        </Pressable>
      ) : null}
      {step.kind === 'scan' ? (
        <Scan colors={colors} hint={step.hint} active={focused} onScanned={onScanned} />
      ) : step.kind === 'confirm' ? (
        <Confirm
          colors={colors}
          offer={step.offer}
          replacing={currentMac && currentMac.id !== step.offer.macId ? currentMac.name : null}
          onConnect={() => connect(step.offer)}
          // Already connected to a Mac: "Not now" keeps it and goes back. Otherwise, back to the camera.
          onCancel={() => (currentMac ? leave() : setStep({ kind: 'scan' }))}
        />
      ) : step.kind === 'connecting' ? (
        <Center colors={colors} symbol="laptopcomputer" tint={colors.accentText} title={`Connecting to ${step.offer.macName}`}>
          <ActivityIndicator style={styles.spinner} color={colors.secondaryLabel} />
        </Center>
      ) : step.kind === 'done' ? (
        <Center
          colors={colors}
          symbol="checkmark.circle.fill"
          tint={colors.green}
          title="You’re all set"
          body="Text Aero anything, like you’d text a friend."
          bounce
        />
      ) : (
        <>
          <Center colors={colors} symbol="exclamationmark.triangle.fill" tint={colors.orange} title={step.title} body={step.message} />
          <PrimaryButton colors={colors} label="Scan again" onPress={() => setStep({ kind: 'scan' })} />
        </>
      )}
    </View>
  );
}

function Scan({
  colors,
  hint,
  active,
  onScanned,
}: {
  colors: Palette;
  hint?: string;
  active: boolean;
  onScanned: (data: string) => void;
}) {
  const { width } = useWindowDimensions();
  const [permission, requestPermission] = useCameraPermissions();
  const [cameraError, setCameraError] = useState<string | null>(null);
  const size = Math.min(width - 64, 340);
  const lastScan = useRef(0);

  const viewfinder = !!permission?.granted && !cameraError;
  let camera: React.ReactNode;
  if (!permission) {
    camera = <ActivityIndicator color={colors.secondaryLabel} />;
  } else if (!permission.granted) {
    camera = (
      <View style={styles.cameraMessage}>
        <Icon name="camera.fill" size={28} color={colors.secondaryLabel} />
        <Text style={[type.subheadline, styles.centerText, { color: colors.secondaryLabel }]}>
          {permission.canAskAgain
            ? 'Aero uses the camera only to scan the code on your Mac.'
            : 'Camera access is off for Aero. Turn it on in Settings to scan the code.'}
        </Text>
        <Pressable
          onPress={() => (permission.canAskAgain ? requestPermission() : Linking.openSettings())}
          accessibilityRole="button"
          style={({ pressed }) => [styles.smallButton, { backgroundColor: colors.accent, opacity: pressed ? 0.8 : 1 }]}
        >
          <Text style={[type.subheadline, styles.bold, { color: colors.onAccent }]}>
            {permission.canAskAgain ? 'Allow Camera' : 'Open Settings'}
          </Text>
        </Pressable>
      </View>
    );
  } else if (cameraError) {
    camera = (
      <View style={styles.cameraMessage}>
        <Icon name="camera.badge.ellipsis" size={28} color={colors.secondaryLabel} />
        <Text style={[type.subheadline, styles.centerText, { color: colors.secondaryLabel }]}>
          The camera isn’t available. Open the pairing link from your Mac instead.
        </Text>
      </View>
    );
  } else {
    camera = (
      <>
        <CameraView
          style={StyleSheet.absoluteFill}
          facing="back"
          active={active}
          barcodeScannerSettings={{ barcodeTypes: ['qr'] }}
          onMountError={(event) => setCameraError(event.message)}
          onBarcodeScanned={({ data }) => {
            const now = Date.now();
            if (now - lastScan.current < 800) return;
            lastScan.current = now;
            onScanned(data);
          }}
        />
        <Corners size={size} />
      </>
    );
  }

  return (
    <ScrollView contentContainerStyle={styles.scanContent} bounces={false}>
      <Image source={ICON} style={styles.appIcon} accessibilityIgnoresInvertColors />
      <Text style={[type.title1, styles.centerText, { color: colors.label }]} accessibilityRole="header">
        Meet Aero
      </Text>
      <Text style={[type.body, styles.centerText, styles.lede, { color: colors.secondaryLabel }]}>
        Your personal agent. Text it like you’d text a friend who knows you: it answers, remembers, and gets things done,
        using your computer when it needs to.
      </Text>
      <View
        style={[
          styles.camera,
          // A viewfinder is dark, before the picture arrives too.
          { width: size, height: size, backgroundColor: viewfinder ? '#000000' : colors.raised },
        ]}
      >
        {camera}
      </View>
      <Text style={[type.subheadline, styles.centerText, styles.instruction, { color: hint ? colors.orange : colors.secondaryLabel }]}>
        {hint ?? 'To set up, open Aero on your Mac and choose Pair iPhone. Then point this camera at the code.'}
      </Text>
    </ScrollView>
  );
}

function Corners({ size }: { size: number }) {
  const inset = size * 0.16;
  const length = 30;
  const corner = { position: 'absolute' as const, width: length, height: length, borderColor: '#FFFFFF' };
  return (
    <View pointerEvents="none" style={StyleSheet.absoluteFill}>
      <View style={[corner, { left: inset, top: inset, borderLeftWidth: 4, borderTopWidth: 4, borderTopLeftRadius: 12 }]} />
      <View style={[corner, { right: inset, top: inset, borderRightWidth: 4, borderTopWidth: 4, borderTopRightRadius: 12 }]} />
      <View style={[corner, { left: inset, bottom: inset, borderLeftWidth: 4, borderBottomWidth: 4, borderBottomLeftRadius: 12 }]} />
      <View style={[corner, { right: inset, bottom: inset, borderRightWidth: 4, borderBottomWidth: 4, borderBottomRightRadius: 12 }]} />
    </View>
  );
}

function Confirm({
  colors,
  offer,
  replacing,
  onConnect,
  onCancel,
}: {
  colors: Palette;
  offer: PairingOffer;
  replacing: string | null;
  onConnect: () => void;
  onCancel: () => void;
}) {
  return (
    <>
      <Center
        colors={colors}
        symbol="laptopcomputer"
        tint={colors.accentText}
        title={`Set up Aero with ${offer.macName}?`}
        body="Aero keeps your conversation and its memory on this Mac, and uses it when something needs doing. It checks with you before it sends, buys or deletes anything."
      >
        {replacing ? (
          <Text style={[type.footnote, styles.centerText, styles.replacing, { color: colors.secondaryLabel }]}>
            This iPhone stops using {replacing}.
          </Text>
        ) : null}
      </Center>
      <PrimaryButton colors={colors} label="Set Up" onPress={onConnect} />
      <Pressable onPress={onCancel} accessibilityRole="button" style={styles.secondary} hitSlop={6}>
        {({ pressed }) => (
          <Text style={[type.body, { color: colors.accentText, opacity: pressed ? 0.5 : 1 }]}>Not now</Text>
        )}
      </Pressable>
    </>
  );
}

function Center({
  colors,
  symbol,
  tint,
  title,
  body,
  bounce,
  children,
}: {
  colors: Palette;
  symbol: 'laptopcomputer' | 'checkmark.circle.fill' | 'exclamationmark.triangle.fill';
  tint: string;
  title: string;
  body?: string;
  bounce?: boolean;
  children?: React.ReactNode;
}) {
  return (
    <View style={styles.center}>
      <View style={[styles.badge, { backgroundColor: symbol === 'laptopcomputer' ? colors.accentSoft : 'transparent' }]}>
        <Icon
          name={symbol}
          size={symbol === 'laptopcomputer' ? 46 : 72}
          color={tint}
          animation={bounce ? { effect: { type: 'bounce' }, repeating: false } : undefined}
        />
      </View>
      <Text style={[type.title1, styles.centerText, { color: colors.label }]} accessibilityRole="header">
        {title}
      </Text>
      {body ? <Text style={[type.body, styles.centerText, styles.body, { color: colors.secondaryLabel }]}>{body}</Text> : null}
      {children}
    </View>
  );
}

function PrimaryButton({ colors, label, onPress }: { colors: Palette; label: string; onPress: () => void }) {
  return (
    <Pressable
      onPress={onPress}
      accessibilityRole="button"
      style={({ pressed }) => [styles.primary, { backgroundColor: colors.accent, opacity: pressed ? 0.8 : 1 }]}
    >
      <Text style={[type.headline, { color: colors.onAccent }]}>{label}</Text>
    </Pressable>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  cancel: { position: 'absolute', top: 56, left: 20, zIndex: 1 },
  scanContent: { alignItems: 'center', paddingHorizontal: 32, paddingTop: 56, paddingBottom: 24 },
  appIcon: { width: 64, height: 64, borderRadius: 15, marginBottom: 20 },
  centerText: { textAlign: 'center' },
  lede: { marginTop: 8, marginBottom: 32 },
  camera: { borderRadius: 32, overflow: 'hidden', alignItems: 'center', justifyContent: 'center' },
  cameraMessage: { alignItems: 'center', gap: 14, paddingHorizontal: 28 },
  smallButton: { paddingHorizontal: 18, height: 38, borderRadius: 19, justifyContent: 'center' },
  bold: { fontWeight: '600' },
  instruction: { marginTop: 20, maxWidth: 320 },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center', paddingHorizontal: 32 },
  badge: { width: 96, height: 96, borderRadius: 48, alignItems: 'center', justifyContent: 'center', marginBottom: 20 },
  body: { marginTop: 10 },
  replacing: { marginTop: 16 },
  spinner: { marginTop: 20 },
  primary: { marginHorizontal: 20, height: 54, borderRadius: 27, alignItems: 'center', justifyContent: 'center' },
  secondary: { alignSelf: 'center', paddingVertical: 14, marginTop: 4 },
});
