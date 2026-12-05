import * as Haptics from 'expo-haptics';
import { router, useIsFocused } from 'expo-router';
import { useCallback, useEffect, useRef, useState } from 'react';
import { ActivityIndicator, AppState, Linking, Pressable, StyleSheet, Text, View } from 'react-native';
import Animated, { useReducedMotion } from 'react-native-reanimated';

import { isAway, type CloudAccount, type CloudMac } from '@/link/cloud';
import { link } from '@/link/controller';
import { findCloudMacs, type CloudSetup } from '@/link/discovery';
import { agree, agreedNow, hasAgreed, PRIVACY_URL, SITE_URL } from '@/state/consent';
import { useNow } from '@/state/hooks';

import { Avatar } from '../Avatar';
import { Icon, type SymbolName } from '../Icon';
import { entrance, fadeOut } from '../motion';
import { PressableScale } from '../Moving';
import { type, usePalette, type Palette } from '../theme';

/** While no computer is found, it looks again this often (Hench may be opening on one right now). */
const LOOK_AGAIN_MS = 8_000;

type Look =
  | { kind: 'looking' }
  | { kind: 'found'; macs: CloudMac[] }
  | { kind: 'none' }
  | { kind: 'signedOut'; account: CloudAccount }
  | { kind: 'notAllowed'; macs: CloudMac[] }
  /** This build has no iCloud: only a code. */
  | { kind: 'unavailable' }
  | { kind: 'connecting'; name: string }
  | { kind: 'failed'; message: string };

function lookFor(setup: CloudSetup): Look {
  switch (setup.kind) {
    case 'unavailable':
      return { kind: 'unavailable' };
    case 'signedOut':
      return { kind: 'signedOut', account: setup.account };
    case 'none':
      return { kind: 'none' };
    case 'one':
      return { kind: 'found', macs: [setup.mac] };
    case 'choose':
      return { kind: 'found', macs: setup.macs };
    case 'notAllowed':
      return { kind: 'notAllowed', macs: setup.macs };
  }
}

/**
 * Setting up, in the conversation, under Hench's first message, while there's no computer yet (the demo answers what
 * they text meanwhile): first that what they text goes to Claude, by Anthropic, then the computer Hench works on,
 * found through their Apple ID (docs/hench-cloud.md). A code to scan is the Connect screen.
 */
export function SetupCards() {
  const [agreed, setAgreed] = useState<boolean | null>(() => agreedNow());
  const reduced = useReducedMotion();
  useEffect(() => {
    if (agreed !== null) return;
    let active = true;
    void hasAgreed().then((known) => active && setAgreed(known));
    return () => {
      active = false;
    };
  }, [agreed]);

  if (agreed === null) return null;
  return agreed ? (
    <Animated.View key="computer" entering={entrance('lift', reduced)}>
      <ComputerCard />
    </Animated.View>
  ) : (
    <Animated.View key="consent" exiting={fadeOut}>
      <ConsentCard
        onAgree={() => {
          void Haptics.selectionAsync();
          void agree();
          setAgreed(true);
        }}
      />
    </Animated.View>
  );
}

/**
 * Asked once, before this iPhone connects to a computer: Hench thinks with Claude, so what they text it goes to
 * Anthropic. The demo sends nothing anywhere, so it answers before this.
 */
function ConsentCard({ onAgree }: { onAgree: () => void }) {
  const colors = usePalette();
  return (
    <View style={[styles.card, { backgroundColor: colors.raised }]}>
      <Title colors={colors} text="I think with Claude" />
      <Text style={[type.subheadline, styles.body, { color: colors.secondaryLabel }]}>
        To answer you, I send Claude, an AI model made by Anthropic, what you text me and what I read to do the job: an
        email, an event, a web page, a picture of a window.
      </Text>
      <View style={styles.points}>
        <Point
          colors={colors}
          symbol="laptopcomputer"
          text="It goes from your own computer, through your own Claude account, under Anthropic’s privacy policy."
        />
        <Point colors={colors} symbol="lock.fill" text="I have no servers. The people who make me never see your messages." />
        <Point
          colors={colors}
          symbol="hand.raised.fill"
          text="Claude never sees your passwords, and I ask you before I send, buy or delete anything."
        />
      </View>
      <View style={styles.buttons}>
        <Button colors={colors} label="Privacy Policy" onPress={() => void Linking.openURL(PRIVACY_URL)} role="link" />
        <Button colors={colors} label="Agree" onPress={onAgree} primary />
      </View>
    </View>
  );
}

/** The computer Hench works on: found through their Apple ID, set up with a tap. */
function ComputerCard() {
  const colors = usePalette();
  const focused = useIsFocused();
  const now = useNow(60_000);
  const [look, setLook] = useState<Look>({ kind: 'looking' });
  const current = useRef(look);
  useEffect(() => {
    current.current = look;
  }, [look]);

  /** What iCloud found replaces the card only while it's still waiting for a computer. */
  const show = useCallback((setup: CloudSetup) => {
    const now = current.current.kind;
    if (now === 'connecting' || now === 'found') return;
    setLook(lookFor(setup));
  }, []);
  const lookAgain = useCallback(
    (visibly: boolean) => {
      if (visibly) setLook({ kind: 'looking' });
      void findCloudMacs().then(show);
    },
    [show],
  );

  useEffect(() => {
    let active = true;
    void findCloudMacs().then((setup) => active && show(setup));
    return () => {
      active = false;
    };
  }, [show]);

  // Nothing yet: look again every few seconds while the conversation shows, and when they come back from Settings.
  const waiting = look.kind === 'none' || look.kind === 'signedOut' || look.kind === 'notAllowed';
  useEffect(() => {
    if (!waiting || !focused) return;
    const timer = setInterval(() => {
      if (AppState.currentState === 'active') lookAgain(false);
    }, LOOK_AGAIN_MS);
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active') lookAgain(false);
    });
    return () => {
      clearInterval(timer);
      subscription.remove();
    };
  }, [waiting, focused, lookAgain]);

  const setUp = async (mac: CloudMac) => {
    setLook({ kind: 'connecting', name: mac.name });
    try {
      await link.connectThroughCloud(mac);
      // The conversation is the real one now, and this card goes with the demo.
      void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success);
    } catch (error) {
      void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Error);
      setLook({ kind: 'failed', message: error instanceof Error ? error.message : 'Something went wrong. Try again.' });
    }
  };
  const scan = () => router.push({ pathname: '/connect', params: { scan: '1' } });
  const retry = () => lookAgain(true);

  return (
    <View style={[styles.card, { backgroundColor: colors.raised }]}>
      <Title colors={colors} symbol="laptopcomputer" text="Your Mac" />
      {look.kind === 'looking' ? (
        <Busy colors={colors} text="Looking for Hench on your Apple ID…" />
      ) : look.kind === 'connecting' ? (
        <Busy colors={colors} text={`Connecting to ${look.name}…`} />
      ) : look.kind === 'found' ? (
        <>
          <Text style={[type.subheadline, styles.body, { color: colors.secondaryLabel }]}>
            {look.macs.length === 1
              ? 'I found Hench on your Mac. Set it up, and I’ll work there, in your own apps.'
              : 'I found Hench on more than one computer. Which one should I use?'}
          </Text>
          <View style={[styles.macs, { borderColor: colors.separator }]}>
            {look.macs.map((mac, index) => (
              <View
                key={mac.id}
                style={[styles.mac, index > 0 ? { borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: colors.separator } : null]}
              >
                <View style={styles.macName}>
                  <Text style={[type.body, { color: colors.label }]} numberOfLines={1}>
                    {mac.name}
                  </Text>
                  {isAway(mac, now) ? (
                    <Text style={[type.footnote, { color: colors.secondaryLabel }]}>Asleep or offline</Text>
                  ) : null}
                </View>
                <Button colors={colors} label="Set Up" onPress={() => void setUp(mac)} primary small />
              </View>
            ))}
          </View>
          <Links colors={colors} links={[{ label: 'Scan a Code Instead', onPress: scan }]} />
        </>
      ) : look.kind === 'none' ? (
        <>
          <Text style={[type.subheadline, styles.body, { color: colors.secondaryLabel }]}>
            I work on your Mac. Open Hench there, and this iPhone connects by itself, through your Apple ID. If it uses
            another Apple ID, choose Pair iPhone in Hench there and scan the code.
          </Text>
          <Links
            colors={colors}
            links={[
              { label: 'About Hench for Mac', onPress: () => void Linking.openURL(SITE_URL), role: 'link' },
              { label: 'Scan a Code', onPress: scan },
            ]}
          />
        </>
      ) : look.kind === 'signedOut' ? (
        <>
          <Text style={[type.subheadline, styles.body, { color: colors.secondaryLabel }]}>
            {look.account === 'noAccount'
              ? 'I find your Mac through your Apple ID. In Settings, sign in to iCloud with the Apple ID your Mac uses, then come back.'
              : 'I find your Mac through your Apple ID, and iCloud isn’t answering right now.'}
          </Text>
          <Links colors={colors} links={[{ label: 'Try Again', onPress: retry }, { label: 'Scan a Code', onPress: scan }]} />
        </>
      ) : look.kind === 'notAllowed' ? (
        <>
          <Text style={[type.subheadline, styles.body, { color: colors.secondaryLabel }]}>
            {`I found ${look.macs.length === 1 ? look.macs[0].name : 'your Mac'}, but it doesn’t let iPhones in through your Apple ID. In Hench’s settings there, turn on Allow iPhones on my Apple ID.`}
          </Text>
          <Links colors={colors} links={[{ label: 'Try Again', onPress: retry }, { label: 'Scan a Code', onPress: scan }]} />
        </>
      ) : look.kind === 'unavailable' ? (
        <>
          <Text style={[type.subheadline, styles.body, { color: colors.secondaryLabel }]}>
            I work on your Mac. Choose Pair iPhone in Hench there, and scan the code.
          </Text>
          <View style={styles.buttons}>
            <Button colors={colors} label="Scan a Code" onPress={scan} primary />
          </View>
          <Links
            colors={colors}
            links={[{ label: 'About Hench for Mac', onPress: () => void Linking.openURL(SITE_URL), role: 'link' }]}
          />
        </>
      ) : (
        <>
          <Text style={[type.subheadline, styles.body, { color: colors.secondaryLabel }]}>{look.message}</Text>
          <Links colors={colors} links={[{ label: 'Try Again', onPress: retry }, { label: 'Scan a Code', onPress: scan }]} />
        </>
      )}
    </View>
  );
}

/** The card's title, after Hench's picture (it's Hench talking), or a symbol for what it's about. */
function Title({ colors, symbol, text }: { colors: Palette; symbol?: SymbolName; text: string }) {
  return (
    <View style={styles.title}>
      {symbol ? <Icon name={symbol} size={17} color={colors.label} /> : <Avatar size={22} />}
      <Text style={[type.headline, { color: colors.label }]} accessibilityRole="header">
        {text}
      </Text>
    </View>
  );
}

function Point({ colors, symbol, text }: { colors: Palette; symbol: SymbolName; text: string }) {
  return (
    <View style={styles.point}>
      <View style={styles.pointIcon}>
        <Icon name={symbol} size={15} color={colors.secondaryLabel} />
      </View>
      <Text style={[type.footnote, styles.pointText, { color: colors.label }]}>{text}</Text>
    </View>
  );
}

function Busy({ colors, text }: { colors: Palette; text: string }) {
  return (
    <View style={styles.busy}>
      <ActivityIndicator color={colors.secondaryLabel} />
      <Text style={[type.subheadline, { color: colors.secondaryLabel }]}>{text}</Text>
    </View>
  );
}

function Button({
  colors,
  label,
  onPress,
  primary,
  small,
  role = 'button',
}: {
  colors: Palette;
  label: string;
  onPress: () => void;
  primary?: boolean;
  small?: boolean;
  role?: 'button' | 'link';
}) {
  return (
    <PressableScale
      onPress={onPress}
      accessibilityRole={role}
      style={[
        small ? styles.smallButton : styles.button,
        { backgroundColor: primary ? colors.accent : colors.fill },
      ]}
    >
      <Text style={[small ? type.subheadline : type.headline, styles.buttonLabel, { color: primary ? colors.onAccent : colors.label }]}>
        {label}
      </Text>
    </PressableScale>
  );
}

type LinkItem = { label: string; onPress: () => void; role?: 'button' | 'link' };

/** Other ways, as text buttons under the card's own. */
function Links({ colors, links }: { colors: Palette; links: LinkItem[] }) {
  return (
    <View style={styles.links}>
      {links.map((item, index) => (
        <View key={item.label} style={styles.linkPair}>
          {index > 0 ? <Text style={[type.footnote, { color: colors.tertiaryLabel }]}>·</Text> : null}
          <Pressable onPress={item.onPress} accessibilityRole={item.role ?? 'button'} hitSlop={8}>
            {({ pressed }) => (
              <Text style={[type.footnote, styles.linkLabel, { color: colors.accentText, opacity: pressed ? 0.5 : 1 }]}>
                {item.label}
              </Text>
            )}
          </Pressable>
        </View>
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  card: { borderRadius: 18, padding: 16 },
  title: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  body: { marginTop: 6 },
  points: { gap: 10, marginTop: 14 },
  point: { flexDirection: 'row', gap: 10, alignItems: 'flex-start' },
  pointIcon: { width: 20, alignItems: 'center', paddingTop: 1 },
  pointText: { flex: 1 },
  buttons: { flexDirection: 'row', gap: 10, marginTop: 16 },
  button: { flex: 1, height: 48, borderRadius: 24, alignItems: 'center', justifyContent: 'center', paddingHorizontal: 12 },
  smallButton: { height: 34, borderRadius: 17, alignItems: 'center', justifyContent: 'center', paddingHorizontal: 16 },
  buttonLabel: { textAlign: 'center' },
  busy: { flexDirection: 'row', alignItems: 'center', gap: 10, marginTop: 12 },
  macs: { marginTop: 12, borderTopWidth: StyleSheet.hairlineWidth },
  mac: { flexDirection: 'row', alignItems: 'center', gap: 12, paddingVertical: 10 },
  macName: { flex: 1 },
  links: { flexDirection: 'row', flexWrap: 'wrap', alignItems: 'center', gap: 8, marginTop: 12 },
  linkPair: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  linkLabel: { fontWeight: '600' },
});
