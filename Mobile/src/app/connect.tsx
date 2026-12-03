import { CameraView, useCameraPermissions } from 'expo-camera';
import * as Haptics from 'expo-haptics';
import { Image } from 'expo-image';
import { router, useFocusEffect } from 'expo-router';
import { useCallback, useEffect, useRef, useState } from 'react';
import {
  ActivityIndicator,
  AppState,
  Linking,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  View,
  useWindowDimensions,
} from 'react-native';
import Animated, { useReducedMotion } from 'react-native-reanimated';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { cloud, isAway, type CloudAccount, type CloudMac } from '@/link/cloud';
import { link } from '@/link/controller';
import { connectsAtOnce, findCloudMacs, type CloudSetup } from '@/link/discovery';
import { isPairingLink, parsePairingLink, type PairingOffer } from '@/link/pairing';
import { useNow } from '@/state/hooks';
import { useLink } from '@/state/store';
import { Icon } from '@/ui/Icon';
import { entrance, fadeOut } from '@/ui/motion';
import { type, usePalette, type Palette } from '@/ui/theme';

type Step =
  /** Looking in the person's iCloud for the Macs with Aero. */
  | { kind: 'looking' }
  | { kind: 'signedOut'; account: CloudAccount }
  | { kind: 'choose'; macs: CloudMac[] }
  | { kind: 'notAllowed'; macs: CloudMac[] }
  /** The QR code: when iCloud can't help (`fallback` says why), or by choice (`back` returns to iCloud). */
  | { kind: 'scan'; hint?: string; fallback?: string; back?: boolean }
  | { kind: 'confirm'; offer: PairingOffer }
  | { kind: 'connecting'; name: string }
  | { kind: 'done'; name: string }
  | { kind: 'error'; title: string; message: string; again: 'scan' | 'look' };

const ICON = require('../../assets/images/icon.png');
/** While no computer is found, Set Up keeps looking this often (Aero may be opening on one right now). */
const LOOK_AGAIN_MS = 5_000;
/** Nothing on this Apple ID yet: Set Up keeps looking, and connects by itself once Aero opens on a computer. */
const NONE_FOUND =
  'Open Aero on your computer and this iPhone connects by itself, through your Apple ID. If that computer uses another Apple ID, choose Pair iPhone in Aero there and scan the code.';

/** Set Up has shown its first step: the ones after it move in. */
let settled = false;

/** Steps under Aero's picture and name keep them in place; the rest each have their own screen. */
function stage(step: Step): string {
  return step.kind === 'looking' || step.kind === 'choose' || step.kind === 'scan' ? 'welcome' : step.kind;
}

/**
 * Setting up. The Apple ID is the pairing (docs/aero-cloud.md): Aero looks for the Macs with Aero on the person's
 * Apple ID and, with one, just connects (with more, the person picks). The QR code is the way when iCloud can't help:
 * signed out, nothing found, another Apple ID.
 */
export default function Connect() {
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const offer = useLink((state) => state.offer);
  const currentMac = useLink((state) => state.mac);
  const forgotten = useLink((state) => state.forgotten);
  const [step, setStep] = useState<Step>(() => (offer ? { kind: 'scan' } : { kind: 'looking' }));
  const [focused, setFocused] = useState(true);
  const reduced = useReducedMotion();
  const [firstStep] = useState(step);
  useEffect(() => {
    settled = true;
    return () => {
      settled = false;
    };
  }, []);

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
        : { kind: 'error', title: 'That code didn’t work', message: offer.result.message, again: 'scan' },
    );
  }
  useEffect(() => {
    if (offer) useLink.setState({ offer: null });
  }, [offer]);

  const connectThroughCloud = useCallback(async (mac: CloudMac) => {
    setStep({ kind: 'connecting', name: mac.name });
    try {
      const saved = await link.connectThroughCloud(mac);
      void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success);
      setStep({ kind: 'done', name: saved.name });
    } catch (error) {
      void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Error);
      setStep({
        kind: 'error',
        title: 'Couldn’t connect',
        message: error instanceof Error ? error.message : 'Something went wrong. Try again.',
        again: 'look',
      });
    }
  }, []);

  // The step now, for what iCloud finds later (the person may have moved on to the scanner meanwhile).
  const current = useRef(step);
  useEffect(() => {
    current.current = step;
  }, [step]);

  /** What looking in iCloud found, as the next step: only while still looking, or waiting for a Mac to turn up. */
  const found = useCallback(
    (setup: CloudSetup) => {
      const now = current.current;
      const waiting = now.kind === 'looking' || (now.kind === 'scan' && now.fallback !== undefined);
      if (!waiting) return;
      if (connectsAtOnce(setup, forgotten)) {
        void connectThroughCloud(setup.mac);
        return;
      }
      const next = stepFor(setup);
      // Still nothing: the scanner stays as it is.
      if (now.kind === 'scan' && next.kind === 'scan') return;
      setStep(next);
    },
    [forgotten, connectThroughCloud],
  );
  const lookAgain = () => setStep({ kind: 'looking' });

  const looking = step.kind === 'looking';
  useEffect(() => {
    if (!looking) return;
    let active = true;
    void findCloudMacs().then((setup) => active && found(setup));
    return () => {
      active = false;
    };
  }, [looking, found]);

  // Nothing found yet: keep looking while the scanner shows, so a Mac that turns up is used at once.
  const keepLooking = step.kind === 'scan' && step.fallback !== undefined && focused;
  useEffect(() => {
    if (!keepLooking) return;
    const timer = setInterval(() => void findCloudMacs().then(found), LOOK_AGAIN_MS);
    return () => clearInterval(timer);
  }, [keepLooking, found]);

  // Back from Settings (signing in to iCloud, say): look again.
  const signedOut = step.kind === 'signedOut';
  useEffect(() => {
    if (!signedOut) return;
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active') setStep({ kind: 'looking' });
    });
    return () => subscription.remove();
  }, [signedOut]);

  const onScanned = useCallback((data: string) => {
    setStep((current) => {
      if (current.kind !== 'scan') return current;
      if (!isPairingLink(data)) {
        return current.hint ? current : { ...current, hint: 'That isn’t a code from Aero. Look for Pair iPhone in Aero on your computer.' };
      }
      const result = parsePairingLink(data);
      void Haptics.selectionAsync();
      return result.ok
        ? { kind: 'confirm', offer: result.offer }
        : { kind: 'error', title: 'That code didn’t work', message: result.message, again: 'scan' };
    });
  }, []);

  const connect = async (pairing: PairingOffer) => {
    setStep({ kind: 'connecting', name: pairing.macName });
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
        again: 'scan',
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
  const scanInstead = () => setStep({ kind: 'scan', back: cloud.supported });

  return (
    // Each step gives way to the next: the old one fades out as the new one settles in.
    <Animated.View
      key={stage(step)}
      entering={step !== firstStep ? entrance('lift', reduced) : undefined}
      exiting={fadeOut}
      style={[styles.screen, { backgroundColor: colors.background, paddingTop: insets.top, paddingBottom: insets.bottom + 12 }]}
    >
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
      {step.kind === 'looking' ? (
        <Welcome colors={colors}>
          <ActivityIndicator style={styles.spinner} color={colors.secondaryLabel} />
          <Text style={[type.subheadline, styles.centerText, styles.instruction, { color: colors.secondaryLabel }]}>
            Looking for Aero on your Apple ID…
          </Text>
        </Welcome>
      ) : step.kind === 'signedOut' ? (
        <>
          <Center
            colors={colors}
            symbol="icloud.slash"
            tint={colors.secondaryLabel}
            title={step.account === 'noAccount' ? 'Sign in to iCloud' : 'iCloud isn’t available'}
            body={
              step.account === 'noAccount'
                ? 'Aero finds your computer through your Apple ID. Open Settings, sign in with the Apple ID your computer uses, and come back here.'
                : 'Aero finds your computer through your Apple ID, and iCloud isn’t answering right now. Try again in a moment.'
            }
          />
          <PrimaryButton colors={colors} label="Try Again" onPress={lookAgain} />
          <SecondaryButton colors={colors} label="Scan a Code Instead" onPress={scanInstead} />
        </>
      ) : step.kind === 'choose' ? (
        <Choose colors={colors} macs={step.macs} onChoose={(mac) => void connectThroughCloud(mac)} onScan={scanInstead} />
      ) : step.kind === 'notAllowed' ? (
        <>
          <Center
            colors={colors}
            symbol="laptopcomputer"
            tint={colors.accentText}
            title={step.macs.length === 1 ? `Let this iPhone in on ${step.macs[0].name}` : 'Let this iPhone in on your computer'}
            body="Aero found your computer, but it doesn’t allow iPhones on your Apple ID. On your computer, open Aero’s settings and turn on Allow iPhones on my Apple ID."
          />
          <PrimaryButton colors={colors} label="Try Again" onPress={lookAgain} />
          <SecondaryButton colors={colors} label="Scan a Code Instead" onPress={scanInstead} />
        </>
      ) : step.kind === 'scan' ? (
        <Scan
          colors={colors}
          hint={step.hint}
          instruction={step.fallback}
          active={focused}
          onScanned={onScanned}
          onBack={step.back ? lookAgain : undefined}
        />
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
        <Center colors={colors} symbol="laptopcomputer" tint={colors.accentText} title={`Connecting to ${step.name}`}>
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
          {step.again === 'look' ? (
            <>
              <PrimaryButton colors={colors} label="Try Again" onPress={lookAgain} />
              <SecondaryButton colors={colors} label="Scan a Code Instead" onPress={scanInstead} />
            </>
          ) : (
            <PrimaryButton colors={colors} label="Scan again" onPress={() => setStep({ kind: 'scan' })} />
          )}
        </>
      )}
    </Animated.View>
  );
}

/** The step for what iCloud found, when Set Up doesn't just connect. */
function stepFor(setup: CloudSetup): Step {
  switch (setup.kind) {
    case 'unavailable':
      return { kind: 'scan' };
    case 'signedOut':
      return { kind: 'signedOut', account: setup.account };
    case 'none':
      return { kind: 'scan', fallback: NONE_FOUND };
    case 'one':
      return { kind: 'choose', macs: [setup.mac] };
    case 'choose':
      return { kind: 'choose', macs: setup.macs };
    case 'notAllowed':
      return { kind: 'notAllowed', macs: setup.macs };
  }
}

/** Aero's picture, name and what it is, over what comes next. */
function Welcome({ colors, children }: { colors: Palette; children?: React.ReactNode }) {
  const reduced = useReducedMotion();
  const [moved] = useState(() => settled);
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
      {/* Aero's picture and name stay; what's under them settles in as the step changes. */}
      <Animated.View entering={moved ? entrance('lift', reduced) : undefined} style={styles.welcomeBody}>
        {children}
      </Animated.View>
    </ScrollView>
  );
}

/** The Macs with Aero on this Apple ID, to pick the one Aero uses. */
function Choose({
  colors,
  macs,
  onChoose,
  onScan,
}: {
  colors: Palette;
  macs: CloudMac[];
  onChoose: (mac: CloudMac) => void;
  onScan: () => void;
}) {
  const now = useNow(60_000);
  return (
    <Welcome colors={colors}>
      <Text style={[type.headline, styles.chooseTitle, { color: colors.label }]} accessibilityRole="header">
        {macs.length === 1 ? 'Set up Aero with your computer' : 'Which computer should Aero use?'}
      </Text>
      <View style={[styles.group, { backgroundColor: colors.raised }]}>
        {macs.map((mac, index) => {
          const away = isAway(mac, now);
          return (
            <Pressable
              key={mac.id}
              onPress={() => onChoose(mac)}
              accessibilityRole="button"
              accessibilityLabel={away ? `${mac.name}, asleep or offline` : mac.name}
              style={({ pressed }) => [
                styles.row,
                index > 0 ? { borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: colors.separator } : null,
                { opacity: pressed ? 0.6 : 1 },
              ]}
            >
              <Icon name="laptopcomputer" size={22} color={colors.accentText} />
              <View style={styles.rowText}>
                <Text style={[type.body, { color: colors.label }]} numberOfLines={1}>
                  {mac.name}
                </Text>
                {away ? (
                  <Text style={[type.footnote, { color: colors.secondaryLabel }]}>Asleep or offline</Text>
                ) : null}
              </View>
              <Icon name="chevron.right" size={12} weight="semibold" color={colors.tertiaryLabel} />
            </Pressable>
          );
        })}
      </View>
      <Text style={[type.footnote, styles.centerText, styles.instruction, { color: colors.secondaryLabel }]}>
        Aero keeps your conversation and its memory on the computer you choose, and checks with you before it sends, buys
        or deletes anything.
      </Text>
      <SecondaryButton colors={colors} label="Scan a Code Instead" onPress={onScan} />
    </Welcome>
  );
}

function Scan({
  colors,
  hint,
  instruction,
  active,
  onScanned,
  onBack,
}: {
  colors: Palette;
  hint?: string;
  /** In place of the usual instruction (why the code is needed). */
  instruction?: string;
  active: boolean;
  onScanned: (data: string) => void;
  /** Back to finding the computer through iCloud. */
  onBack?: () => void;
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
            ? 'Aero uses the camera only to scan the code Aero shows on your computer.'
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
          The camera isn’t available. Open the pairing link from your computer instead.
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
    <Welcome colors={colors}>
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
        {hint ??
          instruction ??
          // With iCloud there to go back to, the code is for a computer on another Apple ID.
          (onBack
            ? 'For a computer on another Apple ID: open Aero there and choose Pair iPhone, then point this camera at the code.'
            : 'Open Aero on your computer and choose Pair iPhone, then point this camera at the code.')}
      </Text>
      {onBack ? <SecondaryButton colors={colors} label="Find It Through iCloud" onPress={onBack} /> : null}
    </Welcome>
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
        body="Aero keeps your conversation and its memory on this computer, and uses it when something needs doing. It checks with you before it sends, buys or deletes anything."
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
  symbol: 'laptopcomputer' | 'checkmark.circle.fill' | 'exclamationmark.triangle.fill' | 'icloud.slash';
  tint: string;
  title: string;
  body?: string;
  bounce?: boolean;
  children?: React.ReactNode;
}) {
  const reduced = useReducedMotion();
  return (
    <View style={styles.center}>
      {/* "You're all set": the checkmark pops in and bounces, with the success haptic. */}
      <Animated.View
        entering={bounce ? entrance('pop', reduced) : undefined}
        style={[styles.badge, { backgroundColor: symbol === 'laptopcomputer' ? colors.accentSoft : 'transparent' }]}
      >
        <Icon
          name={symbol}
          size={symbol === 'laptopcomputer' ? 46 : 72}
          color={tint}
          animation={bounce && !reduced ? { effect: { type: 'bounce' }, repeating: false } : undefined}
        />
      </Animated.View>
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

function SecondaryButton({ colors, label, onPress }: { colors: Palette; label: string; onPress: () => void }) {
  return (
    <Pressable onPress={onPress} accessibilityRole="button" style={styles.secondary} hitSlop={6}>
      {({ pressed }) => <Text style={[type.body, { color: colors.accentText, opacity: pressed ? 0.5 : 1 }]}>{label}</Text>}
    </Pressable>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  cancel: { position: 'absolute', top: 56, left: 20, zIndex: 1 },
  scanContent: { alignItems: 'center', paddingHorizontal: 32, paddingTop: 56, paddingBottom: 24 },
  welcomeBody: { alignSelf: 'stretch', alignItems: 'center' },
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
  chooseTitle: { alignSelf: 'stretch', marginBottom: 10 },
  group: { alignSelf: 'stretch', borderRadius: 14, overflow: 'hidden' },
  row: { flexDirection: 'row', alignItems: 'center', gap: 12, paddingHorizontal: 16, minHeight: 56, paddingVertical: 10 },
  rowText: { flex: 1, gap: 2 },
});
