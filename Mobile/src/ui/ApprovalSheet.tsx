import * as Haptics from 'expo-haptics';
import { Image } from 'expo-image';
import * as LocalAuthentication from 'expo-local-authentication';
import { useEffect, useState } from 'react';
import { create } from 'zustand';
import { ActivityIndicator, Animated, Easing, Modal, Pressable, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { LinkError } from '@/link/client';
import { link } from '@/link/controller';
import type { ApprovalEvent, Risk } from '@/link/protocol';
import { formatClock } from '@/state/fold';
import { useNow, usePendingApprovals } from '@/state/hooks';
import { useLink, type PendingApproval } from '@/state/store';

import { AppTile } from './apps';
import { Icon } from './Icon';
import { type, usePalette } from './theme';

const NEEDS_AUTHENTICATION: Risk[] = ['purchase', 'delete'];

type Phase = 'hidden' | 'shown' | 'leaving';

/** The places approvals can show, bottom to top: the app, then each screen presented over it while it's up. */
const useHosts = create<{ stack: number[] }>(() => ({ stack: [] }));
let nextHost = 0;

/**
 * Where approvals show. The app has one (`base`), and so does each screen presented over it (Aero's details, the live
 * picture): a sheet in the app's own window can't show over a screen presented above it, so the screen on top shows
 * it. When that screen goes away, the one below shows the approval still waiting.
 */
export function ApprovalHost({ base = false }: { base?: boolean }) {
  const [id] = useState(() => (nextHost += 1));
  useEffect(() => {
    useHosts.setState((state) => ({ stack: base ? [id, ...state.stack] : [...state.stack, id] }));
    return () => useHosts.setState((state) => ({ stack: state.stack.filter((entry) => entry !== id) }));
  }, [id, base]);
  const onTop = useHosts((state) => state.stack.at(-1) === id);
  return onTop ? <ApprovalSheet /> : null;
}

/**
 * Asks the user about a risky action, over everything in the app, one approval at a time. It leaves by itself when the
 * approval is answered anywhere (this phone, another device, or the Mac) or expires.
 */
export function ApprovalSheet() {
  const pending = usePendingApprovals();
  const head = pending[0] ?? null;
  const [shown, setShown] = useState<PendingApproval | null>(null);
  const [phase, setPhase] = useState<Phase>('hidden');
  const [modalVisible, setModalVisible] = useState(false);
  const [progress] = useState(() => new Animated.Value(0));

  // Which approval is on screen follows the queue: show the next one when idle, keep the shown one current, and leave
  // once it's no longer first (answered, expired, or gone).
  if (phase === 'hidden' && head) {
    setShown(head);
    setPhase('shown');
    setModalVisible(true);
  } else if (phase === 'hidden' && !head && modalVisible) {
    setModalVisible(false);
  } else if (phase === 'shown' && shown) {
    if (head && head.event.approval_id === shown.event.approval_id) {
      if (head.event !== shown.event) setShown(head);
    } else {
      setPhase('leaving');
    }
  }

  useEffect(() => {
    if (phase === 'shown') {
      progress.setValue(0);
      Animated.spring(progress, { toValue: 1, damping: 22, stiffness: 220, mass: 1, useNativeDriver: true }).start();
      void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Warning);
    } else if (phase === 'leaving') {
      Animated.timing(progress, {
        toValue: 0,
        duration: 240,
        easing: Easing.in(Easing.cubic),
        useNativeDriver: true,
      }).start(() => {
        setShown(null);
        setPhase('hidden');
      });
    }
  }, [phase, progress]);

  return (
    <Modal visible={modalVisible} transparent animationType="none" statusBarTranslucent onRequestClose={() => {}}>
      {shown ? (
        <SheetContent
          key={shown.event.approval_id}
          approval={shown.event}
          progress={progress}
          position={pending.length > 1 ? `1 of ${pending.length}` : null}
        />
      ) : null}
    </Modal>
  );
}

function SheetContent({
  approval,
  progress,
  position,
}: {
  approval: ApprovalEvent;
  progress: Animated.Value;
  position: string | null;
}) {
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const { height: screenHeight } = useWindowDimensions();
  const clockOffset = useLink((state) => state.clockOffset);
  const now = useNow(500);
  const [busy, setBusy] = useState<'approve' | 'deny' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [aspect, setAspect] = useState(1.5);

  const remaining = approval.expires_at - (now + clockOffset);
  const expired = remaining <= 0;
  const needsAuthentication = approval.risks.some((risk) => NEEDS_AUTHENTICATION.includes(risk));
  const action = approval.title.replace(/\?+\s*$/, '');

  useEffect(() => {
    if (!expired) return;
    const timer = setTimeout(() => link.dismissApproval(approval.approval_id), 1600);
    return () => clearTimeout(timer);
  }, [expired, approval.approval_id]);

  const answer = async (decision: 'approve' | 'deny') => {
    if (busy || expired) return;
    setError(null);
    if (decision === 'approve' && needsAuthentication) {
      const result = await LocalAuthentication.authenticateAsync({
        promptMessage: action,
        cancelLabel: 'Cancel',
        disableDeviceFallback: false,
      });
      if (!result.success) {
        if (['not_enrolled', 'passcode_not_set', 'not_available'].includes(result.error)) {
          setError('Set up Face ID or a passcode on this iPhone to allow purchases and deletions.');
        } else if (!['user_cancel', 'system_cancel', 'app_cancel'].includes(result.error)) {
          setError('That didn’t confirm it was you. Try again.');
        }
        return;
      }
    }
    setBusy(decision);
    try {
      await link.respond(approval.approval_id, decision);
      if (decision === 'approve') void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success);
      else void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
    } catch (failure) {
      setBusy(null);
      if (failure instanceof LinkError && failure.code === 'not_found') return;
      setError(failure instanceof Error ? failure.message : 'Couldn’t reach Aero. Try again.');
    }
  };

  const translateY = progress.interpolate({ inputRange: [0, 1], outputRange: [screenHeight * 0.7, 0] });
  const imageMaxHeight = Math.min(260, screenHeight * 0.3);

  return (
    <View style={styles.root} accessibilityViewIsModal>
      <Animated.View style={[StyleSheet.absoluteFill, { backgroundColor: colors.scrim, opacity: progress }]} />
      <Animated.View
        style={[
          styles.sheet,
          { backgroundColor: colors.sheetBackground, paddingBottom: insets.bottom + 12, transform: [{ translateY }] },
        ]}
      >
        <View style={styles.header}>
          <View style={styles.app}>
            <AppTile name={approval.app?.name} size={24} />
            <Text style={[type.subheadline, styles.appName, { color: colors.label }]}>
              {approval.app?.name ?? 'Your computer'}
            </Text>
          </View>
          <View style={styles.headerRight}>
            {position ? <Text style={[type.footnote, { color: colors.secondaryLabel }]}>{position}</Text> : null}
            <View style={[styles.timer, { backgroundColor: expired ? colors.redSoft : colors.tertiaryFill }]}>
              <Icon name="timer" size={12} weight="semibold" color={expired ? colors.red : colors.secondaryLabel} />
              <Text
                style={[
                  type.footnote,
                  { color: expired ? colors.red : colors.secondaryLabel, fontVariant: ['tabular-nums'], fontWeight: '600' },
                ]}
                accessibilityLabel={expired ? 'Expired' : `Expires in ${Math.ceil(remaining / 1000)} seconds`}
              >
                {expired ? 'Expired' : formatClock(remaining + 999)}
              </Text>
            </View>
          </View>
        </View>

        {approval.image ? (
          <View style={[styles.imageFrame, { borderColor: colors.imageBorder, backgroundColor: colors.tertiaryFill }]}>
            <Image
              source={{ uri: `data:image/jpeg;base64,${approval.image}` }}
              style={{ width: '100%', aspectRatio: aspect, maxHeight: imageMaxHeight }}
              contentFit="contain"
              onLoad={(event) => {
                const { width, height } = event.source;
                if (width > 0 && height > 0) setAspect(width / height);
              }}
              accessibilityLabel={`The ${approval.app?.name ?? 'computer'} window as it is now`}
            />
          </View>
        ) : null}

        <Text style={[type.title1, styles.title, { color: colors.label }]} accessibilityRole="header">
          {approval.title}
        </Text>
        {approval.detail ? (
          <Text style={[type.body, styles.detail, { color: colors.secondaryLabel }]}>{approval.detail}</Text>
        ) : null}
        {error ? <Text style={[type.footnote, styles.error, { color: colors.red }]}>{error}</Text> : null}
        {expired ? (
          <Text style={[type.footnote, styles.error, { color: colors.secondaryLabel }]}>
            This waited too long, so Aero didn’t do it.
          </Text>
        ) : null}

        <View style={styles.buttons}>
          <Pressable
            onPress={() => answer('deny')}
            disabled={!!busy || expired}
            accessibilityRole="button"
            accessibilityLabel={`Don't allow: ${action}`}
            style={({ pressed }) => [
              styles.button,
              { backgroundColor: colors.fill, opacity: expired ? 0.4 : pressed ? 0.7 : 1 },
            ]}
          >
            {busy === 'deny' ? (
              <ActivityIndicator color={colors.label} />
            ) : (
              <Text style={[type.headline, { color: colors.label }]}>Don’t allow</Text>
            )}
          </Pressable>
          <Pressable
            onPress={() => answer('approve')}
            disabled={!!busy || expired}
            accessibilityRole="button"
            accessibilityLabel={`Allow: ${action}`}
            accessibilityHint={needsAuthentication ? 'Asks for Face ID or your passcode first' : undefined}
            style={({ pressed }) => [
              styles.button,
              { backgroundColor: colors.accent, opacity: expired ? 0.4 : pressed ? 0.8 : 1 },
            ]}
          >
            {busy === 'approve' ? (
              <ActivityIndicator color={colors.onAccent} />
            ) : (
              <View style={styles.allow}>
                {needsAuthentication ? <Icon name="faceid" size={18} weight="semibold" color={colors.onAccent} /> : null}
                <Text style={[type.headline, { color: colors.onAccent }]}>Allow</Text>
              </View>
            )}
          </Pressable>
        </View>
      </Animated.View>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, justifyContent: 'flex-end' },
  sheet: {
    borderTopLeftRadius: 32,
    borderTopRightRadius: 32,
    paddingHorizontal: 20,
    paddingTop: 18,
  },
  header: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginBottom: 14 },
  app: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  appName: { fontWeight: '600' },
  headerRight: { flexDirection: 'row', alignItems: 'center', gap: 10 },
  timer: { flexDirection: 'row', alignItems: 'center', gap: 4, paddingHorizontal: 9, height: 26, borderRadius: 13 },
  imageFrame: {
    borderRadius: 16,
    overflow: 'hidden',
    borderWidth: StyleSheet.hairlineWidth,
    alignItems: 'center',
    marginBottom: 20,
  },
  title: { textAlign: 'center' },
  detail: { textAlign: 'center', marginTop: 6 },
  error: { textAlign: 'center', marginTop: 10 },
  buttons: { flexDirection: 'row', gap: 12, marginTop: 24 },
  button: { flex: 1, height: 54, borderRadius: 27, alignItems: 'center', justifyContent: 'center' },
  allow: { flexDirection: 'row', alignItems: 'center', gap: 8 },
});
